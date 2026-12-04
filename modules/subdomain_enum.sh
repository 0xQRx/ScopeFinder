#!/bin/bash
# Subdomain enumeration from multiple sources
#
# Pipeline:
#   1. PASSIVE   — subfinder (keyed) + godigger + crt.sh/crt.name + shosubgo
#   2. RESOLVE   — dnsx validates passive names against trusted resolvers,
#                  detects the apex wildcard so brute results can be filtered
#   3. BRUTE     — puredns + DNS wordlist (wildcard-filtered)
#   4. PERMUTE   — alterx mutates known-good names, puredns resolves
#   5. MERGE     — union everything into subdomains.txt (all names, for httpx),
#                  resolvable-only into resolved_subdomains.txt
#
# Stages 2-4 (and subfinder's -rlist) only run with --dns-brute (ScopeFinder.sh
# exports SF_DNS_BRUTE_MODE=1). They send a large volume of DNS queries, enough
# to overwhelm a home router, so the default run is passive only. Within
# --dns-brute, SF_DNS_BRUTE=0 / SF_DNS_PERMUTE=0 drop a single stage.
#
# The query rate to the resolvers (dnsx, puredns) is capped by SF_DNS_RATE
# (default 50 q/s).
# Stages 2-4 also self-skip if their tools/resolvers/wordlist are absent.
# Examples:
#   ScopeFinder example.com                                   # passive only
#   ScopeFinder example.com --dns-brute                       # + resolve, brute, permute
#   ScopeFinder example.com --dns-brute --replay subdomain_enum   # add them to an existing run
#   SF_DNS_RATE=200 ScopeFinder example.com --dns-brute       # faster, if your link copes
#   SF_DNS_PERMUTE=0 ScopeFinder example.com --dns-brute      # brute force, no permutations

MODULE_NAME="subdomain_enum"
MODULE_DESC="Enumerate subdomains using subfinder, godigger, crtsh-tool, shosubgo, then resolve (dnsx) and optionally brute/permute (puredns, alterx)"

# ---- tunables (env-overridable) ----
RESOLVERS_FILE="${SF_RESOLVERS:-/resolvers/resolvers.txt}"
DNS_WORDLIST="${SF_DNS_WORDLIST:-/wordlists/dns-subdomains.txt}"
DNS_RATE="${SF_DNS_RATE:-50}"
DNS_THREADS="${SF_DNS_THREADS:-50}"

module_init() {
    # Create output directories
    mkdir -p "${DIRS[SUBDOMAINS]}"

    # Set up output files
    SUBDOMAINS_FILE="${DIRS[SUBDOMAINS]}/${FILES[SUBDOMAINS]}"
    WILDCARD_FILE="${DIRS[SUBDOMAINS]}/${FILES[WILDCARD_SUBDOMAINS]}"
    RESOLVED_FILE="${DIRS[SUBDOMAINS]}/resolved_subdomains.txt"
    BRUTE_FILE="${DIRS[SUBDOMAINS]}/brute_subdomains.txt"
    PERM_FILE="${DIRS[SUBDOMAINS]}/permutation_subdomains.txt"
    WILDCARD_ROOTS_FILE="${DIRS[SUBDOMAINS]}/wildcard_roots.txt"

    # Prefer the freshly validated resolver list from resolver_refresh over the
    # image's baseline list, unless SF_RESOLVERS explicitly pins one.
    local validated_resolvers="${DIRS[RESOLVERS]}/${FILES[RESOLVERS]}"
    if [[ -z "${SF_RESOLVERS:-}" ]] && check_file "$validated_resolvers"; then
        RESOLVERS_FILE="$validated_resolvers"
    fi
}

# Keep only well-formed hostnames; drop DNS-only (_dmarc, _domainkey ...),
# tool error/warning strings, and JSON noise. Operates in place.
_clean_hostnames() {
    local file=$1
    [[ -f "$file" ]] || return 0
    # Always replace the file: grep exits 1 when NO line is a valid hostname,
    # and a "grep > f.clean && mv" chain would then skip the mv and leave the
    # file full of tool error strings (e.g. "Error fetching subdomains ...:
    # invalid API key") - exactly the case this filter exists for.
    { grep -E '^[a-zA-Z0-9][a-zA-Z0-9.-]*\.[a-zA-Z]{2,}$' "$file" 2>/dev/null || true; } \
        > "${file}.clean"
    mv -f "${file}.clean" "$file"
}

# ---------- Stage 1: passive collection ----------
_passive_collect() {
    log_info "[passive] Collecting from passive sources for: $DOMAIN"

    # subfinder (now keyed via .config/subfinder/provider-config.yaml). Pass the
    # active resolver list (validated by resolver_refresh when present) so
    # subfinder's active resolution doesn't degrade on stale resolvers.
    log_info "[passive] subfinder..."
    local resolver_flag=()
    if _dns_brute_mode && check_file "$RESOLVERS_FILE"; then
        resolver_flag=(-rlist "$RESOLVERS_FILE")
        log_info "[passive] Using $(grep -c . "$RESOLVERS_FILE") resolvers (-rlist $RESOLVERS_FILE)"
    fi
    subfinder -d "$DOMAIN" -all -recursive -silent "${resolver_flag[@]}" >> "$SUBDOMAINS_FILE" 2>/dev/null || true

    # godigger
    log_info "[passive] godigger..."
    godigger -domain "$DOMAIN" -search subdomains -t 20 >> "$SUBDOMAINS_FILE" 2>/dev/null || true

    # crtsh-tool (CT logs)
    log_info "[passive] crtsh-tool..."
    local crtsh_out
    crtsh_out=$(crtsh-tool --domain "$DOMAIN" 2>/dev/null || true)
    echo "$crtsh_out" | grep -v '[DEBUG]' | grep -v '\*\.' >> "$SUBDOMAINS_FILE" || true
    echo "$crtsh_out" | grep -v '[DEBUG]' | grep '\*\.' >> "$WILDCARD_FILE" || true

    # crt.name (plaintext, one hostname per line; may include *. wildcards)
    log_info "[passive] crt.name..."
    pick_user_agent
    local crtname_out
    crtname_out=$(curl -s --max-time 60 -A "$SELECTED_UA" \
        "https://crt.name/v1/search?apex=${DOMAIN}" 2>/dev/null || true)
    echo "$crtname_out" | grep -v '\*\.' >> "$SUBDOMAINS_FILE" || true
    echo "$crtname_out" | grep '\*\.' >> "$WILDCARD_FILE" || true

    # shosubgo (Shodan)
    log_info "[passive] shosubgo..."
    if [[ -n "${SHODAN_API_KEY:-}" ]]; then
        local shosubgo_out
        shosubgo_out=$(shosubgo -d "$DOMAIN" -s "$SHODAN_API_KEY" 2>/dev/null || true)
        echo "$shosubgo_out" | grep -v 'No subdomains found' | grep -v 'apishodan.JsonSubDomain' | grep -v '\*\.' >> "$SUBDOMAINS_FILE" || true
        echo "$shosubgo_out" | grep '\*\.' >> "$WILDCARD_FILE" || true
    else
        log_warn "[passive] Skipping shosubgo - SHODAN_API_KEY not set"
    fi

    _clean_hostnames "$SUBDOMAINS_FILE"
    dedupe_file "$SUBDOMAINS_FILE"
    dedupe_file "$WILDCARD_FILE"
}

# Was --dns-brute given? (gates every active DNS stage)
_dns_brute_mode() {
    [[ "${SF_DNS_BRUTE_MODE:-0}" == "1" ]]
}

# Are the resolver list + dnsx available for the active DNS stages?
_dns_ready() {
    if ! command -v dnsx >/dev/null 2>&1; then
        log_warn "[dns] dnsx not installed - skipping resolve/validate (passive-only build)"
        return 1
    fi
    if [[ ! -s "$RESOLVERS_FILE" ]]; then
        log_warn "[dns] resolver list missing ($RESOLVERS_FILE) - skipping active DNS stages"
        return 1
    fi
    return 0
}

# ---------- Stage 2: resolve/validate passive names + wildcard detection ----------
_resolve_passive() {
    _dns_brute_mode || return 0
    _dns_ready || return 0
    [[ -s "$SUBDOMAINS_FILE" ]] || return 0

    log_info "[resolve] dnsx validating $(wc -l < "$SUBDOMAINS_FILE") passive names..."
    # -wd flags apex wildcard so downstream brute/permute can be filtered.
    dnsx -l "$SUBDOMAINS_FILE" -r "$RESOLVERS_FILE" \
         -t "$DNS_THREADS" -rl "$DNS_RATE" -silent -wd "$DOMAIN" \
         -o "$RESOLVED_FILE" 2>/dev/null || true
    _clean_hostnames "$RESOLVED_FILE"
    dedupe_file "$RESOLVED_FILE"
    local n=0; [[ -f "$RESOLVED_FILE" ]] && n=$(wc -l < "$RESOLVED_FILE")
    log_info "[resolve] $n passive names resolve"
}

# ---------- Stage 3: DNS brute force (gated) ----------
_brute() {
    _dns_brute_mode || return 0
    [[ "${SF_DNS_BRUTE:-1}" == "1" ]] || { log_info "[brute] disabled (SF_DNS_BRUTE=0)"; return 0; }
    if ! command -v puredns >/dev/null 2>&1; then
        log_warn "[brute] puredns not installed - skipping"; return 0
    fi
    if [[ ! -s "$RESOLVERS_FILE" || ! -s "$DNS_WORDLIST" ]]; then
        log_warn "[brute] resolver list or wordlist missing - skipping"; return 0
    fi
    log_info "[brute] puredns bruteforce ($(wc -l < "$DNS_WORDLIST") words, rate=$DNS_RATE) — wildcard-filtered..."
    puredns bruteforce "$DNS_WORDLIST" "$DOMAIN" \
        -r "$RESOLVERS_FILE" --rate-limit "$DNS_RATE" \
        --quiet --write "$BRUTE_FILE" 2>/dev/null || true
    _clean_hostnames "$BRUTE_FILE"
    dedupe_file "$BRUTE_FILE"
    local n=0; [[ -f "$BRUTE_FILE" ]] && n=$(wc -l < "$BRUTE_FILE")
    log_info "[brute] $n names found via brute force"
}

# ---------- Stage 4: permutation scanning (gated) ----------
_permute() {
    _dns_brute_mode || return 0
    [[ "${SF_DNS_PERMUTE:-1}" == "1" ]] || { log_info "[permute] disabled (SF_DNS_PERMUTE=0)"; return 0; }
    if ! command -v alterx >/dev/null 2>&1 || ! command -v puredns >/dev/null 2>&1; then
        log_warn "[permute] alterx/puredns not installed - skipping"; return 0
    fi
    if [[ ! -s "$RESOLVERS_FILE" ]]; then
        log_warn "[permute] resolver list missing - skipping"; return 0
    fi
    # Seed permutations from known-good names (resolved passive + brute hits).
    local seed="${DIRS[SUBDOMAINS]}/.perm_seed.txt"
    : > "$seed"
    [[ -s "$RESOLVED_FILE" ]] && cat "$RESOLVED_FILE" >> "$seed"
    [[ -s "$BRUTE_FILE" ]]    && cat "$BRUTE_FILE"    >> "$seed"
    dedupe_file "$seed"
    if [[ ! -s "$seed" ]]; then
        log_warn "[permute] no resolved seed names - skipping"; rm -f "$seed"; return 0
    fi
    log_info "[permute] alterx generating permutations from $(wc -l < "$seed") seeds, puredns resolving..."
    local perms="${DIRS[SUBDOMAINS]}/.perm_candidates.txt"
    alterx -l "$seed" -silent 2>/dev/null | sort -u > "$perms" || true
    if [[ -s "$perms" ]]; then
        puredns resolve "$perms" -r "$RESOLVERS_FILE" --rate-limit "$DNS_RATE" \
            --quiet --write "$PERM_FILE" 2>/dev/null || true
        _clean_hostnames "$PERM_FILE"
        dedupe_file "$PERM_FILE"
    fi
    rm -f "$seed" "$perms"
    local n=0; [[ -f "$PERM_FILE" ]] && n=$(wc -l < "$PERM_FILE")
    log_info "[permute] $n names found via permutation"
}

# ---------- Stage 5: merge ----------
_merge() {
    # All discovered names -> subdomains.txt (the downstream contract for httpx).
    # The supplied domain is itself in scope, but passive sources rarely list
    # the apex, so without this it was never probed/crawled unless some source
    # happened to return it - and with no passive hits the entire web chain
    # downstream ran on empty input.
    printf '%s\n' "$DOMAIN" >> "$SUBDOMAINS_FILE"
    for f in "$BRUTE_FILE" "$PERM_FILE"; do
        [[ -s "$f" ]] && cat "$f" >> "$SUBDOMAINS_FILE"
    done
    _clean_hostnames "$SUBDOMAINS_FILE"
    dedupe_file "$SUBDOMAINS_FILE"

    # Resolvable-only union -> resolved_subdomains.txt (validated seed/artifact).
    if _dns_brute_mode && command -v dnsx >/dev/null 2>&1 && [[ -s "$RESOLVERS_FILE" ]]; then
        { [[ -s "$RESOLVED_FILE" ]] && cat "$RESOLVED_FILE"
          [[ -s "$BRUTE_FILE" ]]    && cat "$BRUTE_FILE"
          [[ -s "$PERM_FILE" ]]     && cat "$PERM_FILE"; } \
            | sort -u > "${RESOLVED_FILE}.tmp" 2>/dev/null || true
        [[ -f "${RESOLVED_FILE}.tmp" ]] && mv "${RESOLVED_FILE}.tmp" "$RESOLVED_FILE"
        _clean_hostnames "$RESOLVED_FILE"
        dedupe_file "$RESOLVED_FILE"
    fi
}

module_run() {
    log_info "Enumerating subdomains for: $DOMAIN"
    if _dns_brute_mode; then
        log_info "--dns-brute: passive + resolve + brute force + permutations (rate ${DNS_RATE} q/s)"
    else
        log_info "Passive sources only (active DNS resolve/brute/permute need --dns-brute)"
    fi

    _passive_collect
    _resolve_passive
    _brute
    _permute
    _merge

    # Counts
    local sub_count=0 res_count=0 wild_count=0
    [[ -f "$SUBDOMAINS_FILE" ]] && sub_count=$(wc -l < "$SUBDOMAINS_FILE")
    [[ -f "$RESOLVED_FILE" ]]   && res_count=$(wc -l < "$RESOLVED_FILE")
    [[ -f "$WILDCARD_FILE" ]]   && wild_count=$(wc -l < "$WILDCARD_FILE")

    if _dns_brute_mode; then
        log_info "Found $sub_count total subdomains ($res_count resolvable, $wild_count wildcard entries)"
    else
        log_info "Found $sub_count subdomains and $wild_count wildcard entries"
    fi

    # Everything downstream keys off this file. If enumeration produced nothing,
    # surface it as a recorded warning rather than silently checkpointing clean
    # and letting every later module quietly no-op on empty input.
    check_output "$SUBDOMAINS_FILE" "subdomain enumeration" || true

    return 0
}

module_cleanup() {
    log_debug "Cleaning up subdomain enumeration artifacts"
    rm -f "${DIRS[SUBDOMAINS]}/.perm_seed.txt" "${DIRS[SUBDOMAINS]}/.perm_candidates.txt" 2>/dev/null || true
}

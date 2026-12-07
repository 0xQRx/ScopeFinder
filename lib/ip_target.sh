#!/bin/bash
# IP-address targets.
#
# When the target given on the command line is an IPv4 address (and --app is
# not set), ScopeFinder first tries to find the name(s) the IP serves, because
# the rest of the pipeline is built around a domain:
#
#   1. Probe the IP's web ports once with httpx: TLS certificate names, and
#      whether the IP is a CDN/WAF edge (then reverse lookup is meaningless).
#   2. Collect candidate names: PTR record, TLS certificate, Shodan InternetDB,
#      Shodan host lookup (if SHODAN_API_KEY), HackerTarget reverse-IP.
#   3. Keep only names that resolve to the IP *now* (passive data is often
#      years stale).
#   4. Ask which one to run on (or SF_IP_PICK). Picking a name runs the normal
#      full pipeline on it. Skipping - or no names, a CDN edge, or too many
#      names (shared hosting) - runs IP mode: port lookup + httpx on the IP's
#      web ports + the application-layer modules.
#
# Everything is written to <ip>/ip_lookup/. The decision is cached there, so a
# re-run with the same IP doesn't repeat the lookup or the question (use
# --fresh or SF_IP_PICK to decide again).
#
# Environment:
#   SF_IP_PICK=auto|skip|<name>  decide without a prompt (auto = best-supported
#                                confirmed name)
#   SF_IP_PICK_TIMEOUT=30        seconds to wait at the prompt
#   SF_IP_PICK_ON_TIMEOUT=skip   what a timeout / non-interactive run does
#                                (skip or auto)
#   SF_IP_MAX_NAMES=25           more confirmed names than this = shared host
#   SF_IP_HACKERTARGET=0         don't send the IP to HackerTarget

IP_MODE=false

is_ipv4() {
    local ip="$1" o
    [[ "$ip" =~ ^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$ ]] || return 1
    local IFS=.
    for o in $ip; do
        (( 10#$o <= 255 )) || return 1
    done
    return 0
}

# Reject target forms we can't handle yet instead of running a useless scan.
reject_unsupported_target() {
    local t="$1"
    if [[ "$t" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]]; then
        echo "Error: CIDR ranges are not supported as a target yet ($t)."
        echo "Run ScopeFinder on a single IP or a domain."
        exit 1
    fi
    if [[ "$t" == *:*:* && "$t" =~ ^[0-9a-f:.]+$ ]]; then
        echo "Error: IPv6 targets are not supported yet ($t)."
        exit 1
    fi
}

# Lowercase, strip "*." and a trailing dot, keep only valid hostnames.
_ip_clean_names() {
    tr 'A-Z' 'a-z' | sed -E 's/^\*\.//; s/\.$//; s/^[[:space:]]+//; s/[[:space:]]+$//' \
        | { grep -E '^[a-z0-9]([a-z0-9_-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9_-]*[a-z0-9])?)*\.[a-z]{2,}$' || true; } \
        | sort -u
}

# Gather candidate names for $1 into $2/sources/<source>.txt and work out
# whether the IP is a CDN/WAF edge ($2/cdn.txt: "<ip> <provider> <type>").
ip_lookup_collect() {
    local ip="$1" dir="$2"
    local src="$dir/sources"
    mkdir -p "$src"
    rm -f "$src"/*.txt "$dir/cdn.txt"

    # Shodan InternetDB (free, no key): hostnames + open ports
    log_info "[ip] Shodan InternetDB lookup"
    curl -s -m 30 "https://internetdb.shodan.io/${ip}" > "$dir/internetdb.json" 2>/dev/null || true
    jq -r '.hostnames[]?' "$dir/internetdb.json" 2>/dev/null | _ip_clean_names > "$src/internetdb.txt" || true

    # One httpx pass over 443 + the web-ish ports InternetDB knows about:
    # TLS certificate names, and CDN/WAF detection. Deliberately NOT sent
    # through --proxy: an intercepting proxy would present its own certificate.
    if command -v httpx >/dev/null 2>&1; then
        log_info "[ip] Probing the IP's web ports (TLS certificate names, CDN check)"
        {
            echo "${ip}:443"
            jq -r '.ports[]?' "$dir/internetdb.json" 2>/dev/null | head -n 30 | sed "s/^/${ip}:/"
        } | sort -u > "$dir/httpx_targets.txt"
        httpx -l "$dir/httpx_targets.txt" -silent -json -tls-grab -cdn -timeout 10 -retries 1 $(httpx_rate_flags) \
              -no-color </dev/null > "$dir/httpx.json" 2>/dev/null || true
        jq -r '(.tls.subject_cn // empty), (.tls.subject_an[]? // empty)' "$dir/httpx.json" 2>/dev/null \
            | _ip_clean_names > "$src/tls.txt" || true
        jq -r 'select(.cdn == true and ((.cdn_type // "") | IN("cdn", "waf")))
               | "\(.cdn_name // "unknown") \(.cdn_type)"' "$dir/httpx.json" 2>/dev/null \
            | head -n 1 | sed "s/^/${ip} /" > "$dir/cdn.txt" || true
        [[ -s "$dir/cdn.txt" ]] || rm -f "$dir/cdn.txt"
    fi

    if [[ -s "$dir/cdn.txt" ]]; then
        log_warn "[ip] ${ip} is a CDN/WAF edge ($(cut -d' ' -f2- "$dir/cdn.txt")) - reverse lookup skipped, it would list unrelated sites"
        return 0
    fi

    # PTR record
    if command -v dnsx >/dev/null 2>&1; then
        log_info "[ip] PTR lookup"
        dnsx -ptr -resp-only -silent -l <(echo "$ip") </dev/null 2>/dev/null | _ip_clean_names > "$src/ptr.txt" || true
    fi

    # Shodan host lookup (uses the API key; host lookups cost no query credits)
    if [[ -n "${SHODAN_API_KEY:-}" ]]; then
        log_info "[ip] Shodan host lookup"
        curl -s -m 30 "https://api.shodan.io/shodan/host/${ip}?key=${SHODAN_API_KEY}&minify=true" 2>/dev/null \
            | jq -r '.hostnames[]?, .domains[]?' 2>/dev/null | _ip_clean_names > "$src/shodan.txt" || true
    fi

    # HackerTarget reverse-IP (free, rate-limited, no key)
    if [[ "${SF_IP_HACKERTARGET:-1}" != "0" ]]; then
        log_info "[ip] HackerTarget reverse-IP lookup"
        local ht
        ht="$(curl -s -m 30 "https://api.hackertarget.com/reverseiplookup/?q=${ip}" 2>/dev/null || true)"
        if [[ "$ht" == *"API count exceeded"* ]]; then
            log_warn "[ip] HackerTarget daily quota exceeded - source skipped"
        fi
        printf '%s\n' "$ht" | head -n 2000 | _ip_clean_names > "$src/hackertarget.txt" || true
    fi

    local f
    for f in "$src"/*.txt; do [[ -s "$f" ]] || rm -f "$f"; done
    return 0
}

# Merge sources into $2/candidates.txt ("<name> <src,src>"), then split them
# into confirmed.txt (resolves to $1 now) and stale.txt.
ip_lookup_confirm() {
    local ip="$1" dir="$2"
    : > "$dir/candidates.txt"; : > "$dir/confirmed.txt"; : > "$dir/stale.txt"

    local f
    for f in "$dir"/sources/*.txt; do
        [[ -s "$f" ]] || continue
        sed "s/\$/ $(basename "$f" .txt)/" "$f"
    done | awk '{ if ($1 in s) s[$1] = s[$1] "," $2; else s[$1] = $2 } END { for (n in s) print n, s[n] }' \
        | sort > "$dir/candidates.txt"

    [[ -s "$dir/candidates.txt" ]] || return 0
    command -v dnsx >/dev/null 2>&1 || { cp "$dir/candidates.txt" "$dir/stale.txt"; return 0; }

    log_info "[ip] Checking which of $(wc -l < "$dir/candidates.txt") candidate name(s) resolve to ${ip} now"
    cut -d' ' -f1 "$dir/candidates.txt" | head -n 2000 > "$dir/.names"
    dnsx -l "$dir/.names" -a -json -silent -t 50 </dev/null 2>/dev/null \
        | jq -r --arg ip "$ip" 'select(any((.a // [])[]; . == $ip)) | .host' 2>/dev/null \
        | sort -u > "$dir/.resolving" || true

    awk -v conf="$dir/confirmed.txt" -v stale="$dir/stale.txt" '
        FILENAME == ARGV[1] { ok[$1] = 1; next }
        { print > (($1 in ok) ? conf : stale) }
    ' "$dir/.resolving" "$dir/candidates.txt"
    rm -f "$dir/.resolving" "$dir/.names"

    # Rank: most sources first, a TLS-certificate name before others, then
    # the shorter name (closer to the registrable domain).
    awk '{ n = split($2, a, ","); tls = ($2 ~ /(^|,)tls(,|$)/); print n, tls, length($1), $0 }' \
        "$dir/confirmed.txt" | sort -k1,1nr -k2,2nr -k3,3n | cut -d' ' -f4- > "$dir/.ranked"
    mv -f "$dir/.ranked" "$dir/confirmed.txt"
}

# Decide what to run. Prints "domain <name>" or "ip".
ip_lookup_decide() {
    local ip="$1" dir="$2"
    local confirmed="$dir/confirmed.txt"
    local max="${SF_IP_MAX_NAMES:-25}" count=0
    [[ -s "$confirmed" ]] && count=$(wc -l < "$confirmed")
    local pick="${SF_IP_PICK:-}"

    # An explicit name is the user's call, even if we couldn't confirm it.
    if [[ -n "$pick" && "$pick" != "auto" && "$pick" != "skip" ]]; then
        pick="${pick,,}"
        if ! grep -q "^${pick//./\\.} " "$confirmed" 2>/dev/null; then
            log_warn "[ip] SF_IP_PICK=${pick} is not among the names confirmed for ${ip} - using it anyway" >&2
        fi
        echo "domain $pick"; return 0
    fi

    if [[ -s "$dir/cdn.txt" ]]; then
        echo "ip"; return 0
    fi
    if (( count == 0 )); then
        log_info "[ip] No name currently resolves to ${ip}" >&2
        echo "ip"; return 0
    fi
    if (( count > max )); then
        log_warn "[ip] ${count} names resolve to ${ip} (more than SF_IP_MAX_NAMES=${max}) - looks like shared hosting; scanning the IP itself. Names: ${confirmed}" >&2
        echo "ip"; return 0
    fi

    _ip_auto() { echo "domain $(head -n 1 "$confirmed" | cut -d' ' -f1)"; }
    _ip_default() {
        case "${SF_IP_PICK_ON_TIMEOUT:-skip}" in
            auto) _ip_auto ;;
            *)    echo "ip" ;;
        esac
    }

    case "$pick" in
        auto) _ip_auto; return 0 ;;
        skip) echo "ip"; return 0 ;;
    esac

    if [[ ! -t 0 ]]; then
        _ip_default; return 0
    fi

    local timeout="${SF_IP_PICK_TIMEOUT:-30}" i=0 name srcs
    local -a names=()
    {
        echo ""
        echo "Names that resolve to ${ip} right now:"
        while read -r name srcs; do
            i=$((i + 1)); names+=("$name")
            printf "  %2d) %-45s (%s)\n" "$i" "$name" "${srcs//,/, }"
        done < "$confirmed"
        echo "   s) skip - scan the IP itself"
        echo ""
        echo "Picking a name runs the full pipeline on it (and its subdomains)."
    } >&2

    local choice=""
    if read -t "$timeout" -r -p "Choice [1-${#names[@]}/s, ${timeout}s timeout]: " choice; then
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#names[@]} )); then
            echo "domain ${names[$((choice - 1))]}"
        else
            [[ "${choice,,}" == "s" ]] || log_warn "[ip] Invalid choice '${choice}' - scanning the IP itself" >&2
            echo "ip"
        fi
    else
        echo "" >&2
        log_info "[ip] No input after ${timeout}s - default: ${SF_IP_PICK_ON_TIMEOUT:-skip}" >&2
        _ip_default
    fi
}

# Entry point, called from main() before init_dirs. Either changes DOMAIN to
# the picked name or sets IP_MODE=true.
resolve_ip_target() {
    local ip="$DOMAIN"
    local dir="${ip}/ip_lookup"
    local decision_file="$dir/decision.txt"
    local decision=""

    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[dry-run] ${ip} is an IP: would look up the names it serves and ask which to run on; showing the IP-mode module list"
        IP_MODE=true
        return 0
    fi

    if [[ -s "$decision_file" && "$FRESH_RUN" != "true" && -z "${SF_IP_PICK:-}" ]]; then
        decision="$(cat "$decision_file")"
        log_info "[ip] Re-using the earlier decision for ${ip}: ${decision} (--fresh or SF_IP_PICK to decide again)"
    else
        mkdir -p "$dir"
        log_info "[ip] ${ip} is an IP address - looking up the names it serves"
        ip_lookup_collect "$ip" "$dir"
        ip_lookup_confirm "$ip" "$dir"
        local nc=0 ns=0
        [[ -s "$dir/confirmed.txt" ]] && nc=$(wc -l < "$dir/confirmed.txt")
        [[ -s "$dir/stale.txt" ]] && ns=$(wc -l < "$dir/stale.txt")
        log_info "[ip] ${nc} name(s) resolve to ${ip} now, ${ns} only historically (see ${dir}/)"
        decision="$(ip_lookup_decide "$ip" "$dir")"
        echo "$decision" > "$decision_file"
    fi

    if [[ "$decision" == domain\ * ]]; then
        DOMAIN="${decision#domain }"
        log_info "[ip] Running the full pipeline on ${DOMAIN} (picked for ${ip}; lookup in ${dir}/)"
        mkdir -p "$DOMAIN"
        printf 'Target picked from IP %s - see %s/\n' "$ip" "$dir" > "${DOMAIN}/ip_origin.txt"
    else
        IP_MODE=true
        log_info "[ip] IP mode: port lookup + httpx on ${ip}'s web ports + application-layer modules"
    fi
}

# Seed the input IP mode needs: subdomains.txt = the IP, which smap_port_scan
# and httpx_subdomain_probe read. (smap_port_scan also picks up the CDN verdict
# from ip_lookup/cdn.txt.)
seed_ip_target() {
    mkdir -p "${DIRS[SUBDOMAINS]}"
    local subs="${DIRS[SUBDOMAINS]}/${FILES[SUBDOMAINS]}"
    grep -qxF "$DOMAIN" "$subs" 2>/dev/null || echo "$DOMAIN" >> "$subs"
    log_info "[ip] IP target seeded: $DOMAIN"
}

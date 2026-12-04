#!/bin/bash
# Module registry and management

# Ordered list of modules - this determines execution order
declare -a MODULES_ORDER=(
    "google_dorks_generator" # Generates google dorks
    "github_dorks"         # Generates GitHub dorks
    "dockerhub_dorks"      # Generates Docker Hub dorks
    "postman_dorks"        # Generates Postman dorks
    "shodan_search"        # Shodan IP search (with org selection)
    "resolver_refresh"     # Fetch + validate fresh DNS resolvers before enumeration
    "subdomain_enum"       # Subdomain enumeration (multiple sources)
    "subdomain_takeover"   # Subdomain takeover checks with nuclei (takeover tag)
    "ip_discovery"         # IP discovery from open sources
    "credential_intel"     # Email and leaked credential search
    "waymore_archive_recon" # URL collection from web archives (waymore)
    "smap_port_scan"            # Port scanning on subdomains
    "httpx_subdomain_probe"        # Service probing with httpx
    "wordpress_scan"       # WordPress detection and scanning
    "katana_web_crawl"            # Web crawling with katana
    "xnLinkFinder_url_extract"          # URL extraction from downloaded content
    "extract_inline_scripts"     # Extract inline scripts with dynamic URLs
    "extract_params"       # URL sorting and parameter extraction
    "httpx_url_probe"            # URL deduplication and live probing
    "js_download"          # JavaScript file download
    "js_chunk_discovery"   # Discover/download lazy-loaded & webpack JS chunks
    "js_sourcemap"         # Recover source maps, reconstruct original JS source
    "linkfinder_analysis"  # Find links (linkfinder)
    "secret_scan"          # Secret scanning (jshunter, trufflehog)
    # graphql/api_docs probing is time-consuming - run it after the faster
    # web-recon modules above so quick results land first.
    "graphql_probe"        # Discover, confirm, audit GraphQL endpoints and export SDL
    "api_docs_probe"       # Discover, confirm API docs (OpenAPI/Swagger/ReDoc) and save specs
    "cloud_recon"          # Cloud reconnaissance (msftrecon, SNI)
    # "burp_prep"          # Burp Suite prep and x8 fuzzing - commented to match original
    "asn_discovery"        # ASN range discovery
    "asn_port_scan"           # Port scanning on ASN ranges
    "asn_recon"            # SSL certificate analysis with CloudRecon
    # Runs last: reads every module's output into a machine-readable
    # summary.json and diffs the discovered surface against the previous run.
    "run_summary"          # Structured run summary + run-over-run diffing
)

# Modules excluded from --app (application-layer-only) mode.
# --app is for engagements scoped to a single application: the supplied host IS
# the target (see app-target seeding in ScopeFinder.sh), so network/DNS
# discovery, infrastructure/port/ASN enumeration, and non-application OSINT are
# all skipped. Everything NOT listed here (the web-crawl/JS/URL/GraphQL/API-docs
# /WordPress chain, the dork generators, and run_summary) still runs.
declare -a APP_EXCLUDE_MODULES=(
    "shodan_search"          # IP/port/cert discovery (infra)
    "resolver_refresh"       # DNS resolver plumbing (network)
    "subdomain_enum"         # subdomain discovery (network/DNS)
    "subdomain_takeover"     # dangling-DNS finding (network/DNS)
    "ip_discovery"           # IP discovery (infra)
    "credential_intel"       # email/leaked-cred OSINT (not app testing)
    "smap_port_scan"         # port scanning subdomains (network)
    "httpx_subdomain_probe"  # host liveness probing (network)
    "cloud_recon"            # cloud infrastructure recon (infra)
    "asn_discovery"          # ASN range discovery (infra)
    "asn_port_scan"          # port scanning ASN ranges (infra)
    "asn_recon"              # SSL/cert analysis across IP ranges (infra)
)

# Output directories owned *solely* by the --app-excluded modules above. Since
# those modules never run in --app mode, init_workspace skips creating these so
# an app-scoped run doesn't litter the output with empty asn/cloud/shodan/...
# folders. Only keys that init_workspace creates AND that no application-layer
# module writes to are listed here. Notably absent: SUBDOMAINS (seeded by --app
# itself) and HTTPX/WORDPRESS (also used by app-layer modules).
declare -a APP_EXCLUDE_DIRS=(
    "SHODAN"              # shodan_search
    "ASN"                 # asn_discovery / asn_port_scan / asn_recon
    "CLOUD"               # cloud_recon
    "CREDENTIALS"         # credential_intel
    "SCANS"               # ip_discovery / smap_port_scan
    "SUBDOMAIN_TAKEOVER"  # subdomain_takeover
    "RESOLVERS"           # resolver_refresh (+ subdomain_enum)
)

# True if $1 is a directory key skipped in --app mode (owned only by an
# excluded network/infra module). Used by init_workspace.
is_app_excluded_dir() {
    local key=$1 d
    for d in "${APP_EXCLUDE_DIRS[@]}"; do
        [[ "$key" == "$d" ]] && return 0
    done
    return 1
}

# Remove the infrastructure/network modules from an ordered module array in
# place, leaving only the application-layer modules (used for --app mode).
filter_app_modules() {
    local -n _modules_ref=$1
    local kept=() m excluded x
    for m in "${_modules_ref[@]}"; do
        excluded=false
        for x in "${APP_EXCLUDE_MODULES[@]}"; do
            if [[ "$m" == "$x" ]]; then
                excluded=true
                break
            fi
        done
        [[ "$excluded" == "false" ]] && kept+=("$m")
    done
    _modules_ref=("${kept[@]}")
}

# IP mode (target is an IP and no name was picked for it, see lib/ip_target.sh):
# everything that needs a domain is dropped. What remains is smap's port lookup
# on the IP, httpx on its web ports, and the application-layer chain.
declare -a IP_EXCLUDE_MODULES=(
    "google_dorks_generator" # site:<ip> dorks are meaningless
    "github_dorks"
    "dockerhub_dorks"
    "postman_dorks"
    "shodan_search"          # searches certificate CNs by domain
    "resolver_refresh"       # only feeds subdomain enumeration
    "subdomain_enum"
    "subdomain_takeover"
    "ip_discovery"           # domain -> IPs
    "credential_intel"       # domain-based OSINT
    "waymore_archive_recon"  # archives are indexed by domain
    "cloud_recon"            # matches cloud SNI data on the domain name
    "asn_discovery"          # ASN lookup by organisation name
    "asn_port_scan"
    "asn_recon"
)

# Directories only the IP_EXCLUDE_MODULES write to (not created in IP mode).
declare -a IP_EXCLUDE_DIRS=(
    "SHODAN" "ASN" "CLOUD" "CREDENTIALS" "SUBDOMAIN_TAKEOVER" "RESOLVERS" "DORKS"
)

is_ip_excluded_dir() {
    local key=$1 d
    for d in "${IP_EXCLUDE_DIRS[@]}"; do
        [[ "$key" == "$d" ]] && return 0
    done
    return 1
}

# Remove the modules that need a domain from an ordered module array in place.
filter_ip_modules() {
    local -n _ip_modules_ref=$1
    local kept=() m x excluded
    for m in "${_ip_modules_ref[@]}"; do
        excluded=false
        for x in "${IP_EXCLUDE_MODULES[@]}"; do
            [[ "$m" == "$x" ]] && { excluded=true; break; }
        done
        [[ "$excluded" == "false" ]] && kept+=("$m")
    done
    _ip_modules_ref=("${kept[@]}")
}

# Active DNS stages (resolver_refresh, dnsx validation, puredns brute force,
# alterx permutations) only run with --dns-brute. Without it subdomain
# enumeration is passive only, so resolver_refresh is dropped from the run
# (and its directory isn't created).
filter_dns_brute_modules() {
    local -n _dns_modules_ref=$1
    local kept=() m
    for m in "${_dns_modules_ref[@]}"; do
        [[ "$m" == "resolver_refresh" ]] || kept+=("$m")
    done
    _dns_modules_ref=("${kept[@]}")
}

# Module metadata
declare -A MODULE_DESC
declare -A MODULE_LOADED

# Register a module
register_module() {
    local name=$1
    local desc=$2
    MODULE_DESC[$name]="$desc"
    MODULE_LOADED[$name]=true
}

# Load all module files
load_all_modules() {
    for module in "${MODULES_ORDER[@]}"; do
        local module_file="${SCRIPT_DIR}/modules/${module}.sh"
        if [[ -f "$module_file" ]]; then
            # Extract metadata without running the module
            local name=$(grep "^MODULE_NAME=" "$module_file" | cut -d'=' -f2 | tr -d '"')
            local desc=$(grep "^MODULE_DESC=" "$module_file" | cut -d'=' -f2- | tr -d '"')
            if [[ -n "$name" ]]; then
                register_module "$name" "${desc:-No description}"
            fi
        else
            log_warn "Module file not found: $module_file"
        fi
    done
}

# List all available modules
list_all_modules() {
    # Load module descriptions first
    load_all_modules

    echo "Available modules (in execution order):"
    echo ""
    local index=1
    for module in "${MODULES_ORDER[@]}"; do
        if [[ -f "${SCRIPT_DIR}/modules/${module}.sh" ]]; then
            printf "%2d. %-20s - %s\n" "$index" "$module" "${MODULE_DESC[$module]:-No description}"
        else
            printf "%2d. %-20s - %s\n" "$index" "$module" "(not found)"
        fi
        ((index++))
    done
}

# Show module completion status
show_module_status() {
    echo "Module completion status for domain: $DOMAIN"
    echo ""
    printf "%-20s %-22s %-20s\n" "Module" "Status" "Completed At"
    printf "%-20s %-22s %-20s\n" "------" "------" "------------"

    for module in "${MODULES_ORDER[@]}"; do
        local status="❌ Not started"
        local completed_at="-"

        if [[ -f "${DIRS[CHECKPOINTS_DIR]}/${module}.done" ]]; then
            status="✅ Complete"
            local timestamp=$(cat "${DIRS[CHECKPOINTS_DIR]}/${module}.done")
            completed_at=$(date -d "@$timestamp" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -r "$timestamp" '+%Y-%m-%d %H:%M:%S')
        elif [[ -f "${DIRS[CHECKPOINTS_DIR]}/${module}.skipped" ]]; then
            status="⏭️  Skipped"
            local timestamp=$(cat "${DIRS[CHECKPOINTS_DIR]}/${module}.skipped")
            completed_at=$(date -d "@$timestamp" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -r "$timestamp" '+%Y-%m-%d %H:%M:%S')
        elif [[ -f "${DIRS[CHECKPOINTS_DIR]}/${module}.start" ]]; then
            status="⏳ In progress"
        fi

        # Surface recorded warnings/errors for this module so a "completed"
        # module that quietly logged problems isn't mistaken for a clean run.
        # Only annotate modules that actually ran (a never-started module should
        # have no record anyway).
        local warn_rec="${DIRS[CHECKPOINTS_DIR]}/${module}.warnings"
        if [[ -s "$warn_rec" && "$status" != "❌ Not started" ]]; then
            local warn_n
            warn_n=$(grep -c . "$warn_rec" 2>/dev/null || true)
            status="${status} (⚠ ${warn_n})"
        fi

        printf "%-20s %-22s %-20s\n" "$module" "$status" "$completed_at"
    done
}

# Determine which modules to run based on options
determine_modules_to_run() {
    local -n result=$1
    result=()

    # If replay mode, only run specified modules
    if [[ -n "$REPLAY_MODULES" ]]; then
        IFS=',' read -ra modules_to_replay <<< "$REPLAY_MODULES"
        for module in "${modules_to_replay[@]}"; do
            # Trim whitespace
            module=$(echo "$module" | xargs)
            result+=("$module")
        done
    elif [[ -n "$FROM_MODULE" ]]; then
        # From mode - run from specified module onwards
        local found=false
        for module in "${MODULES_ORDER[@]}"; do
            if [[ "$module" == "$FROM_MODULE" ]]; then
                found=true
            fi
            if [[ "$found" == "true" ]]; then
                result+=("$module")
            fi
        done
        if [[ "$found" == "false" ]]; then
            log_error "Module not found: $FROM_MODULE"
            log_info "Available modules: ${MODULES_ORDER[*]}"
            exit 1
        fi
    else
        # Normal mode - run all modules
        for module in "${MODULES_ORDER[@]}"; do
            result+=("$module")
        done
    fi
}
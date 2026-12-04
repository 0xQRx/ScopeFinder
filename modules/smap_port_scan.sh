#!/bin/bash
# Port scanning with smap

MODULE_NAME="smap_port_scan"
MODULE_DESC="Scan ports on discovered hosts using smap"

module_init() {
    # Create output directories
    mkdir -p "${DIRS[SCANS]}"
    mkdir -p "${DIRS[SCANS_SMAP]}"

    # Get input from subdomain enumeration
    SUBDOMAINS_FILE="${DIRS[SUBDOMAINS]}/${FILES[SUBDOMAINS]}"

    if ! check_file "$SUBDOMAINS_FILE"; then
        log_warn "No subdomains found, creating empty file"
        touch "$SUBDOMAINS_FILE"
    fi
}

# Resolve every subdomain with dnsx (A records + cdncheck CDN/WAF tagging).
# Writes:
#   $1  "<ip> <host>" for every A record of every subdomain
#   ${DIRS[SCANS]}/cdn_hosts.txt  "<host> <provider> <type>" for hosts fronted by
#       a CDN or WAF (cdncheck types "cdn"/"waf"; generic "cloud" ranges such as
#       AWS/GCP/Azure are deliberately NOT tagged: a cloud VM's extra ports are
#       the target's own services)
#   ${DIRS[SCANS]}/cdn_ips.txt    the IPs those hosts resolve to (edge IPs)
# Returns non-zero if dnsx is unavailable or resolved nothing.
resolve_and_tag_hosts() {
    local host_ips="$1"
    local cdn_hosts="${DIRS[SCANS]}/${FILES[CDN_HOSTS]}"
    local cdn_ips="${DIRS[SCANS]}/${FILES[CDN_IPS]}"
    : > "$host_ips"; rm -f "$cdn_hosts" "$cdn_ips"

    # IP mode: subdomains.txt holds the target IP itself. It is its own "host"
    # (dnsx resolves names, not IPs), and its CDN verdict comes from the IP
    # lookup (lib/ip_target.sh), so a CDN edge IP also stays on 80/443.
    local ip_lines ip_cdn="${DIRS[IP_LOOKUP]}/cdn.txt"
    ip_lines="$(grep -E '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' "$SUBDOMAINS_FILE" 2>/dev/null || true)"
    if [[ -n "$ip_lines" ]]; then
        awk '{ print $1, $1 }' <<< "$ip_lines" > "$host_ips"
        if [[ -s "$ip_cdn" ]]; then
            cp "$ip_cdn" "$cdn_hosts"
            cut -d' ' -f1 "$ip_cdn" > "$cdn_ips"
        fi
        # Only the IP? Nothing for dnsx to do.
        grep -qvE '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' "$SUBDOMAINS_FILE" 2>/dev/null || return 0
    fi

    if ! command -v dnsx >/dev/null 2>&1; then
        [[ -s "$host_ips" ]]; return
    fi

    local resolvers="${DIRS[RESOLVERS]}/${FILES[RESOLVERS]}"
    local -a resolver_flag=()
    [[ -s "$resolvers" ]] && resolver_flag=(-r "$resolvers")

    local dnsx_json
    dnsx_json="$(mktemp "${TMPDIR:-/tmp}/sf_dnsx.XXXXXX")"
    dnsx -l "$SUBDOMAINS_FILE" -a -cdn -json -silent -t "${SF_DNS_THREADS:-50}" \
         "${resolver_flag[@]}" </dev/null > "$dnsx_json" 2>/dev/null || true

    jq -r 'select(.a != null) | .host as $h | .a[] | "\(.) \($h)"' "$dnsx_json" 2>/dev/null \
        >> "$host_ips" || true
    sort -u "$host_ips" -o "$host_ips"

    local cdn_sel='select(.cdn == true and ((.["cdn-type"] // "") | IN("cdn", "waf")))'
    jq -r "$cdn_sel"' | "\(.host) \(.["cdn-name"] // "unknown") \(.["cdn-type"])"' "$dnsx_json" 2>/dev/null \
        >> "$cdn_hosts" || true
    jq -r "$cdn_sel"' | .a[]?' "$dnsx_json" 2>/dev/null >> "$cdn_ips" || true
    [[ -f "$cdn_hosts" ]] && sort -u "$cdn_hosts" -o "$cdn_hosts"
    [[ -f "$cdn_ips" ]] && sort -u "$cdn_ips" -o "$cdn_ips"
    [[ -s "$cdn_hosts" ]] || rm -f "$cdn_hosts"
    [[ -s "$cdn_ips" ]] || rm -f "$cdn_ips"
    rm -f "$dnsx_json"

    [[ -s "$host_ips" ]]
}

# Map every in-scope hostname to the open ports smap saw on its IP(s) and write
# "<host>:<port>" lines to $3.
#
# smap's .gnmap can't be used for this directly: its hostname field is Shodan's
# first name for the IP (often an unrelated or reverse-DNS name), and smap scans
# each IP once, so other subdomains sharing that IP never appear. Instead, take
# only "which ports are open on which IP" from smap, and join it with our own
# dnsx resolution ($2). Only names from subdomains.txt are emitted, so the
# result never contains an out-of-scope host or a bare IP.
#
# Hosts behind a CDN/WAF (cdn_hosts.txt) keep only 80/443: the other ports
# Shodan lists for an edge IP (Cloudflare's 2052-2096/8080/8443/8880, ...) are
# the CDN's, not the target's, and probing them finds error pages. Set
# SF_CDN_PORTS=1 to keep every port on CDN hosts.
build_open_ports_by_host() {
    local gnmap="$1" host_ips="$2" out="$3"
    local cdn_hosts="${DIRS[SCANS]}/${FILES[CDN_HOSTS]}"
    local ip_ports
    ip_ports="$(mktemp "${TMPDIR:-/tmp}/sf_ipports.XXXXXX")"

    gnmap_open_ports "$gnmap" > "$ip_ports"
    : > "$out"

    if [[ ! -s "$ip_ports" ]]; then
        rm -f "$ip_ports"
        return 0
    fi

    if [[ -s "$host_ips" ]]; then
        local keep_cdn_ports=0 dropped=0 cdn_src="$cdn_hosts"
        [[ -s "$cdn_src" ]] || cdn_src=/dev/null   # awk aborts on a missing file
        [[ "${SF_CDN_PORTS:-0}" == "1" ]] && keep_cdn_ports=1
        awk -v keep="$keep_cdn_ports" -v dropped_file="${out}.dropped" '
            FILENAME == ARGV[1] { cdn[$1] = 1; next }
            FILENAME == ARGV[2] { ports[$1] = ports[$1] " " $2; next }
            ($1 in ports) {
                n = split(ports[$1], p, " ")
                for (i = 1; i <= n; i++) {
                    if (!keep && ($2 in cdn) && p[i] != 80 && p[i] != 443) {
                        if (!(($2 ":" p[i]) in gone)) { gone[$2 ":" p[i]] = 1; d++ }
                        continue
                    }
                    print $2 ":" p[i]
                }
            }
            END { print d + 0 > dropped_file }
        ' "$cdn_src" "$ip_ports" "$host_ips" > "$out"
        dropped="$(cat "${out}.dropped" 2>/dev/null || echo 0)"
        rm -f "${out}.dropped"
        if (( dropped > 0 )); then
            log_info "Skipped $dropped CDN edge port(s) on CDN/WAF-fronted hosts (set SF_CDN_PORTS=1 to keep them)"
        fi
    else
        # No dnsx/resolution: smap's own hostname, kept only when it is in scope.
        # (No CDN information is available on this path.)
        local ip port host
        while read -r ip port host; do
            [[ "$host" != "-" ]] && host_in_scope "$host" && echo "${host}:${port}"
        done < "$ip_ports" >> "$out"
    fi

    sort -u "$out" -o "$out"
    [[ -s "$out" ]] || rm -f "$out"
    rm -f "$ip_ports"
}

module_run() {
    log_info "Scanning ports on discovered hosts"

    local input_count=$(wc -l < "$SUBDOMAINS_FILE" 2>/dev/null || echo "0")
    log_info "Scanning $input_count hosts..."

    local gnmap="${DIRS[SCANS_SMAP]}/open_ports.gnmap"
    local web_servers="${DIRS[SCANS]}/${FILES[WEB_SERVERS]}"
    local by_host="${DIRS[SCANS]}/${FILES[OPEN_PORTS_BY_HOST]}"
    local host_ips=""

    if [[ "$input_count" -gt 0 ]]; then
        # Resolve + CDN/WAF-tag the subdomains (independent of smap's results)
        host_ips="$(mktemp "${TMPDIR:-/tmp}/sf_hostips.XXXXXX")"
        if ! resolve_and_tag_hosts "$host_ips"; then
            if command -v dnsx >/dev/null 2>&1; then
                log_warn "dnsx resolved none of the subdomains - falling back to smap's hostnames (no CDN tagging)"
            else
                log_warn "dnsx not installed - falling back to smap's hostnames for host:port mapping (incomplete for shared IPs, no CDN tagging)"
            fi
        fi

        # Run smap
        smap -iL "$SUBDOMAINS_FILE" -oA "${DIRS[SCANS_SMAP]}/open_ports" 2>/dev/null || true

        if [[ -f "$gnmap" ]]; then
            # Web servers: IPs with exactly port 80 or 443 open ("<ip> <host|No domain>")
            gnmap_open_ports "$gnmap" \
                | awk '$2 == 80 || $2 == 443 { print $1, ($3 == "-" ? "No domain" : $3) }' \
                | sort -u > "$web_servers" || true

            # All IPs smap reported
            grep "^Host:" "$gnmap" | awk '{print $2}' | sort -u > "${DIRS[SCANS]}/${FILES[IPS_FROM_SMAP]}" || true

            # host:port for every subdomain (feeds httpx_subdomain_probe)
            build_open_ports_by_host "$gnmap" "$host_ips" "$by_host"
        fi
    else
        log_warn "No hosts to scan"
        touch "$web_servers"
    fi

    [[ -n "$host_ips" ]] && rm -f "$host_ips"

    # Count results
    local server_count=0 pair_count=0 cdn_count=0
    [[ -f "$web_servers" ]] && server_count=$(wc -l < "$web_servers")
    [[ -f "$by_host" ]] && pair_count=$(wc -l < "$by_host")
    [[ -f "${DIRS[SCANS]}/${FILES[CDN_HOSTS]}" ]] && cdn_count=$(wc -l < "${DIRS[SCANS]}/${FILES[CDN_HOSTS]}")
    log_info "Found $server_count web servers, $pair_count open host:port pairs, $cdn_count CDN/WAF-fronted hosts"

    return 0
}

module_cleanup() {
    log_debug "Cleaning up port scan artifacts"
    rm -f "${TMPDIR:-/tmp}"/sf_ipports.* "${TMPDIR:-/tmp}"/sf_hostips.* "${TMPDIR:-/tmp}"/sf_dnsx.* 2>/dev/null || true
}

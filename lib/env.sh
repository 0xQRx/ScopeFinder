#!/bin/bash
# Environment configuration and directory structure

# Initialize directory paths for a domain
init_dirs() {
    local domain="${1:-$DOMAIN}"

    # Core directories
    DIRS[WORK_DIR]="${domain}"
    DIRS[CHECKPOINTS_DIR]="${domain}/.checkpoints"

    # Main result categories (like original STAGE_1 structure)
    DIRS[SUBDOMAINS]="${domain}/subdomains"
    DIRS[CREDENTIALS]="${domain}/credentials"
    DIRS[URLS]="${domain}/urls"
    DIRS[URLS_ARTIFACTS]="${domain}/urls/artifacts"
    DIRS[URLS_BURP]="${domain}/urls/burp_scanner"
    DIRS[URLS_LINKFINDER]="${domain}/urls/linkfinder"
    DIRS[SCANS]="${domain}/scans"
    DIRS[SCANS_SMAP]="${domain}/scans/smap_results"
    DIRS[HTTPX]="${domain}/httpx"
    DIRS[HTTPX_OUTPUT]="${domain}/httpx/output"
    DIRS[HTTPX_RESPONSE]="${domain}/httpx/output/response"
    DIRS[HTTPX_SCREENSHOT]="${domain}/httpx/output/screenshot"
    DIRS[WORDPRESS]="${domain}/wordpress"
    DIRS[WORDPRESS_SCANS]="${domain}/wordpress/wpscan"
    DIRS[SECRETS]="${domain}/secrets"
    DIRS[SECRETS_ARTIFACTS]="${domain}/secrets/artifacts"
    DIRS[CLOUD]="${domain}/cloud"
    DIRS[SHODAN]="${domain}/shodan"
    DIRS[SHODAN_ARTIFACTS]="${domain}/shodan/artifacts"
    DIRS[JS_DOWNLOADED]="${domain}/urls/artifacts/downloaded_js_files"
    DIRS[JS_ENDPOINTS]="${domain}/urls/artifacts"
    DIRS[JS_SOURCEMAPS]="${domain}/urls/artifacts/js_sourcemaps"
    DIRS[JS_RECONSTRUCTED]="${domain}/urls/artifacts/js_reconstructed_sources"
    DIRS[JS_RECONSTRUCTED_VENDOR]="${domain}/urls/artifacts/js_reconstructed_vendor"   # node_modules etc., not scanned
    DIRS[PARAMETERS]="${domain}/urls/parameters"
    DIRS[ASN]="${domain}/asn"
    DIRS[ASN_SMAP]="${domain}/asn/smap_results"
    DIRS[DORKS]="${domain}/dorks"
    DIRS[EXTRACTED_INLINE_SCRIPTS]="${domain}/urls/extracted_inline_scripts"
    DIRS[XNLINKFINDER]="${domain}/urls/linkfinder/xnLinkFinder"
    DIRS[GRAPHQL]="${domain}/graphql"
    DIRS[GRAPHQL_COP]="${domain}/graphql/cop"
    DIRS[GRAPHQL_SDL]="${domain}/graphql/sdl"
    DIRS[API_DOCS]="${domain}/api_docs"
    DIRS[API_DOCS_SPECS]="${domain}/api_docs/specs"
    DIRS[SUBDOMAIN_TAKEOVER]="${domain}/subdomain_takeover"
    DIRS[SUMMARIES]="${domain}/summaries"
    DIRS[RESOLVERS]="${domain}/resolvers"
    DIRS[IP_LOOKUP]="${domain}/ip_lookup"           # IP targets only (lib/ip_target.sh)

    # Downloaded/raw data directories (in urls/artifacts to match original)
    DIRS[DOWNLOADED_DATA]="${domain}/urls/artifacts/downloaded_data"
    DIRS[WAYMORE_DATA]="${domain}/urls/artifacts/waymore_downloaded_data"
    DIRS[KATANA_DATA]="${domain}/urls/artifacts/katana_downloaded_data"

    # SSL cert analysis creates TLD-specific folders dynamically
    DIRS[SSL_CERTS_BASE]="${domain}"
}

# Global directory mappings
declare -A DIRS

# Standard file names used across steps
declare -A FILES=(
    [SUBDOMAINS]="subdomains.txt"
    [LIVE_SUBDOMAINS]="live_subdomains.txt"
    [SUBDOMAINS_200]="200_subdomains.txt"
    [REDIRECTED_TO_SUBDOMAINS]="redirected_to_subdomains.txt"
    [WILDCARD_SUBDOMAINS]="wildcard_subdomains.txt"
    [EMAILS]="emails.txt"
    [LEAKED_EMAIL_PASSWD]="leaked_email_passwd.txt"
    [LEAKED_USERNAME_PASSWD]="leaked_username_passwd.txt"
    [WAYMORE_URLS_WITH_PARAMS]="waymore_urls_with_params.txt"
    [WAYMORE_URLS_WITHOUT_PARAMS]="waymore_urls_without_params.txt"
    [URLS_WITH_PARAMS]="urls_with_params.txt"
    [URLS_WITHOUT_PARAMS]="urls_without_params.txt"
    [URLS_WITH_PARAMS_UNIQ]="urls_with_params_uniq.txt"
    [URLS_WITHOUT_PARAMS_UNIQ]="urls_without_params_uniq.txt"
    [LIVE_URLS_WITH_PARAMS]="live_urls_with_params_uniq.txt"
    [LIVE_URLS_WITHOUT_PARAMS]="live_urls_without_params_uniq.txt"
    [JS_ENDPOINTS]="js_endpoints.txt"
    [JS_CHUNK_URLS]="js_chunk_urls.txt"
    [OPEN_PORTS]="open_ports.txt"
    [WEB_SERVERS]="webservers.txt"
    [OPEN_PORTS_BY_HOST]="open_ports_by_host.txt"
    [CDN_HOSTS]="cdn_hosts.txt"
    [CDN_IPS]="cdn_ips.txt"
    [LIVE_WEB_SERVICES]="live_web_services.txt"
    [IP_CONFIRMED_NAMES]="confirmed.txt"
    [IP_STALE_NAMES]="stale.txt"
    [ASN_RANGES]="asn_ip_ranges.txt"
    [HTTPX_OUTPUT]="httpx_output.txt"
    [PARAMETERS]="uniq_params.txt"
    [WORDPRESS_SITES]="wordpress_sites.txt"
    [JSHUNTER_ALL]="jshunter_all.txt"
    [TRUFFLEHOG_ALL]="trufflehog_all.txt"
    [JSLUICE_ALL]="jsluice_all.txt"
    [IPS_FROM_SSL]="ips_from_ssl_certs.txt"
    [IPS_FROM_ORG]="ips_belong_to_org.txt"
    [IPS_FROM_SOURCES]="ips_from_open_sources.txt"
    [IPS_FROM_SMAP]="ips_from_smap.txt"
    [ORGS_LIST]="orgs_list.txt"
    [SELECTED_ORG]="selected_org.txt"
    [CLOUDRECON_RAW]="cloudrecon_raw.json"
    [TOP_LEVEL_DOMAINS]="top_level_domains.txt"
    [CLOUD_SNI_DOMAINS]="domain_from_cloud_sni.txt"
    [BURP_URLS]="burp_urls_with_params.txt"
    [BURP_GAP_URLS]="burp_gap_urls_with_params.txt"
    [BURP_X8_URLS]="burp_urls_with_x8_custom_params.txt"
    [COLLECTED_URLS]="waymore_collected_urls.txt"
    [CRAWLED_URLS]="katana_crawled_urls.txt"
    [HTTPX_URLS_WITH_PARAMS_OUTPUT]="httpx_live_links_with_params_output.txt"
    [HTTPX_URLS_WITHOUT_PARAMS_OUTPUT]="httpx_live_links_without_params_output.txt"
    [ALL_SHODAN_IPS]="all_shodan_ips.txt"
    [ASN_WEBSERVERS]="webservers_ip_domain.txt"
    [INLINE_SCRIPTS]="scripts.html"
    [LINKFINDER_UNKNOWN_DOMAINS]="unknown_domain_urls.txt"
    [XNLINKFINDER_OUTPUT]="xnLinkFinder_output.txt"
    [XNLINKFINDER_PARAMS]="xnLinkFinder_parameters.txt"
    [XNLINKFINDER_OUT_OF_SCOPE]="xnLinkFinder_out_of_scope_urls.txt"
    [XNLINKFINDER_DOMAIN_UNKNOWN]="domain_not_known_xnLinkFinder_output.txt"
    [XNLINKFINDER_JS_OUTPUT]="xnLinkFinder_js_output.txt"
    [XNLINKFINDER_JS_PARAMS]="xnLinkFinder_js_parameters.txt"
    [XNLINKFINDER_JS_OUT_OF_SCOPE]="xnLinkFinder_js_out_of_scope_urls.txt"
    [JSLUICE_URLS]="jsluice_urls.txt"
    [MSFTRECON_OUTPUT]="msftrecon.txt"
    [GRAPHQL_ENDPOINTS]="graphql_endpoints.txt"
    [API_DOCS_ENDPOINTS]="api_docs_endpoints.txt"
    [TAKEOVER_RESULTS]="takeover_results.txt"
    [RUN_SUMMARY]="summary.json"
    [RUN_DIFF]="diff.json"
    [RUN_EXPORT]="export.json"
    [RESOLVERS]="resolvers.txt"
    [RESOLVERS_RAW]="resolvers_raw.txt"
)

# Tool-specific proxy configurations
declare -A PROXY_FLAGS=(
    [httpx]="-http-proxy"
    [katana]="-proxy"
    # Tools without proxy support:
    # smap, subfinder, waymore
)

# Export environment for child processes
export_env() {
    export DOMAIN
    export HTTP_PROXY_URL
    export -A DIRS
    export -A FILES
    export -A PROXY_FLAGS
}
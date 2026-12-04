#!/bin/bash
# Discover and confirm API documentation (OpenAPI/Swagger/ReDoc/Postman) endpoints

MODULE_NAME="api_docs_probe"
MODULE_DESC="Discover and confirm API documentation endpoints (OpenAPI/Swagger/ReDoc) and save specs"

module_init() {
    # Create output directories
    mkdir -p "${DIRS[API_DOCS]}"
    mkdir -p "${DIRS[API_DOCS_SPECS]}"

    # Resolve optional input sources (all optional; warn + continue)
    LIVE_SUBS="$(live_web_targets_file)"  # live_web_services.txt, else live_subdomains.txt
    URL_SOURCES=(
        "${DIRS[URLS_ARTIFACTS]}/${FILES[CRAWLED_URLS]}"
        "${DIRS[URLS_ARTIFACTS]}/${FILES[COLLECTED_URLS]}"
        "${DIRS[URLS]}/${FILES[LIVE_URLS_WITH_PARAMS]}"
        "${DIRS[URLS]}/${FILES[LIVE_URLS_WITHOUT_PARAMS]}"
    )

    # Endpoints output file (one confirmed URL + type per line)
    ENDPOINTS_FILE="${DIRS[API_DOCS]}/${FILES[API_DOCS_ENDPOINTS]}"

    # Common API-documentation paths for active probing, GENERATED from a
    # base × version × file matrix rather than hand-listed so version formats stay
    # easy to tune. The version set includes dotted/semver forms (v1.0, 1.0, 1.0.0)
    # so routes like /api/1.0.0/schema.yaml are probed directly. Machine-readable
    # spec files are emitted FIRST (they are the high-value artifact), then human
    # UI pages — order matters because active-probe stops on a host after its first
    # confirmed hit, so a probed spec is preferred over a UI page on the same host.
    # graphql/graphiql paths are intentionally excluded — the dedicated
    # graphql_probe module already covers those. The long tail of arbitrary version
    # strings is caught by the harvest phase (see api_regex in module_run) rather
    # than brute-forced here.
    local api_bases=( "" "/api" )
    local api_versions=( "" "/v1" "/v2" "/v3" "/v1.0" "/1.0" "/1.0.0" )
    local api_spec_files=(
        "openapi.json" "openapi.yaml" "swagger.json" "swagger.yaml"
        "schema.json" "schema.yaml" "api-docs" "doc.json"
    )
    local api_ui_files=(
        "swagger" "swagger-ui.html" "swagger/index.html"
        "redoc" "docs" "api/documentation"
    )

    API_DOCS_PATHS=()
    local _b _v _f
    # Spec files first (highest value)
    for _b in "${api_bases[@]}"; do
        for _v in "${api_versions[@]}"; do
            for _f in "${api_spec_files[@]}"; do
                API_DOCS_PATHS+=( "${_b}${_v}/${_f}" )
            done
        done
    done
    # Then UI pages
    for _b in "${api_bases[@]}"; do
        for _v in "${api_versions[@]}"; do
            for _f in "${api_ui_files[@]}"; do
                API_DOCS_PATHS+=( "${_b}${_v}/${_f}" )
            done
        done
    done
    # Fixed extras that don't fit the matrix
    API_DOCS_PATHS+=(
        "/swagger/swagger.json" "/swagger/v1/swagger.json"
        "/swagger/v2/swagger.json" "/swagger/v3/swagger.json"
        "/docs/openapi.json" "/docs/openapi.yaml"
        "/api/docs/openapi.json" "/api/docs/openapi.yaml"
        "/redoc.html" "/postman.json" "/api/postman.json"
    )

    # curl proxy flag (curl is always present; honor HTTP_PROXY_URL)
    CURL_PROXY=()
    if [[ -n "$HTTP_PROXY_URL" ]]; then
        CURL_PROXY=(-x "$HTTP_PROXY_URL")
    fi

    if ! check_file "$LIVE_SUBS"; then
        log_warn "No live subdomains found from previous step"
    fi
}

# Normalize a URL down to scheme://host/path (strip query string and fragment)
normalize_endpoint() {
    local url="$1"
    url="${url%%#*}"
    url="${url%%\?*}"
    echo "$url"
}

# Turn an endpoint URL into a filesystem-safe slug (host + path)
slugify_endpoint() {
    local url="$1"
    local stripped="${url#*://}"
    echo "$stripped" | sed -E 's/[^A-Za-z0-9._-]/_/g' | sed -E 's/_+/_/g;s/^_//;s/_$//'
}

# Output path for a saved spec: <slug>.<ext>, without doubling the extension
# when the URL already ends in it (".../openapi.json" -> *_openapi.json, not
# *_openapi.json.json). Only an identical suffix is dropped, so openapi.yaml
# served as JSON still gets a distinct name from openapi.json.
spec_out_path() {
    local slug="$1" ext="$2"
    [[ "$ext" == "yaml" && "$slug" == *.yml ]] && slug="${slug%.yml}"
    slug="${slug%.${ext}}"
    printf '%s/%s.%s' "${DIRS[API_DOCS_SPECS]}" "$slug" "$ext"
}

# Decide whether a response body is an OpenAPI/Swagger/AsyncAPI spec document.
# Matches both JSON (quoted keys) and YAML (top-level key) spec files.
is_openapi_spec() {
    local body="$1"
    [[ -n "$body" ]] || return 1
    # JSON-style: "openapi": "3.0.x" / "swagger": "2.0"
    [[ "$body" == *'"swagger"'* || "$body" == *'"openapi"'* || "$body" == *'"asyncapi"'* ]] && return 0
    # YAML-style: top-of-document  openapi: 3.0.0  /  swagger: "2.0"
    # Use a here-string, NOT `printf ... | grep -q`: under `set -o pipefail` (as in
    # ScopeFinder.sh), grep -q exits the instant it matches — often almost
    # immediately for a match on line 1 of a large body — which can SIGPIPE the
    # still-writing printf. pipefail then reports the pipeline's status as
    # printf's SIGPIPE exit code instead of grep's success, making a genuine
    # match look like "no match". A here-string has no live pipe, so no race.
    grep -qiE '^[[:space:]]*(swagger|openapi|asyncapi)[[:space:]]*:' <<< "$body" && return 0
    return 1
}

# Decide whether a response body is a rendered API-docs UI page.
# Requires an actual UI asset/script marker (bundle filename, init call, root div
# id) rather than a bare "swagger-ui" substring match: soft-404 pages (e.g. a CMS
# 404 whose JSON-LD breadcrumb schema echoes the REQUESTED URL's slug, like
# ".../swagger-ui.html") can otherwise contain that exact phrase with zero
# connection to a real Swagger UI deployment.
is_api_docs_ui() {
    local body="$1"
    [[ -n "$body" ]] || return 1
    # Here-string — see is_openapi_spec for why (pipefail + grep -q early-exit race).
    grep -qiE 'swagger-ui-bundle\.js|swagger-ui-standalone-preset\.js|swagger-ui\.css|SwaggerUIBundle\(|id=.swagger-ui.|swagger-ui\.js|redoc\.standalone\.js|<redoc[[:space:]>]|rapi-?doc\.min\.js|stoplight-elements|elements-api\.min\.js' <<< "$body" && return 0
    return 1
}

# Directory a UI page's sibling assets live in (Swagger UI serves
# swagger-initializer.js next to index.html). "/swagger" and "/swagger/index.html"
# both resolve to ".../swagger/"; "/swagger-ui.html" (file at root) resolves to ".../".
ui_asset_dir() {
    local url="$1"
    [[ "$url" == */ ]] && { echo "$url"; return; }
    local last="${url##*/}"
    if [[ "$last" == *.* ]]; then
        echo "${url%/*}/"
    else
        echo "${url}/"
    fi
}

# Resolve a spec path found inside swagger-initializer.js against the UI's
# directory (absolute URL, root-relative "/doc.json", or relative "doc.json").
resolve_spec_url() {
    local spec_path="$1" base_dir="$2"
    if [[ "$spec_path" =~ ^https?:// ]]; then
        echo "$spec_path"
    elif [[ "$spec_path" == /* ]]; then
        local origin
        origin="$(printf '%s' "$base_dir" | sed -E 's#^(https?://[^/]+).*#\1#')"
        echo "${origin}${spec_path}"
    else
        echo "${base_dir}${spec_path}"
    fi
}

module_run() {
    log_info "Starting API docs discovery for $DOMAIN"

    local candidates_file="${DIRS[API_DOCS]}/.apidocs_candidates.txt"
    : > "$candidates_file"

    # --- Discovery A: HARVEST indicators from URL-source files ---
    # Tight regex: only specific doc markers (bare /docs is too noisy to harvest,
    # active probing covers it anyway).
    local api_regex='swagger|openapi|api-docs|apidocs|redoc|postman\.json|schema\.(json|ya?ml)'
    local harvested=0
    for src in "${URL_SOURCES[@]}"; do
        [[ -f "$src" ]] || continue
        while IFS= read -r line; do
            [[ -n "$line" ]] || continue
            [[ "$line" =~ ^https?:// ]] || continue
            local ep
            ep="$(normalize_endpoint "$line")"
            [[ -n "$ep" ]] || continue
            # Skip static assets (swagger-ui.js/.css bundles match by name but are
            # not the doc endpoint itself).
            [[ "$ep" =~ \.(js|css|map|png|jpe?g|gif|svg|woff2?|ttf|ico|webp)$ ]] && continue
            # Tier H = harvested from real output (high-signal, always confirmed)
            printf 'H\t%s\n' "$ep" >> "$candidates_file"
            ((harvested++))
        done < <(grep -iE "$api_regex" "$src" 2>/dev/null || true)
    done
    log_info "Harvested $harvested API-docs indicator(s) from URL sources"

    # --- Discovery B: ACTIVE PROBE common paths on each live subdomain ---
    # LIVE_SUBS is live_web_services.txt (origins, may carry a :port) or, on older
    # runs / --app, live_subdomains.txt (bare hostnames). Accept both: prepend
    # https:// to scheme-less hosts.
    if check_file "$LIVE_SUBS"; then
        while IFS= read -r base; do
            [[ -n "$base" ]] || continue
            base="${base%/}"
            if [[ ! "$base" =~ ^https?:// ]]; then
                base="https://${base}"
            fi
            for p in "${API_DOCS_PATHS[@]}"; do
                # Tier A = active-probe brute path (subject to per-host stop)
                printf 'A\t%s\n' "${base}${p}" >> "$candidates_file"
            done
        done < "$LIVE_SUBS"
    fi

    # De-duplicate by URL (2nd field) PRESERVING order — harvested (H) first, then
    # active (A) paths in spec-first likelihood order. A URL seen in both tiers
    # keeps its H entry (written first), so it is treated as harvested. Order
    # decides which path per host is confirmed first before the per-host stop kicks in.
    if [[ -f "$candidates_file" ]]; then
        awk -F'\t' '!seen[$2]++' "$candidates_file" > "${candidates_file}.tmp" \
            && mv "${candidates_file}.tmp" "$candidates_file"
    fi

    local candidate_count=0
    [[ -f "$candidates_file" ]] && candidate_count=$(wc -l < "$candidates_file")
    log_info "Assembled $candidate_count candidate endpoint(s) to confirm"

    if [[ "$candidate_count" -eq 0 ]]; then
        log_warn "No API-docs candidate endpoints to probe"
        : > "$ENDPOINTS_FILE"
        rm -f "$candidates_file"
        return 0
    fi

    # --- CONFIRM: GET each candidate, keep only real spec/UI responses ---
    # API docs are always served over GET. A response is confirmed only if its body
    # is an OpenAPI/Swagger spec or a rendered docs UI — a plain 200 (SPA index,
    # generic page) is not enough, which keeps false positives low.
    # Two-tier confirmation. Harvested (H) URLs came from real output, so EVERY one
    # is confirmed first and none is ever suppressed. Active-probe (A) brute paths
    # are subject to the per-host stop: once a host yields one doc endpoint (via a
    # harvested hit or an earlier active hit), stop probing its other paths (spec
    # paths are ordered first, so the machine-readable spec wins). Because all H
    # lines sort before A lines, a URL found in output always wins and a harvested
    # confirmation skips that host's active probing entirely. Set API_DOCS_PROBE_ALL=1
    # to probe every active path exhaustively (H is always exhaustive regardless).
    log_info "Confirming candidate endpoints (GET)..."
    local confirmed_file="${DIRS[API_DOCS]}/.apidocs_confirmed.txt"
    : > "$confirmed_file"

    local stop_on_first=1
    [[ "${API_DOCS_PROBE_ALL:-0}" == "1" ]] && stop_on_first=0

    local spec_count=0 ui_count=0
    declare -A host_done=()
    while IFS=$'\t' read -r tier candidate; do
        [[ -n "$candidate" ]] || continue

        # Per-host stop applies ONLY to active (A) candidates; harvested (H) URLs
        # are always checked.
        local host
        host="$(printf '%s' "$candidate" | sed -E 's#^(https?://[^/]+).*#\1#')"
        if [[ "$tier" == "A" && "$stop_on_first" -eq 1 && -n "${host_done[$host]:-}" ]]; then
            continue
        fi

        # Rotate the browser User-Agent per candidate
        pick_user_agent
        local body
        body="$(curl -sk -m 10 -L --max-redirs 3 "${CURL_PROXY[@]}" \
                    -A "$SELECTED_UA" \
                    -H 'Accept: application/json, application/yaml, text/html' \
                    "$candidate" 2>/dev/null || true)"
        [[ -n "$body" ]] || continue

        local slug
        slug="$(slugify_endpoint "$candidate")"
        [[ -n "$slug" ]] || slug="endpoint"

        local klass="none"
        if is_openapi_spec "$body"; then klass="spec"
        elif is_api_docs_ui "$body"; then klass="ui"; fi
        [[ "$klass" == "none" ]] && continue

        if [[ "$klass" == "spec" ]]; then
            # Save the spec document (JSON if it looks like JSON, else YAML)
            local ext="yaml"
            case "$body" in *'"openapi"'*|*'"swagger"'*|*'"asyncapi"'*) ext="json";; esac
            printf '%s' "$body" > "$(spec_out_path "$slug" "$ext")"
            echo -e "${candidate}\tspec" >> "$confirmed_file"
            ((spec_count++)) || true
            # Harvested hit always skips this host's active probing; active hit does
            # so only under stop_on_first.
            [[ "$tier" == "H" || "$stop_on_first" -eq 1 ]] && host_done[$host]=1
            continue
        fi

        # klass == ui
        echo -e "${candidate}\tui" >> "$confirmed_file"
        ((ui_count++)) || true

        # A Swagger UI shell (index.html) never embeds the spec itself — since
        # Swagger UI v4 the `url: "..."` config lives in a sibling
        # swagger-initializer.js. Fetch it and follow the spec URL it points to.
        local ui_dir init_body spec_path spec_url
        ui_dir="$(ui_asset_dir "$candidate")"
        pick_user_agent
        init_body="$(curl -sk -m 10 -L --max-redirs 3 "${CURL_PROXY[@]}" \
                        -A "$SELECTED_UA" \
                        "${ui_dir}swagger-initializer.js" 2>/dev/null || true)"
        if [[ -n "$init_body" ]]; then
            spec_path="$(grep -oE 'url[[:space:]]*:[[:space:]]*["'"'"'][^"'"'"']+' <<< "$init_body" \
                            | head -1 | sed -E 's/^url[[:space:]]*:[[:space:]]*["'"'"']//')"
            if [[ -n "$spec_path" ]]; then
                spec_url="$(resolve_spec_url "$spec_path" "$ui_dir")"
                pick_user_agent
                local spec_body
                spec_body="$(curl -sk -m 10 -L --max-redirs 3 "${CURL_PROXY[@]}" \
                                -A "$SELECTED_UA" \
                                -H 'Accept: application/json, application/yaml' \
                                "$spec_url" 2>/dev/null || true)"
                if is_openapi_spec "$spec_body"; then
                    local spec_slug spec_ext
                    spec_slug="$(slugify_endpoint "$spec_url")"
                    [[ -n "$spec_slug" ]] || spec_slug="endpoint"
                    spec_ext="yaml"
                    case "$spec_body" in *'"openapi"'*|*'"swagger"'*|*'"asyncapi"'*) spec_ext="json";; esac
                    printf '%s' "$spec_body" > "$(spec_out_path "$spec_slug" "$spec_ext")"
                    echo -e "${spec_url}\tspec" >> "$confirmed_file"
                    ((spec_count++)) || true
                fi
            fi
        fi

        [[ "$tier" == "H" || "$stop_on_first" -eq 1 ]] && host_done[$host]=1
    done < "$candidates_file"

    dedupe_file "$confirmed_file"
    mv "$confirmed_file" "$ENDPOINTS_FILE"
    rm -f "$candidates_file"

    local confirmed_count=0
    [[ -f "$ENDPOINTS_FILE" ]] && confirmed_count=$(wc -l < "$ENDPOINTS_FILE")

    log_info "API docs summary: candidates=$candidate_count confirmed=$confirmed_count (spec=$spec_count ui=$ui_count)"

    return 0
}

module_cleanup() {
    rm -f "${DIRS[API_DOCS]}/.apidocs_candidates.txt" "${DIRS[API_DOCS]}/.apidocs_confirmed.txt"
    log_debug "Cleaning up api_docs_probe artifacts"
}

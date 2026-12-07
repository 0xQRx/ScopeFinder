# ScopeFinder

**ScopeFinder** is a comprehensive tool for automated domain enumeration with a modular architecture for flexibility and extensibility.

## 📋 Prerequisites

### Install Docker

**MacOS:**
https://www.docker.com/products/docker-desktop/

**Linux:**
```bash
sudo apt update && sudo apt install -y docker.io && sudo systemctl enable docker --now && sudo usermod -aG docker $USER
```

## 🔨 Build Instructions

1. Clone the repository:
```bash
git clone https://github.com/0xQRx/ScopeFinder.git
cd ScopeFinder/
```

2. Build the Docker image:
```bash
./build.sh
```

The build script will automatically detect your architecture and provide setup instructions upon completion.

## ⚙️ Configuration

### API Keys Setup

Add these environment variables to your shell configuration (`~/.bashrc` or `~/.zshrc`):

```bash
# SCOPEFINDER Configuration
export URLSCAN_API_KEY="your_urlscan_api_key"
export VIRUSTOTAL_API_KEY="your_virustotal_api_key"
export SHODAN_API_KEY="your_shodan_api_key"
export DEHASHED_API_KEY="your_dehashed_api_key"
export DEHASHED_EMAIL="your_dehashed_email"
export HUNTERIO_API_KEY="your_hunterio_api_key"
export PDCP_API_KEY="your_projectdiscovery_api_key"
export WPSCAN_API_KEY="your_wpscan_api_key"
export SCOPEFINDER_PATH="/path/to/scopefinder"
```

## Config Files

Some integrated tools (e.g., Waymore, Subfinder) require specific configuration files containing API keys. Make sure to:

1. Locate the configuration files in the `.config` directory.
2. Remove the `.example` extension (i.e., rename `config.yml.example` to `config.yml`, etc.).
3. Insert your API keys in the corresponding fields.

- **Waymore**: 
  `.config/waymore/config.yml`
  ```yaml
  URLSCAN_API_KEY: your_urlscan_api_key
  VIRUSTOTAL_API_KEY: your_virustotal_api_key
  ```
- **Subfinder**: 
  `.config/subfinder/provider-config.yaml`
  ```yaml
  shodan:
      - your_shodan_api_key
  ```

### Shell Functions

Add these convenience functions to your shell configuration (works in bash and zsh):

```bash
# Run ScopeFinder
ScopeFinder() {
  # Check if scripts exist
  if [[ ! -f "${SCOPEFINDER_PATH}/ScopeFinder.sh" ]]; then
    echo "Error: ScopeFinder.sh not found at ${SCOPEFINDER_PATH}/ScopeFinder.sh"
    echo "Please set SCOPEFINDER_PATH to the correct directory"
    return 1
  fi

  # -t only when stdout is a terminal (needed for the animated progress bar).
  # Test it here: inside $( ... ) stdout is a pipe, so the test is always false.
  local tty_flag=()
  [[ -t 1 ]] && tty_flag=(-t)
  # Forward ScopeFinder settings set in the environment or in front of the
  # command (e.g. SF_DNS_RATE=200 ScopeFinder example.com --dns-brute).
  local env_args=() name
  for name in $(env | sed -nE 's/^(SF_[A-Z0-9_]*|RESOLVERS_[A-Z0-9_]*|SHODAN_ORG[A-Z0-9_]*|SCOPEFINDER_SKIP_[A-Z0-9_]*|HTTP_USER_AGENT)=.*/\1/p'); do
    env_args+=(-e "$name")
  done
  # API keys are passed by name only (-e NAME): docker copies the value from
  # your environment, so it never shows up in the process list.
  docker run --rm -i "${tty_flag[@]}" "${env_args[@]}" \
    --entrypoint "/bin/bash" \
    -e SHODAN_API_KEY \
    -e DEHASHED_API_KEY \
    -e DEHASHED_EMAIL \
    -e HUNTERIO_API_KEY \
    -e WPSCAN_API_KEY \
    -e URLSCAN_API_KEY \
    -e VIRUSTOTAL_API_KEY \
    -e PDCP_API_KEY \
    -v "${SCOPEFINDER_PATH}/ScopeFinder.sh:/opt/ScopeFinder.sh" \
    -v "${SCOPEFINDER_PATH}/lib:/opt/lib" \
    -v "${SCOPEFINDER_PATH}/modules:/opt/modules" \
    -v "${SCOPEFINDER_PATH}/.config:/root/.config" \
    -v "$(pwd):/output" \
    -w /output \
    scopefinder \
    -c "chmod +x /opt/ScopeFinder.sh && /opt/ScopeFinder.sh $*"
}

# Access container shell for running individual tools
sf-run() {
  # -t only when stdout is a terminal (needed for the animated progress bar).
  # Test it here: inside $( ... ) stdout is a pipe, so the test is always false.
  local tty_flag=()
  [[ -t 1 ]] && tty_flag=(-t)
  # Forward ScopeFinder settings set in the environment or in front of the
  # command (e.g. SF_DNS_RATE=200 ScopeFinder example.com --dns-brute).
  local env_args=() name
  for name in $(env | sed -nE 's/^(SF_[A-Z0-9_]*|RESOLVERS_[A-Z0-9_]*|SHODAN_ORG[A-Z0-9_]*|SCOPEFINDER_SKIP_[A-Z0-9_]*|HTTP_USER_AGENT)=.*/\1/p'); do
    env_args+=(-e "$name")
  done
  # API keys are passed by name only (-e NAME): docker copies the value from
  # your environment, so it never shows up in the process list.
  docker run --rm -i "${tty_flag[@]}" "${env_args[@]}" \
    --entrypoint "/bin/bash" \
    -e SHODAN_API_KEY \
    -e DEHASHED_API_KEY \
    -e DEHASHED_EMAIL \
    -e HUNTERIO_API_KEY \
    -e WPSCAN_API_KEY \
    -e URLSCAN_API_KEY \
    -e VIRUSTOTAL_API_KEY \
    -e PDCP_API_KEY \
    -v "${SCOPEFINDER_PATH}/.config:/root/.config" \
    -v "$(pwd):/output" \
    -w /output \
    scopefinder -c "$*"
}
```

#### Updating an older setup

If your `ScopeFinder` / `sf-run` functions predate these, make these changes
(or replace them with the versions above):

| Change | Why |
|--------|-----|
| Mount `ScopeFinder.sh`, `lib/` and `modules/` from `$SCOPEFINDER_PATH` (as above) | The image contains the tools only. With the mounts, `git pull` updates ScopeFinder with no image rebuild. Without them you run whatever scripts were baked in at build time. |
| `local tty_flag=(); [[ -t 1 ]] && tty_flag=(-t)` before `docker run`, and `"${tty_flag[@]}"` in it | The animated progress bar needs a terminal (`-t`). A plain `-it` fails when output is piped ("the input device is not a TTY"), and `$([ -t 1 ] && printf %s -t)` never adds `-t`, because inside `$( ... )` stdout is a pipe. |
| The `env_args` loop, and `"${env_args[@]}"` in `docker run` | Settings such as `SF_DNS_RATE`, `SF_IP_PICK`, `SHODAN_ORG` or `SF_PROGRESS` only reach the container if they are passed in. The loop forwards every `SF_*`, `RESOLVERS_*`, `SHODAN_ORG*`, `SCOPEFINDER_SKIP_*` and `HTTP_USER_AGENT` variable that is set. |
| `-e SHODAN_API_KEY` instead of `-e SHODAN_API_KEY="${SHODAN_API_KEY}"` (all keys) | Same result inside the container, but the key values no longer appear in `ps` output while a scan runs. |

Check the result:
```bash
ScopeFinder --version                                   # prints the version from your checkout
SF_DNS_RATE=123 sf-run 'echo $SF_DNS_RATE'              # prints 123: settings are forwarded
```

Reload your shell configuration:
```bash
source ~/.bashrc  # or source ~/.zshrc
```

### Active DNS Enumeration (`--dns-brute`)

By default `subdomain_enum` is **passive only**: subfinder, godigger, crt.sh,
crt.name and shosubgo. It sends no brute-force DNS traffic.

`--dns-brute` adds the active DNS stages:

1. `resolver_refresh` fetches and validates a fresh resolver list (below).
2. dnsx checks which passive names resolve (`resolved_subdomains.txt`) and
   detects wildcard DNS.
3. puredns brute-forces names from a 110k-word list (`brute_subdomains.txt`).
4. alterx builds permutations of the known names; puredns resolves them
   (`permutation_subdomains.txt`).

These send a large volume of DNS queries: hundreds of thousands on a big target.
Too high a rate can knock a home connection offline, so the rate is capped.

```bash
ScopeFinder example.com --dns-brute                          # full run with active DNS
ScopeFinder example.com --dns-brute --replay subdomain_enum  # add it to an existing run
```

| Variable | Default | Purpose |
|----------|---------|---------|
| `SF_DNS_RATE` | `50` | Max DNS queries per second for brute force and permutations |
| `SF_DNS_BRUTE` | `1` | Set `0` to skip brute force within `--dns-brute` |
| `SF_DNS_PERMUTE` | `1` | Set `0` to skip permutations within `--dns-brute` |
| `SF_DNS_WORDLIST` | `/wordlists/dns-subdomains.txt` | Brute-force wordlist |

Adding `--dns-brute` with `--replay subdomain_enum` uses the image's baseline
resolver list, because `resolver_refresh` didn't run before; use
`--replay-from resolver_refresh` to refresh the resolvers too.

Outside subdomain enumeration, `smap_port_scan` still does one DNS lookup per
subdomain to map open ports to hosts and tag CDN-fronted hosts, and an IP target
does one lookup per candidate name. These are small and always on.

### DNS Resolvers

With `--dns-brute`, the `resolver_refresh` module runs before subdomain
enumeration. It fetches a current public resolver list, validates each resolver
with `dig` (it must resolve a neutral anchor host and must *not* answer a random
non-existent name, which weeds out dead and lying/wildcarding resolvers), and
writes a validated `<domain>/resolvers/resolvers.txt` that `subdomain_enum` passes
to subfinder (`-rlist`), dnsx and puredns. This keeps stale resolver lists from
silently degrading DNS resolution. It degrades gracefully: a failed refresh warns
and falls back to a cache or the tools' built-in defaults rather than failing the
run.

Tunable via environment variables (all optional):

| Variable | Default | Purpose |
|----------|---------|---------|
| `RESOLVERS_URL` | trickest trusted list | Public resolver list to fetch |
| `RESOLVERS_FILE` | – | Use a local list verbatim (skips fetching) |
| `RESOLVERS_CACHE_DIR` | – | Persist/reuse a validated list across runs (age-checked) |
| `RESOLVERS_MAX_AGE_HOURS` | `168` | Staleness threshold for cache/fallback |
| `RESOLVERS_VALIDATE` | `true` | Set `false` to skip `dig` validation |
| `RESOLVERS_VALIDATE_LIMIT` | `200` | Max resolvers to validate |
| `RESOLVERS_ANCHOR` | `www.google.com` | Neutral host used to test resolvers |
| `SCOPEFINDER_SKIP_RESOLVER_REFRESH` | – | Set to skip the module entirely |

### Shodan Organization Search

After the Shodan SSL-certificate search, `shodan_search` can run a second query
for a discovered *organization* to widen IP coverage. Interactively it presents
a numbered org menu, but the prompt no longer blocks an unattended run forever:
it has a timeout and a configurable default, and it can be driven entirely by
environment variables so a scheduled/CI run never hangs.

| Variable | Default | Purpose |
|----------|---------|---------|
| `SHODAN_ORG` | – | `<name>`: scan that org directly (no prompt). `auto`: auto-pick the most common org from the cert matches. `skip`/`none`: skip the org scan |
| `SHODAN_ORG_TIMEOUT` | `30` | Seconds to wait at the interactive org prompt before applying the default |
| `SHODAN_ORG_ON_TIMEOUT` | `skip` | Action when the prompt times out, or when running non-interactively with no `SHODAN_ORG`: `skip` or `auto` |

Precedence: an explicit `SHODAN_ORG` wins; otherwise an interactive terminal is
prompted (with the timeout); a non-interactive run applies
`SHODAN_ORG_ON_TIMEOUT` immediately. `auto` selects the *most frequently seen*
org among the certificate matches (the likeliest true owner), not an
alphabetical first.

## 📖 Usage

### Basic Commands

```bash
# Run full enumeration
ScopeFinder example.com

# Start from an IP: pick one of the names it serves, or scan the IP itself
ScopeFinder 192.0.2.10

# Show help
ScopeFinder --help

# Check module completion status
ScopeFinder example.com --status

# List all available modules
ScopeFinder --list-modules
```

### Advanced Options

```bash
# Re-run specific completed modules
ScopeFinder example.com --replay wordpress_scan,secret_scan

# Reset all checkpoints
ScopeFinder example.com --fresh

# Add active DNS: resolver refresh, brute force, permutations (heavy DNS traffic)
ScopeFinder example.com --dns-brute

# Application-layer-only scan of a single host
ScopeFinder www.example.com --app

# Dry run (show what would be executed)
ScopeFinder example.com --dry-run

# Run with proxy
ScopeFinder example.com --proxy http://127.0.0.1:8080

# Print the version
ScopeFinder --version
```

### Running Individual Tools

```bash
# Access container shell
sf-run bash

# Run specific tools directly
sf-run subfinder -d example.com
sf-run trufflehog filesystem /output/example.com
```

### Application-Layer-Only Mode (`--app`)

For engagements scoped to a single application rather than a whole domain's
infrastructure, `--app` runs only the application-layer modules and skips all
network/DNS discovery and infrastructure enumeration:

```bash
ScopeFinder www.example.com --app
```

In this mode **the supplied host is the target** — there is no subdomain
enumeration, so the app modules are seeded directly from the host you pass.

**Runs (application layer):** web crawling (`katana`), URL/JS extraction
(`xnLinkFinder`, inline scripts, `js_download`, `linkfinder`), parameter
extraction, URL probing (`httpx`), secret scanning, GraphQL and API-docs
discovery, WordPress scanning, the dork generators (Google/GitHub/Docker
Hub/Postman), and the `run_summary` artifact.

**Skipped (network / infrastructure):** `subdomain_enum`, `resolver_refresh`,
`subdomain_takeover`, `httpx_subdomain_probe`, `shodan_search`, `ip_discovery`,
`smap_port_scan`, `cloud_recon`, `asn_discovery`, `asn_port_scan`, `asn_recon`,
and `credential_intel` (OSINT).

Notes:
- The target host is seeded into the live-host list (and as a WordPress-scan URL,
  so WPScan evaluates it — it self-detects and exits cleanly on non-WordPress
  targets). Seeding is append-if-missing, so `--app` layered on top of a prior
  full scan reuses that run's discovered hosts rather than overwriting them.
- `--app` composes with the other flags; combine with `--fresh` to re-run the
  app modules from scratch against the seeded target.
- Output stays clean: the folders owned solely by the skipped modules (`asn`,
  `cloud`, `shodan`, `scans`, `credentials`, `resolvers`, `subdomain_takeover`)
  are **not created** in `--app` mode, so an app-scoped run no longer leaves a
  litter of empty infrastructure directories.

### IP Address as the Target

ScopeFinder is built around a domain, so when the target is an IPv4 address it
first works out which name(s) the IP serves:

```bash
ScopeFinder 192.0.2.10
```

1. **CDN check.** The IP's web ports are probed once with `httpx`. If the IP is a
   CDN/WAF edge, a reverse lookup would list thousands of unrelated sites, so it
   is skipped and the IP itself is scanned.
2. **Candidate names** come from the TLS certificate on the IP's web ports, the
   PTR record, Shodan InternetDB, Shodan host lookup (with `SHODAN_API_KEY`; it
   costs no query credits) and HackerTarget's free reverse-IP lookup.
3. **Only names that resolve to the IP right now are offered.** Passive data is
   often years stale. Names that only pointed there in the past are kept in
   `stale.txt` for reference.
4. **You pick.** A numbered menu lists the confirmed names, best-supported first
   (most sources, TLS-certificate names first). Picking one runs the normal full
   pipeline on that name and its subdomains, with output in `<name>/`. Skipping,
   finding no names, a CDN edge, or more names than `SF_IP_MAX_NAMES` (shared
   hosting) runs **IP mode** instead.

A name resolving to the IP doesn't make it part of your engagement: shared and
reassigned IPs are common, so check the name against your scope before you pick it.

**IP mode** scans the IP itself: `smap_port_scan` (open ports), `httpx_subdomain_probe`
(every web port, including non-standard ones), then the application-layer modules
(crawl, URL/JS extraction, secrets, GraphQL, API docs, WordPress) and `run_summary`.
Modules that need a domain (dorks, subdomain enumeration and takeover, Shodan
certificate search, IP discovery, credential intel, waymore, cloud and ASN recon)
are skipped. A CDN edge IP keeps only ports 80/443, like CDN-fronted hostnames.

The lookup is saved in `<ip>/ip_lookup/` (`confirmed.txt`, `stale.txt`,
`sources/`, `decision.txt`). The decision is reused when you run the same IP
again; use `--fresh` or set `SF_IP_PICK` to decide again. After picking a name,
use that name (not the IP) with `--status` and `--replay`.

| Variable | Default | Purpose |
|----------|---------|---------|
| `SF_IP_PICK` | – | `<name>`: run on that name (no prompt). `auto`: the best-supported confirmed name. `skip`: IP mode |
| `SF_IP_PICK_TIMEOUT` | `30` | Seconds to wait at the prompt |
| `SF_IP_PICK_ON_TIMEOUT` | `skip` | What a timeout or a non-interactive run does: `skip` or `auto` |
| `SF_IP_MAX_NAMES` | `25` | More confirmed names than this is treated as shared hosting (IP mode) |
| `SF_IP_HACKERTARGET` | `1` | `0` to not send the IP to HackerTarget |

With `--app`, an IP is used as the application target directly, without the
lookup. CIDR ranges and IPv6 addresses are rejected for now.

## 📂 Run Output

### Web services on non-standard ports

`smap_port_scan` takes the open ports smap reports for each IP and maps them back
onto **your own subdomains** (resolved with `dnsx`), writing
`<domain>/scans/open_ports_by_host.txt` as `host:port` lines. smap's own
hostname column isn't used for this: it is Shodan's first name for the IP, and
smap reports each IP only once even when several subdomains share it.

`httpx_subdomain_probe` then probes every subdomain plus each of those
`host:port` pairs, and writes the live origins (`scheme://host[:port]`) to
`<domain>/subdomains/live_web_services.txt`. The crawl, GraphQL and API-docs
modules read that file, so an admin panel on `:8443` or a dev server on `:3000`
is crawled like any other host. `live_subdomains.txt` still holds bare hostnames.
Only in-scope subdomains are ever probed this way, never bare IPs.

**CDN/WAF-fronted hosts stay on 80/443.** The same `dnsx` pass tags each
subdomain using ProjectDiscovery's cdncheck data and writes
`<domain>/scans/cdn_hosts.txt` (`<host> <provider> <cdn|waf>`) plus the edge IPs
to `<domain>/scans/cdn_ips.txt`. For a host behind a CDN or WAF, the extra ports
Shodan lists belong to the CDN edge (e.g. Cloudflare's 2052-2096/8080/8443/8880),
not the target, so they are left out of `open_ports_by_host.txt` and never
probed. Generic cloud ranges (AWS/GCP/Azure) are not treated as CDN: a cloud
VM's extra ports are the target's own services. Set `SF_CDN_PORTS=1` to keep
every port on CDN hosts too (e.g. an app deliberately served on a CDN alternate port).

### Request rate

| Variable | Default | Applies to |
|----------|---------|------------|
| `SF_HTTPX_RATE` | `75` (requests/second) | httpx: subdomain, URL, ASN and IP probes. Half of httpx's own default of 150; at least 2-5 minutes per 10,000 URLs (more when servers respond slowly) |
| `SF_RATE_PER_MIN` | `120` (requests/minute) | katana and the JS fetch modules |

Both are passed as httpx/katana's per-second flag `-rl` (for `SF_RATE_PER_MIN`,
`rate/60` rounded down), which spreads requests evenly. The per-minute flag `-rlm`
is used only below 60/min: it refills its whole budget once a minute, so the
minute's requests can all go out in the first seconds. `0` removes either limit
and leaves the tools on their own defaults. The modules run one after another,
so these caps are the most sent at any one time.

### JS chunks and source maps

`js_download`, `js_chunk_discovery` and `js_sourcemap` fetch in parallel but stay
within the shared request rate (`SF_RATE_PER_MIN`, see [Request rate](#request-rate)).
`SF_JS_THREADS` (default `5`) sets the most parallel workers; it is lowered to the
per-second rate so workers don't fire in bursts (2 at the default 120/min).

`js_chunk_discovery` fetches lazy-loaded JS chunks in two ways. It always fetches
chunk paths that literally appear in a downloaded bundle. In bundles that contain
the webpack runtime, it also guesses chunk filenames from the `{id:"hash"}` map
(`<id>.<hash>.chunk.js` / `<id>.<hash>.js`). Most guesses return 404, so they are
limited:

| Variable | Default | Effect |
|----------|---------|--------|
| `SF_JS_CHUNK_MAX_ROUNDS` | `3` | Rounds of mining newly downloaded chunks |
| `SF_JS_CHUNK_MAX_GUESSES_PER_FILE` | `300` | `id:hash` pairs taken from one bundle (2 guesses each); `0` turns guessing off |
| `SF_JS_CHUNK_MAX_GUESSES` | `2000` | Guessed URLs fetched per round; a warning is logged when the cap is hit |

`js_sourcemap` rebuilds original sources into `urls/artifacts/js_reconstructed_sources/`,
which `linkfinder_analysis` and `secret_scan` then analyze. Third-party code
(`node_modules`, `bower_components`) is moved to
`urls/artifacts/js_reconstructed_vendor/` first: it is kept for manual review but
not scanned, because it is slow to scan and full of false-positive "secrets".
Set `SF_JS_SOURCEMAP_KEEP_VENDOR=1` to leave it in place and scan it too.


Each run writes its results under `<domain>/` as per-module text files, plus three
machine-readable artifacts produced by the final `run_summary` module:

- **`<domain>/summary.json`** — a structured snapshot of the discovered surface
  (subdomains, live hosts, open ports, URL/parameter counts, and findings such
  as subdomain takeovers, GraphQL/API-docs endpoints, WordPress sites, secrets,
  and credentials), plus per-module completion status. Consume this from
  external tooling/pipelines instead of parsing individual text files. A
  timestamped copy is kept under `<domain>/summaries/`, and `summary.json`
  always points at the newest run.

  ```bash
  # e.g. list newly discovered live hosts programmatically
  jq -r '.surface.live_subdomains.items[]' example.com/summary.json
  ```

- **`<domain>/diff.json`** — when a previous summary exists, the run flags the
  *new* surface (new subdomains, newly live hosts, new web services, newly open
  ports) relative to
  the previous baseline, along with removed entries and counts. High value for
  the baseline-before-engagement workflow.

  ```bash
  jq '.counts' example.com/diff.json
  ```

- **`<domain>/export.json`** — a manifest of every raw result file the run
  produced, so tooling can ingest the *full* data rather than the counts in
  `summary.json`. Each entry under `artifacts` gives the file's `path`
  (relative to the `<domain>/` work dir), its line `format` (`host`, `url`,
  `httpx`, `gnmap`, `secret`, `dir`, ...), the producing `module`, and
  `exists` / `lines` / `bytes`. Missing files are listed with `exists: false`,
  so consumers can tell "module didn't run" from "ran, found nothing".

  ```bash
  # e.g. read every live URL the run found, wherever it is stored
  cd example.com
  for a in live_urls_with_params live_urls_without_params; do
    cat "$(jq -r --arg a "$a" '.artifacts[$a].path' export.json)"
  done
  ```

Because `run_summary` is checkpointed like any other module, a plain re-run
reuses the existing summary; regenerate it with `--fresh`, `--replay-from`, or
`--replay run_summary`.

### Progress

Each module banner shows its place in the run (`Executing [8/30]: smap_port_scan`)
and each module reports how long it took (`✓ Module completed: smap_port_scan (2:14)`).

On a terminal, an animated status bar is pinned to the bottom line while the
tools' output scrolls above it:

```
⠹ smap_port_scan  [█████████▒░░░░░░░░░░░░░░] 8/30 · 0:42 in module · 14:03 total
```

The bar counts modules, not time: some modules take far longer than others.
Without a terminal (piped to a file, cron, `docker run` without `-t`) there is
no animation; a plain progress line is printed after each module instead, so
logs contain no escape codes. Set `SF_PROGRESS=0` to turn the live bar off.

### Error Visibility

Modules lean on `|| true` / `2>/dev/null` so one tool failing never aborts the
whole run — but that can also hide a tool that crashed and left empty output
while the module still checkpoints as "completed". To keep failures visible,
every warning and error a module logs is recorded against that module. These
surface in three places:

- a `⚠ Module completed with N warning(s)/error(s)` line at the end of the module,
- an aggregate `⚠ Run completed with N warning(s)...` line at the end of the run,
- `--status`, which marks affected modules `✅ Complete (⚠ N)`,

and the per-module counts plus a `warnings_total` are included in `summary.json`.
Full details for each module are kept in `<domain>/.checkpoints/<module>.warnings`.

## 🗺️ Roadmap

Planned work, roughly in priority order. Contributions toward any of these are welcome.

- **Wider passive breadth** — wire in more passive subdomain sources as API keys become available (Censys, FOFA, Netlas, BinaryEdge, GitHub token, etc.).

## 🤝 Contributing

Contributions are welcome! To add a new module:

1. Create a new module file in `modules/`:
```bash
#!/bin/bash
MODULE_NAME="my_module"
MODULE_DESC="Description of my module"

module_init() {
    # Initialize directories
}

module_run() {
    # Main logic
}

module_cleanup() {
    # Cleanup on failure
}
```

2. Register in `lib/registry.sh`:
```bash
declare -a MODULES_ORDER=(
    # ... existing modules ...
    "my_module"
)
```

## 🙏 Acknowledgments

ScopeFinder integrates many excellent tools from the security community. Special thanks to all tool authors and contributors.

## 🔗 Integration

Use the [ActiveScan Kicker](https://github.com/0xQRx/BurpPlugins/tree/master/ActiveScanKicker) Burp Suite extension to perform audits on URLs prepared for Burp's active scanner.
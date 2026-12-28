# Official Cloudflare CLI (cf) Corrections

The official `cf` (npm package `cf`) entered beta in 2026 and its command surface is generated from Cloudflare's OpenAPI release. Training data is thin and frequently confuses it with the coollabs `cf` DNS tool or with `wrangler`. Use these patterns when generating or reviewing commands. Verified against 1.0.0-beta.13.

For the coollabs tool, see `coollabs-cf.md`.

## Command structure

`cf <product> [group…] <operation> [positionals] [flags]`

When unsure, do not guess — ask the CLI:

```bash
cf cli search "<describe the task>"   # returns five {command, summary} matches
cf <command> --help
cf schema <command path>              # e.g. cf schema dns records create
```

## Authentication

```bash
cf auth login                # OAuth, default profile
cf auth login --no-browser   # print the link instead of opening a browser
cf auth login --force        # re-authenticate
cf auth whoami
cf auth logout
cf auth create <name>        # named profile
cf auth activate <name> [dir]
cf auth deactivate [dir]
cf auth list
cf auth delete <name>

# WRONG
# cf login / cf whoami          -> "cf auth login" / "cf auth whoami"
# cf auth save <token>          -> coollabs syntax; set CLOUDFLARE_API_TOKEN instead
# cf auth verify                -> "cf auth whoami"
# cf auth switch <name>         -> "cf auth activate <name> [dir]" or "--profile <name>"
# cf config set api_token ...   -> no config command; use the env var
# wrangler login                -> separate tool, separate credentials
```

Token auth: `CLOUDFLARE_API_TOKEN` in the environment takes precedence over any OAuth profile.

## Zone selection

```bash
cf dns records list -z example.com
cf dns records list --zone 023e105f4ecef8ad9ca31a8b6d5c1f00
export CLOUDFLARE_ZONE_ID=023e105f4ecef8ad9ca31a8b6d5c1f00

# WRONG
# cf dns records list example.com   -> zone is a flag (-z), not a positional
# cf zones get example.com          -> "cf zones get -z example.com"
# --zone-id / --zone-name           -> "-z" / "--zone" accepts either an ID or a domain
```

## Zones

```bash
cf zones list
cf zones list --name example.com --status active
cf zones get -z example.com
cf zones create --name example.com --account-id <account-id>
cf zones edit -z example.com --paused          # one property per call

# WRONG
# cf zone list      -> "zones" (plural). "cf zone" is a different product group
# cf zones show     -> "get"
```

## DNS records

```bash
cf dns records list -z <zone> [--type A] [--name <fqdn>] [--name-contains x] [--content <v>] [--comment-contains x] [--proxied]
cf dns records get <dns-record-id> -z <zone>
cf dns records create -z <zone> --body '<json>'
cf dns records edit <dns-record-id> -z <zone> --body '<json>'     # PATCH, partial
cf dns records update <dns-record-id> -z <zone> --body '<json>'   # PUT, full overwrite
cf dns records delete <dns-record-id> -z <zone> [--force]
cf dns records batch | export | import | scan

# WRONG
# cf dns list / create / update / delete   -> add the "records" group
# cf dns records add / remove / set        -> "create" / "delete" / "edit"
# cf dns find ...                          -> "cf dns records list" with filters
# cf dns records create -t A -n www -c IP  -> no field flags on writes; use --body JSON
# cf dns records create --type A ...       -> same; --type is a list filter only
# cf dns records update ID --body '{"content":"x"}'  -> that overwrites; use "edit" for partial changes
# cf dns records list --search foo         -> use --name-contains / --content-contains / --comment-contains
```

Body fields mirror the Cloudflare API: `type`, `name`, `content`, `ttl` (1 = auto), `proxied`, `priority` (MX/SRV), `comment`, `tags`.

## Dry run and confirmation

```bash
cf <any api command> --dry-run   # prints method, URL, query and body; sends nothing
cf dns records delete <id> -z <zone> --force   # skip the confirmation prompt

# WRONG
# --yes / -y        -> "--force" / "-f"
# --what-if / -n    -> "--dry-run"
```

## Output

Output is always JSON on stdout; pipe to `jq`.

```bash
# WRONG
# -o json / --output json / --json / --format json   -> none exist; remove the flag
# -o table                                             -> no table mode
# cf config set output_format json                     -> no config command
```

## Install and update

```bash
npm install -g cf@latest
cf --version

# WRONG
# cf update / cf upgrade          -> coollabs self-update; use npm
# cf version                      -> "cf --version"
# npm install -g cloudflare       -> that is the API SDK; the CLI package is "cf"
# npm install -g @cloudflare/cf   -> the package is unscoped: "cf"
# curl .../coollabsio/.../install.sh | bash  -> installs the coollabs tool, not this one
```

## cf vs the other Cloudflare tools

| Tool | Binary | Purpose |
|---|---|---|
| **cf** (official, this file) | `cf`, `cloudflare` | Whole Cloudflare API + Workers project commands |
| cf (coollabs) | `cf`, `cloudflare-cli` | DNS and zones only; see `coollabs-cf.md` |
| wrangler | `wrangler` | Workers development and deploy (established tool) |
| cloudflared | `cloudflared` | Tunnel daemon and Access client |
| flarectl | `flarectl` | Older Go API CLI from cloudflare-go |

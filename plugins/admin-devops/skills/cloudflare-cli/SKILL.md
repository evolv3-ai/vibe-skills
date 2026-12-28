---
name: cloudflare-cli
description: |
  Manage Cloudflare from the terminal with the official cf CLI (npm package `cf`, beta) — DNS records, zones, Workers, KV, R2, D1 and the rest of the Cloudflare API, with OAuth or API-token auth, intent-based command search, dry-run, and JSON output. Also covers the older coollabs `cf` DNS tool, which shares the binary name.

  Use when: installing or updating the Cloudflare CLI, authenticating cf, managing DNS records or zones via CLI, finding the right cf command for a Cloudflare task, scripting Cloudflare API calls, or troubleshooting "Not logged in", wrong `cf` on PATH, `cf dns create` / `cf auth save` not found, Node version errors.
---

# Cloudflare CLI (cf)

Two unrelated tools install a binary named `cf`. Identify which one you have before running anything.

| | Official Cloudflare `cf` | coollabs `cf` |
|---|---|---|
| Source | npm package `cf` (github.com/cloudflare/cf) | Go, github.com/coollabsio/cloudflare-cli |
| Scope | Whole Cloudflare API + Workers project tooling | DNS records and zones only |
| Version output | `1.0.0-beta.N` | `0.0.x` |
| Auth | `cf auth login` (OAuth) or `CLOUDFLARE_API_TOKEN` | `cf auth save <token>` |
| Aliases | `cloudflare` | often `cloudflare-cli` / `cloudflare-cli.exe` |

### Which cf is this?

```bash
command -v cf && cf --version
```

- Prints `1.0.0-beta.N` and `cf auth whoami` exists → official CLI. **This file applies.**
- `cf version` (no dashes) works and `cf auth verify` exists → coollabs tool. **Read `references/coollabs-cf.md` instead**; nothing below applies.

If both are installed, PATH order decides which `cf` runs. Call the other by full path.

---

## Install / Update

Requires Node.js 22 or newer.

```bash
npm install -g cf@latest     # install or update
cf --version
```

The CLI is in beta and the command surface is generated from Cloudflare's OpenAPI release, so commands change between betas. Update before trusting older notes, and check `npm view cf version` for the current release.

Optional shell completions: `cf complete bash >> ~/.bashrc` (also zsh/fish).

## Authenticate

Credentials resolve in this order:

1. `CLOUDFLARE_API_TOKEN` environment variable
2. OAuth profile: `--profile <name>`, else the nearest directory binding, else the default profile (refreshed automatically)

```bash
cf auth login                 # default profile, OAuth device flow, opens a browser
cf auth login --no-browser    # print the link instead (SSH / headless / WSL without a browser)
cf auth whoami                # JSON: {"authenticated": true|false, ...}
cf auth logout
```

`cf auth login` is interactive — an agent cannot complete it. Ask the user to run it, or use a token for unattended work:

```bash
CLOUDFLARE_API_TOKEN="$(secrets CLOUDFLARE_API_TOKEN)" cf zones list
```

Pass the token inline per command or export it in the current shell only. Never write it to a file inside a skill folder.

### Named profiles (multiple accounts)

```bash
cf auth create work           # create or re-authenticate a named profile
cf auth list
cf auth activate work .       # bind profile to a directory (applies to subdirectories)
cf auth deactivate .
cf auth delete work
cf zones list --profile work  # one-off override
```

## Discover commands (do this instead of guessing)

Commands follow `cf <product> [group…] <operation>`. There are ~100 products, so search by intent rather than walking `--help` trees:

```bash
cf cli search "create a dns record"     # five JSON matches: command + summary
cf dns records create --help            # flags for the chosen command
cf schema dns records create            # HTTP method, path, params for the API call
cf schema --list                        # every available schema
```

Keep search queries generic: describe the action and resource type only. Do not put domains, account IDs, emails, or tokens in a `cf cli search` query.

## Zones

```bash
cf zones list
cf zones list --name example.com
cf zones list --status active --per-page 50
cf zones get -z example.com
```

Zone-scoped commands take the zone from `-z/--zone` (zone ID or domain name) or the `CLOUDFLARE_ZONE_ID` environment variable. The zone is a flag, not a positional argument.

## DNS records

Records live under `cf dns records`, not directly under `cf dns`.

```bash
# List / filter
cf dns records list -z example.com
cf dns records list -z example.com --type A
cf dns records list -z example.com --name www.example.com
cf dns records list -z example.com --name-contains api --type CNAME
cf dns records list -z example.com --comment-contains production

# One record
cf dns records get <dns-record-id> -z example.com
```

Create, edit and update take the record as a JSON `--body` — there are no `--type/--name/--content` flags on writes:

```bash
# Create
cf dns records create -z example.com \
  --body '{"type":"A","name":"www","content":"192.0.2.1","proxied":true,"ttl":1,"comment":"Production web"}'

# Partial change (PATCH) — only the fields you send
cf dns records edit <dns-record-id> -z example.com --body '{"content":"192.0.2.2"}'

# Full overwrite (PUT) — send the whole record
cf dns records update <dns-record-id> -z example.com \
  --body '{"type":"A","name":"www","content":"192.0.2.2","proxied":true,"ttl":1}'

# Delete (prompts; --force skips the prompt in scripts)
cf dns records delete <dns-record-id> -z example.com
```

`ttl: 1` means automatic. `proxied` is only valid for A, AAAA and CNAME. A/AAAA cannot share a name with a CNAME.

Bulk and migration: `cf dns records batch`, `export` (BIND zone file to stdout), `import`, `scan`.

### Preview before writing

Every API command accepts `--dry-run`, which prints the method, URL and body without sending it:

```bash
cf dns records create -z example.com --dry-run \
  --body '{"type":"CNAME","name":"blog","content":"example.com","proxied":true}'
```

Run the dry-run first for any create, edit, update or delete, then repeat without the flag.

## Output and scripting

API results are pretty-printed JSON on stdout — there is no `--output` flag and no table mode. Status and progress messages go to stderr.

```bash
cf dns records list -z example.com | jq -r '.[] | "\(.id)\t\(.type)\t\(.name)\t\(.content)"'
cf dns records list -z example.com --name www.example.com --type A | jq -r '.[0].id'
```

Inspect the JSON shape once before writing a `jq` filter; result envelopes can differ by command and by beta. Use `-q/--quiet` to suppress non-essential output and `NO_COLOR=1` to disable styling in logs.

## Beyond DNS

The same CLI covers Workers and the rest of the platform. Find the exact command with `cf cli search`; common entry points:

| Area | Entry point |
|---|---|
| Workers project | `cf init`, `cf dev`, `cf build`, `cf deploy` |
| Storage | `cf kv`, `cf r2`, `cf d1`, `cf queues`, `cf vectorize`, `cf hyperdrive` |
| Pages | `cf pages` |
| Zero Trust / tunnels | `cf zero-trust`, `cf access` |
| Security / rules | `cf firewall`, `cf rulesets`, `cf rules` |
| Account | `cf accounts`, `cf billing`, `cf user` |

`--local` runs supported KV, D1 and R2 commands against local simulated state instead of the live account.

`wrangler` and `cloudflared` remain separate tools. Use them where a project already depends on them; do not assume `cf` has replaced a specific wrangler workflow without checking `cf cli search`.

---

## Critical rules

### Always

- Run the "Which cf is this?" check on a machine you have not used before.
- Confirm auth with `cf auth whoami` before the first API call.
- Use `cf cli search` then `--help` to confirm a command exists in the installed beta.
- `--dry-run` every write, and look up the record ID with `list` before `edit`, `update` or `delete`.
- Put a `comment` in the body of records you create.

### Never

- Mix syntax between the two tools (`cf dns create -t A …` and `cf auth save` are coollabs-only).
- Use `update` for a one-field change — it overwrites the whole record. Use `edit`.
- Pass `--force` on `delete` unless the record ID came from a lookup in the same script.
- Put identifying values (domains, IDs, tokens) into `cf cli search` queries.
- Paste API tokens into commands that land in shell history; read them from the secrets backend.

### Command corrections

| Wrong | Right |
|---|---|
| `cf dns list example.com` | `cf dns records list -z example.com` |
| `cf dns create … -t A -n www -c 1.2.3.4` | `cf dns records create -z … --body '{"type":"A",…}'` |
| `cf auth save <token>` / `cf auth verify` | `CLOUDFLARE_API_TOKEN=…` / `cf auth whoami` |
| `cf login`, `cf whoami` | `cf auth login`, `cf auth whoami` |
| `-o json`, `--output json`, `--json` | nothing — output is already JSON |
| `cf update` (self-update) | `npm install -g cf@latest` |
| `cf version` | `cf --version` |

More patterns: `references/correction-rules.md`.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `"authenticated": false, "error": "Not logged in"` | No token in env and no OAuth profile | `cf auth login`, or set `CLOUDFLARE_API_TOKEN` |
| Unknown command `auth save`, `dns create`, `dns list` | Official `cf` given coollabs syntax | Use the commands in this file |
| Unknown command `auth login`, `dns records` | coollabs `cf` is first on PATH | `command -v cf`; call the npm one by path or fix PATH order |
| Node version error on start | Node older than 22 | Upgrade Node, reinstall with `npm install -g cf@latest` |
| Command from older notes no longer exists | Beta surface regenerated | `cf cli search "<task>"` |
| Wrong account's zones returned | A directory profile binding or `CLOUDFLARE_API_TOKEN` is overriding the default | `cf auth whoami`, `cf auth list`, unset the env var or pass `--profile` |
| 403 on a write with a token | Token lacks the permission (DNS writes need Zone → DNS → Edit) | Reissue the token with the needed permission, or use OAuth |

## Global flags

| Flag | Purpose |
|---|---|
| `-z, --zone` | Zone ID or domain name (overrides `CLOUDFLARE_ZONE_ID`) |
| `--profile` | Use a specific auth profile |
| `-q, --quiet` | Suppress non-essential output |
| `--local` | Use local resource simulations |
| `--persist-to` | Directory for local persisted state (default `~/.config/cloudflare/state`) |
| `-m, --mode` | Mode used to evaluate project configuration |

Verified against `cf` 1.0.0-beta.13.

#!/usr/bin/env bash
# Regression test: `secrets --encrypt` / `secrets.ps1 -Encrypt` must never drop
# keys that are already in the vault. Same for the migrate-to-vault scripts
# and for `secrets --edit` (bash only).
#
# Usage: test-secrets-encrypt.sh [bash|pwsh|winps]...   (default: bash, plus pwsh if installed)
#   winps = Windows PowerShell 5.1 with the Windows age.exe, run from WSL
#
# Uses a throwaway age key and vault. Never touches the real ones.
set -uo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS="$BASE/skills/admin/scripts"
fail=0
DIRS=()
cleanup() { local d; for d in ${DIRS[@]+"${DIRS[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT

check() { # label condition...
  local label="$1"; shift
  if "$@"; then echo "  [pass] $label"; else echo "  [FAIL] $label"; fail=1; fi
}

encrypt() { # input-file; runs the script under test
  case "$MODE" in
    bash)  HOME="$T" ADMIN_ROOT="$T" AGE_KEY_PATH="$T/key.txt" "$SCRIPTS/secrets" --encrypt "$1" ;;
    pwsh)  HOME="$T" ADMIN_ROOT="$T" AGE_KEY_PATH="$T/key.txt" pwsh -NoProfile -File "$SCRIPTS/secrets.ps1" -Encrypt "$1" ;;
    winps) ADMIN_ROOT="$T" AGE_KEY_PATH="$T/key.txt" WSLENV="ADMIN_ROOT/p:AGE_KEY_PATH/p" \
             powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$T/secrets.ps1")" -Encrypt "$(wslpath -w "$1")" ;;
  esac >"$T/out.log" 2>&1 </dev/null
}
migrate() { # migrates $T/.env. HOME is redirected so the real satellite .env is never seen
  case "$MODE" in
    bash)  HOME="$T" ADMIN_ROOT="$T" AGE_KEY_PATH="$T/key.txt" "$SCRIPTS/migrate-to-vault.sh" ;;
    pwsh)  HOME="$T" ADMIN_ROOT="$T" AGE_KEY_PATH="$T/key.txt" pwsh -NoProfile -File "$SCRIPTS/migrate-to-vault.ps1" ;;
    winps) ADMIN_ROOT="$T" AGE_KEY_PATH="$T/key.txt" WSLENV="ADMIN_ROOT/p:AGE_KEY_PATH/p" \
             powershell.exe -NoProfile -ExecutionPolicy Bypass -Command \
             'Set-Variable HOME $env:ADMIN_ROOT -Force; & "$env:ADMIN_ROOT\migrate-to-vault.ps1"; exit $LASTEXITCODE' ;;
  esac >"$T/out.log" 2>&1 </dev/null
}
edit() { # editor-script [stdin-file]; runs `secrets --edit` with that editor
  HOME="$T" ADMIN_ROOT="$T" AGE_KEY_PATH="$T/key.txt" TMPDIR="$T" EDITOR="$1" \
    "$SCRIPTS/secrets" --edit >"$T/out.log" 2>&1 <"${2:-/dev/null}"
}
edit_tty() { # editor-script answer; runs `secrets --edit` on a pseudo-terminal
  printf '%s\n' "$2" | HOME="$T" ADMIN_ROOT="$T" AGE_KEY_PATH="$T/key.txt" TMPDIR="$T" EDITOR="$1" \
    script -qec "$(printf '%q' "$SCRIPTS/secrets") --edit" /dev/null >"$T/out.log" 2>&1
}
editor() { # name body; writes an editor script that gets the file as "$1"
  printf '#!/bin/sh\n%s\n' "$2" >"$T/$1"; chmod +x "$T/$1"
}
test_edit() {
  echo "bash --edit:"
  local n
  SUM="$(cksum <"$T/vault.age")"; n="$(backups)"
  editor ed-same 'true'
  check "unchanged edit succeeds" edit "$T/ed-same"
  check "unchanged edit leaves the vault" unchanged
  check "unchanged edit makes no backup" test "$(backups)" = "$n"

  editor ed-fail 'exit 3'
  check "failed editor is refused" fails edit "$T/ed-fail"
  check "failed editor leaves the vault" unchanged

  editor ed-empty ': >"$1"'
  check "empty result is refused" fails edit "$T/ed-empty"
  check "empty result leaves the vault" unchanged
  editor ed-blank 'printf "# only a comment\n\n" >"$1"'
  check "result with no keys is refused" fails edit "$T/ed-blank"
  check "no-key result leaves the vault" unchanged

  editor ed-drop 'sed -i "/^GAMMA=/d" "$1"'
  check "removing a key without a terminal is refused" fails edit "$T/ed-drop"
  check "refusal names the removed key" grep -q GAMMA "$T/out.log"
  check "refusal does not print its value" bash -c '! grep -q three "$1"' _ "$T/out.log"
  check "refused removal leaves the vault" unchanged
  check "refusals make no backups" test "$(backups)" = "$n"

  editor ed-add 'printf "EDITED=yes\n" >>"$1"'
  local before; before="$(vault | grep -c '^[^#=]*=')"
  check "adding a key succeeds" edit "$T/ed-add"
  check "added key is readable" value_is EDITED yes
  check "edit keeps the other keys" key_count "$((before + 1))"
  check "edit backs up the vault" test "$(backups)" = "$((n + 1))"

  SUM="$(cksum <"$T/vault.age")"
  edit_tty "$T/ed-drop" n
  check "answering no on a terminal" grep -q "Vault not changed" "$T/out.log"
  check "'no' leaves the vault" unchanged
  check "answering yes on a terminal removes the key" edit_tty "$T/ed-drop" y
  check "removed key is gone" bash -c '! age -d -i "$1/key.txt" "$1/vault.age" | grep -q "^GAMMA="' _ "$T"
  check "removal keeps the other keys" key_count "$before"
  check "removal backs up the vault" test "$(backups)" = "$((n + 2))"
  check "no temp files left after edits" bash -c '[[ -z "$(find "$1" -name "*.tmp*" -o -name "vault-edit.*")" ]]' _ "$T"
}
env_has() { tr -d '\r' <"$T/.env" | grep -q "$1"; }
vault() { age -d -i "$T/key.txt" "$T/vault.age"; }
value_is() { [[ "$(vault | grep "^$1=" )" == "$1=$2" ]]; }
key_count() { [[ "$(vault | grep -c '^[^#=]*=')" == "$1" ]]; }
backups() { find "$T" -name 'vault.age.bak-*' | wc -l | tr -d ' '; }
no_leftovers() { [[ -z "$(find "$T" -name '*.tmp*')" ]]; }
rejects() { ! encrypt "$1"; }
fails() { ! "$@"; }
unchanged() { [[ "$(cksum <"$T/vault.age")" == "$SUM" ]]; }

run_mode() {
  MODE="$1"
  echo "$MODE:"
  if [[ "$MODE" == winps ]]; then
    local wintmp
    wintmp="$(wslpath "$(powershell.exe -NoProfile -Command '[IO.Path]::GetTempPath()' | tr -d '\r')")"
    T="$(mktemp -d "$wintmp/secrets test.XXXXXX")"
    cp "$SCRIPTS/secrets.ps1" "$SCRIPTS/migrate-to-vault.ps1" "$T/"
  else
    T="$(mktemp -d "${TMPDIR:-/tmp}/secrets test.XXXXXX")"
  fi
  DIRS+=("$T")
  age-keygen -o "$T/key.txt" 2>/dev/null

  # shellcheck disable=SC2016
  printf '# header\nALPHA=one\nBETA="two = 2"\nUNI=caf\xc3\xa9\nDOLLAR=$x`y\\z\n' >"$T/first.env"
  check "creates a vault when none exists" encrypt "$T/first.env"
  check "new vault has all keys" key_count 4
  check "no backup for a new vault" test "$(backups)" = 0

  printf 'GAMMA=three\n' >"$T/add.env"
  check "adds one key" encrypt "$T/add.env"
  check "existing keys survive" key_count 5
  check "added key is readable" value_is GAMMA three
  check "quoted value unchanged" value_is BETA '"two = 2"'
  check "UTF-8 value unchanged" value_is UNI $'caf\xc3\xa9'
  # shellcheck disable=SC2016
  check "special characters unchanged" value_is DOLLAR '$x`y\z'
  check "previous vault backed up" test "$(backups)" = 1

  printf 'ALPHA=uno\n' >"$T/upd.env"
  check "updates an existing key" encrypt "$T/upd.env"
  check "updated value wins, once" value_is ALPHA uno
  check "update keeps the others" key_count 5
  check "each write gets its own backup" test "$(backups)" = 2

  printf 'alpha=lower\n' >"$T/case.env"
  check "accepts a key differing only in case" encrypt "$T/case.env"
  check "keys are case-sensitive" value_is ALPHA uno

  printf '\xef\xbb\xbfALPHA=bom\r\nDELTA=four\r\n' >"$T/bom.env"
  check "accepts BOM + CRLF input" encrypt "$T/bom.env"
  check "BOM does not hide the first key" value_is ALPHA bom
  check "CR is not stored in values" value_is DELTA four

  vault >"$T/full.env"
  check "re-encrypting the full file works" encrypt "$T/full.env"
  check "comments do not pile up" test "$(vault | grep -c '^# header')" = 1

  SUM="$(cksum <"$T/vault.age")"
  local n; n="$(backups)"
  printf 'ALPHA=                 # in vault\nNEW=1\n' >"$T/manifest.env"
  check "refuses to blank a stored value" rejects "$T/manifest.env"
  check "refusal names the key" grep -q ALPHA "$T/out.log"
  check "refusal does not print the stored value" bash -c '! grep -q bom "$1"' _ "$T/out.log"
  check "vault untouched after refusal" unchanged
  printf '# nothing here\n' >"$T/empty.env"
  check "refuses a file with no keys" rejects "$T/empty.env"

  cp "$T/key.txt" "$T/key.good"
  rm "$T/key.txt"; age-keygen -o "$T/key.txt" 2>/dev/null
  check "refuses when the vault cannot be decrypted" rejects "$T/add.env"
  check "vault untouched after decrypt failure" unchanged
  cp "$T/key.good" "$T/key.txt"
  check "refusals leave no backups" test "$(backups)" = "$n"
  check "no temp files left" no_leftovers
  [[ "$MODE" == bash ]] && test_edit

  local before; before="$(vault | grep -c '^[^#=]*=')"; n="$(backups)"
  printf 'ADMIN_DEVICE=box\nMIGRATED=secret-m\n' >"$T/.env"
  check "migrate succeeds with an existing vault" migrate
  check "migrate keeps existing keys" key_count "$((before + 2))"
  check "migrate adds the new key" value_is MIGRATED secret-m
  check "migrate backs up the vault" test "$(backups)" = "$((n + 1))"
  check "manifest keeps non-secret values" env_has '^ADMIN_DEVICE=box$'
  check "manifest lists secret keys without values" env_has '^MIGRATED= *# in vault$'
  check "manifest has no secret value" bash -c '! grep -q secret-m "$1"' _ "$T/.env"

  SUM="$(cksum <"$T/vault.age")"
  local envsum; envsum="$(cksum <"$T/.env")"
  if migrate; then check "re-running on the manifest is refused" false
  else check "re-running on the manifest is refused" true; fi
  check "vault untouched after re-run" unchanged
  check ".env untouched after re-run" test "$(cksum <"$T/.env")" = "$envsum"

  rm "$T/vault.age"
  printf 'ADMIN_DEVICE=box\nFRESH=1\n' >"$T/.env"
  check "migrate creates a vault when none exists" migrate
  check "fresh vault has the source keys" key_count 2
}

for tool in age age-keygen; do
  command -v "$tool" >/dev/null || { echo "skip: $tool not installed"; exit 0; }
done
if (( $# == 0 )); then
  set -- bash
  command -v pwsh >/dev/null && set -- bash pwsh
fi
for m in "$@"; do run_mode "$m"; done
if (( fail )); then echo '{"ok":false}'; exit 1; fi
echo '{"ok":true}'

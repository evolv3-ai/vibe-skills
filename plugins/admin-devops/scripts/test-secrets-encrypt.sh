#!/usr/bin/env bash
# Regression test: `secrets --encrypt` / `secrets.ps1 -Encrypt` must never drop
# keys that are already in the vault.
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
vault() { age -d -i "$T/key.txt" "$T/vault.age"; }
value_is() { [[ "$(vault | grep "^$1=" )" == "$1=$2" ]]; }
key_count() { [[ "$(vault | grep -c '^[^#=]*=')" == "$1" ]]; }
backups() { find "$T" -name 'vault.age.bak-*' | wc -l | tr -d ' '; }
no_leftovers() { [[ -z "$(find "$T" -name '*.tmp*')" ]]; }
rejects() { ! encrypt "$1"; }
unchanged() { [[ "$(cksum <"$T/vault.age")" == "$SUM" ]]; }

run_mode() {
  MODE="$1"
  echo "$MODE:"
  if [[ "$MODE" == winps ]]; then
    local wintmp
    wintmp="$(wslpath "$(powershell.exe -NoProfile -Command '[IO.Path]::GetTempPath()' | tr -d '\r')")"
    T="$(mktemp -d "$wintmp/secrets test.XXXXXX")"
    cp "$SCRIPTS/secrets.ps1" "$T/"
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

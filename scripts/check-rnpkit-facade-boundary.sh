#!/usr/bin/env bash
set -euo pipefail

root="$(git rev-parse --show-toplevel)"
cd "$root"

fail=0

report_matches() {
  local label="$1"
  local matches="$2"

  if [[ -n "$matches" ]]; then
    printf 'RNPKit facade boundary violation: %s\n' "$label" >&2
    printf '%s\n' "$matches" >&2
    fail=1
  fi
}

raw_accessor_matches="$(rg -n 'keyringService\.rawKey|func rawKey\(for:' MacPGP/MacPGP -g '*.swift' || true)"
report_matches "raw KeyringService accessor usage is not allowed" "$raw_accessor_matches"

service_rnp_matches="$(rg -n '\bRNP\.' MacPGP/MacPGP/Core/Services -g '*.swift' || true)"
report_matches "Core/Services must use Core/Crypto material instead of RNP.* directly" "$service_rnp_matches"

raw_key_matches="$(rg -n '\.rawKey\b' MacPGP/MacPGP -g '*.swift' || true)"
disallowed_raw_key_matches="$(printf '%s\n' "$raw_key_matches" | grep -Ev '^(MacPGP/MacPGP/Core/Models/PGPKeyModel\.swift|MacPGP/MacPGP/Core/Crypto/RNPKitFacade\.swift|MacPGP/MacPGP/Core/Services/KeyringService\.swift):|^$' || true)"
report_matches "production rawKey access is limited to the model, keyring owner, and crypto material" "$disallowed_raw_key_matches"

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi

printf 'RNPKit facade boundary check passed.\n'

#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION_JSON="${1:-$ROOT/Vendor/RNPBridge/VERSION.json}"
RNP_HEADER="${2:-$ROOT/Vendor/RNPBridge/headers/rnp/rnp_ver.h}"
BRIDGE_ARCHIVE="${3:-$ROOT/Vendor/RNPBridge/RNPBridge.xcframework/macos-arm64/libRNPBridge.a}"

python3 - "$VERSION_JSON" "$RNP_HEADER" "$BRIDGE_ARCHIVE" <<'PY'
import json
import re
import subprocess
import sys
from pathlib import Path

version_path = Path(sys.argv[1])
header_path = Path(sys.argv[2])
archive_path = Path(sys.argv[3])

errors = []


def fail(message):
    errors.append(message)


for path, label in (
    (version_path, "VERSION.json"),
    (header_path, "rnp_ver.h"),
    (archive_path, "RNPBridge archive"),
):
    if not path.is_file():
        fail(f"{label} was not found: {path}")

if errors:
    for error in errors:
        print(f"::error::{error}", file=sys.stderr)
    sys.exit(1)

with version_path.open(encoding="utf-8") as handle:
    metadata = json.load(handle)

required_keys = (
    "rnpVersion",
    "rnpHeaderBackend",
    "rnpHeaderBackendVersion",
    "botanVersion",
    "jsonCVersion",
)
for key in required_keys:
    if not metadata.get(key):
        fail(f"{version_path} is missing non-empty key: {key}")

header = header_path.read_text(encoding="utf-8")


def header_macro(name):
    match = re.search(rf'^\s*#define\s+{re.escape(name)}\s+"([^"]+)"', header, re.MULTILINE)
    if not match:
        fail(f"{header_path} is missing macro {name}")
        return ""
    return match.group(1)


rnp_header_version = header_macro("RNP_VERSION_STRING")
rnp_header_backend = header_macro("RNP_BACKEND")
rnp_header_backend_version = header_macro("RNP_BACKEND_VERSION")

strings = subprocess.run(
    ["strings", str(archive_path)],
    check=True,
    capture_output=True,
    text=True,
).stdout.splitlines()

botan_versions = sorted(
    {
        match.group(1)
        for line in strings
        for match in [re.match(r"Botan ([0-9]+(?:\.[0-9]+)+)\b", line)]
        if match
    }
)

if len(botan_versions) != 1:
    fail(
        "Expected exactly one embedded Botan version string in "
        f"{archive_path}, found: {', '.join(botan_versions) or '<none>'}"
    )
    embedded_botan_version = ""
else:
    embedded_botan_version = botan_versions[0]

string_set = set(strings)
checks = (
    ("rnpVersion", metadata.get("rnpVersion"), rnp_header_version, "RNP header version"),
    ("rnpHeaderBackend", metadata.get("rnpHeaderBackend"), rnp_header_backend, "RNP header backend"),
    (
        "rnpHeaderBackendVersion",
        metadata.get("rnpHeaderBackendVersion"),
        rnp_header_backend_version,
        "RNP header backend version",
    ),
    ("botanVersion", metadata.get("botanVersion"), embedded_botan_version, "embedded Botan version"),
)

for key, recorded, actual, label in checks:
    if recorded != actual:
        fail(f"{key} records {recorded!r}, but {label} is {actual!r}")

if metadata.get("rnpVersion") not in string_set:
    fail(f"RNP version {metadata.get('rnpVersion')!r} was not found in archive strings")

if metadata.get("jsonCVersion") not in string_set:
    fail(f"json-c version {metadata.get('jsonCVersion')!r} was not found in archive strings")

if errors:
    for error in errors:
        print(f"::error::{error}", file=sys.stderr)
    sys.exit(1)

print("RNPBridge security metadata check passed:")
print(f"  RNP: {metadata['rnpVersion']}")
print(f"  RNP header backend: {metadata['rnpHeaderBackend']} {metadata['rnpHeaderBackendVersion']}")
print(f"  Botan static archive: {metadata['botanVersion']}")
print(f"  json-c static archive: {metadata['jsonCVersion']}")
PY

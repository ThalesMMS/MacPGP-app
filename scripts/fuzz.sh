#!/usr/bin/env bash
# Builds and runs libFuzzer targets for MacPGP's parsers of untrusted input
# (issue #185). Xcode's toolchain does not ship libFuzzer, so use a swift.org
# toolchain:
#
#   TOOLCHAINS=swift scripts/fuzz.sh [target|all] [seconds-per-target]
#
# Targets (Fuzz/<target>/FuzzEntry.swift):
#   PacketParserFuzz    OpenPGP signature packets and armor detection
#   HKPIndexFuzz        keyserver HKP index responses
#   BackupEnvelopeFuzz  encrypted backup envelopes
#
# Seeds live in Fuzz/Corpus/<target>/ and are never modified; libFuzzer grows a
# working corpus under Fuzz/.build/corpus/<target>/. Crashing inputs are written
# to Fuzz/Crashes/<target>/; turn each into a regression test in
# MacPGP/MacPGPTests/MalformedInputMutationTests.swift.
#
# Overrides, e.g. to fuzz on Linux against a system librnp:
#   SWIFTC             swiftc command (default: xcrun swiftc, else swiftc)
#   RNPBRIDGE_INCLUDE  directory with the RNPBridge module map
#   RNPBRIDGE_LINK     linker flags for the bridge (space separated)
#   FUZZ_SWIFTC_FLAGS  extra swiftc flags (space separated)

set -euo pipefail
cd "$(dirname "$0")/.."

target_arg="${1:-all}"
seconds="${2:-60}"
build="Fuzz/.build"

if [[ -n "${SWIFTC:-}" ]]; then
  read -r -a swiftc <<<"$SWIFTC"
elif command -v xcrun >/dev/null 2>&1; then
  swiftc=(xcrun swiftc)
else
  swiftc=(swiftc)
fi

bridge_include="${RNPBRIDGE_INCLUDE:-Vendor/RNPBridge/headers}"
if [[ -n "${RNPBRIDGE_LINK:-}" ]]; then
  read -r -a bridge_link <<<"$RNPBRIDGE_LINK"
else
  bridge_link=(
    Vendor/RNPBridge/RNPBridge.xcframework/macos-arm64/libRNPBridge.a
    -lc++ -lz -lbz2 -lsqlite3 -framework Security
  )
fi
read -r -a extra_flags <<<"${FUZZ_SWIFTC_FLAGS:-}"

sources_for() {
  case "$1" in
    PacketParserFuzz)
      echo MacPGP/MacPGP/Core/Services/OpenPGPPacketParser.swift \
        MacPGP/Shared/PGPExtensionKit/PGPArmorDetector.swift ;;
    HKPIndexFuzz)
      echo MacPGP/MacPGP/Core/Services/HKPIndexParser.swift \
        MacPGP/MacPGP/Core/Services/KeyServerModels.swift ;;
    BackupEnvelopeFuzz)
      echo MacPGP/MacPGP/Core/Security/EncryptedBackupEnvelope.swift ;;
    *)
      echo "unknown fuzz target: $1" >&2
      exit 2 ;;
  esac
}

if [[ "$target_arg" == "all" ]]; then
  targets=(PacketParserFuzz HKPIndexFuzz BackupEnvelopeFuzz)
else
  targets=("$target_arg")
fi

mkdir -p "$build"

echo "==> Building RNPKit"
"${swiftc[@]}" -emit-library -static -emit-module -parse-as-library -O \
  -swift-version 6 -module-name RNPKit \
  -I "$bridge_include" \
  -emit-module-path "$build/RNPKit.swiftmodule" \
  -o "$build/libRNPKit.a" \
  Vendor/RNPKit/Sources/RNPKit/*.swift \
  ${extra_flags[@]+"${extra_flags[@]}"}

for target in "${targets[@]}"; do
  read -r -a sources <<<"$(sources_for "$target")"

  echo "==> Building $target"
  # Same language mode and default isolation as the app target.
  "${swiftc[@]}" -sanitize=fuzzer,address -parse-as-library -O -g \
    -swift-version 5 -default-isolation MainActor \
    -I "$build" -I "$bridge_include" -L "$build" -lRNPKit \
    -o "$build/$target" \
    "${sources[@]}" "Fuzz/$target/FuzzEntry.swift" \
    "${bridge_link[@]}" \
    ${extra_flags[@]+"${extra_flags[@]}"}

  corpus="$build/corpus/$target"
  crashes="Fuzz/Crashes/$target"
  mkdir -p "$corpus" "$crashes"

  echo "==> Fuzzing $target for ${seconds}s"
  "$build/$target" \
    -max_total_time="$seconds" \
    -artifact_prefix="$crashes/" \
    "$corpus" "Fuzz/Corpus/$target"
done

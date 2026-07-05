#!/usr/bin/env bash
set -euo pipefail

root="$(git rev-parse --show-toplevel)"
hooks_dir="$(git rev-parse --git-path hooks)"

mkdir -p "$hooks_dir"
chmod +x "$root/scripts/pre-push"
ln -sf "$root/scripts/pre-push" "$hooks_dir/pre-push"

echo "Installed MacPGP pre-push hook at $hooks_dir/pre-push"

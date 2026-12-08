#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
raw_out_dir="${1:-$repo_root/.build/helpers}"

if ! command -v go >/dev/null 2>&1; then
    echo "Error: Go toolchain not found in PATH. Install Go (e.g. 'brew install go') to build loyaltybase-tsnet-edge." >&2
    exit 1
fi

mkdir -p "$raw_out_dir"
out_dir="$(cd "$raw_out_dir" && pwd)"
out_bin="$out_dir/loyaltybase-tsnet-edge"

cd "$script_dir"
CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "$out_bin" .
chmod +x "$out_bin"
echo "Built $out_bin"

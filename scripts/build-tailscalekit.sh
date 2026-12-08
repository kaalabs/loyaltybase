#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
pinned_commit="6e39932dde8ba75d13a79281cb0792d78e74e79f"
out_xcframework="${1:-$repo_root/Apps/LoyaltyBaseClient/Frameworks/TailscaleKit.xcframework}"
privacy_manifest="$repo_root/scripts/TailscaleKit.PrivacyInfo.xcprivacy"
src_dir="${LIBTAILSCALE_SRC_DIR:-$repo_root/.build/libtailscale-src}"

if ! command -v go >/dev/null 2>&1; then
    echo "Error: Go toolchain not found in PATH. Install Go (e.g. 'brew install go')." >&2
    exit 1
fi

if [ -z "${DEVELOPER_DIR:-}" ]; then
    active_dev_dir="$(xcode-select -p 2>/dev/null || true)"
    if [ ! -d "$active_dev_dir/Platforms/iPhoneOS.platform" ]; then
        for candidate in /Applications/Xcode.app/Contents/Developer /Applications/Xcode-beta.app/Contents/Developer; do
            if [ -d "$candidate/Platforms/iPhoneOS.platform" ]; then
                export DEVELOPER_DIR="$candidate"
                break
            fi
        done
    fi
fi

if [ ! -d "$src_dir/.git" ]; then
    mkdir -p "$(dirname "$src_dir")"
    git clone https://github.com/tailscale/libtailscale.git "$src_dir"
fi

git -C "$src_dir" fetch --depth 1 origin "$pinned_commit" >/dev/null 2>&1 || true
git -C "$src_dir" checkout --quiet "$pinned_commit"

cd "$src_dir/swift"
rm -rf build/Build/Products/Release-iphonefat

make ios-sim
make ios

ios_fw="$src_dir/swift/build/Build/Products/Release-iphoneos/TailscaleKit.framework"
sim_fw="$src_dir/swift/build/Build/Products/Release-iphonesimulator/TailscaleKit.framework"

# Ensure iOS framework slices carry PrivacyInfo.xcprivacy (avoids App Store Connect ITMS-91053)
# and contain no stray symlinks rejected by App Store validation.
for fw in "$ios_fw" "$sim_fw"; do
    cp "$privacy_manifest" "$fw/PrivacyInfo.xcprivacy"
    find "$fw" -type l -delete
done

mkdir -p "$(dirname "$out_xcframework")"
rm -rf "$out_xcframework"

xcodebuild -create-xcframework \
    -framework "$ios_fw" \
    -framework "$sim_fw" \
    -output "$out_xcframework"

# Verify both slices and privacy manifests exist.
for slice in ios-arm64 ios-arm64_x86_64-simulator; do
    manifest="$out_xcframework/$slice/TailscaleKit.framework/PrivacyInfo.xcprivacy"
    if [ ! -f "$manifest" ]; then
        echo "Error: missing privacy manifest in slice $slice ($manifest)" >&2
        exit 1
    fi
done

echo "Built and verified $out_xcframework"

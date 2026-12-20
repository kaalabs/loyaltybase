#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

bump_mode="build"
explicit_version=""
remote_access=0
create_dmg=0

while [ $# -gt 0 ]; do
    case "$1" in
        --bump)
            if [ $# -lt 2 ]; then
                echo "Error: --bump requires an argument (build|patch|minor|major)." >&2
                exit 1
            fi
            bump_mode="$2"
            shift 2
            ;;
        --version)
            if [ $# -lt 2 ]; then
                echo "Error: --version requires an argument (X.Y or X.Y.Z)." >&2
                exit 1
            fi
            bump_mode="set"
            explicit_version="$2"
            shift 2
            ;;
        --no-bump)
            bump_mode="none"
            shift
            ;;
        --remote-access)
            remote_access=1
            shift
            ;;
        --no-remote-access)
            remote_access=0
            shift
            ;;
        --dmg)
            create_dmg=1
            shift
            ;;
        -h|--help)
            cat <<'EOF'
Usage: scripts/package-app.sh [options]

Options:
  --bump <build|patch|minor|major>  Version bump to apply before packaging (default: build)
  --version <X.Y[.Z]>               Set explicit marketing version and increment build
  --no-bump                         Package without changing scripts/Info.plist
  --remote-access                   Include built-in Tailscale remote access server and helper
  --no-remote-access                Exclude remote access functionality (default)
  --dmg                             Also package a compressed LoyaltyBase-<version>.dmg disk image
EOF
            exit 0
            ;;
        *)
            echo "Error: unknown option '$1'." >&2
            exit 1
            ;;
    esac
done

# SwiftData @Model requires the SwiftDataMacros plugin shipped with Xcode.
# If DEVELOPER_DIR is unset and the active developer dir lacks it, locate Xcode automatically.
if [ -z "${DEVELOPER_DIR:-}" ]; then
    active_dev_dir="$(xcode-select -p 2>/dev/null || true)"
    if [ ! -e "$active_dev_dir/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins/libSwiftDataMacros.dylib" ] && \
       [ ! -e "$active_dev_dir/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftDataMacros.dylib" ]; then
        for candidate in /Applications/Xcode.app/Contents/Developer /Applications/Xcode-beta.app/Contents/Developer; do
            if [ -d "$candidate" ]; then
                export DEVELOPER_DIR="$candidate"
                break
            fi
        done
    fi
fi

if [ "$remote_access" -eq 1 ]; then
    swift build -c release --traits RemoteAccess
else
    swift build -c release
fi

edge_helper_bin=""
if [ "$remote_access" -eq 1 ]; then
    if [ -x "Tools/tsnet-edge/build.sh" ] && command -v go >/dev/null 2>&1; then
        ./Tools/tsnet-edge/build.sh .build/helpers
        edge_helper_bin=".build/helpers/loyaltybase-tsnet-edge"
    elif [ -x ".build/helpers/loyaltybase-tsnet-edge" ]; then
        edge_helper_bin=".build/helpers/loyaltybase-tsnet-edge"
    else
        echo "Note: Go toolchain not found; packaging LoyaltyBase.app without Contents/Helpers/loyaltybase-tsnet-edge." >&2
    fi
fi

case "$bump_mode" in
    none)
        ;;
    set)
        ./scripts/bump-version.sh set "$explicit_version"
        ;;
    build|patch|minor|major)
        ./scripts/bump-version.sh "$bump_mode"
        ;;
    *)
        echo "Error: invalid --bump mode '$bump_mode' (expected build|patch|minor|major)." >&2
        exit 1
        ;;
esac

rm -rf LoyaltyBase.app
mkdir -p LoyaltyBase.app/Contents/MacOS
cp .build/release/LoyaltyBase LoyaltyBase.app/Contents/MacOS/LoyaltyBase
chmod +x LoyaltyBase.app/Contents/MacOS/LoyaltyBase
cp scripts/Info.plist LoyaltyBase.app/Contents/Info.plist

if [ -n "$edge_helper_bin" ]; then
    mkdir -p LoyaltyBase.app/Contents/Helpers
    cp "$edge_helper_bin" LoyaltyBase.app/Contents/Helpers/loyaltybase-tsnet-edge
    chmod +x LoyaltyBase.app/Contents/Helpers/loyaltybase-tsnet-edge
fi

tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT
iconset="$tmp_dir/AppIcon.iconset"
mkdir -p "$iconset"
src=scripts/AppIcon.png
sips -z 16 16 "$src" --out "$iconset/icon_16x16.png" >/dev/null
sips -z 32 32 "$src" --out "$iconset/icon_16x16@2x.png" >/dev/null
sips -z 32 32 "$src" --out "$iconset/icon_32x32.png" >/dev/null
sips -z 64 64 "$src" --out "$iconset/icon_32x32@2x.png" >/dev/null
sips -z 128 128 "$src" --out "$iconset/icon_128x128.png" >/dev/null
sips -z 256 256 "$src" --out "$iconset/icon_128x128@2x.png" >/dev/null
sips -z 256 256 "$src" --out "$iconset/icon_256x256.png" >/dev/null
sips -z 512 512 "$src" --out "$iconset/icon_256x256@2x.png" >/dev/null
sips -z 512 512 "$src" --out "$iconset/icon_512x512.png" >/dev/null
sips -z 1024 1024 "$src" --out "$iconset/icon_512x512@2x.png" >/dev/null
mkdir -p LoyaltyBase.app/Contents/Resources
iconutil -c icns "$iconset" -o LoyaltyBase.app/Contents/Resources/LoyaltyBase.icns

# Set CODESIGN_IDENTITY (e.g. "Apple Development: ...") to keep a stable Keychain ACL across rebuilds.
if [ -x "LoyaltyBase.app/Contents/Helpers/loyaltybase-tsnet-edge" ]; then
    codesign --force --sign "${CODESIGN_IDENTITY:--}" LoyaltyBase.app/Contents/Helpers/loyaltybase-tsnet-edge
fi
codesign --force --sign "${CODESIGN_IDENTITY:--}" LoyaltyBase.app

if [ "$remote_access" -eq 1 ]; then
    echo "Packaged LoyaltyBase.app $(./scripts/bump-version.sh show) (RemoteAccess enabled)"
else
    echo "Packaged LoyaltyBase.app $(./scripts/bump-version.sh show) (RemoteAccess disabled)"
fi

if [ "$create_dmg" -eq 1 ]; then
    marketing_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' scripts/Info.plist)"
    dmg_path="LoyaltyBase-${marketing_version}.dmg"
    dmg_staging="$tmp_dir/dmg-root"
    mkdir -p "$dmg_staging"
    cp -R LoyaltyBase.app "$dmg_staging/LoyaltyBase.app"
    ln -s /Applications "$dmg_staging/Applications"
    rm -f "$dmg_path"
    hdiutil create \
        -volname "LoyaltyBase ${marketing_version}" \
        -srcfolder "$dmg_staging" \
        -ov \
        -format UDZO \
        -imagekey zlib-level=9 \
        "$dmg_path" >/dev/null
    if [ -n "${CODESIGN_IDENTITY:-}" ]; then
        codesign --force --sign "$CODESIGN_IDENTITY" "$dmg_path"
    fi
    echo "Packaged $dmg_path"
fi

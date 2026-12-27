#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
plist="scripts/Info.plist"
version_blood="core/src/version.blood"
pkgbuild="packaging/arch/PKGBUILD"
pb="/usr/libexec/PlistBuddy"

read_plist_key() {
    local key="$1"
    if [ -x "$pb" ]; then
        "$pb" -c "Print :${key}" "$plist"
    else
        python3 -c "import plistlib, sys; print(plistlib.load(open(sys.argv[1], 'rb'))[sys.argv[2]])" "$plist" "$key"
    fi
}

write_plist_version() {
    local short_ver="$1"
    local build_num="$2"
    if [ -x "$pb" ]; then
        "$pb" -c "Set :CFBundleShortVersionString $short_ver" "$plist"
        "$pb" -c "Set :CFBundleVersion $build_num" "$plist"
    else
        python3 - "$plist" "$short_ver" "$build_num" <<'PY'
import plistlib, sys
path, short_ver, build_num = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, "rb") as f:
    data = plistlib.load(f)
data["CFBundleShortVersionString"] = short_ver
data["CFBundleVersion"] = build_num
with open(path, "wb") as f:
    plistlib.dump(data, f)
PY
    fi
}

write_version_blood() {
    local short_ver="$1"
    local build_num="$2"
    cat > "$version_blood" <<EOF
namespace loyaltybase_core;

pub const APP_VERSION: str = "${short_ver}"
pub const APP_BUILD: u64 = ${build_num}

pub fn app_version_display() -> str {
    "\${APP_VERSION} (Build \${APP_BUILD})"
}
EOF
}

write_pkgbuild_version() {
    local short_ver="$1"
    if [ -f "$pkgbuild" ]; then
        local tmp_pkg
        tmp_pkg="$(mktemp)"
        sed "s/^pkgver=.*/pkgver=${short_ver}/" "$pkgbuild" > "$tmp_pkg"
        mv "$tmp_pkg" "$pkgbuild"
    fi
}

usage() {
    cat <<'EOF'
Usage: scripts/bump-version.sh <command>

Commands:
  show                Print current CFBundleShortVersionString and CFBundleVersion
  build               Increment CFBundleVersion (build number) only
  patch               Bump patch version (X.Y.Z -> X.Y.(Z+1)) and increment build
  minor               Bump minor version (X.Y.Z -> X.(Y+1).0) and increment build
  major               Bump major version (X.Y.Z -> (X+1).0.0) and increment build
  set <X.Y[.Z]>       Set explicit marketing version and increment build
EOF
}

if [ $# -lt 1 ]; then
    usage >&2
    exit 1
fi

current_short="$(read_plist_key CFBundleShortVersionString)"
current_build="$(read_plist_key CFBundleVersion)"

if ! [[ "$current_build" =~ ^[0-9]+$ ]]; then
    echo "Error: CFBundleVersion '$current_build' is not an integer." >&2
    exit 1
fi

IFS='.' read -r major minor patch <<< "$current_short"
major="${major:-0}"
minor="${minor:-0}"
patch="${patch:-0}"

if ! [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ && "$patch" =~ ^[0-9]+$ ]]; then
    echo "Error: CFBundleShortVersionString '$current_short' is not a numeric version." >&2
    exit 1
fi

cmd="$1"
case "$cmd" in
    show)
        echo "$current_short ($current_build)"
        exit 0
        ;;
    build)
        new_short="$current_short"
        ;;
    patch)
        new_short="${major}.${minor}.$((patch + 1))"
        ;;
    minor)
        new_short="${major}.$((minor + 1)).0"
        ;;
    major)
        new_short="$((major + 1)).0.0"
        ;;
    set)
        if [ $# -ne 2 ]; then
            usage >&2
            exit 1
        fi
        new_short="$2"
        if ! [[ "$new_short" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]; then
            echo "Error: version '$new_short' must match X.Y or X.Y.Z." >&2
            exit 1
        fi
        ;;
    -h|--help)
        usage
        exit 0
        ;;
    *)
        echo "Error: unknown command '$cmd'." >&2
        usage >&2
        exit 1
        ;;
esac

new_build=$((current_build + 1))

write_plist_version "$new_short" "$new_build"
write_version_blood "$new_short" "$new_build"
write_pkgbuild_version "$new_short"

echo "LoyaltyBase version: $current_short ($current_build) -> $new_short ($new_build)"

#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
plist="scripts/Info.plist"
pb="/usr/libexec/PlistBuddy"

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

current_short="$("$pb" -c "Print :CFBundleShortVersionString" "$plist")"
current_build="$("$pb" -c "Print :CFBundleVersion" "$plist")"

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

"$pb" -c "Set :CFBundleShortVersionString $new_short" "$plist"
"$pb" -c "Set :CFBundleVersion $new_build" "$plist"

echo "LoyaltyBase version: $current_short ($current_build) -> $new_short ($new_build)"

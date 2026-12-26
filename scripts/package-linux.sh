#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

repo_root="$(pwd)"
remote_access=1
run_tests=1
mode="auto" # auto | native | docker
pkgrel="1"
explicit_version=""
docker_image="loyaltybase-arch-builder:0.0.20"

while [ $# -gt 0 ]; do
    case "$1" in
        --remote-access)
            remote_access=1
            shift
            ;;
        --no-remote-access)
            remote_access=0
            shift
            ;;
        --skip-tests)
            run_tests=0
            shift
            ;;
        --native)
            mode="native"
            shift
            ;;
        --docker)
            mode="docker"
            shift
            ;;
        --version)
            if [ $# -lt 2 ]; then
                echo "Error: --version requires an argument (X.Y.Z)." >&2
                exit 1
            fi
            explicit_version="$2"
            shift 2
            ;;
        --pkgrel)
            if [ $# -lt 2 ]; then
                echo "Error: --pkgrel requires an integer." >&2
                exit 1
            fi
            pkgrel="$2"
            shift 2
            ;;
        -h|--help)
            cat <<'EOF'
Usage: scripts/package-linux.sh [options]

Builds and packages a native Arch Linux / Omarchy (x86_64) .pkg.tar.zst package.

Options:
  --remote-access       Include built-in Tailscale helper (default)
  --no-remote-access    Exclude built-in Tailscale helper
  --skip-tests          Skip `blood check && blood test` before building
  --native              Build directly on the current Arch/Omarchy Linux host
  --docker              Build inside an Arch Linux x86_64 Docker container
  --version <X.Y.Z>     Override package version (default: from scripts/Info.plist)
  --pkgrel <N>          Arch package release number (default: 1)
EOF
            exit 0
            ;;
        *)
            echo "Error: unknown option '$1'." >&2
            exit 1
            ;;
    esac
done

read_version() {
    if [ -n "$explicit_version" ]; then
        echo "$explicit_version"
        return
    fi
    if command -v /usr/libexec/PlistBuddy >/dev/null 2>&1; then
        /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' scripts/Info.plist
    else
        python3 -c "import plistlib; print(plistlib.load(open('scripts/Info.plist','rb'))['CFBundleShortVersionString'])"
    fi
}

version="$(read_version)"

if [ "$mode" = "auto" ]; then
    if [ "$(uname -s)" = "Linux" ] && command -v makepkg >/dev/null 2>&1 && command -v blood >/dev/null 2>&1; then
        mode="native"
    else
        mode="docker"
    fi
fi

if [ "$mode" = "docker" ]; then
    if ! command -v docker >/dev/null 2>&1; then
        echo "Error: docker not found. Run on an Arch/Omarchy Linux host with --native or start Docker/Colima." >&2
        exit 1
    fi
    echo "==> Building Arch Linux x86_64 builder image (${docker_image})..."
    docker build --platform linux/amd64 -f packaging/linux/Dockerfile.arch -t "${docker_image}" packaging/linux

    extra_flags=()
    if [ "$remote_access" -eq 1 ]; then extra_flags+=(--remote-access); else extra_flags+=(--no-remote-access); fi
    if [ "$run_tests" -eq 0 ]; then extra_flags+=(--skip-tests); fi

    if [ "$remote_access" -eq 1 ] && [ -d "Tools/tsnet-edge" ] && command -v go >/dev/null 2>&1; then
        echo "==> Cross-compiling Linux x86_64 loyaltybase-tsnet-edge helper on host..."
        mkdir -p .build/linux-x86_64
        (
            cd Tools/tsnet-edge
            CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o "${repo_root}/.build/linux-x86_64/loyaltybase-tsnet-edge" .
        )
        chmod +x .build/linux-x86_64/loyaltybase-tsnet-edge
    fi

    echo "==> Running native Arch/Omarchy build & makepkg inside container..."
    docker run --rm --platform linux/amd64 \
        -e QEMU_CPU=max \
        -v "${repo_root}:/src" \
        -w /src \
        "${docker_image}" \
        bash -c "
            set -euo pipefail
            export QEMU_CPU=max
            mkdir -p /tmp/lb-work
            cp -a /src/workspace.blood /src/package.lock /src/blood-lint.json /src/LICENSE /tmp/lb-work/
            cp -a /src/core /src/platform /src/server /src/app /src/scripts /src/packaging /tmp/lb-work/
            if [ -d /src/Tools ]; then cp -a /src/Tools /tmp/lb-work/; fi
            if [ -x /src/.build/linux-x86_64/loyaltybase-tsnet-edge ]; then
                mkdir -p /tmp/lb-work/.build/linux-x86_64
                cp -a /src/.build/linux-x86_64/loyaltybase-tsnet-edge /tmp/lb-work/.build/linux-x86_64/
            fi
            chown -R builder:builder /tmp/lb-work
            su - builder -c 'export QEMU_CPU=max; cd /tmp/lb-work && ./scripts/package-linux.sh --native --version ${version} --pkgrel ${pkgrel} ${extra_flags[*]}'
            pkg_file=\$(ls -1 /tmp/lb-work/loyaltybase-${version}-${pkgrel}-x86_64.pkg.tar.zst)
            cp -v \"\${pkg_file}\" /src/
            # Verify clean package installation and dynamic library resolution
            pacman -U --noconfirm --disable-sandbox \"\${pkg_file}\"
            echo '==> Verifying /usr/bin/loyaltybase dynamic links:'
            ldd /usr/bin/loyaltybase
            if ldd /usr/bin/loyaltybase | grep -q 'not found'; then
                echo 'ERROR: unresolved shared library detected!' >&2
                exit 1
            fi
            ls -la /usr/bin/loyaltybase /usr/lib/loyaltybase/ /usr/share/applications/loyaltybase.desktop
        "
    echo "==> Built ${repo_root}/loyaltybase-${version}-${pkgrel}-x86_64.pkg.tar.zst"
    exit 0
fi

# --- Native Linux (Arch / Omarchy) build & makepkg path ---
if ! command -v blood >/dev/null 2>&1 && [ -x "/opt/blood/blood" ]; then
    export PATH="/opt/blood:${PATH}"
fi
export BLOOD_CC="${BLOOD_CC:-clang}"
echo "==> Blood version: $(blood --version)"
echo "==> Clang version: $(clang --version | head -n 1)"

echo "==> Fetching locked Blood dependencies..."
blood pkg fetch

if [ "$run_tests" -eq 1 ]; then
    echo "==> Running Blood check and tests on Linux..."
    blood check
    blood test
fi

echo "==> Building release binary loyaltybase_app.main..."
mkdir -p .build/linux-x86_64
blood build loyaltybase_app.main -o .build/linux-x86_64/loyaltybase

# Locate libwgpu_native.so
wgpu_so=""
for cand in /usr/local/lib/libwgpu_native.so /usr/lib/libwgpu_native.so /usr/lib64/libwgpu_native.so; do
    if [ -f "$cand" ]; then
        wgpu_so="$cand"
        break
    fi
done
if [ -z "$wgpu_so" ]; then
    echo "Error: libwgpu_native.so not found in /usr/local/lib or /usr/lib." >&2
    exit 1
fi

# Patch ELF RPATH so /usr/bin/loyaltybase finds its bundled /usr/lib/loyaltybase/libwgpu_native.so
if command -v patchelf >/dev/null 2>&1; then
    patchelf --set-rpath '$ORIGIN/../lib/loyaltybase' .build/linux-x86_64/loyaltybase
fi

edge_helper=""
if [ "$remote_access" -eq 1 ]; then
    if [ -x ".build/linux-x86_64/loyaltybase-tsnet-edge" ]; then
        echo "==> Using prebuilt Linux x86_64 loyaltybase-tsnet-edge helper"
        edge_helper=".build/linux-x86_64/loyaltybase-tsnet-edge"
    elif [ -d "Tools/tsnet-edge" ] && command -v go >/dev/null 2>&1; then
        echo "==> Building Linux x86_64 loyaltybase-tsnet-edge helper..."
        (
            cd Tools/tsnet-edge
            CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o "${repo_root}/.build/linux-x86_64/loyaltybase-tsnet-edge" .
        )
        chmod +x .build/linux-x86_64/loyaltybase-tsnet-edge
        edge_helper=".build/linux-x86_64/loyaltybase-tsnet-edge"
    else
        echo "Note: Go toolchain not found; packaging without loyaltybase-tsnet-edge." >&2
    fi
fi

# Stage files for makepkg
stage_dir="$(mktemp -d)"
trap 'rm -rf "$stage_dir"' EXIT

mkdir -p "${stage_dir}/stage/icons" "${stage_dir}/pkgbuild"
cp .build/linux-x86_64/loyaltybase "${stage_dir}/stage/loyaltybase"
cp "${wgpu_so}" "${stage_dir}/stage/libwgpu_native.so"
if [ -n "$edge_helper" ]; then
    cp "${edge_helper}" "${stage_dir}/stage/loyaltybase-tsnet-edge"
fi
cp packaging/linux/loyaltybase.desktop "${stage_dir}/stage/loyaltybase.desktop"
cp LICENSE "${stage_dir}/stage/LICENSE"

# Generate hicolor icons from scripts/AppIcon.png
python3 - <<PY
from PIL import Image
src = Image.open("scripts/AppIcon.png").convert("RGBA")
for sz in (16, 32, 48, 64, 128, 256, 512):
    out = src.resize((sz, sz), Image.Resampling.LANCZOS)
    out.save("${stage_dir}/stage/icons/icon_%d.png" % sz)
PY

sed -e "s/^pkgver=.*/pkgver=${version}/" \
    -e "s/^pkgrel=.*/pkgrel=${pkgrel}/" \
    packaging/arch/PKGBUILD > "${stage_dir}/pkgbuild/PKGBUILD"

echo "==> Packaging Arch Linux / Omarchy package with makepkg..."
(
    cd "${stage_dir}/pkgbuild"
    LB_STAGE_DIR="${stage_dir}/stage" PKGDEST="${repo_root}" makepkg -f --nodeps --skipinteg
)

echo "==> Created ${repo_root}/loyaltybase-${version}-${pkgrel}-x86_64.pkg.tar.zst"

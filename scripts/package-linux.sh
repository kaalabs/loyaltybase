#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

repo_root="$(pwd)"
remote_access=1
run_tests=1
mode="auto" # auto | native | docker
clean_cache=0
auto_prune=1
prune_only=0
force_emulate=0
pkgrel="1"
explicit_version=""

blood_version="$(sed -n 's/^ARG BLOOD_VERSION=//p' packaging/linux/Dockerfile.arch | head -n 1)"
blood_version="${blood_version:-0.0.30}"
docker_image="loyaltybase-arch-builder:${blood_version}"
cross_image="loyaltybase-arch-cross:${blood_version}"
test_image="loyaltybase-arch-test:${blood_version}"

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
        --clean-cache)
            clean_cache=1
            shift
            ;;
        --no-prune)
            auto_prune=0
            shift
            ;;
        --prune-only)
            prune_only=1
            mode="docker"
            shift
            ;;
        --emulate)
            force_emulate=1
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
  --docker              Build inside Docker containers (auto-uses native ARM64
                        cross-compilation on Apple Silicon / ARM64 Docker hosts)
  --clean-cache         Reset persistent build caches before building
  --no-prune            Skip auto-pruning superseded LoyaltyBase Docker images/volumes
  --prune-only          Prune superseded LoyaltyBase Docker images/volumes and exit
  --emulate             Force full x86_64 QEMU container build on ARM64 Docker hosts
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

sha256_cmd() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$@"
    else
        shasum -a 256 "$@"
    fi
}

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

compute_tsnet_hash() {
    (
        cd Tools/tsnet-edge
        {
            go version
            LC_ALL=C find . -maxdepth 2 -type f \( -name 'go.mod' -o -name 'go.sum' -o -name '*.go' \) | sort | while IFS= read -r f; do
                sha256_cmd "$f"
            done
        } | sha256_cmd | awk '{print $1}'
    )
}

build_tsnet_edge_if_needed() {
    local out_bin="${repo_root}/.build/linux-x86_64/loyaltybase-tsnet-edge"
    local hash_file="${out_bin}.sha256"
    local cur_hash=""

    if [ ! -d "Tools/tsnet-edge" ] || ! command -v go >/dev/null 2>&1; then
        return 1
    fi

    mkdir -p "${repo_root}/.build/linux-x86_64"
    cur_hash="$(compute_tsnet_hash)"

    if [ "$clean_cache" -eq 0 ] && [ -x "$out_bin" ] && [ -f "$hash_file" ] && [ "$(cat "$hash_file")" = "$cur_hash" ]; then
        echo "==> Reusing cached Linux x86_64 loyaltybase-tsnet-edge helper"
        return 0
    fi

    echo "==> Building Linux x86_64 loyaltybase-tsnet-edge helper..."
    (
        cd Tools/tsnet-edge
        CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o "${out_bin}.tmp" .
    )
    chmod +x "${out_bin}.tmp"
    mv "${out_bin}.tmp" "$out_bin"
    printf '%s\n' "$cur_hash" > "$hash_file"
}

generate_icons_cached() {
    local icon_src="$1"
    local cache_dir="$2"
    local dest_dir="$3"
    local src_hash=""
    local hash_file="${cache_dir}/AppIcon.sha256"
    local need_regen=0

    mkdir -p "$cache_dir" "$dest_dir"
    src_hash="$(sha256_cmd "$icon_src" | awk '{print $1}')"

    if [ "$clean_cache" -eq 1 ] || [ ! -f "$hash_file" ] || [ "$(cat "$hash_file")" != "$src_hash" ]; then
        need_regen=1
    else
        for sz in 16 32 48 64 128 256 512; do
            if [ ! -f "${cache_dir}/icon_${sz}.png" ]; then
                need_regen=1
                break
            fi
        done
    fi

    if [ "$need_regen" -eq 1 ]; then
        python3 - "$icon_src" "$cache_dir" <<'PY'
import sys
from PIL import Image
src_path, out_dir = sys.argv[1], sys.argv[2]
src = Image.open(src_path).convert("RGBA")
for sz in (16, 32, 48, 64, 128, 256, 512):
    out = src.resize((sz, sz), Image.Resampling.LANCZOS)
    out.save(f"{out_dir}/icon_{sz}.png")
PY
        printf '%s\n' "$src_hash" > "$hash_file"
    fi

    cp "${cache_dir}"/icon_*.png "${dest_dir}/"
}

prune_old_docker_artifacts() {
    local pruned_any=0
    local img=""
    local vol=""

    while IFS= read -r img; do
        [ -n "$img" ] || continue
        case "$img" in
            loyaltybase-arch-builder:*|loyaltybase-arch-cross:*|loyaltybase-arch-test:*)
                local tag="${img##*:}"
                if [ "$tag" != "<none>" ] && [ "$tag" != "${blood_version}" ]; then
                    if [ "$pruned_any" -eq 0 ]; then
                        echo "==> Auto-pruning superseded LoyaltyBase Docker artifacts (keeping Blood ${blood_version})..."
                        pruned_any=1
                    fi
                    echo "    removing old image: ${img}"
                    docker rmi -f "$img" >/dev/null 2>&1 || true
                fi
                ;;
        esac
    done < <(docker images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null || true)

    while IFS= read -r vol; do
        [ -n "$vol" ] || continue
        case "$vol" in
            loyaltybase-linux-cache-arm64-*|loyaltybase-linux-cache-x86_64-*)
                if [ "$vol" != "loyaltybase-linux-cache-arm64-${blood_version}" ] && \
                   [ "$vol" != "loyaltybase-linux-cache-x86_64-${blood_version}" ]; then
                    if [ "$pruned_any" -eq 0 ]; then
                        echo "==> Auto-pruning superseded LoyaltyBase Docker artifacts (keeping Blood ${blood_version})..."
                        pruned_any=1
                    fi
                    echo "    removing old cache volume: ${vol}"
                    docker volume rm -f "$vol" >/dev/null 2>&1 || true
                fi
                ;;
        esac
    done < <(docker volume ls --format '{{.Name}}' 2>/dev/null || true)

    local dangling_out=""
    dangling_out="$(docker image prune -f --filter "label=com.kaalabs.project=loyaltybase" 2>/dev/null || true)"
    if printf '%s\n' "$dangling_out" | grep -qE '^deleted:'; then
        if [ "$pruned_any" -eq 0 ]; then
            echo "==> Auto-pruning superseded LoyaltyBase Docker artifacts (keeping Blood ${blood_version})..."
            pruned_any=1
        fi
        printf '%s\n' "$dangling_out" | grep -E '^Total reclaimed space:' || true
    fi

    if [ "$prune_only" -eq 1 ] && [ "$pruned_any" -eq 0 ]; then
        echo "==> No superseded LoyaltyBase Docker images or cache volumes found (current Blood ${blood_version})."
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

    if [ "$auto_prune" -eq 1 ] || [ "$prune_only" -eq 1 ]; then
        prune_old_docker_artifacts
        if [ "$prune_only" -eq 1 ]; then
            exit 0
        fi
    fi

    docker_arch="$(docker info --format '{{.Architecture}}' 2>/dev/null || echo unknown)"
    use_arm64_cross=0
    if [ "$force_emulate" -eq 0 ] && { [ "$docker_arch" = "aarch64" ] || [ "$docker_arch" = "arm64" ]; }; then
        use_arm64_cross=1
    fi

    if [ "$clean_cache" -eq 1 ]; then
        rm -rf "${repo_root}/.build/linux-x86_64/icons" \
               "${repo_root}/.build/linux-x86_64/loyaltybase-tsnet-edge" \
               "${repo_root}/.build/linux-x86_64/loyaltybase-tsnet-edge.sha256"
    fi

    # Start host Go cross-compile in parallel with Docker image checks when needed
    go_pid=""
    if [ "$remote_access" -eq 1 ] && [ -d "Tools/tsnet-edge" ] && command -v go >/dev/null 2>&1; then
        build_tsnet_edge_if_needed &
        go_pid=$!
    fi

    # Optional read-only mount of host Blood package cache to seed fresh container volumes offline
    host_pkgs_mount=()
    if [ -d "${HOME}/.cache/blood/v1/pkgs" ]; then
        host_pkgs_mount=(-v "${HOME}/.cache/blood/v1/pkgs:/host-pkgs:ro")
    fi

    echo "==> Ensuring Arch Linux x86_64 builder image (${docker_image})..."
    docker build --platform linux/amd64 -f packaging/linux/Dockerfile.arch -t "${docker_image}" packaging/linux

    if [ "$use_arm64_cross" -eq 1 ]; then
        cache_volume="loyaltybase-linux-cache-arm64-${blood_version}"
        if [ "$clean_cache" -eq 1 ]; then
            echo "==> Resetting Docker build cache volume (${cache_volume})..."
            docker volume rm -f "${cache_volume}" >/dev/null 2>&1 || true
        fi

        echo "==> Ensuring native ARM64 cross-compiler image (${cross_image})..."
        docker build --platform linux/arm64 \
            --target arm64-cross \
            --build-arg "ARCH_BUILDER_IMAGE=${docker_image}" \
            --build-arg "BLOOD_VERSION=${blood_version}" \
            -f packaging/linux/Dockerfile.arch-cross \
            -t "${cross_image}" \
            packaging/linux

        if [ "$run_tests" -eq 1 ]; then
            echo "==> Ensuring native ARM64 Linux test image (${test_image})..."
            docker build --platform linux/arm64 \
                --target arm64-test \
                --build-arg "ARCH_BUILDER_IMAGE=${docker_image}" \
                --build-arg "BLOOD_VERSION=${blood_version}" \
                -f packaging/linux/Dockerfile.arch-cross \
                -t "${test_image}" \
                packaging/linux

            echo "==> Running Blood check and Linux test suite natively (linux/arm64)..."
            docker run --rm --platform linux/arm64 \
                -v "${repo_root}:/src:ro" \
                -v "${cache_volume}:/cache" \
                "${host_pkgs_mount[@]}" \
                "${test_image}" \
                bash -c '
                    set -euo pipefail
                    export BLOOD_CACHE_DIR=/cache/blood
                    export BLOOD_PKG_CACHE=/cache/blood/v1/pkgs
                    mkdir -p /cache/work /cache/blood/v1/pkgs /cache/out /cache/icons

                    if [ -d /host-pkgs ]; then
                        for d in /host-pkgs/*; do
                            [ -d "$d" ] || continue
                            base="$(basename "$d")"
                            if [ ! -d "/cache/blood/v1/pkgs/${base}" ]; then
                                cp -a "$d" "/cache/blood/v1/pkgs/${base}"
                            fi
                        done
                    fi

                    rsync -a --delete \
                        --exclude ".git" \
                        --exclude ".blood" \
                        --exclude ".build" \
                        --exclude ".swiftpm" \
                        --exclude ".worktrees" \
                        --exclude ".superpowers" \
                        --exclude "Apps" \
                        --exclude "Tools" \
                        --exclude "LoyaltyBase.app" \
                        --exclude "*.dmg" \
                        --exclude "*.pkg.tar.zst" \
                        /src/ /cache/work/

                    cd /cache/work
                    echo "==> Blood version: $(blood --version)"
                    echo "==> Clang version: $(clang --version | head -n 1)"
                    echo "==> Fetching locked Blood dependencies..."
                    blood pkg fetch --offline || blood pkg fetch
                    echo "==> Running Blood check and tests on Linux..."
                    blood check
                    blood test
                '
        fi

        echo "==> Cross-compiling Arch Linux x86_64 release binary natively (linux/arm64 -> x86_64)..."
        docker run --rm --platform linux/arm64 \
            -e "LB_RUN_TESTS=${run_tests}" \
            -v "${repo_root}:/src:ro" \
            -v "${cache_volume}:/cache" \
            "${host_pkgs_mount[@]}" \
            "${cross_image}" \
            bash -c '
                set -euo pipefail
                export BLOOD_CACHE_DIR=/cache/blood
                export BLOOD_PKG_CACHE=/cache/blood/v1/pkgs
                mkdir -p /cache/work /cache/blood/v1/pkgs /cache/out /cache/icons

                if [ "${LB_RUN_TESTS}" -eq 0 ]; then
                    if [ -d /host-pkgs ]; then
                        for d in /host-pkgs/*; do
                            [ -d "$d" ] || continue
                            base="$(basename "$d")"
                            if [ ! -d "/cache/blood/v1/pkgs/${base}" ]; then
                                cp -a "$d" "/cache/blood/v1/pkgs/${base}"
                            fi
                        done
                    fi

                    rsync -a --delete \
                        --exclude ".git" \
                        --exclude ".blood" \
                        --exclude ".build" \
                        --exclude ".swiftpm" \
                        --exclude ".worktrees" \
                        --exclude ".superpowers" \
                        --exclude "Apps" \
                        --exclude "Tools" \
                        --exclude "LoyaltyBase.app" \
                        --exclude "*.dmg" \
                        --exclude "*.pkg.tar.zst" \
                        /src/ /cache/work/
                fi

                cd /cache/work
                if [ "${LB_RUN_TESTS}" -eq 0 ]; then
                    echo "==> Blood version: $(blood --version)"
                    echo "==> Clang version: $(clang --version | head -n 1)"
                    echo "==> Fetching locked Blood dependencies..."
                    blood pkg fetch --offline || blood pkg fetch
                fi

                echo "==> Building release binary loyaltybase_app.main (x86_64-unknown-linux-gnu)..."
                blood build loyaltybase_app.main --target x86_64-unknown-linux-gnu -o /cache/out/loyaltybase
                patchelf --set-rpath '\''$ORIGIN/../lib/loyaltybase'\'' /cache/out/loyaltybase
                blood cache prune --max-gb 4 >/dev/null 2>&1 || true

                # Generate & cache hicolor icons natively on ARM64
                icon_hash="$(sha256sum scripts/AppIcon.png | awk '\''{print $1}'\'')"
                need_icons=0
                if [ ! -f /cache/icons/AppIcon.sha256 ] || [ "$(cat /cache/icons/AppIcon.sha256)" != "${icon_hash}" ]; then
                    need_icons=1
                else
                    for sz in 16 32 48 64 128 256 512; do
                        [ -f "/cache/icons/icon_${sz}.png" ] || need_icons=1
                    done
                fi
                if [ "${need_icons}" -eq 1 ]; then
                    python3 - <<'\''PY'\''
from PIL import Image
src = Image.open("scripts/AppIcon.png").convert("RGBA")
for sz in (16, 32, 48, 64, 128, 256, 512):
    out = src.resize((sz, sz), Image.Resampling.LANCZOS)
    out.save(f"/cache/icons/icon_{sz}.png")
PY
                    printf "%s\n" "${icon_hash}" > /cache/icons/AppIcon.sha256
                fi
            '

        if [ -n "$go_pid" ]; then
            wait "$go_pid"
        fi

        echo "==> Packaging Arch Linux / Omarchy .pkg.tar.zst and verifying with pacman + ldd..."
        docker run --rm --platform linux/amd64 \
            --ulimit nofile=1024:4096 \
            -e QEMU_CPU=max \
            -e "LB_VERSION=${version}" \
            -e "LB_PKGREL=${pkgrel}" \
            -e "LB_REMOTE_ACCESS=${remote_access}" \
            -v "${repo_root}:/src" \
            -v "${cache_volume}:/cache:ro" \
            -w /src \
            "${docker_image}" \
            bash -c '
                set -euo pipefail
                export QEMU_CPU=max
                stage_root="$(mktemp -d)"
                trap '\''rm -rf "${stage_root}"'\'' EXIT
                mkdir -p "${stage_root}/stage/icons" "${stage_root}/pkgbuild" "${stage_root}/pkgout"

                cp /cache/out/loyaltybase "${stage_root}/stage/loyaltybase"
                cp /usr/local/lib/libwgpu_native.so "${stage_root}/stage/libwgpu_native.so"
                cp /cache/icons/icon_*.png "${stage_root}/stage/icons/"
                cp /src/packaging/linux/loyaltybase.desktop "${stage_root}/stage/loyaltybase.desktop"
                cp /src/LICENSE "${stage_root}/stage/LICENSE"

                if [ "${LB_REMOTE_ACCESS}" -eq 1 ]; then
                    if [ -x /src/.build/linux-x86_64/loyaltybase-tsnet-edge ]; then
                        cp /src/.build/linux-x86_64/loyaltybase-tsnet-edge "${stage_root}/stage/loyaltybase-tsnet-edge"
                    elif [ -d /src/Tools/tsnet-edge ] && command -v go >/dev/null 2>&1; then
                        echo "==> Building Linux x86_64 loyaltybase-tsnet-edge helper in Arch container..."
                        (
                            cd /src/Tools/tsnet-edge
                            CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o "${stage_root}/stage/loyaltybase-tsnet-edge" .
                        )
                        chmod +x "${stage_root}/stage/loyaltybase-tsnet-edge"
                    fi
                fi

                sed -e "s/^pkgver=.*/pkgver=${LB_VERSION}/" \
                    -e "s/^pkgrel=.*/pkgrel=${LB_PKGREL}/" \
                    /src/packaging/arch/PKGBUILD > "${stage_root}/pkgbuild/PKGBUILD"

                chown -R builder:builder "${stage_root}"
                su - builder -c "export QEMU_CPU=max; cd '\''${stage_root}/pkgbuild'\'' && LB_STAGE_DIR='\''${stage_root}/stage'\'' PKGDEST='\''${stage_root}/pkgout'\'' makepkg -f --nodeps --skipinteg"

                pkg_file="$(ls -1 "${stage_root}/pkgout/loyaltybase-${LB_VERSION}-${LB_PKGREL}-x86_64.pkg.tar.zst")"
                cp -v "${pkg_file}" /src/

                # Verify clean package installation and dynamic library resolution
                pacman -U --noconfirm --disable-sandbox "${pkg_file}"
                echo "==> Verifying /usr/bin/loyaltybase dynamic links:"
                ldd /usr/bin/loyaltybase
                if ldd /usr/bin/loyaltybase | grep -q "not found"; then
                    echo "ERROR: unresolved shared library detected!" >&2
                    exit 1
                fi
                ls -la /usr/bin/loyaltybase /usr/lib/loyaltybase/ /usr/share/applications/loyaltybase.desktop
            '

        echo "==> Built ${repo_root}/loyaltybase-${version}-${pkgrel}-x86_64.pkg.tar.zst"
        exit 0
    fi

    # --- x86_64 Docker host (or --emulate) path with persistent build cache volume ---
    if [ -n "$go_pid" ]; then
        wait "$go_pid"
    fi

    cache_volume="loyaltybase-linux-cache-x86_64-${blood_version}"
    if [ "$clean_cache" -eq 1 ]; then
        echo "==> Resetting Docker build cache volume (${cache_volume})..."
        docker volume rm -f "${cache_volume}" >/dev/null 2>&1 || true
    fi

    extra_flags=()
    if [ "$remote_access" -eq 1 ]; then extra_flags+=(--remote-access); else extra_flags+=(--no-remote-access); fi
    if [ "$run_tests" -eq 0 ]; then extra_flags+=(--skip-tests); fi

    echo "==> Running Arch/Omarchy build & makepkg inside cached x86_64 container..."
    docker run --rm --platform linux/amd64 \
        --ulimit nofile=1024:4096 \
        -e QEMU_CPU=max \
        -e "LB_VERSION=${version}" \
        -e "LB_PKGREL=${pkgrel}" \
        -e "LB_REMOTE_ACCESS=${remote_access}" \
        -e "LB_EXTRA_FLAGS=${extra_flags[*]}" \
        -v "${repo_root}:/src" \
        -v "${cache_volume}:/cache" \
        "${host_pkgs_mount[@]}" \
        -w /src \
        "${docker_image}" \
        bash -c '
            set -euo pipefail
            export QEMU_CPU=max
            mkdir -p /cache/work /cache/blood/v1/pkgs

            if [ -d /host-pkgs ]; then
                for d in /host-pkgs/*; do
                    [ -d "$d" ] || continue
                    base="$(basename "$d")"
                    if [ ! -d "/cache/blood/v1/pkgs/${base}" ]; then
                        cp -a "$d" "/cache/blood/v1/pkgs/${base}"
                    fi
                done
            fi

            # Sync workspace preserving unchanged file mtimes so Blood incremental cache stays warm
            python3 - <<'\''PY'\''
import os, shutil

src_root = "/src"
dst_root = "/cache/work"
include_top = {"workspace.blood", "package.lock", "blood-lint.json", "LICENSE", "core", "platform", "server", "app", "scripts", "packaging", "Tools"}

def sync_file(s, d):
    if os.path.lexists(d) and not os.path.islink(d) and os.path.isfile(d):
        st_s = os.stat(s)
        st_d = os.stat(d)
        if st_s.st_size == st_d.st_size and int(st_s.st_mtime) == int(st_d.st_mtime):
            return
    os.makedirs(os.path.dirname(d), exist_ok=True)
    shutil.copy2(s, d)

def sync_dir(s_dir, d_dir):
    os.makedirs(d_dir, exist_ok=True)
    src_entries = set(os.listdir(s_dir))
    for name in os.listdir(d_dir):
        if name not in src_entries:
            p = os.path.join(d_dir, name)
            if os.path.isdir(p) and not os.path.islink(p):
                shutil.rmtree(p)
            else:
                os.unlink(p)
    for name in src_entries:
        s = os.path.join(s_dir, name)
        d = os.path.join(d_dir, name)
        if os.path.islink(s):
            target = os.readlink(s)
            if os.path.islink(d) and os.readlink(d) == target:
                continue
            if os.path.lexists(d):
                shutil.rmtree(d) if os.path.isdir(d) and not os.path.islink(d) else os.unlink(d)
            os.symlink(target, d)
        elif os.path.isdir(s):
            sync_dir(s, d)
        else:
            sync_file(s, d)

for name in include_top:
    s = os.path.join(src_root, name)
    d = os.path.join(dst_root, name)
    if not os.path.exists(s):
        if os.path.exists(d):
            shutil.rmtree(d) if os.path.isdir(d) else os.unlink(d)
        continue
    if os.path.isdir(s):
        sync_dir(s, d)
    else:
        sync_file(s, d)
PY

            if [ "${LB_REMOTE_ACCESS}" -eq 1 ] && [ -x /src/.build/linux-x86_64/loyaltybase-tsnet-edge ]; then
                mkdir -p /cache/work/.build/linux-x86_64
                cp -a /src/.build/linux-x86_64/loyaltybase-tsnet-edge /cache/work/.build/linux-x86_64/
                if [ -f /src/.build/linux-x86_64/loyaltybase-tsnet-edge.sha256 ]; then
                    cp -a /src/.build/linux-x86_64/loyaltybase-tsnet-edge.sha256 /cache/work/.build/linux-x86_64/
                fi
            fi

            chown -R builder:builder /cache
            su - builder -c "export QEMU_CPU=max BLOOD_CACHE_DIR=/cache/blood BLOOD_PKG_CACHE=/cache/blood/v1/pkgs BLOOD_LD=lld; cd /cache/work && ./scripts/package-linux.sh --native --version '\''${LB_VERSION}'\'' --pkgrel '\''${LB_PKGREL}'\'' ${LB_EXTRA_FLAGS} && blood cache prune --max-gb 4 >/dev/null 2>&1 || true"
            pkg_file="$(ls -1 "/cache/work/loyaltybase-${LB_VERSION}-${LB_PKGREL}-x86_64.pkg.tar.zst")"
            cp -v "${pkg_file}" /src/

            # Verify clean package installation and dynamic library resolution
            pacman -U --noconfirm --disable-sandbox "${pkg_file}"
            echo "==> Verifying /usr/bin/loyaltybase dynamic links:"
            ldd /usr/bin/loyaltybase
            if ldd /usr/bin/loyaltybase | grep -q "not found"; then
                echo "ERROR: unresolved shared library detected!" >&2
                exit 1
            fi
            ls -la /usr/bin/loyaltybase /usr/lib/loyaltybase/ /usr/share/applications/loyaltybase.desktop
        '
    echo "==> Built ${repo_root}/loyaltybase-${version}-${pkgrel}-x86_64.pkg.tar.zst"
    exit 0
fi

# --- Native Linux (Arch / Omarchy) build & makepkg path ---
if ! command -v blood >/dev/null 2>&1 && [ -x "/opt/blood/blood" ]; then
    export PATH="/opt/blood:${PATH}"
fi
export BLOOD_CC="${BLOOD_CC:-clang}"
if [ -z "${BLOOD_LD:-}" ] && command -v ld.lld >/dev/null 2>&1; then
    export BLOOD_LD="lld"
fi

echo "==> Blood version: $(blood --version)"
echo "==> Clang version: $(clang --version | head -n 1)"

echo "==> Fetching locked Blood dependencies..."
blood pkg fetch --offline || blood pkg fetch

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
    if build_tsnet_edge_if_needed; then
        edge_helper=".build/linux-x86_64/loyaltybase-tsnet-edge"
    elif [ -x ".build/linux-x86_64/loyaltybase-tsnet-edge" ]; then
        echo "==> Using prebuilt Linux x86_64 loyaltybase-tsnet-edge helper"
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

# Generate (or reuse cached) hicolor icons from scripts/AppIcon.png
generate_icons_cached "scripts/AppIcon.png" "${repo_root}/.build/linux-x86_64/icons" "${stage_dir}/stage/icons"

sed -e "s/^pkgver=.*/pkgver=${version}/" \
    -e "s/^pkgrel=.*/pkgrel=${pkgrel}/" \
    packaging/arch/PKGBUILD > "${stage_dir}/pkgbuild/PKGBUILD"

echo "==> Packaging Arch Linux / Omarchy package with makepkg..."
(
    cd "${stage_dir}/pkgbuild"
    LB_STAGE_DIR="${stage_dir}/stage" PKGDEST="${repo_root}" makepkg -f --nodeps --skipinteg
)

echo "==> Created ${repo_root}/loyaltybase-${version}-${pkgrel}-x86_64.pkg.tar.zst"

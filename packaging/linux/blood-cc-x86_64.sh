#!/bin/bash
# Cross-compilation wrapper for targeting Arch Linux x86_64 from native arm64 Clang + LLD.
# /usr/include and /usr/local/include hold the Arch Linux x86_64 headers directly so
# Blood's external-package depfile validator sees canonical system include paths, while
# /sysroot holds the Arch Linux x86_64 libraries, CRT objects, and GCC runtime.
set -euo pipefail

gcc_dirs=(/sysroot/usr/lib/gcc/x86_64-pc-linux-gnu/*)
gcc_dir="${gcc_dirs[0]}"

compiling_only=0
compiling_c=0
for arg in "$@"; do
    case "$arg" in
        -c|-E|-S|-fsyntax-only)
            compiling_only=1
            ;;
        *.c)
            compiling_c=1
            ;;
    esac
done

args=(
    --sysroot=/sysroot
    --gcc-install-dir="$gcc_dir"
    -isystem /usr/local/include
    -isystem /usr/include
)

if [ "$compiling_c" -eq 1 ]; then
    # Match Arch Linux Clang's default -fstack-protector-strong hardening on C sources
    # (must appear before any `-- <file.c>` separator passed by Blood).
    args+=(-fstack-protector-strong)
fi

if [ "$compiling_only" -eq 0 ]; then
    args+=(
        -L/sysroot/usr/lib
        -L/sysroot/usr/local/lib
        -fuse-ld=lld
    )
fi

for arg in "$@"; do
    case "$arg" in
        -L/usr/*)
            args+=("-L/sysroot${arg#-L}")
            ;;
        *)
            args+=("$arg")
            ;;
    esac
done

exec clang "${args[@]}"

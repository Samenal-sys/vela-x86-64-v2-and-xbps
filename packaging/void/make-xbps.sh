#!/bin/bash
# SPDX-FileCopyrightText: 2026 Vela contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Build Vela on Void Linux as one XBPS package directly from this checkout,
# without requiring a void-packages tree.
#
# The default code-generation target is Vela's x86-64-v3 baseline. For an
# older x86-64 CPU without AVX2/FMA/BMI, opt into the supported x86-64-v2
# baseline and its matching session preflight:
#
#   VELA_CPU_TARGET=x86-64-v2 packaging/void/make-xbps.sh
#
# Optional environment variables:
#   VELA_CPU_TARGET  x86-64-v3 (default), x86-64-v2, or another CMake -march target
#   BUILD_DIR        build directory (default: build-xbps in the checkout)
#   OUT_DIR          directory for the .xbps file (default: packaging/void)
#   STAGE_DIR        DESTDIR staging directory (default: $BUILD_DIR/stage)
#   TMP_ROOT         disk-backed temporary directory (default: /var/tmp/vela-tmp)
#   CCACHE_ROOT      ccache directory when ccache is installed (default: /var/tmp/vela-ccache)
#   JOBS             parallel compiler jobs (default: 2)
#   SKIP_BUILD=1     stage and package an already-built $BUILD_DIR
#
# ccache and mold are used when available. Package dependencies are resolved
# from the built binaries and the Void runtime packages listed below.

set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ROOT"

CPU_TARGET=${VELA_CPU_TARGET:-x86-64-v3}
BUILD_DIR=${BUILD_DIR:-$ROOT/build-xbps}
STAGE_DIR=${STAGE_DIR:-$BUILD_DIR/stage}
TMP_ROOT=${TMP_ROOT:-/var/tmp/vela-tmp}
CCACHE_ROOT=${CCACHE_ROOT:-/var/tmp/vela-ccache}
JOBS=${JOBS:-2}
OUT_DIR=${OUT_DIR:-$ROOT/packaging/void}

export TMPDIR=$TMP_ROOT
mkdir -p "$TMP_ROOT" "$CCACHE_ROOT"

if [[ ${SKIP_BUILD:-0} != 1 ]]; then
    cmake_options=(
        -S "$ROOT" -B "$BUILD_DIR" -G Ninja
        -DCMAKE_BUILD_TYPE=Release
        -DCMAKE_C_FLAGS_RELEASE='-O2 -DNDEBUG'
        -DCMAKE_CXX_FLAGS_RELEASE='-O2 -DNDEBUG'
        -DVELA_CPU_TARGET="$CPU_TARGET"
        -DCMAKE_INSTALL_PREFIX=/usr
        -DCMAKE_INSTALL_LIBEXECDIR=libexec/vela
        -DVELA_BUILD_TOOLS=OFF
        -DVELA_BUILD_TREE_PATHS=OFF
    )
    if command -v ccache >/dev/null 2>&1; then
        export CCACHE_DIR=$CCACHE_ROOT
        export CCACHE_MAXSIZE=${CCACHE_MAXSIZE:-3G}
        cmake_options+=(-DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache)
    fi
    if command -v mold >/dev/null 2>&1; then
        cmake_options+=(
            -DCMAKE_EXE_LINKER_FLAGS='-fuse-ld=mold'
            -DCMAKE_SHARED_LINKER_FLAGS='-fuse-ld=mold'
        )
    fi
    if [[ ! -f "$BUILD_DIR/build.ninja" ]] && [[ -f "$BUILD_DIR/CMakeCache.txt" ]]; then
        echo "make-xbps.sh: $BUILD_DIR exists but was not configured for Ninja" >&2
        exit 1
    fi
    cmake "${cmake_options[@]}"
    cmake --build "$BUILD_DIR" --parallel "$JOBS"
else
    if [[ ! -f "$BUILD_DIR/CMakeCache.txt" ]]; then
        echo "make-xbps.sh: SKIP_BUILD=1 but $BUILD_DIR is not configured" >&2
        exit 1
    fi
    configured_target=$(sed -n 's/^VELA_CPU_TARGET:STRING=//p' "$BUILD_DIR/CMakeCache.txt" | head -n1)
    if [[ $configured_target != "$CPU_TARGET" ]]; then
        echo "make-xbps.sh: $BUILD_DIR is configured for VELA_CPU_TARGET=${configured_target:-unknown}, not $CPU_TARGET" >&2
        exit 1
    fi
fi

rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
DESTDIR="$STAGE_DIR" cmake --install "$BUILD_DIR"

# Void has no systemd --user manager. Keep the upstream launcher in libexec and
# install a Void entry point that bootstraps D-Bus/PipeWire before running it;
# replace the systemd-only environment hook with the D-Bus equivalent.
mv "$STAGE_DIR/usr/bin/vela-session" "$STAGE_DIR/usr/libexec/vela/vela-session"
install -m755 "$ROOT/packaging/void/vela-session" \
    "$STAGE_DIR/usr/bin/vela-session"
install -m755 "$ROOT/packaging/void/vela-session-env" \
    "$STAGE_DIR/usr/libexec/vela/vela-session-env"
# Updater scripts are installed by native package recipes, not CMake
# (CMake only adds them for the CPack DEB build).
install -Dm755 "$ROOT/packaging/vela-update" \
    "$STAGE_DIR/usr/bin/vela-update"
install -Dm755 "$ROOT/packaging/vela-update-beta" \
    "$STAGE_DIR/usr/libexec/vela/vela-update-beta"
install -Dm644 "$ROOT/packaging/verify-attestation.py" \
    "$STAGE_DIR/usr/libexec/vela/verify-attestation.py"
install -Dm755 "$ROOT/packaging/vela-update-state" \
    "$STAGE_DIR/usr/libexec/vela/vela-update-state"
sh -n "$STAGE_DIR/usr/bin/vela-session"
sh -n "$STAGE_DIR/usr/libexec/vela/vela-session"
sh -n "$STAGE_DIR/usr/libexec/vela/vela-session-env"
sh -n "$STAGE_DIR/usr/bin/vela-update"
sh -n "$STAGE_DIR/usr/libexec/vela/vela-update-beta"
PYTHONPYCACHEPREFIX="$TMP_ROOT/pycache" python3 -m py_compile \
    "$STAGE_DIR/usr/libexec/vela/verify-attestation.py" \
    "$STAGE_DIR/usr/libexec/vela/vela-update-state"

# Strip ELF files (the Release build keeps symbols from linkers otherwise).
find "$STAGE_DIR" -type f -exec sh -c '
    for f do
        if [ "$(head -c 4 "$f" | od -An -tx1 | tr -d " \n")" = 7f454c46 ]; then
            strip --strip-unneeded "$f" 2>/dev/null || true
        fi
    done
' sh {} +

# Work out the linked runtime packages from the installed binaries.
mapfile -t SHLIBS < <(
    find "$STAGE_DIR" -type f -exec sh -c '
        for f do
            if [ "$(head -c 4 "$f" | od -An -tx1 | tr -d " \n")" = 7f454c46 ]; then
                readelf -d "$f" 2>/dev/null |
                    sed -n "s/.*(NEEDED).*\\[\\(.*\\)\\].*/\\1/p"
            fi
        done
    ' sh {} + | sort -u
)
mapfile -t RUN_DEPS < <(
    find "$STAGE_DIR" -type f -exec sh -c '
        for f do
            if [ "$(head -c 4 "$f" | od -An -tx1 | tr -d " \n")" = 7f454c46 ]; then
                ldd "$f" 2>/dev/null || true
            fi
        done
    ' sh {} + |
    awk '{ if ($2 == "=>" && $3 ~ /^\//) print $3; else if ($1 ~ /^\//) print $1 }' |
    sort -u |
    while IFS= read -r lib; do
        owner=$(xbps-query -o "$lib" 2>/dev/null | head -n1 | cut -d: -f1 | sed 's/-[0-9].*$//' || true)
        if [ -z "$owner" ]; then
            real=$(readlink -f "$lib" 2>/dev/null || true)
            if [ -n "$real" ]; then
                owner=$(xbps-query -o "$real" 2>/dev/null | head -n1 | cut -d: -f1 | sed 's/-[0-9].*$//' || true)
            fi
        fi
        [ -n "$owner" ] && printf '%s\n' "$owner"
    done |
    sort -u
)

# Libraries linked from Vela's own binaries are mapped to owner packages above.
# Add the non-ELF runtime pieces the desktop needs on Void.
EXTRA_DEPS=(
    dbus elogind polkit pam util-linux
    hicolor-icon-theme breeze-icons shared-mime-info desktop-file-utils
    xdg-utils xdg-desktop-portal xdg-desktop-portal-gtk xdg-desktop-portal-wlr
    xorg-server-xwayland
    pipewire wireplumber
    mesa mesa-vulkan-intel mesa-vulkan-radeon vulkan-loader
    qterminal bsdtar
    # Tools required by the installed vela-update command.
    git curl sudo
    'python3>=3.13'
    qt6-declarative qt6-svg qt6-wayland qt6-wayland-client qt6-multimedia
    layer-shell-qt
)
ALL_DEPS=$(printf '%s\n' "${RUN_DEPS[@]}" "${EXTRA_DEPS[@]}" |
    sed '/^$/d' | sort -u |
    awk '
    {
        package = $0
        sub(/[<>=].*/, "", package)
        if (!(package in dep) || $0 ~ /[<>=]/)
            dep[package] = ($0 ~ /[<>=]/) ? $0 : $0 ">=0"
    }
    END { for (package in dep) print dep[package] }
    ' | sort | tr '\n' ' ' | sed 's/ $//')

VERSION=$(sed -n 's/^VELA_VERSION=//p' packaging/versions.conf | head -n1)
if [[ ! $VERSION =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
    echo "make-xbps.sh: unable to read VELA_VERSION from packaging/versions.conf" >&2
    exit 1
fi
PKGVER="${VERSION}_1"
BUILD_OPTS="VELA_CPU_TARGET=$CPU_TARGET VELA_BUILD_TOOLS=OFF VELA_BUILD_TREE_PATHS=OFF"

mkdir -p "$OUT_DIR"
cd "$OUT_DIR"
rm -f "vela-${PKGVER}.x86_64.xbps"
xbps-create \
    -A x86_64 \
    -n "vela-${PKGVER}" \
    -s "Modern Wayland desktop environment with its own Vulkan renderer" \
    -S "Vela is an experimental Wayland desktop environment with a custom compositor, Vulkan renderer, Qt Quick shell, file manager, settings, and lock screen." \
    -H "https://github.com/vela-desktop/vela" \
    -l "GPL-3.0-or-later" \
    -m "Vela contributors <dev@velade.org>" \
    -D "$ALL_DEPS" \
    --shlib-requires "${SHLIBS[*]}" \
    -F "/etc/pam.d/vela-lock /etc/xdg/xdg-desktop-portal-wlr/Vela" \
    --build-options "$BUILD_OPTS" \
    --compression zstd \
    "$STAGE_DIR"

ls -lh "$OUT_DIR/vela-${PKGVER}.x86_64.xbps"

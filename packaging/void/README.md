# Void Linux (XBPS)

`make-xbps.sh` builds a native XBPS package directly from this checkout with
`xbps-create`; it does not require a `void-packages` tree. The default
code-generation baseline is Vela's standard x86-64-v3 build. For older x86-64
CPUs without AVX2/FMA/BMI, opt into the supported x86-64-v2 baseline:

```sh
packaging/void/make-xbps.sh
# or, for older x86-64 CPUs:
VELA_CPU_TARGET=x86-64-v2 packaging/void/make-xbps.sh
```

The second command installs Vela's x86-64-v2 `vela-cpu-check` preflight
automatically. The default x86-64-v3 build and preflight are unchanged.

## Build dependencies

On Void Linux, install the build toolchain and development packages (ccache
and mold are optional; the script uses them when present):

```sh
sudo xbps-install -S bash base-devel cmake ninja pkgconf shaderc \
    Vulkan-Headers vulkan-loader-devel wayland-devel wayland-protocols \
    wlroots0.20-devel libxkbcommon-devel libxcb-devel \
    pixman-devel libinput-devel libdrm-devel \
    MesaLib-devel libgbm-devel freetype-devel harfbuzz-devel \
    fontconfig-devel cairo-devel librsvg-devel pam-devel polkit-devel \
    elogind-devel zlib-devel python3 \
    qt6-base-devel qt6-declarative-devel qt6-svg-devel qt6-wayland-devel \
    qt6-tools-devel qt6-multimedia-devel layer-shell-qt-devel \
    pipewire-devel wireplumber-devel
```

The same package list is kept in [build-depends](build-depends) for CI.

The package installs under `/usr` with helpers in `/usr/libexec/vela`. Since
Void has no systemd user manager, the package adds a small session entry point
that starts a private D-Bus session when needed and runs PipeWire/WirePlumber
once, and a D-Bus-based `vela-session-env` hook. `qterminal` is the default
terminal because Void does not ship `xdg-terminal-exec`.

## Installing the local package

XBPS can install from an indexed local repository:

```sh
mkdir -p /var/tmp/vela-repo
cp packaging/void/vela-*.x86_64.xbps /var/tmp/vela-repo/
xbps-rindex -a /var/tmp/vela-repo/*.xbps
sudo xbps-install -y --repository=/var/tmp/vela-repo vela
```

`make-xbps.sh` uses `ccache` and `mold`, a disk-backed temporary directory
(`TMP_ROOT`, default `/var/tmp/vela-tmp`), and two parallel jobs by default.
Override `BUILD_DIR`, `OUT_DIR`, `STAGE_DIR`, `TMP_ROOT`, `CCACHE_ROOT` or
`JOBS` as needed; set `SKIP_BUILD=1` to repackage an existing build tree.
The build directory's configured `VELA_CPU_TARGET` must match the target
being packaged.

The package installs `vela-update` and its helpers, but `vela-update` currently
supports Arch, Fedora and Ubuntu only. On Void, rebuild the XBPS package for the
desired commit and reinstall it to update.

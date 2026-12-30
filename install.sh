#!/bin/sh
set -eu

REPO="0xadityaa/wingsuit"
BLOOD_VERSION="0.0.27"
INSTALL_DIR="${WINGSUIT_INSTALL_DIR:-$HOME/.local/bin}"

say() { printf '%s\n' "$*"; }
die() { printf 'wingsuit install: %s\n' "$*" >&2; exit 1; }

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"
}

detect_target() {
    os="$(uname -s)"
    arch="$(uname -m)"
    case "${os}:${arch}" in
        Darwin:arm64|Darwin:aarch64)
            TARGET="macos-arm64"
            BLOOD_SHA="cc95dee3f8a31e936fe7514a99278d6b0498cbb72079a117b37cb08515e1ce2a"
            ;;
        Linux:x86_64|Linux:amd64)
            TARGET="linux-x86_64"
            BLOOD_SHA="cf8ed8424b7a6bf28425c3464ba9f4d4c005bd0a3c424a14df612ece0e28878a"
            ;;
        *)
            die "unsupported platform ${os} ${arch} (supported: macOS arm64, Linux x86_64)"
            ;;
    esac
}

verify_sha256() {
    file="$1"
    expected="$2"
    if command -v sha256sum >/dev/null 2>&1; then
        actual="$(sha256sum "$file" | awk '{print $1}')"
    elif command -v shasum >/dev/null 2>&1; then
        actual="$(shasum -a 256 "$file" | awk '{print $1}')"
    else
        die "need sha256sum or shasum to verify downloads"
    fi
    [ "$actual" = "$expected" ] || die "checksum mismatch for ${file}: expected ${expected}, got ${actual}"
}

try_release() {
    release_base="https://github.com/${REPO}/releases/latest/download"
    archive="wingsuit-${TARGET}.tar.gz"
    if ! curl -fsSL "${release_base}/SHA256SUMS" -o "${TMPDIR_WORK}/SHA256SUMS" 2>/dev/null; then
        return 1
    fi
    expected="$(awk -v f="$archive" '$2 == f || $2 == "*"f {print $1; exit}' "${TMPDIR_WORK}/SHA256SUMS")"
    [ -n "$expected" ] || return 1
    curl -fsSL "${release_base}/${archive}" -o "${TMPDIR_WORK}/${archive}" || return 1
    verify_sha256 "${TMPDIR_WORK}/${archive}" "$expected"
    tar -xzf "${TMPDIR_WORK}/${archive}" -C "${TMPDIR_WORK}"
    bin="$(find "${TMPDIR_WORK}" -maxdepth 3 -type f -name wingsuit | head -n 1)"
    [ -n "$bin" ] || return 1
    mkdir -p "$INSTALL_DIR"
    cp "$bin" "${INSTALL_DIR}/wingsuit"
    chmod 755 "${INSTALL_DIR}/wingsuit"
    say "Installed prebuilt wingsuit (${TARGET}) to ${INSTALL_DIR}/wingsuit"
    return 0
}

install_blood() {
    if command -v blood >/dev/null 2>&1; then
        return 0
    fi
    if [ -x "$HOME/.blood/bin/blood" ]; then
        PATH="$HOME/.blood/bin:$PATH"
        export PATH
        return 0
    fi
    say "Installing Blood v${BLOOD_VERSION} (${TARGET})..."
    archive="blood-${BLOOD_VERSION}-${TARGET}.tar.gz"
    url="https://github.com/anomalyco/blood/releases/download/v${BLOOD_VERSION}/${archive}"
    curl -fsSL "$url" -o "${TMPDIR_WORK}/${archive}"
    verify_sha256 "${TMPDIR_WORK}/${archive}" "$BLOOD_SHA"
    mkdir -p "$HOME/.blood"
    tar -xzf "${TMPDIR_WORK}/${archive}" -C "$HOME/.blood"
    if [ -x "$HOME/.blood/bin/blood" ]; then
        PATH="$HOME/.blood/bin:$PATH"
    else
        blood_dir="$(dirname "$(find "$HOME/.blood" -maxdepth 3 -type f -name blood | head -n 1)")"
        [ -n "$blood_dir" ] || die "blood binary not found after extraction"
        PATH="${blood_dir}:$PATH"
    fi
    export PATH
}

build_from_source() {
    need_cmd git
    install_blood
    say "No prebuilt release found; building Wingsuit from source..."
    src="${TMPDIR_WORK}/wingsuit"
    git clone --depth 1 "https://github.com/${REPO}.git" "$src"
    (
        cd "$src"
        mkdir -p dist
        blood build cli.main --release -o dist/wingsuit
    )
    mkdir -p "$INSTALL_DIR"
    cp "${src}/dist/wingsuit" "${INSTALL_DIR}/wingsuit"
    chmod 755 "${INSTALL_DIR}/wingsuit"
    say "Built and installed wingsuit (${TARGET}) to ${INSTALL_DIR}/wingsuit"
}

main() {
    need_cmd curl
    need_cmd tar
    detect_target
    TMPDIR_WORK="$(mktemp -d)"
    trap 'rm -rf "$TMPDIR_WORK"' EXIT INT TERM

    if ! try_release; then
        build_from_source
    fi

    case ":${PATH}:" in
        *":${INSTALL_DIR}:"*) ;;
        *) say "Add ${INSTALL_DIR} to your PATH: export PATH=\"${INSTALL_DIR}:\$PATH\"" ;;
    esac
    say "Next: wingsuit demo"
}

main "$@"

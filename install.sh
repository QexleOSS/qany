#!/bin/sh
# qany installer for Linux & macOS.
#
#   curl -fsSL https://raw.githubusercontent.com/QexleOSS/qany/main/install.sh | sh
#
# Overrides:
#   QANY_REPO=owner/repo   GitHub repo releases are downloaded from (default: QexleOSS/qany)
#   QANY_VERSION=v0.1.0    install this version instead of the latest
#   QANY_INSTALL_DIR=dir   install dir (default: ~/.local/bin)

set -eu

REPO="${QANY_REPO:-QexleOSS/qany}"
INSTALL_DIR="${QANY_INSTALL_DIR:-$HOME/.local/bin}"

os=$(uname -s)
arch=$(uname -m)
case "$os" in
  Linux)  os_part=linux ;;
  Darwin) os_part=macos ;;
  *) echo "qany: unsupported OS '$os' (use install.ps1 on Windows, or build from source)" >&2; exit 1 ;;
esac
case "$arch" in
  x86_64|amd64) arch_part=x86_64 ;;
  arm64|aarch64) arch_part=aarch64 ;;
  *) echo "qany: unsupported arch '$arch' (build from source: zig build)" >&2; exit 1 ;;
esac
target="${arch_part}-${os_part}"
# Linux CI builds are static musl binaries; the asset name carries that.
asset_os="$os_part"
[ "$os_part" = linux ] && asset_os=linux-musl

version="${QANY_VERSION:-}"
if [ -z "$version" ]; then
  version=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" \
    | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
fi
[ -n "$version" ] || { echo "qany: could not resolve latest release (set QANY_VERSION=vX.Y.Z)" >&2; exit 1; }

asset="qany-${version}-${arch_part}-${asset_os}.tar.gz"
url="https://github.com/$REPO/releases/download/$version/$asset"
echo "qany: downloading $url"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/$asset" "$url"
tar -xzf "$tmp/$asset" -C "$tmp"

# Best-effort checksum verification when sha256sum/shasum is available.
if command -v sha256sum >/dev/null 2>&1 || command -v shasum >/dev/null 2>&1; then
  if curl -fsSL -o "$tmp/checksums.txt" \
       "https://github.com/$REPO/releases/download/$version/checksums.txt" 2>/dev/null; then
    sum=$(grep " $asset\$" "$tmp/checksums.txt" | awk '{print $1}')
    if [ -n "$sum" ]; then
      if command -v sha256sum >/dev/null 2>&1; then actual=$(sha256sum "$tmp/$asset" | awk '{print $1}')
      else actual=$(shasum -a 256 "$tmp/$asset" | awk '{print $1}'); fi
      [ "$actual" = "$sum" ] || { echo "qany: checksum mismatch, aborting" >&2; exit 1; }
      echo "qany: checksum ok"
    fi
  fi
fi

mkdir -p "$INSTALL_DIR"
if [ -w "$INSTALL_DIR" ]; then
  install -m 755 "$tmp/qany" "$INSTALL_DIR/qany"
else
  echo "qany: $INSTALL_DIR not writable, using sudo"
  sudo install -m 755 "$tmp/qany" "$INSTALL_DIR/qany"
fi

case ":$PATH:" in
  *":$INSTALL_DIR:"*) ;;
  *) echo "qany: note: $INSTALL_DIR is not on your PATH. Add it, for example:" >&2
     echo "  echo 'export PATH=\"$INSTALL_DIR:\$PATH\"' >> ~/.profile" >&2 ;;
esac

echo "qany: installed $version to $INSTALL_DIR/qany"
echo "try:  qany help"

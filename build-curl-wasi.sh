#!/usr/bin/env bash
# Build curl as a WASI Preview 2 component for the Lodebear sandbox.
# See WASI-BUILD.md for the toolchain, the settings and the runtime contract.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${WASI_SDK_PATH:?Set WASI_SDK_PATH to wasi-sdk 35}"
SYSROOT="${WASI_SYSROOT:-$ROOT/../wasi-libc/sysroot-wasip2}"
BUILD_DIR="${CURL_BUILD_DIR:-$ROOT/build-wasip2}"
JOBS="${JOBS:-8}"
# The upstream release. A checkout calls itself "8.24.0-DEV [unreleased]":
# upstream sets the number and the date when it packs the release archive.
RELEASE=8.24.0
RELEASE_DATE=2026-12-09

if [[ ! -d "$SYSROOT" ]]; then
  echo "Sysroot not found at $SYSROOT. Build lodebear/wasi-libc first." >&2
  exit 1
fi
SYSROOT="$(cd "$SYSROOT" && pwd)"
if [[ ! -f "$SYSROOT/lib/wasm32-wasip2/libssl.a" ]]; then
  echo "OpenSSL not found in $SYSROOT." >&2
  echo "Build lodebear/openssl-wasm and run ../wasi-libc/install-openssl-wasm.sh." >&2
  exit 1
fi
mkdir -p "$BUILD_DIR/wasi"
BUILD_DIR="$(cd "$BUILD_DIR" && pwd)"

[[ -f "$ROOT/deps/wasi/lib/libz.a" ]] || WASI_SYSROOT="$SYSROOT" "$ROOT/deps/build-deps-wasi.sh"

# Generate configure from the checkout.
cd "$ROOT"
[[ -f configure ]] || autoreconf -fi

export CC="$WASI_SDK_PATH/bin/clang --target=wasm32-wasip2 --sysroot=$SYSROOT -ffile-prefix-map=$ROOT=/src/curl -ffile-prefix-map=$SYSROOT=/sysroot"
export AR="$WASI_SDK_PATH/bin/llvm-ar" RANLIB="$WASI_SDK_PATH/bin/llvm-ranlib"
export CFLAGS="${CFLAGS:--O2}"
export CPPFLAGS="${CPPFLAGS:-} -I$ROOT/wasi/include -include $BUILD_DIR/wasi/curlver.h -D_WASI_EMULATED_SIGNAL -D_WASI_EMULATED_PROCESS_CLOCKS -D_WASI_EMULATED_GETPID -D_WASI_EMULATED_MMAN"
# The default stack of 64 KiB is small for a TLS handshake.
export LDFLAGS="${LDFLAGS:-} -Wl,-z,stack-size=1048576"
export LIBS="-lwasi-emulated-signal -lwasi-emulated-process-clocks -lwasi-emulated-getpid -lwasi-emulated-mman"
export PKG_CONFIG_LIBDIR=/nonexistent PKG_CONFIG_PATH=

# A configured directory keeps its compiler and sysroot. Do not mix two.
if [[ -f "$BUILD_DIR/Makefile" ]] && ! grep -Fqx "CC = $CC" "$BUILD_DIR/Makefile"; then
  echo "The compiler or the sysroot changed. Use a fresh CURL_BUILD_DIR." >&2
  exit 1
fi

cd "$BUILD_DIR"
if [[ ! -f Makefile ]]; then
  # The include guard makes the compiler skip include/curl/curlver.h.
  sed -e "s/^\(#define LIBCURL_VERSION\) .*/\1 \"$RELEASE\"/" \
    -e "s/^\(#define LIBCURL_TIMESTAMP\) .*/\1 \"$RELEASE_DATE\"/" \
    "$ROOT/include/curl/curlver.h" >wasi/curlver.h
  "$ROOT/configure" --host=wasm32-wasip2 --build="$("$ROOT/config.guess")" \
    --disable-shared --with-openssl --with-zlib="$ROOT/deps/wasi" \
    --without-ca-bundle --without-ca-path --with-ca-fallback \
    --without-brotli --without-zstd --without-nghttp2 --without-libpsl \
    --without-libidn2 --without-libssh2 --disable-ares \
    --disable-threaded-resolver --disable-socketpair --disable-unix-sockets \
    --disable-dict --disable-gopher --disable-imap --disable-ipfs \
    --disable-ldap --disable-ldaps --disable-mqtt --disable-pop3 \
    --disable-rtsp --disable-smtp --disable-telnet --disable-tftp
fi

# Only the command and what it needs: the library and the built-in manual.
make -C lib -j"$JOBS"
make -C docs/cmdline-opts curl.txt
make -C src -j"$JOBS" curl
echo "Built $BUILD_DIR/src/curl"

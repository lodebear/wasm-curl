#!/usr/bin/env bash
# Build the libraries that curl needs and the shared sysroot does not have, as
# static WASI Preview 2 libraries from pinned release tags. The sources go to
# deps/src and the results to deps/wasi; Git ignores both. build-curl-wasi.sh
# runs this script when deps/wasi has no libz.a.
set -euo pipefail

DEPS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${WASI_SDK_PATH:?Set WASI_SDK_PATH to wasi-sdk 35}"
SYSROOT="${WASI_SYSROOT:-$DEPS/../../wasi-libc/sysroot-wasip2}"
SRC="$DEPS/src"
PREFIX="$DEPS/wasi"
ZLIB_TAG=v1.3.2

if [[ ! -d "$SYSROOT" ]]; then
  echo "Sysroot not found at $SYSROOT. Build lodebear/wasi-libc first." >&2
  exit 1
fi
mkdir -p "$SRC" "$PREFIX/lib" "$PREFIX/include"

# zlib: compressed responses (--compressed) and the packed built-in manual.
if [[ ! -d "$SRC/zlib-$ZLIB_TAG" ]]; then
  git -c advice.detachedHead=false clone --depth 1 --branch "$ZLIB_TAG" \
    https://github.com/madler/zlib.git "$SRC/zlib-$ZLIB_TAG"
fi
cd "$SRC/zlib-$ZLIB_TAG"
rm -f ./*.o "$PREFIX/lib/libz.a"
"$WASI_SDK_PATH/bin/clang" --target=wasm32-wasip2 --sysroot="$SYSROOT" \
  -ffile-prefix-map="$DEPS=/src/curl/deps" -ffile-prefix-map="$SYSROOT=/sysroot" \
  ${CFLAGS:--O2} -DHAVE_UNISTD_H -DHAVE_STDARG_H -c \
  adler32.c compress.c crc32.c deflate.c gzclose.c gzlib.c gzread.c gzwrite.c \
  infback.c inffast.c inflate.c inftrees.c trees.c uncompr.c zutil.c
"$WASI_SDK_PATH/bin/llvm-ar" rcs "$PREFIX/lib/libz.a" ./*.o
cp zlib.h zconf.h "$PREFIX/include/"
echo "Built $PREFIX/lib/libz.a"

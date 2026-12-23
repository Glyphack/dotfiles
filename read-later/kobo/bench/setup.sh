#!/usr/bin/env bash
# Prepares the bench: the KOReader Linux build in bench/koreader/ (a link to
# one that is somewhere else is fine too) and a throwaway CA plus a
# "localhost" server certificate in bench/work/tls/.
# Idempotent: what is already there is kept. Needs gh or curl, tar, xz,
# openssl. Installs nothing outside bench/.
#
#   bench/setup.sh            set up
#   KOREADER_TARBALL=path bench/setup.sh   use an already downloaded tarball
set -euo pipefail

BENCH="$(cd "$(dirname "$0")" && pwd)"
VERSION="v2026.07.1"
case "$(uname -m)" in
    aarch64|arm64) ARCH=arm64 ;;
    x86_64) ARCH=x86_64 ;;
    *) echo "setup: no KOReader Linux build for $(uname -m)" >&2; exit 1 ;;
esac
ASSET="koreader-linux-${ARCH}-${VERSION}.tar.xz"
KO="$BENCH/koreader"
APP="$KO/lib/koreader"   # the tarball's layout: bin/koreader, lib/koreader/{reader.lua,luajit,libs,...}
WORK="$BENCH/work"
mkdir -p "$WORK"

# 1. KOReader
if [ -x "$APP/luajit" ] && [ -f "$APP/reader.lua" ] && grep -q "$VERSION" "$APP/git-rev" 2>/dev/null; then
    echo "setup: KOReader $VERSION already in $KO"
else
    TARBALL="${KOREADER_TARBALL:-$WORK/$ASSET}"
    if [ ! -s "$TARBALL" ]; then
        echo "setup: downloading $ASSET"
        if command -v gh >/dev/null 2>&1 && gh release download "$VERSION" -R koreader/koreader \
                -p "$ASSET" -D "$WORK" --clobber; then
            :
        else
            curl -fL --retry 3 -o "$WORK/$ASSET.part" \
                "https://github.com/koreader/koreader/releases/download/$VERSION/$ASSET"
            mv "$WORK/$ASSET.part" "$WORK/$ASSET"
        fi
        TARBALL="$WORK/$ASSET"
    fi
    echo "setup: unpacking into $KO"
    rm -rf "$KO.tmp"
    mkdir -p "$KO.tmp"
    tar -xJf "$TARBALL" -C "$KO.tmp"
    rm -rf "$KO"
    mv "$KO.tmp" "$KO"
    [ -f "$APP/reader.lua" ] || { echo "setup: unexpected tarball layout (no lib/koreader/reader.lua)" >&2; exit 1; }
fi

# 2. Shared libraries: report what the dynamic loader cannot find.
missing=$(find "$APP" -maxdepth 2 \( -name '*.so*' -o -name luajit \) -type f -print0 2>/dev/null \
    | xargs -0 -r env LD_LIBRARY_PATH="$APP/libs" ldd 2>/dev/null \
    | awk '/not found/ {print $1}' | sort -u || true)
if [ -n "$missing" ]; then
    echo "setup: WARNING shared libraries not found by the loader:" >&2
    echo "$missing" | sed 's/^/  /' >&2
else
    echo "setup: all linked shared libraries resolve"
fi
# SDL3 ships in libs/; its X11 back end opens these at run time (dlopen).
for lib in libX11.so.6 libXext.so.6 libXrandr.so.2 libXi.so.6 libXcursor.so.1 libXfixes.so.3 libxkbcommon.so.0; do
    if ! ldconfig -p 2>/dev/null | grep -q "$lib"; then
        echo "setup: NOTE $lib not found: SDL's x11 driver will not work, run.sh falls back to SDL_VIDEODRIVER=offscreen" >&2
    fi
done

# 3. Throwaway CA and a certificate for localhost, signed by it.
TLS="$WORK/tls"
mkdir -p "$TLS"
if [ ! -s "$TLS/ca.pem" ] || [ ! -s "$TLS/server.pem" ]; then
    echo "setup: creating the throwaway CA and localhost certificate in $TLS"
    (
        cd "$TLS"
        openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=read-later bench CA" \
            -keyout ca.key -out ca.pem \
            -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
        openssl req -newkey rsa:2048 -nodes -subj "/CN=localhost" -keyout server.key -out server.csr 2>/dev/null
        printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n' > server.ext
        openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 3650 \
            -extfile server.ext -out server.pem 2>/dev/null
        rm -f server.csr server.ext
    )
else
    echo "setup: TLS files already in $TLS"
fi
echo "setup: done. CA for the plugin: $TLS/ca.pem"

#!/bin/bash
# Installs Erlang/OTP and rebar3 for x86_64 Ubuntu 26.04 into one directory,
# without root. Used by CI and by the container build.
# usage: toolchain.sh OTP_VERSION REBAR3_VERSION DIRECTORY
set -euo pipefail
OTP=$1 REBAR3=$2 DIR=$3
OTP_DIR="$DIR/otp-$OTP"
mkdir -p "$DIR/bin"

if [ ! -x "$OTP_DIR/bin/erl" ]; then
    TARBALL="$DIR/OTP-$OTP.tar.gz"
    BUILDS=https://builds.hex.pm/builds/otp/amd64/ubuntu-26.04
    curl -fsSL "$BUILDS/OTP-$OTP.tar.gz" -o "$TARBALL"
    SHA=$(curl -fsSL "$BUILDS/builds.txt" | awk -v v="OTP-$OTP" '$1 == v { print $4 }')
    echo "$SHA  $TARBALL" | sha256sum -c -
    mkdir -p "$OTP_DIR"
    tar -xzf "$TARBALL" -C "$OTP_DIR" --strip-components=1
    rm -f "$TARBALL"
    (cd "$OTP_DIR" && ./Install -minimal "$OTP_DIR")
fi

# A new version needs its checksum here. It is on the rebar3 release page.
case "$REBAR3" in
    3.28.1) REBAR3_SHA=e4946e0906c5116dc2fabf80ea4831adab69137b43c8aa1aed719d2e91093122 ;;
    *) echo "toolchain.sh has no checksum for rebar3 $REBAR3" >&2; exit 1 ;;
esac
if ! echo "$REBAR3_SHA  $DIR/bin/rebar3" | sha256sum -c --status - 2>/dev/null; then
    curl -fsSL "https://github.com/erlang/rebar3/releases/download/$REBAR3/rebar3" -o "$DIR/bin/rebar3"
    echo "$REBAR3_SHA  $DIR/bin/rebar3" | sha256sum -c -
    chmod +x "$DIR/bin/rebar3"
fi

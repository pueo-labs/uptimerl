#!/bin/bash
# Builds the package a release publishes, with live upgrade instructions from
# the release before it, and its checksum.
# usage: package.sh PREVIOUS_VERSION OUTPUT_DIR
# Needs erl and rebar3 on PATH, git with tags, and Ubuntu 26.04 on x86_64.
set -euo pipefail
PREV=$1
mkdir -p "$2"
OUT=$(cd "$2" && pwd)
cd "$(dirname "$0")/.."
NOW=$(sed -n 's/.*{vsn, "\(.*\)"}.*/\1/p' apps/uptimerl/src/uptimerl.app.src)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/old" "$TMP/new"
# From git, so that nothing left lying about in the checkout gets in.
git archive "v$PREV" | tar -x -C "$TMP/old"
git archive HEAD | tar -x -C "$TMP/new"

# Both share one output directory, which relup needs.
export REBAR_BASE_DIR="$TMP/build"
(cd "$TMP/old" && rebar3 release)
rm -r "$TMP/build/default/lib"
(cd "$TMP/new" && rebar3 release && rebar3 relup -n uptimerl -v "$NOW" -u "$PREV" && rebar3 tar -n uptimerl -v "$NOW")

# Record SHA-256 digests of every uptimerl .beam file inside the release package
# so read-only live upgrades verify code integrity before loading.
mkdir -p "$TMP/digest/releases/$NOW"
escript "$TMP/new/tools/release_state.escript" digest \
    "$TMP/build/default/rel/uptimerl/lib/uptimerl-$NOW/ebin" \
    "$TMP/digest/releases/$NOW/beam.sha256"
TAR="$TMP/build/default/rel/uptimerl/uptimerl-$NOW.tar.gz"
gunzip "$TAR"
tar -C "$TMP/digest" -rf "${TAR%.gz}" "releases/$NOW/beam.sha256"
gzip -n "${TAR%.gz}"

NAME="uptimerl-$NOW-linux-x86_64.tar.gz"
cp "$TMP/build/default/rel/uptimerl/uptimerl-$NOW.tar.gz" "$OUT/$NAME"
cd "$OUT"
sha256sum "$NAME" | tee "$NAME.sha256"

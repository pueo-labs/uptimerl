#!/bin/bash
# Writes a copy of this source as a made-up next release with changed session
# and command code, to check that this release can be upgraded live.
# usage: next-release.sh NEW_DIRECTORY
set -euo pipefail
cd "$(dirname "$0")/.."
SRC=apps/uptimerl/src
NOW=$(sed -n 's/.*{vsn, "\(.*\)"}.*/\1/p' "$SRC/uptimerl.app.src")
NEXT="$NOW-next"
mkdir "$1"
cp -r apps config deploy tools rebar.config rebar.lock "$1/"
cd "$1"
sed -i "s/\"$NOW\"/\"$NEXT\"/" rebar.config "$SRC/uptimerl.app.src"
sed -i 's/Unknown command/Unknown command in the next release/' "$SRC/uptimerl_session.erl"
sed -i 's/HOSTING\\r/HOSTING, NEXT\\r/' "$SRC/uptimerl_world_data.erl"
cat > "$SRC/uptimerl.appup.src" <<APPUP
{"$NEXT",
 [{"$NOW", [{load_module, uptimerl_world_data, soft_purge, soft_purge, []},
            {update, uptimerl_session, {advanced, []}, soft_purge, soft_purge, []}]}],
 [{"$NOW", [{update, uptimerl_session, {advanced, []}, soft_purge, soft_purge, []},
            {load_module, uptimerl_world_data, soft_purge, soft_purge, []}]}]}.
APPUP

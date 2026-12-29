#!/bin/bash
# Upgrades a running release with two players connected, then goes back.
# usage: check-upgrade.sh [--read-only] OLD_SOURCE_DIR NEW_SOURCE_DIR
# Needs erl and rebar3 on PATH, Linux, and port 4000 free.
set -euo pipefail

READ_ONLY=false
if [ "${1:-}" = "--read-only" ]; then
    READ_ONLY=true
    shift
fi
OLD=$(cd "$1" && pwd) NEW=$(cd "$2" && pwd)
TMP=$(mktemp -d)
cleanup() {
    [ -z "${WORLD:-}" ] || kill "$WORLD" 2> /dev/null || true
    wait 2> /dev/null || true
    chmod -R u+w "$TMP" 2> /dev/null || true
    rm -rf "$TMP"
}
trap cleanup EXIT
fail() { echo "FAILED: $*"; tail -n 60 "$TMP"/*.log 2> /dev/null || true; exit 1; }
vsn() { sed -n 's/.*{vsn, "\(.*\)"}.*/\1/p' "$1/apps/uptimerl/src/uptimerl.app.src"; }
FROM=$(vsn "$OLD") TO=$(vsn "$NEW")
echo "== Building $FROM and $TO (read-only: $READ_ONLY)"
[ "$FROM" != "$TO" ] || fail "both are $FROM"

# Both releases share one output directory, which relup needs.
export REBAR_BASE_DIR="$TMP/build"
(cd "$OLD" && rebar3 release) > "$TMP/build-old.log" 2>&1 || fail "cannot build $FROM"
OUT="$TMP/build/default/rel/uptimerl"
cp -r "$OUT" "$TMP/world"
# rebar3 goes by file times and would keep the old code of an older checkout.
rm -r "$TMP/build/default/lib"
(cd "$NEW" && rebar3 release && rebar3 relup -n uptimerl -v "$TO" -u "$FROM" && rebar3 tar -n uptimerl -v "$TO") \
    > "$TMP/build-new.log" 2>&1 || fail "cannot build $TO with upgrade instructions from $FROM"
if [ -f "$NEW/tools/release_state.escript" ]; then
    mkdir -p "$TMP/digest/releases/$TO"
    escript "$NEW/tools/release_state.escript" digest \
        "$OUT/lib/uptimerl-$TO/ebin" "$TMP/digest/releases/$TO/beam.sha256"
    gunzip "$OUT/uptimerl-$TO.tar.gz"
    tar -C "$TMP/digest" -rf "$OUT/uptimerl-$TO.tar" "releases/$TO/beam.sha256"
    gzip -n "$OUT/uptimerl-$TO.tar"
fi
unset REBAR_BASE_DIR

wait_for() { # FILE TEXT
    for _ in $(seq 1 80); do grep -qF -- "$2" "$1" 2> /dev/null && return; sleep 0.25; done
    fail "never saw '$2' in $1"
}
WORLD_LOG="$TMP/world.log"
ask() { # expression; prints its value
    local N; N=$(date +%s%N)
    printf 'io:format("<<%s:~0p>>~n", [%s]).\n' "$N" "$1" >&"$CONSOLE"
    wait_for "$WORLD_LOG" "<<$N:"
    sed -n "s/.*<<$N:\(.*\)>>.*/\1/p" "$WORLD_LOG" | tail -1
}

WORLD_DATA="$TMP/world"
ENV_ARGS=()
if [ "$READ_ONLY" = true ]; then
    mkdir -p "$TMP/state" "$TMP/releases/$TO"
    WORLD_DATA="$TMP/state"
    # Keep the program directory strictly read-only.
    chmod -R a-w "$TMP/world"
    if touch "$TMP/world/.write-probe" 2>/dev/null; then
        fail "read-only world directory was writable"
    fi
    ENV_ARGS=(UPTIMERL_HOME="$TMP/state" RELDIR="$TMP/state/releases" UPTIMERL_RELEASE_ROOT="$TMP/releases")
    env "${ENV_ARGS[@]}" "$TMP/world/bin/uptimerl" setup > /dev/null
else
    "$TMP/world/bin/uptimerl" setup > /dev/null
fi

# The operator's own config, which an upgrade must not replace.
sed 's/{persist_dir, undefined}/{persist_dir, "data"}, {max_sessions, 77}/' "$OLD/config/sys.config" > "$TMP/world.config"

start_world() { # BIN_DIR LOG_FILE
    local BIN_DIR=$1 LOG_FILE=$2
    WORLD_LOG=$LOG_FILE
    rm -f "$TMP/console"
    mkfifo "$TMP/console"
    env "${ENV_ARGS[@]}" UPTIMERL_CONFIG="$TMP/world.config" "$BIN_DIR/bin/uptimerl" console \
        < "$TMP/console" > "$LOG_FILE" 2>&1 &
    WORLD=$!
    exec {CONSOLE}> "$TMP/console"
    for _ in $(seq 1 60); do ss -Hltn 'sport = :4000' | grep -q . && return 0; sleep 0.25; done
    fail "world did not listen on port 4000"
}

stop_world() {
    if [ -n "${WORLD:-}" ]; then
        kill "$WORLD" 2> /dev/null || true
        wait "$WORLD" 2> /dev/null || true
        WORLD=
    fi
    if [ -n "${CONSOLE:-}" ]; then
        exec {CONSOLE}>&- 2> /dev/null || true
        CONSOLE=
    fi
    for _ in $(seq 1 40); do ! ss -Hltn 'sport = :4000' | grep -q . && break; sleep 0.1; done
}

connect_players() {
    for P in Ada Bot; do
        rm -f "$TMP/$P.in" "$TMP/$P.log"
        mkfifo "$TMP/$P.in"
        env "${ENV_ARGS[@]}" "$TMP/world/bin/uptimerl" client localhost 4000 --ca "$WORLD_DATA/data/identity/ca.pem" < "$TMP/$P.in" > "$TMP/$P.log" 2>&1 &
        exec {fd}> "$TMP/$P.in"
        printf -v "$P" %s "$fd"
        printf '%s\n' "$P" >&"$fd"
        wait_for "$TMP/$P.log" "The Brass Gate"
    done
    printf 'w\nnote before the upgrade\njournal keep\n' >&"$Ada"
    wait_for "$TMP/Ada.log" "The Hearth and Relay Tavern"
}

start_world "$TMP/world" "$TMP/world.log"
connect_players
ask 'uptimerl:shift_law(law_gravity, low_g)' > /dev/null

# Which process and connection each player has, where they are, and every law.
STATE='{[{maps:get(name, P), maps:get(pid, P), maps:get(room, P), maps:get(socket, sys:get_state(maps:get(pid, P)))} || P <- lists:sort(uptimerl_registry:who())], [{maps:get(module, L, L), maps:get(vsn, L)} || L <- uptimerl:laws()], whereis(uptimerl_sup), application:get_env(uptimerl, max_sessions)}'
BEFORE=$(ask "$STATE")
echo "$BEFORE" | cut -c1-300

echo "== $FROM to $TO with both players connected"
[[ $(ask "uptimerl:upgrade_release(\"$TO\")") == *no_package* ]] || fail "upgraded without a package"

# What the console changed must outlive a move and a refusal, and the world must
# go on being saved. OTP reads all settings from the config again in both cases.
REMEMBERS=$(ask 'code:which(uptimerl_memory) =/= non_existing')
[ "$REMEMBERS" = false ] || ask 'uptimerl:votes(false)' > /dev/null
still_kept() { # NOTE
    [ "$REMEMBERS" = true ] || return 0
    [ "$(ask 'uptimerl_vote:enabled()')" = false ] || fail "votes were switched on again: $1"
    ask "uptimerl_chronicle:record_event(<<\"kept $1\">>)" > /dev/null
    wait_for "$WORLD_DATA/data/uptimerl_world.dat" "kept $1"
}
still_kept "before the move"

if [ "$READ_ONLY" = true ]; then
    tar -xzf "$OUT/uptimerl-$TO.tar.gz" -C "$TMP/releases/$TO"
    # Verify a tampered .beam file is refused before loading.
    cp -r "$TMP/releases/$TO" "$TMP/tampered-$TO"
    printf 'X' >> "$TMP/tampered-$TO/lib/uptimerl-$TO/ebin/uptimerl_world_data.beam"
    TAMPER_RES=$(ask "uptimerl:upgrade_release(\"$TO\", \"$TMP/tampered-$TO\")"); echo "$TAMPER_RES"
    [[ $TAMPER_RES == *digest_mismatch* ]] || fail "accepted tampered beam file: $TAMPER_RES"
    [ "$(ask "$STATE")" = "$BEFORE" ] || fail "a refused tampered upgrade changed something"
    chmod -R a-w "$TMP/releases/$TO"
else
    mkdir "$TMP/world/releases/$TO"
    cp "$OUT/uptimerl-$TO.tar.gz" "$TMP/world/releases/$TO/uptimerl.tar.gz"
fi

# A process stopped in the middle of code that would be removed.
# Hold code that this particular upgrade will actually replace. Use a
# synthetic gate state so the test never consumes a real invitation.
if grep -q 'load_module, uptimerl_gate,' "$NEW/apps/uptimerl/src/uptimerl.appup.src"; then
    MOD=uptimerl_gate
    CALL='uptimerl_gate:handle_call(invites, ignored, #{invites => #{1 => #{role => guest, seats => 2, hash => <<>>, expires => infinity}}, seats => #{}})'
else
    MOD=uptimerl_world_data
    CALL='uptimerl_world_data:rooms_in_region(foundry)'
fi
HELD=$(ask "begin L = fun L(N) when N > 0 -> P = spawn(fun() -> (fun S() -> $CALL, S() end)() end), timer:sleep(5), erlang:suspend_process(P), case process_info(P, current_function) of {_, {$MOD, _, _}} -> P; _ -> exit(P, kill), L(N - 1) end end, LINGER = L(500), {module, $MOD} = code:load_file($MOD), erlang:check_process_code(LINGER, $MOD) end")
[ "$HELD" = true ] || fail "could not hold old code in $MOD"
RESULT=$(ask "uptimerl:upgrade_release(\"$TO\")"); echo "$RESULT"
[[ $RESULT == *lingering_processes* ]] || fail "moved although a process was in old code"
[ "$(ask "$STATE")" = "$BEFORE" ] || fail "a refused upgrade changed something"
still_kept "after a refusal"
ask 'exit(LINGER, kill)' > /dev/null

RESULT=$(ask "uptimerl:upgrade_release(\"$TO\")"); echo "$RESULT"
[[ $RESULT == "{ok,"* ]] || fail "the upgrade was refused"
same_world() {
    [ "$(ask "$STATE")" = "$BEFORE" ] || fail "players, laws or settings changed: $(ask "$STATE")"
    printf 'say still here at %s\n' "$1" >&"$Bot"
    printf 'notes\ne\nw\nshout back from %s\n' "$1" >&"$Ada"
    wait_for "$TMP/Bot.log" "still here at $1"
    wait_for "$TMP/Bot.log" "back from $1"
    wait_for "$TMP/Ada.log" "before the upgrade"
    [ "$(ask 'element(2, application:get_key(uptimerl, vsn))')" = "\"$1\"" ] || fail "not running $1"
    # A changed module missing from the instructions would still run old code.
    STALE=$(ask '[M || M <- element(2, application:get_key(uptimerl, modules)), M =/= law_gravity, code:is_loaded(M) =/= false, {ok, {M, code:module_md5(element(2, file:read_file(code:which(M))))}} =/= {ok, {M, M:module_info(md5)}}]')
    [ "$STALE" = "[]" ] || fail "still running old code in $STALE"
    # A process this release adds must be running, and one it lacks must not.
    MISSING=$(ask '[N || N <- element(2, application:get_key(uptimerl, registered)), whereis(N) =:= undefined]')
    [ "$MISSING" = "[]" ] || fail "not running after the move: $MISSING"
    EXTRA=$(ask '[I || {I, _, _, [M]} <- supervisor:which_children(uptimerl_sup), not lists:member(M, element(2, application:get_key(uptimerl, modules)))]')
    [ "$EXTRA" = "[]" ] || fail "left behind by the other release: $EXTRA"
    still_kept "at $1"
}
same_world "$TO"

if [ "$READ_ONLY" = true ]; then
    LIBDIR=$(ask 'code:lib_dir(uptimerl)')
    [[ $LIBDIR == *"$TMP/releases/$TO"* ]] || fail "expected code:lib_dir inside $TMP/releases/$TO, got $LIBDIR"
fi

echo "== And back to $FROM"
RESULT=$(ask "uptimerl:upgrade_release(\"$FROM\")"); echo "$RESULT"
[[ $RESULT == "{ok,"* ]] || fail "going back was refused"
same_world "$FROM"
[ "$(ask 'maps:get(restarts, uptimerl_chronicle:stats())')" = 0 ] || fail "something was restarted"
grep -q "Connection closed" "$TMP/Ada.log" "$TMP/Bot.log" && fail "a player was disconnected"

if [ "$READ_ONLY" = true ]; then
    echo "== Read-only SIGHUP live upgrade, restart persistence, mismatch refusal, and newer base image"
    # Trigger live upgrade to $TO via SIGHUP (bin/uptimerl upgrade) while players stay connected.
    UPG_OUT=$(env "${ENV_ARGS[@]}" UPTIMERL_PID="$WORLD" "$TMP/world/bin/uptimerl" upgrade "$TO")
    echo "$UPG_OUT"
    [[ $UPG_OUT == "{ok,"* ]] || fail "SIGHUP live upgrade failed: $UPG_OUT"
    same_world "$TO"
    grep -q "Connection closed" "$TMP/Ada.log" "$TMP/Bot.log" && fail "a player was disconnected during SIGHUP upgrade"

    # Restart after live upgrade: must boot $TO as permanent from the read-only release dir.
    stop_world
    start_world "$TMP/world" "$TMP/world-restart.log"
    [ "$(ask 'element(2, application:get_key(uptimerl, vsn))')" = "\"$TO\"" ] || fail "restart did not boot $TO"
    PERM=$(ask '[V || {_, V, _, permanent} <- release_handler:which_releases()]')
    [ "$PERM" = "[\"$TO\"]" ] || fail "permanent release after restart was $PERM, expected [\"$TO\"]"
    LIBDIR=$(ask 'code:lib_dir(uptimerl)')
    [[ $LIBDIR == *"$TMP/releases/$TO"* ]] || fail "restart did not load from $TMP/releases/$TO: $LIBDIR"

    # Mismatch between RELEASES and start.boot must refuse to start instead of silently going back.
    stop_world
    cp "$TMP/state/releases/$TO/start.boot" "$TMP/saved-start.boot"
    cp "$TMP/state/releases/$FROM/start.boot" "$TMP/state/releases/$TO/start.boot"
    if env "${ENV_ARGS[@]}" UPTIMERL_CONFIG="$TMP/world.config" "$TMP/world/bin/uptimerl" foreground > "$TMP/mismatch.log" 2>&1; then
        fail "started despite RELEASES and start.boot disagreeing"
    fi
    grep -q "boot file" "$TMP/mismatch.log" || fail "unexpected mismatch diagnostic: $(cat "$TMP/mismatch.log")"
    mv "$TMP/saved-start.boot" "$TMP/state/releases/$TO/start.boot"

    # Downgrade state back to $FROM, then verify a newer base installation ($TO) takes precedence.
    start_world "$TMP/world" "$TMP/world-back.log"
    [[ $(ask "uptimerl:upgrade_release(\"$FROM\")") == "{ok,"* ]] || fail "downgrade before newer-image check failed"
    stop_world

    mkdir -p "$TMP/newer-world"
    tar -xzf "$OUT/uptimerl-$TO.tar.gz" -C "$TMP/newer-world"
    chmod -R a-w "$TMP/newer-world"
    start_world "$TMP/newer-world" "$TMP/world-newer.log"
    [ "$(ask 'element(2, application:get_key(uptimerl, vsn))')" = "\"$TO\"" ] || fail "newer base installation did not override older state"
    stop_world
fi

# Retain the exact package exercised above, only after both directions pass.
if [ -n "${UPTIMERL_PACKAGE_DIR:-}" ]; then
    mkdir -p "$UPTIMERL_PACKAGE_DIR"
    NAME="uptimerl-$TO-linux-x86_64.tar.gz"
    cp "$OUT/uptimerl-$TO.tar.gz" "$UPTIMERL_PACKAGE_DIR/$NAME"
    (cd "$UPTIMERL_PACKAGE_DIR" && sha256sum "$NAME" > "$NAME.sha256")
fi
echo "All checks passed."

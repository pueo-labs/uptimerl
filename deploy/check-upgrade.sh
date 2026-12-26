#!/bin/bash
# Upgrades a running release with two players connected, then goes back.
# usage: check-upgrade.sh OLD_SOURCE_DIR NEW_SOURCE_DIR
# Needs erl and rebar3 on PATH, Linux, and port 4000 free.
set -euo pipefail
OLD=$(cd "$1" && pwd) NEW=$(cd "$2" && pwd)
TMP=$(mktemp -d)
cleanup() { [ -z "${WORLD:-}" ] || kill "$WORLD" 2> /dev/null || true; wait 2> /dev/null || true; rm -rf "$TMP"; }
trap cleanup EXIT
fail() { echo "FAILED: $*"; tail -n 60 "$TMP"/*.log 2> /dev/null || true; exit 1; }
vsn() { sed -n 's/.*{vsn, "\(.*\)"}.*/\1/p' "$1/apps/uptimerl/src/uptimerl.app.src"; }
FROM=$(vsn "$OLD") TO=$(vsn "$NEW")
echo "== Building $FROM and $TO"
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
unset REBAR_BASE_DIR

wait_for() { # FILE TEXT
    for _ in $(seq 1 80); do grep -qF -- "$2" "$1" 2> /dev/null && return; sleep 0.25; done
    fail "never saw '$2' in $1"
}
ask() { # expression; prints its value
    local N; N=$(date +%s%N)
    printf 'io:format("<<%s:~0p>>~n", [%s]).\n' "$N" "$1" >&"$CONSOLE"
    wait_for "$TMP/world.log" "<<$N:"
    sed -n "s/.*<<$N:\(.*\)>>.*/\1/p" "$TMP/world.log" | tail -1
}

"$TMP/world/bin/uptimerl" setup > /dev/null
# The operator's own config, which an upgrade must not replace.
sed 's/{persist_dir, undefined}/{persist_dir, "data"}, {max_sessions, 77}/' "$OLD/config/sys.config" > "$TMP/world.config"
mkfifo "$TMP/console"
UPTIMERL_CONFIG="$TMP/world.config" "$TMP/world/bin/uptimerl" console < "$TMP/console" > "$TMP/world.log" 2>&1 &
WORLD=$!
exec {CONSOLE}> "$TMP/console"
for _ in $(seq 1 60); do ss -Hltn 'sport = :4000' | grep -q . && break; sleep 0.25; done

for P in Ada Bot; do
    mkfifo "$TMP/$P.in"
    "$TMP/world/bin/uptimerl" client < "$TMP/$P.in" > "$TMP/$P.log" 2>&1 &
    exec {fd}> "$TMP/$P.in"
    printf -v "$P" %s "$fd"
    printf '%s\n' "$P" >&"$fd"
    wait_for "$TMP/$P.log" "The Brass Gate"
done
printf 'w\nnote before the upgrade\njournal keep\n' >&"$Ada"
wait_for "$TMP/Ada.log" "The Hearth and Relay Tavern"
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
    wait_for "$TMP/world/data/uptimerl_world.dat" "kept $1"
}
still_kept "before the move"
mkdir "$TMP/world/releases/$TO"
cp "$OUT/uptimerl-$TO.tar.gz" "$TMP/world/releases/$TO/uptimerl.tar.gz"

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

echo "== And back to $FROM"
RESULT=$(ask "uptimerl:upgrade_release(\"$FROM\")"); echo "$RESULT"
[[ $RESULT == "{ok,"* ]] || fail "going back was refused"
same_world "$FROM"
[ "$(ask 'maps:get(restarts, uptimerl_chronicle:stats())')" = 0 ] || fail "something was restarted"
grep -q "Connection closed" "$TMP/Ada.log" "$TMP/Bot.log" && fail "a player was disconnected"
# Retain the exact package exercised above, only after both directions pass.
if [ -n "${UPTIMERL_PACKAGE_DIR:-}" ]; then
    mkdir -p "$UPTIMERL_PACKAGE_DIR"
    NAME="uptimerl-$TO-linux-x86_64.tar.gz"
    cp "$OUT/uptimerl-$TO.tar.gz" "$UPTIMERL_PACKAGE_DIR/$NAME"
    (cd "$UPTIMERL_PACKAGE_DIR" && sha256sum "$NAME" > "$NAME.sha256")
fi
echo "All checks passed."

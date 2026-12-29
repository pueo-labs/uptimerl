#!/bin/sh
# Release control script. No node name, no cookie and no epmd: the game port is
# the only socket this release opens. The daemon console uses OTP's local named
# pipes (run_erl and to_erl), readable only by the user who started the node.
set -eu

ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)
# The file has no trailing newline, so read reports end of file on success.
read -r ROOT_ERTS ROOT_VSN < "$ROOT/releases/start_erl.data" || [ -n "$ROOT_VSN" ]
ERTS=$ROOT_ERTS
VSN=$ROOT_VSN
REL="$ROOT/releases/$VSN"
# Everything the world writes goes below here, so the release can be read-only.
WORLD=$(readlink -m "${UPTIMERL_HOME:-$ROOT}")
RUN_DIR=$(readlink -m "${UPTIMERL_RUN_DIR:-$WORLD/run}")
RELDIR_PATH=
if [ -n "${RELDIR:-}" ]; then
    RELDIR_PATH=$(readlink -m "$RELDIR")
fi

ROOTDIR=$ROOT
BINDIR="$ROOT/erts-$ERTS/bin"
EMU=beam
PROGNAME=erl
export ROOTDIR BINDIR EMU PROGNAME
# A crash dump is a copy of memory, including what players said.
export ERL_CRASH_DUMP_SECONDS="${ERL_CRASH_DUMP_SECONDS:-0}"

usage() {
    cat <<USAGE
Usage: uptimerl <command>
  setup                    create this machine's server identity (once, before starting)
  setup ssh                create the host key for the opt-in ssh profile
  foreground               run the world in this terminal, for service managers
  console                  run the world with an Erlang shell attached
  daemon                   run the world in the background
  attach                   open the console of a background world (Ctrl-D detaches)
  upgrade <vsn> [dir]      trigger a live release upgrade via SIGHUP
  client [args]            join a world (default localhost 4000), always verified
UPTIMERL_CONFIG        use another config file
UPTIMERL_HOME          keep data in another directory (default: the release directory)
RELDIR                 keep release records in a writable directory (for read-only roots)
UPTIMERL_RELEASE_ROOT  read-only directory containing unpacked releases (<root>/<vsn>/)
USAGE
}

resolve_release() {
    CODE_ROOT=
    if [ -n "$RELDIR_PATH" ]; then
        RESOLVED=$("$BINDIR/escript" "$ROOT/tools/release_state.escript" resolve "$ROOT" "$RELDIR_PATH")
        ERTS=$(printf '%s\n' "$RESOLVED" | sed -n '1p')
        VSN=$(printf '%s\n' "$RESOLVED" | sed -n '2p')
        CODE_ROOT=$(printf '%s\n' "$RESOLVED" | sed -n '3p')
        REL="$RELDIR_PATH/$VSN"
        BINDIR="$ROOT/erts-$ERTS/bin"
        export RELDIR="$RELDIR_PATH"
        export BINDIR
    fi
    CONFIG=$(readlink -f "${UPTIMERL_CONFIG:-$REL/sys.config}")
}

# Relative paths in the config, such as data/identity, start here.
world() {
    resolve_release
    cd "$WORLD"
    if [ -n "$CODE_ROOT" ]; then
        exec "$BINDIR/erlexec" -boot "$REL/start" -boot_var UPTIMERL_LIB "$CODE_ROOT" \
            -mode embedded -config "$CONFIG" -args_file "$REL/vm.args" "$@"
    else
        exec "$BINDIR/erlexec" -boot "$REL/start" -mode embedded \
            -config "$CONFIG" -args_file "$REL/vm.args" "$@"
    fi
}

script() {
    file=$1
    shift
    exec "$BINDIR/escript" "$ROOT/tools/$file" "$@"
}

cmd=${1:-help}
[ $# -eq 0 ] || shift
case "$cmd" in
    setup) script identity.escript "$WORLD/data/identity" "$@" ;;
    client) script client/pqtelnet.escript "$@" ;;
    foreground) world -noinput "$@" ;;
    console) world "$@" ;;
    daemon)
        umask 077
        mkdir -p "$RUN_DIR/log"
        "$BINDIR/run_erl" -daemon "$RUN_DIR/" "$RUN_DIR/log" "exec '$0' console"
        ;;
    attach) exec "$BINDIR/to_erl" "$RUN_DIR/" ;;
    upgrade)
        if [ $# -lt 1 ] || [ $# -gt 2 ]; then
            echo "Usage: uptimerl upgrade <version> [release_dir]" >&2
            exit 2
        fi
        TARGET_RELDIR=${RELDIR_PATH:-$ROOT/releases}
        REQ_ID="$(date +%s)-$$"
        if [ $# -eq 2 ]; then
            "$BINDIR/escript" "$ROOT/tools/release_state.escript" write-req \
                "$TARGET_RELDIR" "$REQ_ID" "$1" "$(readlink -f "$2")"
        else
            "$BINDIR/escript" "$ROOT/tools/release_state.escript" write-req \
                "$TARGET_RELDIR" "$REQ_ID" "$1"
        fi
        TARGET_PID=${UPTIMERL_PID:-}
        if [ -z "$TARGET_PID" ] && [ -r /proc/1/comm ] && grep -q '^beam' /proc/1/comm 2>/dev/null; then
            TARGET_PID=1
        fi
        if [ -n "$TARGET_PID" ]; then
            kill -HUP "$TARGET_PID"
            exec "$BINDIR/escript" "$ROOT/tools/release_state.escript" wait-res \
                "$TARGET_RELDIR" "$REQ_ID" "${UPTIMERL_UPGRADE_TIMEOUT_MS:-15000}"
        else
            echo "Upgrade request $REQ_ID staged in $TARGET_RELDIR/upgrade.req. Send SIGHUP (for example: systemctl reload uptimerl) to apply."
        fi
        ;;
    help|-h|--help) usage ;;
    *) usage >&2; exit 2 ;;
esac

#!/bin/sh
# Release control script. No node name, no cookie and no epmd: the game port is
# the only socket this release opens. The daemon console uses OTP's local named
# pipes (run_erl and to_erl), readable only by the user who started the node.
set -eu

ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)
# The file has no trailing newline, so read reports end of file on success.
read -r ERTS VSN < "$ROOT/releases/start_erl.data" || [ -n "$VSN" ]
REL="$ROOT/releases/$VSN"
CONFIG=$(readlink -f "${UPTIMERL_CONFIG:-$REL/sys.config}")
# Everything the world writes goes below here, so the release can be read-only.
WORLD=$(readlink -m "${UPTIMERL_HOME:-$ROOT}")
RUN_DIR=$(readlink -m "${UPTIMERL_RUN_DIR:-$WORLD/run}")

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
  setup              create this machine's server identity (once, before starting)
  setup ssh          create the host key for the ssh profile
  foreground         run the world in this terminal, for service managers
  console            run the world with an Erlang shell attached
  daemon             run the world in the background
  attach             open the console of a background world (Ctrl-D detaches)
  client [args]      join a world (default localhost 4000), always verified
UPTIMERL_CONFIG  use another config file
UPTIMERL_HOME    keep data in another directory (default: the release directory)
USAGE
}

# Relative paths in the config, such as data/identity, start here.
world() {
    cd "$WORLD"
    exec "$BINDIR/erlexec" -boot "$REL/start" -mode embedded \
        -config "$CONFIG" -args_file "$REL/vm.args" "$@"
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
    help|-h|--help) usage ;;
    *) usage >&2; exit 2 ;;
esac

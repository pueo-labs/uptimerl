#!/bin/bash
# Installs a world, has two players meet in it, replaces it, removes it, and
# checks that nothing is left. Needs a disposable Linux machine with port 4000
# free. It prints what the world used.
# usage: check.sh service RELEASE_DIR | check.sh container IMAGE
set -euo pipefail
KIND=$1 WHAT=$2
TMP=$(mktemp -d)

fail() { echo "FAILED: $*"; tail -n 40 "$TMP"/*.log 2>/dev/null || true; exit 1; }

case "$KIND" in
service)
    UNIT=/etc/systemd/system/uptimerl.service STATE=/var/lib/uptimerl
    install_world() {
        sudo useradd --system --home-dir "$STATE" uptimerl
        sudo cp -r "$WHAT" /opt/uptimerl
        sudo cp /opt/uptimerl/etc/uptimerl.service "$UNIT"
        # The same world as the default, but invite-only.
        sudo mkdir -p "$UNIT.d"
        sed 's/{profile, secure},/{profile, secure}, {invites, true},/' config/sys.config | sudo tee /etc/uptimerl.config > /dev/null
        printf '[Service]\nEnvironment=UPTIMERL_CONFIG=/etc/uptimerl.config\n' | sudo tee "$UNIT.d/check.conf" > /dev/null
        sudo install -d -o uptimerl -g uptimerl -m 750 "$STATE"
        sudo -u uptimerl env UPTIMERL_HOME="$STATE" /opt/uptimerl/bin/uptimerl setup
        sudo systemctl daemon-reload
        sudo systemctl start uptimerl
    }
    in_world() { sudo cat "$STATE/$1"; }
    client() { "$WHAT/bin/uptimerl" client "$@"; }
    restart_world() { sudo systemctl restart uptimerl; }
    pid() { systemctl show -P MainPID uptimerl; }
    cpu_us() { echo $(($(systemctl show -P CPUUsageNSec uptimerl) / 1000)); }
    logs() { sudo journalctl -u uptimerl --no-pager; }
    remove_world() {
        sudo systemctl stop uptimerl
        sudo rm -rf "$UNIT" "$UNIT.d" /etc/uptimerl.config /opt/uptimerl "$STATE"
        sudo systemctl daemon-reload
        sudo userdel uptimerl
    }
    ;;
container)
    NAME=uptimerl-check
    # The limits a small host might set.
    LIMITS=(--read-only --cap-drop ALL --security-opt no-new-privileges
            --memory 512m --cpus 1 --pids-limit 256 --ulimit core=0)
    install_world() {
        docker volume create "$NAME" > /dev/null
        docker run --rm "${LIMITS[@]}" -v "$NAME:/world" "$WHAT" setup
        docker run -d --name "$NAME" "${LIMITS[@]}" -v "$NAME:/world" -p 127.0.0.1:4000:4000 "$WHAT" > /dev/null
    }
    in_world() { docker exec "$NAME" cat "/world/$1"; }
    # A separate container on the host's network, so it uses the published port.
    client() { docker run --rm -i --network host -v "$TMP:$TMP:ro" "$WHAT" client "$@"; }
    restart_world() {
        docker rm -f "$NAME" > /dev/null
        docker run -d --name "$NAME" "${LIMITS[@]}" -v "$NAME:/world" -p 127.0.0.1:4000:4000 "$WHAT" > /dev/null
    }
    pid() { docker inspect -f '{{.State.Pid}}' "$NAME"; }
    cpu_us() { docker exec "$NAME" awk '$1 == "usage_usec" { print $2 }' /sys/fs/cgroup/cpu.stat; }
    logs() { docker logs "$NAME" 2>&1; }
    remove_world() {
        docker rm -f "$NAME" > /dev/null
        docker volume rm "$NAME" > /dev/null
    }
    ;;
*)
    echo "usage: check.sh service RELEASE_DIR | check.sh container IMAGE"; exit 2
    ;;
esac

wait_for() { # FILE TEXT
    for _ in $(seq 1 80); do grep -qF -- "$2" "$1" 2>/dev/null && return; sleep 0.25; done
    fail "never saw '$2' in $1"
}
wait_ready() {
    for _ in $(seq 1 60); do
        in_world data/host-invite.txt > "$TMP/code" 2>/dev/null && ss -Hltn 'sport = :4000' | grep -q . \
            && ! cmp -s "$TMP/code" "$TMP/old-code" && return
        sleep 0.5
    done
    logs > "$TMP/world.log"; fail "the world did not start"
}
join() { # NAME CODE
    mkfifo "$TMP/$1.in"
    client localhost 4000 --ca "$TMP/ca.pem" < "$TMP/$1.in" > "$TMP/$1.log" 2>&1 &
    exec {fd}> "$TMP/$1.in"
    printf -v "$1" %s "$fd"
    wait_for "$TMP/$1.log" "Invitation code"
    printf '%s\n%s\n' "$2" "$1" >&"$fd"
    wait_for "$TMP/$1.log" "Uptime"
}
type_as() { printf '%s\n' "$2" >&"${!1}"; }

ss -Hltn 'sport = :4000' | grep -q . && fail "port 4000 is already in use"
chmod 755 "$TMP"
install_world
trap 'remove_world > /dev/null 2>&1 || true; rm -rf "$TMP"' EXIT
wait_ready
in_world data/identity/ca.pem > "$TMP/ca.pem"

echo "== Only 127.0.0.1:4000 is open"
ss -Hltn 'sport = :4000' | awk '{print $4}' | tee "$TMP/listeners"
grep -qx '127.0.0.1:4000' "$TMP/listeners" || fail "not on loopback"
[ "$(wc -l < "$TMP/listeners")" -eq 1 ] || fail "more than one listener"

echo "== The certificate satisfies strict clients"
in_world data/identity/server.pem > "$TMP/server.pem"
openssl verify -x509_strict -CAfile "$TMP/ca.pem" "$TMP/server.pem" || fail "refused by a strict client"

echo "== A certificate from someone else is refused"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=stranger \
    -keyout /dev/null -out "$TMP/stranger.pem" 2> /dev/null
client localhost 4000 --ca "$TMP/stranger.pem" < /dev/null > "$TMP/stranger.log" 2>&1 && fail "accepted a stranger"
wait_for "$TMP/stranger.log" "Nothing was sent"

echo "== Two players meet"
join Hana "$(cat "$TMP/code")"
type_as Hana invite
wait_for "$TMP/Hana.log" "Send it privately"
join Bot "$(grep -oE '[0-9a-f]{5}(-[0-9a-f]{5}){3}' "$TMP/Hana.log" | tail -1)"
wait_for "$TMP/Bot.log" "x25519mlkem768"
type_as Hana "say hello from outside"
wait_for "$TMP/Bot.log" 'Hana says: "hello from outside"'
type_as Bot quit
wait_for "$TMP/Bot.log" "Goodbye, Bot"

echo "== What it used"
awk '/VmRSS/ { printf "memory: %d MB\n", $2 / 1024 }' "/proc/$(pid)/status"
START=$(cpu_us); sleep 10
awk -v us="$(($(cpu_us) - START))" 'BEGIN { printf "CPU with one quiet player: %.1f%% of one core\n", us / 10 / 10000 }'
echo "text sent to one short visit: $(wc -c < "$TMP/Bot.log") bytes"

echo "== Nothing said is in the logs"
logs > "$TMP/world.log"
grep -q "invite-only" "$TMP/world.log" || fail "no logs to check"
grep -q "hello from outside" "$TMP/world.log" && fail "talk was logged"

echo "== Replacing it ends connections, keeps the identity and withdraws codes"
cp "$TMP/code" "$TMP/old-code"
restart_world
wait_ready
wait_for "$TMP/Hana.log" "Connection"
in_world data/identity/ca.pem | cmp - "$TMP/ca.pem" || fail "the identity changed"
printf '%s\n' "$(cat "$TMP/old-code")" | client localhost 4000 --ca "$TMP/ca.pem" > "$TMP/again.log" 2>&1 || true
wait_for "$TMP/again.log" "not valid"

echo "== Removing it leaves nothing"
remove_world
trap 'rm -rf "$TMP"' EXIT
ss -Hltn 'sport = :4000' | grep -q . && fail "the port is still open"
if [ "$KIND" = container ]; then
    [ -z "$(docker ps -aq -f name="$NAME")$(docker volume ls -q -f name="$NAME")" ] || fail "something was left behind"
else
    ls -d "$STATE" /opt/uptimerl "$UNIT" 2> /dev/null && fail "something was left behind"
fi
echo "All checks passed."

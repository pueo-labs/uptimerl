# Operations and Deployment

## Default network safety

By default, uptimerl opens exactly one listening TCP socket bound to `{ip, {127,0,0,1}}` on port `4000`. It makes zero outbound connections, sends no telemetry, and runs no update checks.

### Profiles

Set `profile` in `config/sys.config`. A world that cannot meet its profile does not start, and it says what to fix. It never falls back to a weaker one.

| Profile | Connection | Address | Server identity |
|---|---|---|---|
| `secure` (default) | TLS 1.3, `x25519mlkem768` only | loopback only | made on this machine by the setup step, or your own files |
| `retro` | classic Telnet, **unencrypted** | loopback only | none |
| `remote` | TLS 1.3, `x25519mlkem768` only | the address you choose | `tls_certfile` and `tls_keyfile` are required |
| `ssh` | SSH 2.0, `mlkem768x25519-sha256` only | loopback by default; any address you choose | `ssh_host_ed25519_key` made by `setup ssh` |

### First start

In a release:

```sh
bin/uptimerl setup        # once per machine
bin/uptimerl foreground
bin/uptimerl client       # in another terminal
```

In a checkout, `escript tools/identity.escript` is the setup step and `escript tools/client/pqtelnet.escript` is the client.

Setup writes three files to `data/identity`: the server certificate, its private key, and `ca.pem`, the trust anchor that clients check against. The anchor's own private key is thrown away, so nobody can use it to vouch for another server. Setup never replaces an existing identity. The certificate lasts two years. An identity made by 0.5.0 or earlier works with the bundled client, but some strict clients, such as Python 3.13 and later, refuse it. To replace it, move `data/identity` away, run `setup` again, then [reload it](#renewing-a-certificate).

**Classic Telnet is plaintext.** Keep it on loopback for local guests. Never forward this port or enter secrets. For a local session, use `rebar3 shell --config config/retro.config`, or `UPTIMERL_CONFIG=etc/retro.config bin/uptimerl foreground` from the release directory. Then `telnet 127.0.0.1 4000`.

### What the encryption does and does not prove

- **Key exchange** is a hybrid of X25519 and ML-KEM-768 (`x25519mlkem768`, TLS 1.3 minimum), designed to protect recorded sessions against future quantum decryption.
- **Server identity** is proven by the X.509 certificate. By default, local setup generates an ECDSA P-256 certificate (`ecdsa_p256`) for compatibility with classical clients and external CAs. On Erlang/OTP 29 with OpenSSL 3.5+, opt-in NIST FIPS 204 `ML-DSA-87` local identities (`escript tools/identity.escript [dir] --pq`) and strict post-quantum server authentication (`{tls_auth_policy, pq_only}` on the server, `--auth-policy pq_only` on `pqtelnet.escript`) are supported using pure OTP `public_key` and `ssl`. Standardized composite X.509 signatures (RFC 10073) are not shipped in OTP 29 / OpenSSL 3.5.5, so classical ECDSA remains the default compatibility profile rather than inventing custom crypto.
- **Player identity** is not proven by the connection. See journals below.

The server reads game traffic. [Signal's ratchet research](https://signal.org/blog/spqr/) addresses a different problem, keeping end-to-end messages protected as conversations continue. [NSA's CNSA 2.0 FAQ](https://www.nsa.gov/Portals/75/documents/CNSA%20Suite%20documents%2009-2026/CSI_CNSA_2.0_FAQ_.pdf) treats key establishment and signatures separately for US national security systems. This game makes no CNSA compliance or FIPS validation claim. TLS remains the default profile (`secure`) for verified network play.

### Opt-in SSH profile (`ssh`)

The `ssh` profile runs OTP's standard `ssh` server in place of the TLS listener (never beside it, still one socket). It is off by default; `secure` and `remote` never start the `ssh` application.

1. Create the Ed25519 host key once:
   - In a release: `bin/uptimerl setup ssh`
   - In a checkout: `escript tools/identity.escript data/identity ssh`
   Setup prints the `SHA256:...` host-key fingerprint and a `known_hosts` line (`[localhost]:4000 ssh-ed25519 ...`). Share that `known_hosts` line with players so their client verifies the host on first use instead of trusting on first sight.
2. Enable `{profile, ssh}` in `config/sys.config` (loopback `{127,0,0,1}` by default; setting a non-loopback `listen_ip` applies the same invite-only, per-address, and idle limits as `remote` and refuses `trust_local_names`).
3. Join as a guest without offering personal SSH keys:

```sh
ssh -o IdentitiesOnly=yes -o IdentityFile=none \
    -o StrictHostKeyChecking=yes -o UserKnownHostsFile=known_hosts \
    -p 4000 guest@localhost
```

4. To bind a saved journal to a dedicated SSH key (when `persist_dir` is enabled), connect as `journal@` with `-i <key> -o IdentitiesOnly=yes`, type `journal keep`, and return with `resume` at the name prompt. Only a domain-separated SHA-256 hash of the proven key is stored, and no client public keys, usernames, or packets are logged.

Security boundaries and client compatibility:
- Requires `mlkem768x25519-sha256` post-quantum hybrid key exchange with no classical fallback. OpenSSH 9.9 or newer is required (OpenSSH 10.2p1 on Ubuntu 26.04 joins; Windows 11's bundled OpenSSH 9.5p2 is refused cleanly at key exchange; macOS stock OpenSSH has not been tested on hardware here).
- Allows one channel per connection holding only the game session. Erlang shell, remote commands (`exec`), SFTP/subsystems, environment variables, and local/remote TCP port forwarding are all refused.
- Note on attack surface: OTP's `ssh` parser handles more pre-login protocol state than TLS (including past pre-auth CVEs such as CVE-2025-32433, fixed in OTP 29). Keep `secure` / `remote` TLS as the default unless ordinary SSH client access is specifically needed.

### Letting other machines join

Use `remote` with a certificate for the name players will type:

```erlang
{profile, remote},
{listen_ip, {192, 168, 1, 20}},
{tls_certfile, "/path/to/fullchain.pem"},
{tls_keyfile, "/path/to/privkey.pem"}
```

Players connect with `pqtelnet.escript world.example 4000`, plus `--ca FILE` if your certificate comes from a private authority. One address may hold 16 places (`max_per_address`) out of 128 (`max_sessions`), and a player who is idle for 30 minutes (`idle_ms`) gives theirs up. Everyone behind one home router shares an address, so raise the limit for a larger group in one place. When every place is taken, a connection that has not started to play gives way to the next one, starting with the address that holds the most of them. It first gets a few seconds to come in (`doorway_ms`, 5000), unless its address has sent a crowd. Players never give way.

A remote world is always invite-only. On every start it writes a new host code to `data/host-invite.txt` (`host_invite_file`), and the host invites everyone else from inside the world. `uptimerl:invite(guest, 1, 24).` in the console does the same for one person and 24 hours. See [gatherings.md](gatherings.md).

### Running it as a service

The release needs no installed Erlang. On x86_64 Linux with OpenSSL 3.5 (such as Ubuntu 26.04), with the release copied to `/opt/uptimerl`:

```sh
sudo useradd --system --home-dir /var/lib/uptimerl uptimerl
sudo install -d -o uptimerl -g uptimerl -m 750 /var/lib/uptimerl
sudo -u uptimerl env UPTIMERL_HOME=/var/lib/uptimerl /opt/uptimerl/bin/uptimerl setup
sudo cp /opt/uptimerl/etc/uptimerl.service /etc/systemd/system/
sudo systemctl enable --now uptimerl
```

The [sample unit](../deploy/uptimerl.service) runs as its own user with no privileges, can write only to `/var/lib/uptimerl`, can listen only on port 4000, and is limited to 512 MB and one core. To change the config, copy `releases/<version>/sys.config` and point `UPTIMERL_CONFIG` at the copy with `systemctl edit uptimerl`.

### Running it in a container

```sh
docker build -f deploy/Containerfile -t uptimerl .
docker volume create world
docker run --rm -v world:/world uptimerl setup
docker run -d --name world -v world:/world -p 127.0.0.1:4000:4000 \
  --read-only --cap-drop ALL --security-opt no-new-privileges \
  --memory 512m --cpus 1 --pids-limit 256 uptimerl
docker exec world cat data/host-invite.txt     # the host's invitation
docker exec -it world /opt/uptimerl/bin/uptimerl client
```

Keep `127.0.0.1:` in the port. Without it, Docker opens the port to other machines and can bypass the host's firewall. Inside a container the world has to listen on more than loopback, so it uses the `remote` profile and is invite-only. The identity from `setup` is valid only for `localhost`. To let other machines in, put your own certificate and config in the volume and set `UPTIMERL_CONFIG`.

There is no Compose file, because there is only one container and it would not save a step. There is no published image. Only x86_64 is tested.

### What survives

| Event | Connections and uptime | Invitations | Identity | Notices, marks, kept journals, laws, passages and history |
|---|---|---|---|---|
| A room or creature crashes | kept | kept | kept | kept |
| A core service crashes | kept | kept (unless the gate itself restarts) | kept | kept |
| A player session or `uptimerl_session_sup` crashes | kept on the same socket (line owner restarts the session) | kept | kept | kept |
| A law is upgraded | kept | kept | kept | kept |
| The process, service or container restarts | PQ-TLS clients with `persist_dir` reconnect and resume automatically (new TCP socket, uptime starts at zero); plaintext Telnet disconnects | lost | kept in the data directory or volume | kept only with `persist_dir`, and the interruption is counted |

### Session crash recovery, TLS resume, and socket activation

- **Socket-owning line process (`uptimerl_line` under `uptimerl_line_sup`):** Each accepted connection is owned by a minimal `uptimerl_line` process that sits outside `uptimerl_session_sup` and holds only the socket plus a small non-chat snapshot (name, room, theme, display flags, journal handle, and invitation id). If the paired `uptimerl_session` process or `uptimerl_session_sup` crashes abnormally while the player is in the world, the line keeps the TCP/TLS socket open, starts a fresh session (bounded to 5 restarts in 30 seconds), reattaches its invitation seat with `uptimerl_gate`, preserves per-address listener accounting, re-enters the player's room, prints a short Loom recovery notice, and counts the restart in the chronicle. Sessions also monitor their line process so an abnormal line crash cleans up the session immediately without leaving orphans while keeping any TLS resume token valid. Deliberate exits (`quit`, host `kick`, invitation `revoke`, `place_taken`, idle timeout, login timeout, or client disconnect) stop the line normally and never restart it.
- **One-time TLS resume across node restarts (`uptimerl_resume` + `pqtelnet.escript`):** On `secure` and `remote` profiles, the server issues a 128-bit one-time resume token over TLS (carried in Telnet private subnegotiation `IAC SB 200`, never printed or logged) and stores only its SHA-256 hash plus non-chat session metadata. With `persist_dir` enabled, hashed tokens are written atomically to `uptimerl_resume.dat` (`0600`) with a bounded TTL (`resume_ttl_s`, default 300s). On an unexpected disconnect (such as a node restart), `pqtelnet.escript` reconnects with the same strict certificate verification, `x25519mlkem768` key exchange, and `--auth-policy`, fails closed immediately if TLS verification alerts occur, sends `resume-session <token>`, and lands the player back in their room with a freshly rotated token. Tokens are single-use, revoked immediately on `quit`, `kick`, or invitation `revoke` (even while disconnected), and always refused on plaintext `retro` connections. Pass `--no-resume` to disable automatic reconnect or `--resume-timeout SEC` to adjust the reconnect window.
- **Listening socket adoption (`LISTEN_FDS`):** On startup, `uptimerl_transport` checks `LISTEN_PID` and `LISTEN_FDS` and adopts descriptor `3` via standard OTP `{fd, 3}` (on both IPv4 and IPv6) when started under systemd socket activation so incoming connections queue in the kernel across a node restart. Adopting already-accepted raw Telnet descriptors via systemd `FDSTORE=1` requires low-level Unix domain socket SCM_RIGHTS (`socket` module), which remains intentionally out of scope unless the static auditor's pure-OTP boundary is explicitly relaxed.

[`deploy/check.sh`](../deploy/check.sh) installs the service or container on a disposable machine, has two players meet, replaces it, removes it and checks that nothing is left. CI runs both on every change. A local container run on 2026-12-21 measured 139 MB of memory and 0.8% of one core with one quiet player, and sent 2 KB of text for a short visit. That is a starting point for sizing, not a capacity test.

`uptimerl_survival_SUITE` runs a fault-survival campaign in Common Test on every change: it connects players on the `retro` profile, injects faults across core services, supervisors, rooms, mobs, a single session, a law fault after probation, and restart-budget exhaustion, prints `survived N of M`, and fails CI if any class listed in `apps/uptimerl/test/survival_ratchet.config` drops.

### Changing a private trust anchor (including ECDSA to ML-DSA-87 rollover)

For a planned change with both authorities still trusted (including migrating a local or private CA from classical ECDSA P-256 to post-quantum ML-DSA-87), rehearse the transition on a test world first. Use separate PEM files for each step so clients open the intended trust set, and keep `tls_auth_policy` at `any` until every client trusts the new authority.

1. Generate the replacement identity in a staging directory (for ML-DSA-87: `escript tools/identity.escript /path/to/new --pq`). Verify the new CA's printed `CA SHA-256` fingerprint through an independent trusted channel. Build a temporary overlap PEM bundle containing both public CA certificates (`uptimerl_identity:write_overlap_bundle(OldCa, NewCa, OverlapPem)`). Keep private keys on the server.
2. Check the current server with the overlap bundle and the expected hostname. A client trusting only the future CA, or requiring `--auth-policy pq_only`, must still refuse the old ECDSA server.
3. Install the replacement `server.pem` and `server-key.pem`, then run `uptimerl:reload_identity().` in the console. Check that existing players remain connected. Fresh connections with the overlap bundle and the new CA alone (including `--auth-policy pq_only` for ML-DSA-87) must work, and `pqtelnet.escript` reports both negotiated key exchange (`x25519mlkem768`) and verified peer certificate algorithm (`mldsa87`). The retired CA alone must fail.
4. If a client or operator issue requires rollback before retiring the overlap bundle, restore the previous `server.pem` and `server-key.pem` and call `uptimerl:reload_identity().` again. Connected sessions remain open, overlap and old-CA clients connect cleanly, and `pq_only` clients fail closed rather than downgrading.
5. Once all clients trust only the new CA, retire the overlap bundle. For ML-DSA-87 worlds, operators may then set `{tls_auth_policy, pq_only}` so the server refuses to start with a non-post-quantum certificate. Never extend trust in a suspected compromised CA with this overlap procedure.

`uptimerl_identity_SUITE` exercises classical rotation, strict `pq_only` downgrade refusal, expired certificate rejection, and full staged ECDSA-to-ML-DSA-87 rollover and rollback with persistent world state.

### Renewing a certificate

Replace both files, then run `uptimerl:reload_identity().` in the console. New connections use the new certificate and connected players are not affected.

### Moving from 0.4

The `transport` setting is gone. A config that still has it stops with a message, because guessing could weaken or expose a world. Remove it and pick a profile. `tcp` was `retro`, and `pq_tls` on loopback is now simply the default.

## Sysop shell commands

Use the shell of `rebar3 shell` or `bin/uptimerl console`. For a world started with `bin/uptimerl daemon`, run `bin/uptimerl attach` as the same user and press Ctrl-D to detach. There is no `remote_console`: releases start no node name, cookie or `epmd`, so the game port is the only socket.

```erlang
%% Operational dashboard (uptime, sessions, regions, laws, restarts)
uptimerl:status().

%% Reload a freshly compiled law_* module. It is tried first, and for a minute
%% its first failure brings the previous version back.
uptimerl:upgrade_law(law_gravity).

%% Compile and hot-load a built-in live law preset via pure OTP compile:forms/2
uptimerl:shift_law(law_gravity, low_g).
uptimerl:shift_law(law_weather, static_storm).
uptimerl:shift_law(law_combat, brutal).
uptimerl:shift_law(law_economy, scarcity).
uptimerl:shift_law(law_speech, cavern_echo).
uptimerl:shift_law(law_time, twilight).

%% Stop players from voting on laws, ending any open vote. true allows it again.
uptimerl:votes(false).

%% Trigger a real supervised mob or director crash to verify recovery and announcements
uptimerl:poke_crash(paradox_golem).
uptimerl:poke_crash(director).

%% Dynamically spawn a brand-new room under a running region supervisor and wire exits live
uptimerl:add_room(#{id => signal_alcove, region => switchyard, title => <<"The Signal Alcove">>,
    desc => <<"A newly welded brass alcove.">>, exits => #{}, coords => {0, -1, 0}}).
uptimerl:link_rooms(switchyard_gate, north, signal_alcove).

%% Inspect live BEAM VM telemetry and recent chronicle events
uptimerl:beam_stats().
uptimerl_chronicle:recent_events(10).
```

## Saving (off by default)

With `{persist_dir, "data"}`, the world remembers itself across restarts: noticeboard posts, marks, kept journals, and what makes it the same world. The files are readable only by the user who runs it. A restart still resets node uptime to `0s`.

**The world's memory** (`uptimerl_world.dat`) holds when the world began, how often and how long it was interrupted, the laws in force, whether the Whispering Valve was opened, the last 50 chronicle events and the restart totals. Chat, presence, invitations and unkept journals are never in it. Chronicle events do name players who did something the world remembers, such as posting a notice or defeating the dragon.

- It is written half a second after a change and replaced as a whole. A stop without warning can lose that half second, and the world says so when it returns. The length of the gap is then accurate to about half a minute.
- Laws are stored by name, and only presets that ship with the release are put back. A law nobody changed follows the release, so a newer version that ships is used. The file never contains code. A law you loaded from your own file, or a room you added in the console, is not remembered.
- A file that cannot be understood is renamed to `uptimerl_world.dat.damaged-...`, never changed again, and a new world begins. Look at it, restore a backup under the original name, or delete it.
- A file that cannot be opened, or that a newer release wrote, is left alone. The world starts, says that nothing will be remembered, and does not write over it.
- To begin a new world on purpose, stop the server and move the file away.

Stop the server before copying the directory as a backup.

**Marks** (`uptimerl_marks.dat`). A player can `leave` up to 80 characters in a room for whoever comes next. Each player has one mark in a room, a room holds five, and a mark is gone after a week. When a room is full the oldest gives way, but never in its first hour, so nobody can clear a room by coming back often. Without saving, marks live in memory. They end with the server, or earlier if its listener or invitations crash and restart. The file holds the words, the room, the time and when somebody last left, with no names. A `kick` removes what that player left on this connection, and with the same journal before, as long as the server has not restarted since. Marks that a guest without a journal left on an earlier visit stay, and a host can `erase <number>` any of them. In the console, `uptimerl_traces:erase(12)` or `uptimerl_traces:erase(all)` does the same. Settings: `mark_hours` (168), `mark_places` (5, and 0 switches marks off), `mark_wait_ms` (20000 between two marks), `mark_keep_s` (3600, how long a mark is safe from newer ones).

**Notices.** A connection can `post` three notices an hour, everyone on one invitation six, and all guests together twenty. Hosts have no limit. The board holds 100, and when it is full, whoever has the most up loses their oldest. The server knows who wrote what only until it restarts, or on a world without invitations until they reconnect. A host can `unpost <number>`, and in the console `uptimerl_chronicle:take_down(12)` does the same. A `kick` removes what that player posted on this visit.

**Journals.** Everyone starts as a guest, and a guest's progress is gone when they leave. A player who types `journal keep` gets a key, shown once. `resume <key>` at the name prompt brings the journal back, under any free name. Whoever has the key owns the journal. It also notes where the world was when they left, so it can tell them what changed. Only a hash of it is stored, so a lost key cannot be recovered. `journal forget` deletes the saved copy. Changes are written every ten seconds and when a player or the server stops, so a power cut can lose the last few seconds. A world keeps up to 1000 journals (`max_journals`). One invitation can make three for each person it admits, so a single code cannot use them all up.

**Journals from 0.4** belonged to whoever typed the name. They stay in the file and are ignored. To use them on a machine where you trust every user, set `{trust_local_names, true}`. The `remote` profile refuses that setting.

## Release upgrades

A running world can move to the next release with players connected. Put the package at `releases/<version>/uptimerl.tar.gz` inside a writable installation, or unpack it into a read-only directory when `RELDIR` keeps release bookkeeping in the state directory, then in the console:

```erlang
uptimerl:upgrade_release("0.10.0").
```

You can also pass an explicit unpacked release directory with `uptimerl:upgrade_release("0.10.0", "/opt/uptimerl-releases/0.10.0")`, or trigger the upgrade on a `foreground` service or container with `bin/uptimerl upgrade <version> [dir]` (which stages a request in `RELDIR` and sends `SIGHUP`).

It either succeeds or refuses with a reason and leaves the world as it was. It refuses when the release needs a restart, when there are no instructions from the running version, when any `.beam` file does not match its SHA-256 digest in `releases/<version>/beam.sha256`, or when a process still runs old code. Your config is carried over, and laws you changed live stay as they are. Calling it with the older version goes back, where the release supports that.

When `RELDIR` is set (as in the sample service and container), only OTP's small release bookkeeping (`RELEASES`, `start_erl.data`, and per-release metadata) lives in `RELDIR`; the program installation and unpacked release directories remain read-only. On restart, `bin/uptimerl` boots the permanent release recorded in `RELDIR`, loads external application code via `-boot_var UPTIMERL_LIB`, and refuses to start if `RELEASES`, `start_erl.data`, and `start.boot` disagree. If the base installation or container image is replaced with a newer release or newer Erlang runtime, `bin/uptimerl` prefers the newer image and refreshes `RELDIR`.

### Upgrading the service

The [sample unit](../deploy/uptimerl.service) keeps `ProtectSystem=strict` (no `ReadWritePaths` needed) and sets `RELDIR=/var/lib/uptimerl/releases` and `UPTIMERL_RELEASE_ROOT=/opt/uptimerl-releases`. After verifying the release archive:

```sh
sudo install -d -m 755 /opt/uptimerl-releases/<version>
sudo tar -xzf uptimerl-<version>-linux-x86_64.tar.gz -C /opt/uptimerl-releases/<version>
sudo chmod -R a-w /opt/uptimerl-releases/<version>
sudo -u uptimerl env UPTIMERL_HOME=/var/lib/uptimerl RELDIR=/var/lib/uptimerl/releases \
    UPTIMERL_PID="$(systemctl show -P MainPID uptimerl)" \
    /opt/uptimerl/bin/uptimerl upgrade <version>
```

Connected players stay connected and the uptime counter keeps counting. A subsequent `systemctl restart uptimerl` boots `<version>` from `/opt/uptimerl-releases/<version>`.

### Upgrading the container

Mount a read-only host directory at `/releases:ro` when starting the container (the image sets `RELDIR=/world/releases` and `UPTIMERL_RELEASE_ROOT=/releases`):

```sh
docker run -d --name world -v world:/world -v /srv/uptimerl-releases:/releases:ro \
  -p 127.0.0.1:4000:4000 --read-only --cap-drop ALL --security-opt no-new-privileges \
  --memory 512m --cpus 1 --pids-limit 256 uptimerl
```

To upgrade live without dropping connections, unpack the verified archive into `/srv/uptimerl-releases/<version>` on the host (read-only to the container), then run:

```sh
docker exec world /opt/uptimerl/bin/uptimerl upgrade <version>
```

Restarting the container boots `<version>` from `/releases/<version>`. Recreating the container from a newer image automatically boots the newer image's release.

- A new Erlang runtime always needs a restart.
- Moving from 0.9.0 to 0.10.0 adds the opt-in post-quantum SSH profile (`uptimerl_ssh`, `mlkem768x25519-sha256` on OTP 29.2.1), SSH terminal resize forwarding on `uptimerl_line`, and SSH identity and configuration support live via `soft_purge`. Going back restores 0.9.0 cleanly.
- Moving from 0.8.0 to 0.9.0 adds live upgrades from read-only program roots (`RELDIR`, `UPTIMERL_RELEASE_ROOT`, `beam.sha256` verification, and `SIGHUP`), socket-owning line processes (`uptimerl_line_sup` and `uptimerl_line`), one-time TLS resume across restarts (`uptimerl_resume`), and systemd `LISTEN_FDS` socket adoption live via `soft_purge`. Going back restores 0.8.0 cleanly.
- Moving from 0.7.2 to 0.8.0 adds opt-in ML-DSA-87 server identity and strict PQ auth policy, core-service restart survival (`uptimerl_keeper`), and the plain-OTP town director (`uptimerl_director`) live via `soft_purge`. Going back restores 0.7.2 cleanly.
- Moving from 0.7.1 to 0.7.2 adds the bounded `review` command live via `soft_purge` and `uptimerl_session:code_change/3`. Going back restores the 0.7.1 session state and behavior.
- Moving from 0.7.0 to 0.7.1 updates the invitation gate and law manager live. Going back restores the previous behavior.
- Moving from 0.6.0 to 0.7.0 works live, and back. The noticeboard keeps the notices it has.
- Moving from 0.5.0 to 0.6.0 works live, and back. If saving is on, what the world remembers starts with its present laws. Moving from 0.4.0 to 0.5.0 needs a restart.

CI upgrades each change to a made-up next release and back with two players connected, and checks that they keep the same process, connection and room. It also checks that every release upgrades the last published one the same way, or that its [notes](releases) name the restart it needs.

To make the package yourself, run `deploy/package.sh 0.6.0 out` on the operating system it is for. It builds the checked-out commit with upgrade instructions from the version you name.

### Verify a tested package before extraction

After a successful live upgrade and rollback on `main`, CI retains the tested Linux archive and checksum for seven days. A separate job attests both files after the container check passes. For release preparation, use that run's `tested-linux-x86_64` files unchanged. A local rebuild can produce different bytes. Pull requests and releases that skip the live test because they require a restart do not receive this attestation.

From a clean download directory, set `VERSION` to the version without the leading v and `COMMIT` to the full reviewed release commit. Check that the tag resolves to that commit. Use a trusted [GitHub CLI](https://cli.github.com/manual/gh_attestation_verify) before extracting or starting the release.

```bash
set -euo pipefail
archive="uptimerl-${VERSION:?set VERSION}-linux-x86_64.tar.gz"
for file in "$archive" "$archive.sha256"; do
    gh attestation verify "$file" --repo pueo-labs/uptimerl \
        --signer-workflow pueo-labs/uptimerl/.github/workflows/ci.yml \
        --source-ref refs/heads/main --source-digest "${COMMIT:?set COMMIT}" \
        --deny-self-hosted-runners
done
sha256sum -- "$archive" | cmp - "$archive.sha256"
```

Stop if any check fails. The signed source ref is the tested branch. Historical files, including the original 0.7.1 release, predate this check. A matching checksum alone does not establish build provenance.

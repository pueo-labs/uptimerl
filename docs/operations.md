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
| `ssh` | SSH, `mlkem768x25519-sha256` only | loopback unless you choose another | a host key made by `setup ssh` |

### First start

In a release:

```sh
bin/uptimerl setup        # once per machine
bin/uptimerl foreground
bin/uptimerl client       # in another terminal
```

In a checkout, `escript tools/identity.escript` is the setup step and `escript tools/client/pqtelnet.escript` is the client.

Setup writes three files to `data/identity`: the server certificate, its private key, and `ca.pem`, the trust anchor that clients check against. The anchor's own private key is thrown away, so nobody can use it to vouch for another server. Setup never replaces an existing identity. The certificate lasts two years. An identity made by 0.5.0 or earlier works with the bundled client, but some strict clients, such as Python 3.13 and later, refuse it. To replace it, move `data/identity` away, run `setup` again, then [reload it](#renewing-a-certificate).

For classic Telnet on the same machine, use `rebar3 shell --config config/retro.config`, or `UPTIMERL_CONFIG=etc/retro.config bin/uptimerl foreground` from the release directory. Then `telnet 127.0.0.1 4000`.

### What the encryption does and does not prove

- **Key exchange** is a hybrid of X25519 and ML-KEM-768, so recorded traffic stays private even if one of the two is broken later.
- **Server identity** is proven by the certificate, which uses ordinary ECDSA. That part is not post-quantum.
- **Player identity** is not proven by the connection. See journals below.

### Letting other machines join

Use `remote` with a certificate for the name players will type:

```erlang
{profile, remote},
{listen_ip, {192, 168, 1, 20}},
{tls_certfile, "/path/to/fullchain.pem"},
{tls_keyfile, "/path/to/privkey.pem"}
```

Players connect with `pqtelnet.escript world.example 4000`, plus `--ca FILE` if your certificate comes from a private authority. One address may hold 16 places (`max_per_address`) out of 128 (`max_sessions`), and a player who is idle for 30 minutes (`idle_ms`) gives theirs up. Everyone behind one home router shares an address, so raise the limit for a larger group in one place.

A remote world is always invite-only. On every start it writes a new host code to `data/host-invite.txt` (`host_invite_file`), and the host invites everyone else from inside the world. `uptimerl:invite(guest, 1, 24).` in the console does the same for one person and 24 hours. See [gatherings.md](gatherings.md).

### Playing with an ordinary SSH client

The `ssh` profile lets people join with the SSH client they already have. It takes the place of the TLS listener: there is still one socket, on loopback unless you choose an address. TLS stays the default.

```sh
bin/uptimerl setup ssh    # once. In a checkout: escript tools/identity.escript data/identity ssh
```

```erlang
{profile, ssh},
{listen_ip, {192, 168, 1, 20}}   % leave this out to stay on this machine
```

Setup creates `ssh_host_ed25519_key`, readable only by the user who runs the world, and prints its fingerprint. The world logs the same fingerprint on every start. Setup never replaces an existing key. To replace one, delete it and `ssh_host_ed25519_key.pub`, run setup again, and tell your players, because their clients will refuse the new key. With any address other than loopback, the invitations and limits of `remote` apply. Changing profile needs a restart.

Players connect with:

```sh
ssh -p 4000 guest@world.example
```

and press Enter at the prompt. There is no password, and nothing typed there is read. The user name is not used either, but without `guest@` most clients send the name of your local account. Lines piped into `ssh -T` work too, but `BatchMode=yes` cannot answer the prompt and is refused.

**Check the fingerprint.** On a first visit, an SSH client cannot know whether it reached the right server. It shows a fingerprint and asks. Someone between you and the world could answer instead, and would see everything typed, including an invitation or a journal key. So send the fingerprint with the invitation, by a route you trust. Better, send the line in `ssh_host_ed25519_key.pub`. Added to `~/.ssh/known_hosts` as `[world.example]:4000 ssh-ed25519 AAAA...`, it means the client never has to ask.

**Clients.** The only key exchange is the hybrid `mlkem768x25519-sha256`, with no fallback. OpenSSH has it [from 9.9, and prefers it from 10.0](https://www.openssh.org/pq.html). As with TLS, the host key itself is not post-quantum.

| Client | Result on 2026-12-21 |
|---|---|
| OpenSSH 10.2p1, Ubuntu 26.04 | works |
| OpenSSH 10.6p2, Alpine edge | works |
| OpenSSH 10.6p2, Git for Windows | works with `-T`; interactive use not tried |
| OpenSSH 9.5p2, included with Windows 11 | refused: `no matching key exchange method found` |
| macOS, PuTTY | not tested |

**SSH keys and journals.** With saving on, an SSH key can own a journal in place of a typed one. Connect as `journal` with the key you want to use:

```sh
ssh -p 4000 -i ~/.ssh/id_ed25519 -o IdentitiesOnly=yes journal@world.example
```

Type `journal keep` once. After that, connect the same way and type `resume` at the name prompt. The client signs with the private key and never sends it. Only the first key a client offers counts, which is why the command names one. Typed journal keys work as before.

**What your client reveals.** SSH clients offer your public keys to every server they connect to, without asking. A public key can identify you: GitHub, for example, publishes those of its users. For anyone who does not connect as `journal`, uptimerl ignores these offers and keeps nothing. It never logs keys or user names. If you keep a journal with a key, the world stores a hash of that key, so someone who has both the journal file and your public key can tell that you have a journal here. To offer no keys at all, add `-o PubkeyAuthentication=no`.

**Why TLS is still the default.** SSH asks more of the code that strangers can reach before they log in. It includes user authentication, channels, terminals, commands, file transfer and forwarding, and most of that is of no use to a game. uptimerl turns off commands, the Erlang shell, file transfer, other subsystems, forwarding and compression, and allows one channel per connection, one minute to log in and ten seconds to start playing. The remaining code still has to be right. In 2025, [CVE-2025-32433](https://nvd.nist.gov/vuln/detail/CVE-2025-32433) let anyone run code on servers using OTP's `ssh` without logging in. It is fixed in the versions this project supports. OTP's TLS has had security fixes too ([ssh](https://www.erlang.org/doc/apps/ssh/notes.html), [ssl](https://www.erlang.org/doc/apps/ssl/notes.html)), so keep Erlang up to date with either. TLS also checks the server's certificate without asking the player to compare anything. Choose `ssh` when joining without a download matters more. The `ssh` application is part of every release, but it is only started for this profile.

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
| A law is upgraded | kept | kept | kept | kept |
| The process, service or container restarts | lost, uptime starts at zero | lost | kept in the data directory or volume | kept only with `persist_dir`, and the interruption is counted |

[`deploy/check.sh`](../deploy/check.sh) installs the service or container on a disposable machine, has two players meet, replaces it, removes it and checks that nothing is left. CI runs both on every change. A local container run on 2026-12-21 measured 139 MB of memory and 0.8% of one core with one quiet player, and sent 2 KB of text for a short visit. That is a starting point for sizing, not a capacity test.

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

%% Trigger a real supervised mob crash to verify recovery and announcements
uptimerl:poke_crash(paradox_golem).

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
- Laws are stored by name, and only presets that ship with the release are put back. The file never contains code. A law you loaded from your own file, or a room you added in the console, is not remembered.
- A file that cannot be understood is renamed to `uptimerl_world.dat.damaged-...`, never changed again, and a new world begins. Look at it, restore a backup under the original name, or delete it.
- A file that cannot be opened, or that a newer release wrote, is left alone. The world starts, says that nothing will be remembered, and does not write over it.
- To begin a new world on purpose, stop the server and move the file away.

Stop the server before copying the directory as a backup.

**Marks** (`uptimerl_marks.dat`). A player can `leave` up to 80 characters in a room for whoever comes next. Each player has one mark in a room, a room holds five and the oldest gives way, and a mark is gone after a week. Without saving, marks live in memory and end with the server. The file holds the words, the room, the time and when somebody last left, with no names. A `kick` removes what that player left, as long as the server has not restarted since, and a host can `erase <number>`. In the console, `uptimerl_traces:erase(12)` or `uptimerl_traces:erase(all)` does the same. Settings: `mark_hours` (168), `mark_places` (5, and 0 switches marks off), `mark_wait_ms` (20000 between two marks).

**Journals.** Everyone starts as a guest, and a guest's progress is gone when they leave. A player who types `journal keep` gets a key, shown once. `resume <key>` at the name prompt brings the journal back, under any free name. Whoever has the key owns the journal. It also notes where the world was when they left, so it can tell them what changed. Only a hash of it is stored, so a lost key cannot be recovered. `journal forget` deletes the saved copy. Changes are written every ten seconds and when a player or the server stops, so a power cut can lose the last few seconds. A world keeps up to 1000 journals (`max_journals`).

**Journals from 0.4** belonged to whoever typed the name. They stay in the file and are ignored. To use them on a machine where you trust every user, set `{trust_local_names, true}`. A world open to other machines refuses that setting.

## Release upgrades

A running world can move to the next release with players connected. Put the package at `releases/<version>/uptimerl.tar.gz` inside the installation, then in the console:

```erlang
uptimerl:upgrade_release("0.6.0").
```

It either succeeds or refuses with a reason and leaves the world as it was. It refuses when the release needs a restart, when there are no instructions from the running version, or when a process still runs old code. Your config is carried over, and laws you changed live stay as they are. Calling it with the older version goes back, where the release supports that.

- The user running the world must be able to write to the installation, so this does not work with the sample service or the container. Both keep the program read-only, and replacing it ends connections.
- A new Erlang runtime always needs a restart.
- Moving from 0.4.0 to 0.5.0 needs a restart.

CI upgrades each change to a made-up next release and back with two players connected, and checks that they keep the same process, connection and room. It also checks that every release upgrades the last published one the same way, or that its [notes](releases) name the restart it needs.

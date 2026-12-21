# Operations and Deployment

## Default network safety

By default, uptimerl opens exactly one listening TCP socket bound to `{ip, {127,0,0,1}}` on port `4000`. It makes zero outbound connections, sends no telemetry, and runs no update checks.

### Quantum-resistant Telnet-over-TLS 1.3 (`tls` and `pq_tls`)

On Erlang/OTP 29, uptimerl natively supports **Post-Quantum Hybrid TLS 1.3 (`x25519mlkem768` = ML-KEM-768 + X25519)** using standard OTP `ssl`, `crypto`, and `public_key` applications only (still opening exactly one listening socket, still defaulting to `{127, 0, 0, 1}`).

Configure `transport` in `config/sys.config`:

```erlang
[
  {uptimerl, [
    {listen_ip, {127, 0, 0, 1}},
    {listen_port, 4000},
    {transport, tls},            %% tcp (default) | tls (PQ-preferred TLS 1.3) | pq_tls (strict x25519mlkem768 only)
    %% Optional operator certificates (if omitted, pure-Erlang ECDSA P-256 self-signed cert is generated via OTP public_key):
    %% {tls_certfile, "/path/to/fullchain.pem"},
    %% {tls_keyfile, "/path/to/privkey.pem"},
    {persist_dir, undefined}
  ]}
].
```

Connect using the included pure-Erlang quantum-resistant telnet client (or `openssl s_client` / Mudlet / TinTin++ with TLS):

```sh
escript tools/client/pqtelnet.escript 127.0.0.1 4000 --pq-only
```

Inside the game, `status`, `who`, and `hud on` show the live negotiated link (`TLSv1.3 | x25519mlkem768 (post-quantum hybrid) | aes_256_gcm` when the host's OpenSSL provides ML-KEM 3.5+, or `TLSv1.3 | x25519` on older OpenSSL 3.0 hosts). In strict `{transport, pq_tls}` mode, startup fails closed with `{pq_groups_unavailable, ...}` if the host OpenSSL lacks ML-KEM rather than silently downgrading to classical key exchange.

### Optional LAN or internet binding

Classic `{transport, tcp}` telnet is a **cleartext protocol** by design. Anyone on the same network path can read everything typed or received on a non-loopback TCP telnet connection.

If you explicitly opt in to exposing uptimerl beyond loopback, prefer `{transport, tls}` (or `{transport, pq_tls}`) with operator-supplied `tls_certfile` and `tls_keyfile`, or terminate TLS outside the product with `stunnel`/`haproxy` while keeping `{listen_ip, {127, 0, 0, 1}}`.

## Sysop shell commands

Use the shell of `rebar3 shell` or `bin/uptimerl console`. For a world started with `bin/uptimerl daemon`, run `bin/uptimerl attach` as the same user and press Ctrl-D to detach. There is no `remote_console`: releases start no node name, cookie or `epmd`, so the game port is the only socket.

```erlang
%% Operational dashboard (uptime, sessions, regions, laws, restarts)
uptimerl:status().

%% Reload a freshly compiled law_* module safely (soft_purge gated)
uptimerl:upgrade_law(law_gravity).

%% Compile and hot-load a built-in live law preset via pure OTP compile:forms/2
uptimerl:shift_law(law_gravity, low_g).
uptimerl:shift_law(law_weather, static_storm).
uptimerl:shift_law(law_combat, brutal).
uptimerl:shift_law(law_economy, scarcity).
uptimerl:shift_law(law_speech, cavern_echo).
uptimerl:shift_law(law_time, twilight).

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

## Optional persistence (honest uptime)

By default, `persist_dir` is `undefined` (pure in-memory ETS). Setting `{persist_dir, "data"}` enables OTP `dets` snapshots in `data/` for community noticeboard posts and player journals.

Persistence never fakes node uptime: if the BEAM node stops and starts again, the uptime badge resets honestly to `0s`.

## Release upgrades

uptimerl ships with `relx` configuration in `rebar.config` and `apps/uptimerl/src/uptimerl.appup.src` using `soft_purge` exclusively (never `brutal_purge`). Stateful upgrades suspend rooms/mobs, invoke `code_change/3`, and resume without dropping connected telnet sessions.

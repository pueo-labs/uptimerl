# Operations and Deployment

## Default network safety

By default, uptimerl opens exactly one listening TCP socket bound to `{ip, {127,0,0,1}}` on port `4000`. It makes zero outbound connections, sends no telemetry, and runs no update checks.

### Optional LAN or internet binding

Telnet is a **cleartext protocol** by design. Anyone on the same network path can read everything typed or received on a non-loopback telnet connection.

If you explicitly opt in to exposing uptimerl beyond loopback, configure `listen_ip` and `listen_port` in `config/sys.config`:

```erlang
[
  {uptimerl, [
    {listen_ip, {127, 0, 0, 1}},
    {listen_port, 4000},
    {persist_dir, undefined}
  ]}
].
```

For remote access over untrusted networks, keep `{listen_ip, {127, 0, 0, 1}}` inside uptimerl and terminate TLS outside the product using a standard TCP TLS proxy such as `stunnel` or `haproxy`:

```ini
; Example external stunnel config (outside uptimerl)
[uptimerl-tls]
accept  = 0.0.0.0:4443
connect = 127.0.0.1:4000
cert    = /path/to/fullchain.pem
key     = /path/to/privkey.pem
```

Clients then connect with `openssl s_client -quiet -connect host:4443` or any TLS-capable MUD client, while uptimerl itself remains bound strictly to `127.0.0.1`.

## Sysop shell commands

Connect to a running node via `rebar3 shell` or `_build/default/rel/uptimerl/bin/uptimerl remote_console`:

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

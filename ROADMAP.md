# Roadmap

Small stages, in order, each with an exit criterion that can be run. This is a plan, not a promise. All stages follow the language rule in the [README](README.md).

**CI.** No workflow is committed at the docs stage. When CI arrives it runs on the owner's private self-hosted runners with user-space installs only (Erlang/OTP and rebar3 installed under the runner user, no root, no system packages).

## Stage 0: docs and research (this commit)

**Exit:** the owner has reviewed the docs.

## Stage 1: language-rule auditor

- The first code milestone: an escript, in Erlang, that fails the build if `apps/` contains anything other than `.erl`, `.hrl`, `.app.src` and documented config, if `rebar.config` declares any dependency, or if source calls `erlang:load_nif`, `open_port`, `os:cmd` or `code:purge`, or captures a `fun law_*` value. It also checks that the listener default is `{ip, {127,0,0,1}}`.
- rebar3 project skeleton, EUnit, Common Test, dialyzer and xref wired up.

**Exit:** the auditor passes on the tree and fails on four planted violations.

## Stage 2: one room, one telnet session (first playable)

- `gen_tcp` listener on `127.0.0.1:4000` with `{packet, line}`, telnet IAC negotiation bytes stripped and ignored ([RFC 854](https://www.rfc-editor.org/rfc/rfc854)), one session process per connection.
- Commands: `look`, `say`, `who`, `quit`, `uptime`.
- `quit` exits `normal`; Common Test proves the session is not restarted.

**Exit:** two telnet clients chat in one room; the CT suite passes; a connection from a non-loopback address is impossible with default settings (CT checks the socket's bound address).

## Stage 3: the world under supervision

- Rooms and mobs as supervised processes; crash announcements and the restart counter.
- Explicit restart intensity per region.

**Exit:** a CT test kills a mob 3 times; each restart is announced, the region survives, the counter reads 3.

## Stage 4: live laws

- `law_gravity`, `law_weather` and the `uptimerl:upgrade_law/1` command following [docs/law-upgrades.md](docs/law-upgrades.md).

**Exit:** a CT test performs three consecutive upgrades of the same law with players connected; no process dies; a planted lingering process makes the second upgrade refuse instead of kill.

## Stage 5: stateful upgrades

- `code_change/3` on rooms; a release with an appup that changes room state shape live.

**Exit:** a CT test upgrades the release with sessions connected and every session survives.

## Stage 6: agents welcome

- A short "how to play" text that an agent can read on connect (`help agents`), describing the plain-text grammar. No special endpoints.

**Exit:** a scripted text client (test harness, not product) plays through the tavern quest over telnet.

## Later

- Optional persistence of world state across host restarts, with the uptime badge resetting honestly.
- LAN and internet opt-in documentation with a TLS-terminating proxy recipe outside the product.

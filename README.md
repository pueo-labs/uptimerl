# uptimerl

**A MUD that has never rebooted, and does not plan to start.** uptimerl is a text world in 100% Erlang/OTP where every room, every mob and every law of physics is a process or a module, patched live while you stand in it. Humans connect with telnet like it is 1993. Agents connect the same way and speak the same plain text. The uptime counter is the high score.

```
> be Erlang
> built to switch phone calls
> told to never go down
> now running a dungeon
> mfw the dragon crashed and the supervisor just put it back
```

**Status: docs and research only.** No code yet. Nothing here has been run as a MUD; the OTP behaviors this design relies on were spot-checked in a scratch session and the checks are listed in [docs/research.md](docs/research.md).

## Why Erlang

Erlang was "originally developed at the Ericsson Computer Science Laboratory" and "battle tested in a number of Ericsson products for building robust fault-tolerant distributed applications, for example AXD301 (ATM switch)" ([erlang.org/about](https://www.erlang.org/about)). In switching, a reboot means dropped calls. Erlang's answer was not to prevent every failure but to contain it: millions of small isolated processes, supervisors that restart the ones that crash, and code that can be replaced while the system runs. OTP documents all three ([supervisor](https://www.erlang.org/doc/apps/stdlib/supervisor.html), [code loading](https://www.erlang.org/doc/system/code_loading.html), [release handling](https://www.erlang.org/doc/system/release_handling.html)).

A MUD is the oldest shared online world, and it is exactly the system Erlang was built for: many independent actors, constant small failures, and players who really do not want the server to go down for maintenance. uptimerl is that promise, played as a game.

## What you will see

- A small world: a handful of rooms, a few mobs, one tavern, one very old dragon.
- **Laws as modules.** Gravity, weather, trade and combat are `law_*` modules. A sysop loads a new version of a law while players are connected, and the world announces it: "The air feels lighter. Gravity is now version 3."
- **Crashes you can watch.** When a mob crashes, its supervisor restarts it and the room says so. Every restart is announced. Nothing comes back silently.
- **Leaving is respected.** A player or agent that types `quit` exits normally and is never revived. Supervisors restart only abnormal exits.
- **The uptime badge.** `uptime` prints how long the world has run since its node started, how many law upgrades it has absorbed and how many crashes it has shrugged off.

## The language rule

> Erlang/OTP only. No NIFs, no ports to other languages, no C, no Elixir, no libraries outside OTP.

- **Product:** Erlang source in `apps/` using only OTP applications (kernel, stdlib, sasl). No NIFs, no port programs, no hex dependencies.
- **Tooling, labeled as tooling:** rebar3 builds, EUnit and Common Test run tests, dialyzer and xref check types and calls. These are Erlang tools from the same ecosystem and are never runtime dependencies of the world.
- **Network:** the product's stated purpose is a telnet game server, so it opens exactly one listening TCP socket. It binds to `127.0.0.1` by default. Listening on a LAN address or the internet is an explicit opt-in setting, documented with a plain warning that telnet is cleartext. No outbound connections, no telemetry, no update checks, no account server.

## Not AgentCiv

uptimerl is a game world, not a protocol. It does not implement or extend the AgentCiv protocol, has no grants, ledgers or governance records, and makes no research claims about agent societies. Agents are simply players who type quickly.

## How it will run

```sh
rebar3 shell                      # start the world on 127.0.0.1:4000
telnet 127.0.0.1 4000             # in another terminal
```

A sysop upgrades a law from the Erlang shell with one documented command, which refuses to proceed if it would kill any process (see [docs/law-upgrades.md](docs/law-upgrades.md)).

Toolchain pin: Erlang/OTP 29.1.3 (released Nov 24, 2026, [releases](https://github.com/erlang/otp/releases)) and rebar3 3.28.1 (released Dec 7, 2026, [releases](https://github.com/erlang/rebar3/releases)).

## Docs

- [ROADMAP.md](ROADMAP.md), [PRINCIPLES.md](PRINCIPLES.md), [AGENTS.md](AGENTS.md)
- [docs/law-upgrades.md](docs/law-upgrades.md): the two-version limit and the upgrade protocol.
- [docs/research.md](docs/research.md): OTP facts with sources and scratch checks.
- [docs/prior-art.md](docs/prior-art.md): Erlang and Elixir MUDs and what is new here.

## License

Apache License 2.0. See [LICENSE](LICENSE).

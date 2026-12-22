# uptimerl

**A MUD that has never rebooted, and does not plan to start.** uptimerl is a text world in 100% Erlang/OTP where every region is a supervisor, every room is a `gen_server`, every mob is a `gen_statem`, and every law of physics is a stateless module patched live while you stand in it. Humans and agents join the same way and type the same plain text, like it is 1993, over a connection that is verified and encrypted. The uptime counter is the high score.

```
> be Erlang
> built to switch phone calls
> told to never go down
> now running a dungeon
> mfw the dragon crashed and the supervisor just put it back
```

## Live terminal previews

Captured from live local sessions (optional P1 green or P3 amber phosphor palettes; `theme plain` emits zero ANSI escape sequences):

![uptimerl P1 green phosphor session showing Process Sight, live Paradox Golem supervisor reconstruction, and live law_gravity v2 hot upgrade](docs/assets/terminal-green.svg)

![uptimerl P3 amber phosphor session showing the Uptime Badge and live room topology minimap](docs/assets/terminal-amber.svg)

## Why Erlang

Erlang was "originally developed at the Ericsson Computer Science Laboratory" and "battle tested in a number of Ericsson products for building robust fault-tolerant distributed applications, for example AXD301 (ATM switch)" ([erlang.org/about](https://www.erlang.org/about)). In switching, a reboot means dropped calls. Erlang's answer was not to prevent every failure but to contain it: millions of small isolated processes, supervisors that restart the ones that crash, and code that can be replaced while the system runs. OTP documents all three ([supervisor](https://www.erlang.org/doc/apps/stdlib/supervisor.html), [code loading](https://www.erlang.org/doc/system/code_loading.html), [release handling](https://www.erlang.org/doc/system/release_handling.html)).

A MUD is the oldest shared online world, and it is exactly the system Erlang was built for: many independent actors, constant small failures, and players who really do not want the server to go down for maintenance. uptimerl is that promise, played as a game.

## What makes it special

- **Verified and encrypted by default:** the server proves its identity and uses TLS 1.3 with a hybrid post-quantum key exchange (`x25519mlkem768`), from OTP's own `ssl` application. If that is not possible the world does not start. Classic unencrypted Telnet is one config file away, for this machine only. An opt-in profile lets people join with [a recent OpenSSH client](docs/operations.md#playing-with-an-ordinary-ssh-client) instead.
- **Your name is not your password:** everyone starts as a guest. If the operator turns on saving, `journal keep` gives you a private key that brings your progress back under any name.
- **Gather with people you invite:** a world open to other machines is always invite-only. Hosts hand out codes and can withdraw them, and anyone can mute or report. Talk is never written to disk or logs. See [hosting a gathering](docs/gatherings.md).
- **The Kiln and the Loom:** a handcrafted 12-room world (plus a 13th hidden room, *The Loom Sanctum*, spawned dynamically under live supervision when the Whispering Valve is turned) across 3 supervised regions (The Switchyard, The Foundry Quarter, and The Cinder Vaults), each with its own restart intensity and blast radius.
- **Six live laws as hot-loaded modules:** `law_gravity`, `law_weather`, `law_combat`, `law_economy`, `law_speech`, and `law_time`. A sysop patches any law live (`uptimerl:upgrade_law/1` or `uptimerl:shift_law/2`), or a Keeper of the Loom bearing the Signet of Uptime attunes laws directly from the Law Hall (`attune <law> <preset>`), and every room announces it: "The air feels lighter. Gravity is now version 2 (low_g)." A law that breaks its promises is refused before it loads, and one that fails in its first minute gives way to the version before it.
- **Safe upgrades that refuse rather than kill:** upgrades enforce `code:soft_purge/1` and never call `code:purge/1`. If any process lingers in old code, the upgrade refuses safely and lists the lingering PIDs.
- **Whole releases, live:** `uptimerl:upgrade_release("0.6.0")` moves a running installation to the next release while people play, or refuses and changes nothing. CI does it on every change, forwards and back, with two players connected.
- **Dynamic world expansion and perpetual replenishment:** `uptimerl:add_room/1` and `uptimerl:link_rooms/3` spawn new supervised room processes live; rooms automatically replenish missing seed items on world ticks so a never-rebooting server never runs dry for new travelers.
- **Crashes you can watch:** every abnormal exit of a room or mob is monitored, counted, and announced in-world with an incarnation number (`#2`, `#3`, ...). Even if a room crashes underneath players, its restarted process seamlessly re-attaches live players and mobs.
- **Process Sight (`loom`), BEAM Observatory (`beam`), and Hall of Keepers (`hall`):** inspect live OTP supervision trees, real Erlang PIDs, incarnations, queue depth, OTP/ERTS release, scheduler count, memory breakdown, reductions, GC cycles, and the world's reconstruction ledger.
- **Rich lore, tactical combat, co-op, crafting, and deeds:** deep `ask <mob> <topic>` OTP folklore, 3 readable Law Hall archive volumes (`library`, `read volume 1..3`), interactive fixtures in every room, tactical `feint` and `brace` against Vaelith's telegraphed phosphor breath, living world micro-events, workbench crafting (`recipes`, `craft`), gear `compare`, private `tell`/`reply`, `follow`/`unfollow`, player-to-player `give`, explorer `notes`, context-aware `hint`, and persistent `deeds`.
- **Modern UX over a classic line protocol:** RFC 854 + RFC 1073 (NAWS) dynamic terminal sizing + RFC 1091 (TTYPE) terminal detection, boxed CRT cards, toggleable phosphor `hud on|off`, auto-brief travel (`brief on|off`), P1 green / P3 amber phosphor palettes plus pure plain text (`theme plain|green|amber`), `mode compact`, live 2D ASCII minimap (`map`, `map world`), command chaining (`;`), custom aliases, command history (`!!`), and edit-distance typo suggestions.
- **See it break in your first minutes:** a newcomer's first `hint` leads to one real crash and repair, explained as it happens, in four lines of typing including your name.
- **Playable by ear:** `mode reader` replaces every drawing with short sentences for screen readers, and turns on by itself when a client asks.
- **Leaving is respected:** sessions are `transient` and exit `normal` on `quit`. Supervisors restart only abnormal exits.
- **One protocol for humans and agents:** no agent API, no side channel. Type `help agents` inside the game for the complete plain-text grammar.
- **Laws by agreement:** in the Law Hall, `propose gravity low_g` shows what would differ, and the people in the room decide with `vote yes` or `vote no`. No record is kept of who voted for what.
- **Traces of others:** `leave <a few words>` marks a room for whoever comes next, without a name. Return with a kept journal and the world says in up to five lines what changed while you were away, or nothing if nothing did.
- **The uptime badge:** `uptime` and `chronicle` report exact BEAM node uptime, law upgrades absorbed, crashes shrugged off, and recent world events.
- **The same world after a restart:** machines do stop. With saving on, laws, opened passages, notices, history and totals come back, uptime honestly starts at zero, and the world counts the interruption: "The Loom was dark for 4 minutes. Interruption 3 since this world began."

## The language rule

> Erlang/OTP only. No NIFs, no ports to other languages, no C, no Elixir, no libraries outside OTP.

- **Product:** Erlang source in `apps/` using only OTP standard applications (`kernel`, `stdlib`, `sasl`, `compiler`, `crypto`, `public_key`, `ssl`, `ssh`). No NIFs, no port programs, no `os:cmd`, no hex dependencies.
- **Tooling, labeled as tooling:** `rebar3` builds, EUnit and Common Test run tests, `dialyzer` and `xref` check types and calls, and `tools/audit/audit.escript` audits the source AST against the language rule.
- **Network:** opens exactly one listening TCP socket, on `127.0.0.1:4000` by default. Accepting other machines is an explicit choice that requires your own certificate or SSH host key ([docs/operations.md](docs/operations.md)). No outbound connections, no telemetry, no update checks, no account server.

## Not AgentCiv

uptimerl is a game world, not a protocol. It does not implement or extend the AgentCiv protocol, has no grants, ledgers or governance records, and makes no research claims about agent societies. Agents are simply players who type quickly.

## Running and verifying

```sh
rebar3 compile
escript tools/identity.escript            # once: make this machine's server identity
rebar3 shell                              # start the world on 127.0.0.1:4000
escript tools/client/pqtelnet.escript     # join it from another terminal
```

Prefer real Telnet? `rebar3 shell --config config/retro.config`, then `telnet 127.0.0.1 4000`. That connection is not encrypted and works only on the same machine.

An assembled release (`rebar3 release`) brings its own Erlang runtime and has the same steps built in: `bin/uptimerl setup`, `foreground` and `client`.

To keep a world running, use the sample service unit or the container ([docs/operations.md](docs/operations.md#running-it-as-a-service)).

From the Erlang shell while players are connected:

```erlang
uptimerl:status().                        %% live uptime, sessions, regions, laws, restarts
uptimerl:shift_law(law_gravity, low_g).   %% compile and hot-load a new gravity law live
uptimerl:upgrade_law(law_weather).        %% reload a freshly compiled law module safely
uptimerl:poke_crash(paradox_golem).       %% trigger a real supervised reconstruction
```

Verification suite:

```sh
escript tools/audit/audit.escript
rebar3 compile
rebar3 eunit
rebar3 ct
rebar3 dialyzer
rebar3 xref
```

Toolchain pin: Erlang/OTP 29.2.1 (released Dec 21, 2026, [releases](https://github.com/erlang/otp/releases)) and rebar3 3.28.1 (released Dec 7, 2026, [releases](https://github.com/erlang/rebar3/releases)).

## Docs

- [ROADMAP.md](ROADMAP.md): wave-by-wave build plan with runnable exit criteria.
- [PRINCIPLES.md](PRINCIPLES.md): project goals and non-goals.
- [AGENTS.md](AGENTS.md): repository gates and working agreements.
- [docs/architecture.md](docs/architecture.md): supervision tree, visible restarts, law upgrades, and stateful `code_change/3`.
- [docs/world-design.md](docs/world-design.md): The Kiln and the Loom (regions, rooms, mobs, laws, items, quests).
- [docs/protocol-and-ux.md](docs/protocol-and-ux.md): Telnet RFC 854/1073, phosphor themes, ergonomics, and agent grammar.
- [docs/gatherings.md](docs/gatherings.md): inviting people, moderation, and what is kept.
- [docs/law-upgrades.md](docs/law-upgrades.md): the two-version limit and the zero-kill upgrade protocol.
- [docs/research.md](docs/research.md): OTP 29.2.1 facts, RFC notes, and verification details.
- [docs/prior-art.md](docs/prior-art.md): Erlang and Elixir MUDs and what is new here.

## License

Apache License 2.0. See [LICENSE](LICENSE).

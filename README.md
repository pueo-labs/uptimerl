# uptimerl

**A town that is not allowed to close, in 100% Erlang/OTP.** It is a multiplayer text world where every room is a process, every creature is a process, and the laws of physics are modules that get replaced while you stand in them. When something breaks, a supervisor throws it out and starts a new one, in front of you, with a number on it. The uptime counter is the high score. No dependencies.

```
> be telephone exchange
> told never to stop
> phones go away
> nobody comes back to tell exchange
> there is a town inside it now
> dragon crashes
> mfw the supervisor just put her back
```

## Who lives there

| | |
|---|---|
| **Mara** runs the tavern. | She has worked every shift since the node came up, because there has only been one. She owns a CLOSED sign, still in its wrapper. |
| **Wren** keeps the archive. | She has recorded every crash in the town's history and seen none of them. She was writing down the one before. |
| **Vex** builds things. | The golem is not broken. |
| **The Paradox Golem** divides by zero. | It has a really good feeling about this one. |
| **The Brass Automaton** keeps order. | Its beat is two rooms long. It is looking for a crime and would settle for litter. |
| **Vaelith** is a dragon. | People come down to fight her, and some of them win, and she is back before they have finished the pose. Nobody asks how she is. |

They remember you, until they crash. Then they really have never met you, because that is a new process.

```
> poke golem
You poke the Paradox Golem. 'FINALLY,' it says. 'ONE DIVIDED BY ZERO. EASY. IT IS'
A seam of phosphor static tears the air! Paradox Golem shatters and is
reconstructed by the Loom [incarnation #2, restarts: 1].
'HELLO,' says the Paradox Golem. 'I AM NEW. I HAVE A GOOD FEELING ABOUT TODAY.'
```

That is a real `badarith`, a real supervisor and a real new pid. Nothing here pretends to crash. Somewhere in town there is also an off switch, and it works.

## Come in

```sh
rebar3 compile
escript tools/identity.escript            # once: make this machine's server identity
rebar3 shell                              # start the world on 127.0.0.1:4000
escript tools/client/pqtelnet.escript     # join it from another terminal
```

Then type `hint`. Four lines of typing, counting your name, get you to something that breaks and is rebuilt.

Prefer real Telnet? `rebar3 shell --config config/retro.config`, then `telnet 127.0.0.1 4000`. **Plaintext, local guests only.** Never forward this port or type secrets. For network play use the verified TLS client above.

Needs Erlang/OTP 29.2.1 ([releases](https://github.com/erlang/otp/releases)) and rebar3 3.28.1 ([releases](https://github.com/erlang/rebar3/releases)). Or take a [release](https://github.com/pueo-labs/uptimerl/releases), which brings its own Erlang and has the same steps built in: `bin/uptimerl setup`, `foreground` and `client`. To keep a world running, use the sample service unit or the container ([docs/operations.md](docs/operations.md#running-it-as-a-service)).

![A session in green phosphor: the golem crashes and returns, and gravity changes while players are connected](docs/assets/terminal-green.svg)

## Change the rules while people play

From the Erlang shell, with players connected:

```erlang
uptimerl:shift_law(law_gravity, low_g).   %% "Everyone is two inches off the floor and pretending not to be."
uptimerl:poke_crash(vaelith).             %% crash anybody
uptimerl:status().                        %% uptime, sessions, laws, restarts
```

Players can do it too. In the Law Hall, `propose gravity low_g` shows what would differ and the people in the room vote.

- **Refuses rather than kills.** An upgrade never removes code that a process is still running. It names the process and stops.
- **Laws on probation.** A law that breaks its promises is refused before it loads. The first failure can restore the previous version even after the first minute.
- **Whole releases, live.** `uptimerl:upgrade_release("0.10.0")` moves a running installation to the next release while people play, or changes nothing. CI does it on every change, there and back, with two players connected.
- **The same world after a restart.** Machines do stop. With saving on, laws, notices and history return, uptime honestly starts at zero, and the world counts the interruption.

## Why Erlang

Erlang was "originally developed at the Ericsson Computer Science Laboratory" and "battle tested in a number of Ericsson products for building robust fault-tolerant distributed applications, for example AXD301 (ATM switch)" ([erlang.org/about](https://www.erlang.org/about)). In switching, a reboot means dropped calls. Erlang's answer was not to prevent every failure but to contain it: small isolated processes, [supervisors](https://www.erlang.org/doc/apps/stdlib/supervisor.html) that restart the ones that crash, and [code that can be replaced](https://www.erlang.org/doc/system/code_loading.html) while the system runs.

A MUD needs the same things: many independent actors, constant small failures, and people who do not want the server to go down for maintenance. So the story is not laid over the engine. It is the engine, described by the people who have to live in it. [How the world is written](docs/world-design.md)

## What else is in here

**For players**

- 12 rooms, and a 13th that does not exist until somebody turns a valve. Three quests, a dragon with three endings, crafting, fights with `feint` and `brace`, a noticeboard with opinions, and three books.
- `hint` always says what to do next and the way there.
- `leave <a few words>` marks a room for whoever comes next. Return with a kept journal and the world says what changed.
- `loom` and `beam` show the real processes, pids and memory under the town.
- `mode reader` replaces every drawing with short sentences for screen readers. Green, amber or plain text, a map, a status bar, aliases and command history.
- `quit` means quit. Nothing asks you to stay.

**For whoever runs it**

- **Verified and encrypted by default:** TLS 1.3 with a hybrid post-quantum key exchange (`x25519mlkem768`) from OTP's own `ssl`. The secure profiles refuse to start without it. The generated certificate uses classical ECDSA. See [what the connection protects](docs/operations.md#what-the-encryption-does-and-does-not-prove).
- **Your name is not your password:** everyone starts as a guest. If the operator turns on saving, `journal keep` gives a private key that brings your progress back.
- **Invite only beyond this machine:** hosts hand out codes and can withdraw them, and anyone can mute or report. Talk is never written to disk or logs. [Hosting a gathering](docs/gatherings.md)
- **One protocol for people and agents:** the same connection and the same plain text. `help agents` has the whole grammar.

![A session in amber phosphor: the uptime badge, the map and the runtime observatory](docs/assets/terminal-amber.svg)

## The language rule

> Erlang/OTP only. No NIFs, no ports to other languages, no C, no Elixir, no libraries outside OTP.

- **Product:** Erlang source in `apps/` using only OTP standard applications (`kernel`, `stdlib`, `sasl`, `compiler`, `crypto`, `public_key`, `ssl`, and `ssh` loaded on demand for the opt-in `ssh` profile). No NIFs, no port programs, no `os:cmd`, no hex dependencies.
- **Tooling, labeled as tooling:** `rebar3` builds, EUnit and Common Test run tests, `dialyzer` and `xref` check types and calls, and `tools/audit/audit.escript` audits the source AST against the language rule.
- **Network:** opens exactly one listening TCP socket, on `127.0.0.1:4000` by default. Accepting other machines is an explicit choice that requires your own certificate ([docs/operations.md](docs/operations.md)). No outbound connections, no telemetry, no update checks, no account server.

## Not AgentCiv

uptimerl is a game world, not a protocol. It does not implement or extend the AgentCiv protocol, has no grants, ledgers or governance records, and makes no research claims about agent societies. Agents are simply players who type quickly.

## Verifying

```sh
escript tools/audit/audit.escript
rebar3 compile
rebar3 eunit
rebar3 ct
rebar3 dialyzer
rebar3 xref
```

## Docs

- [ROADMAP.md](ROADMAP.md): wave-by-wave build plan with runnable exit criteria.
- [PRINCIPLES.md](PRINCIPLES.md): project goals and non-goals.
- [AGENTS.md](AGENTS.md): repository gates and working agreements.
- [docs/architecture.md](docs/architecture.md): supervision tree, visible restarts, law upgrades, and stateful `code_change/3`.
- [docs/world-design.md](docs/world-design.md): the story, who wants what, how it is written, and the map.
- [docs/protocol-and-ux.md](docs/protocol-and-ux.md): Telnet RFC 854/1073, phosphor themes, ergonomics, and agent grammar.
- [docs/gatherings.md](docs/gatherings.md): inviting people, moderation, and what is kept.
- [docs/law-upgrades.md](docs/law-upgrades.md): the two-version limit and the zero-kill upgrade protocol.
- [docs/research.md](docs/research.md): OTP 29.2.1 facts, RFC notes, and verification details.
- [docs/prior-art.md](docs/prior-art.md): Erlang and Elixir MUDs and what is new here.

## License

Apache License 2.0. See [LICENSE](LICENSE).

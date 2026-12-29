# Roadmap

Built in disciplined waves, each with runnable exit criteria. Every wave strictly follows the language rule in [README.md](README.md) and the repository gates in [AGENTS.md](AGENTS.md).

**CI.** Public repository CI runs on GitHub-hosted `ubuntu-26.04` runners (OpenSSL 3.5, so ML-KEM is really exercised) using checksum-verified user-space installs of Erlang/OTP 29.2.1 and rebar3 3.28.1 (`.github/workflows/ci.yml`), running the AST auditor, compile, EUnit, Common Test, xref, dialyzer, and release assembly on every push and PR.

## Wave 0: Docs, architecture, and world design

- Research OTP 29.1.3 code loading, supervision, `gen_statem`, `code_change/3`, RFC 854, and RFC 1073 (NAWS).
- Document the complete system in [docs/architecture.md](docs/architecture.md), [docs/world-design.md](docs/world-design.md), [docs/protocol-and-ux.md](docs/protocol-and-ux.md), [docs/law-upgrades.md](docs/law-upgrades.md), [docs/research.md](docs/research.md), and [docs/prior-art.md](docs/prior-art.md).

**Exit:** all design docs are consistent, clear, and aligned with [PRINCIPLES.md](PRINCIPLES.md).

## Wave 1: Project skeleton and AST language-rule auditor

- Set up `rebar.config`, `apps/uptimerl/src/uptimerl.app.src`, `config/sys.config`, and `config/vm.args` with zero dependencies.
- Build `tools/audit/audit.escript` in pure Erlang using `erl_scan`/`erl_parse` AST inspection to fail the build if:
  1. `apps/` contains unauthorized file types (anything outside `.erl`, `.hrl`, `.app.src`, `.appup.src`, and documented config).
  2. `rebar.config` declares any dependency (`deps` non-empty).
  3. Product source calls `erlang:load_nif`, `open_port`, `os:cmd`, or `code:purge`.
  4. Product source captures a `fun law_...` value.
  5. The listener default IP is not `{127,0,0,1}`.
- Wire up EUnit, Common Test, dialyzer, and xref.

**Exit:** the auditor passes on the repository tree and fails on all planted violations in automated tests; `rebar3 compile`, `eunit`, `ct`, `dialyzer`, and `xref` succeed.

## Wave 2: Telnet engine, phosphor UX, and first playable room

- Single `gen_tcp` listener bound to `{ip, {127,0,0,1}}` on port `4000` (configurable, loopback default).
- Incremental RFC 854 + RFC 1073 (NAWS) Telnet byte parser (`uptimerl_telnet`) stripping IAC negotiations cleanly and updating live terminal width/height.
- `transient` `uptimerl_session` processes under `uptimerl_session_sup`; `quit` exits `normal` and is never restarted.
- Phosphor renderer (`uptimerl_render`) supporting `theme plain`, `theme green`, `theme amber`, `mode standard`, `mode compact`, and NAWS-aware word wrapping.
- Modern command engine (`uptimerl_cmd`): short aliases, `;` chaining, command history (`history`, `!!`), custom player aliases (`alias`/`unalias`), and Levenshtein typo suggestions.
- Core commands: `look`, `say`, `emote`, `who`, `uptime`, `theme`, `mode`, `help`, `quit`.

**Exit:** two telnet clients chat in one room; `quit` exits `normal` and is proven not restarted; CT verifies the listening socket is bound to `{127,0,0,1}` and NAWS negotiation updates terminal width.

## Wave 3: The Kiln and the Loom under supervision

- `uptimerl_chronicle` tracking node uptime, global and per-region restart counters, incarnation counts, law upgrade ledger, event chronicle, and community noticeboard.
- `uptimerl_world_sup` supervising three isolated `uptimerl_region_sup` trees (`switchyard`, `foundry`, `cinder_vaults`) with explicit restart intensities.
- All 12 rooms of The Kiln and the Loom running as supervised `uptimerl_room` processes with exits, lighting, fixtures (`monolith`, `codex`, `bell`, `hearth`, `scales`, `parapet`, `plaque`), and noticeboard (`board`, `post`, `read`).
- Dynamic topology minimap (`map`) and Process Sight (`loom`) showing live PIDs, incarnations, queue depth, and law versions.
- Living `gen_statem` mobs (`mara`, `wren`, `vex`, `brass_automaton`, `paradox_golem`, `cinder_wisp`, `vaelith`) with patrols, dialogue, reactions, and watchable crash recovery (`poke golem` and `uptimerl:poke_crash/1`).

**Exit:** a CT test kills a mob 3 times; each restart is announced in-world with incrementing incarnation numbers, the region survives, and the chronicle restart counter reads 3.

## Wave 4: Six live laws, items, trade, combat, and zero-kill upgrades

- Six stateless `law_*` modules: `law_gravity`, `law_weather`, `law_combat`, `law_economy`, `law_speech`, `law_time`.
- `uptimerl_law_mgr` implementing `uptimerl:upgrade_law/1` and `uptimerl:shift_law/2` (pure OTP `compile:forms/2` + `code:load_binary/3`), strictly gating every upgrade on `code:soft_purge/1` and returning lingering PIDs instead of killing.
- `uptimerl_clock` driving world ticks via `law_time` and `law_weather`, burning lantern oil, moving patrolling mobs, and shifting ambient conditions.
- Full item, inventory, equipment, lighting (`light`/`extinguish`), parapet gravity drops (`drop <item> parapet`), scales (`weigh <item>`), shop trading (`list`/`buy`/`sell`), and live combat (`attack`/`flee`/`status`).

**Exit:** a CT test performs 3 consecutive upgrades of the same law with players connected (no process dies, announcements arrive, new physics take effect immediately), and proves a planted lingering process causes the upgrade to refuse safely with its PID instead of killing it.

## Wave 5: Stateful upgrades, quests, persistence, and agents welcome

- Versioned room, mob, and session state with `code_change/3` migrations (`1 <-> 2`) and `uptimerl.appup.src` using `soft_purge` only, plus `relx` release configuration.
- Complete 3-quest arc playable by humans and automated agents: *The Barkeep's Delivery* (Tavern Quest -> Harmonic Key), *Witness the Seam* (Uptime Scroll), and *The Furnace Crown* (defeat or appease Vaelith for the Signet of Uptime).
- Optional DETS snapshot persistence (`uptimerl_store`) for noticeboard posts and player journals across host restarts, while resetting the uptime badge honestly to zero on node boot.
- Complete `help agents` plain-text grammar inside the game.

**Exit:**
- A CT test runs a live stateful `code_change/3` migration on active rooms with telnet sessions connected; every session survives without dropping and sees the upgraded room state.
- A scripted telnet agent test client connects over raw TCP, reads `help agents`, completes the Tavern and Loom quests end-to-end, and exits cleanly with `quit`.

## Wave 6: Operational hardening and LAN/TLS recipe

- Full verification pass: `audit.escript`, `rebar3 compile`, `rebar3 eunit`, `rebar3 ct`, `rebar3 dialyzer`, `rebar3 xref`, and `rebar3 release`.
- Document optional LAN/internet binding with explicit cleartext warning and an external TLS-terminating proxy recipe ([docs/operations.md](docs/operations.md)).

## Wave 7: Dynamic world expansion, co-op social, crafting, and BEAM observatory (v0.2.0)

- Dynamic runtime room spawning (`uptimerl:add_room/1`, `uptimerl:link_rooms/3`) via `supervisor:start_child/2` under live region supervisors, plus the in-world Whispering Valve puzzle (`turn valve` in `sunken_cistern`) spawning the hidden 13th room (`loom_sanctum`).
- Live 2D spatial ASCII minimap (`map`) grouped by elevation and full world atlas (`map world`).
- BEAM Observatory (`beam`, `read observatory`) exposing live OTP/ERTS version, scheduler count, process counts, memory breakdown, reductions, and GC stats.
- Co-op social and trading: private `tell`/`reply`, automatic party movement (`follow`/`unfollow`), and player-to-player `give`.
- Tinker's Workbench crafting (`recipes`, `craft`), gear `compare`, persistent achievements (`deeds`), RFC 1091 TTYPE detection, and endgame Keeper of the Loom law attuning (`attune <law> <preset>` in `archive_hall`).
- Release `0.2.0` with a full `0.1.0 -> 0.2.0` `soft_purge`-only `.appup.src`.

**Exit:** all 11 EUnit tests and 13 Common Test suites pass locally and in CI on `ubuntu-latest`, with zero warnings from `audit.escript`, `compile`, `xref`, and `dialyzer`.

## Wave 8: Deep lore, tactical combat, replenishment, and chaos hardening (v0.3.0)

- Deep NPC topic folklore (`ask <mob> <topic>`), interactive lore for every fixture across all 13 rooms, and dynamic room ambience reacting to live `law_time`, `law_weather`, `law_gravity`, and `law_speech`.
- Perpetual world replenishment: rooms automatically restore missing seed items on world clock ticks so a never-rebooting server never runs dry for new players.
- Tactical boss combat: Vaelith's telegraphed `breathing` state, `feint <mob>` (+4 exposed bonus), `brace` (halves incoming damage and dragon breath), plus silent abnormal mob exits for punchier Loom reconstruction announcements.
- Context-aware `hint` onboarding, Hall of Keepers world ledger (`hall`), persisted custom aliases, and follow encumbrance checks.

## Wave 9: Quantum-resistant Telnet for 2026+ and best-of-all-time terminal UX (v0.4.0)

- Native Erlang/OTP 29 Post-Quantum Hybrid Telnet-over-TLS 1.3 (`uptimerl_transport`, `uptimerl_cert`) prioritizing **`x25519mlkem768`** (ML-KEM-768 + X25519), supporting `tcp` (default), `tls` (PQ-preferred TLS 1.3), and `pq_tls` (strict PQ-only TLS 1.3) on the single listening socket, with zero-setup pure-Erlang ECDSA P-256 certificates (`public_key`) or operator-supplied `certfile`/`keyfile`, plus `tools/client/pqtelnet.escript`.
- Boxed CRT welcome cards, toggleable phosphor HUD bar (`hud on|off`), auto-brief travel mode (`brief on|off`), 3 readable Law Hall archive volumes (`library`, `read volume 1..3`), persistent explorer notebooks (`note`, `notes`), enhanced `who` with transport security badges (`[PQ-TLS]` / `[TLS]` / `[TCP]`), and living world micro-events (`relay_chime`, `static_surge`, `dragon_rumble`).

**Exit:** 15 EUnit tests and 18 Common Test suites pass locally and in CI (proving live `x25519mlkem768` TLS 1.3 handshakes, strict refusal of classical-only clients in `pq_tls` mode, chaos resilience, tactical combat, replenishment, and full UX), with 0 warnings from `audit.escript`, `compile`, `xref`, and `dialyzer`.

## Wave 10: Shippable foundation

- Release starts with no node name, cookie or `epmd`, so the game port is its only socket. Upgrade instructions are included in the release. OTP 29.2.1.

**Exit:** CI starts the assembled release and finds one listener, on loopback.

## Wave 11: Correct through interruptions ([#2](https://github.com/pueo-labs/uptimerl/issues/2), [#3](https://github.com/pueo-labs/uptimerl/issues/3))

- One commit point for every room change, and a law ledger that reconciles with the code actually loaded.

**Exit:** tests interrupt moves and law upgrades at each step. Connections survive and nothing is recorded twice.

## Wave 12: Verified by default ([#1](https://github.com/pueo-labs/uptimerl/issues/1), [#6](https://github.com/pueo-labs/uptimerl/issues/6))

- `secure`, `retro` and `remote` profiles, a local trust setup step, a client that always verifies, and journals owned by a key instead of a name.

**Exit:** wrong names, unknown authorities, classical-only clients and plaintext are refused. A failed setup opens no listener. Two guests never see each other's data.

## Wave 13: Somewhere to gather ([#4](https://github.com/pueo-labs/uptimerl/issues/4), [#7](https://github.com/pueo-labs/uptimerl/issues/7), [#5](https://github.com/pueo-labs/uptimerl/issues/5))

- Done: `trian` previews a rule without changing it. Remote worlds are invite-only, with mute, report, kick and revoke, labelled player speech, and no talk in logs or files.
- Done: a sample service unit and a container, each installed, used, replaced and removed in CI.
- Done: four [simulated gatherings](docs/simulated-visits.md) over an encrypted, invite-only connection, with a hostile guest. They led to a plain warning after words that pose as the world.
- Not done: a gathering of real people.

**Exit:** a scripted person and agent join by invitation, talk, walk together and stay connected through a room restart. Uninvited, expired and withdrawn codes are refused.

## Wave 14: The promise, tested ([#12](https://github.com/pueo-labs/uptimerl/issues/12), [#10](https://github.com/pueo-labs/uptimerl/issues/10), [#13](https://github.com/pueo-labs/uptimerl/issues/13))

- Done: a running release moves to the next one, or refuses. Notes for every release either pass that check or name the restart.
- Done: a newcomer's first hints lead to a real restart, and `mode reader` speaks instead of drawing.
- Done: [simulated first visits](docs/simulated-visits.md) before and after each change, which led to shorter help and to hints that give the way from any room.
- Not done: watching a real newcomer, or someone who uses a screen reader.

**Exit:** two players keep their connection, process and room while the release under them is upgraded and rolled back.

## Wave 15: Outlives its machine and its mistakes ([#11](https://github.com/pueo-labs/uptimerl/issues/11), [#14](https://github.com/pueo-labs/uptimerl/issues/14))

- A law is tried before it loads and goes back by itself if it fails in its first minute.
- With saving on, the world keeps its age, laws, opened rooms and history over a restart, and counts every interruption.

**Exit:** a node is killed without warning and comes back as the same world. A law that crashes in use is replaced by the version before it, without ending a connection.

## Wave 16: Worth coming back to ([#16](https://github.com/pueo-labs/uptimerl/issues/16), [#17](https://github.com/pueo-labs/uptimerl/issues/17))

- The people in the Law Hall change a law together, after seeing what would differ. Nothing is kept about who voted.
- Visitors leave marks for whoever comes next, and a returning player hears what changed.

**Exit:** scripted players carry, reject and withdraw a proposal while the law manager and the vote itself are restarted. Two players who never meet find what the other left.

## Wave 17: Somebody lives here

- The residents want things and the engine gets in their way. What they say follows what a player did, and is forgotten when their process is replaced. The rules for writing them are in [docs/world-design.md](docs/world-design.md).
- The quest key is an off switch. Giving it back is the good ending, and turning it stops a real process and measures the gap.
- A live upgrade brings the new words to rooms and creatures that are already running.

**Exit:** a scripted player walks the whole story and hears the first line of everything. Twelve keys turned in a row do not wear out a region.

## Wave 18: One player cannot spoil it for the rest

- An independent security and bug review of the whole product, and a fix with a test for all ten things it found.
- The chronicle no longer waits for the disk. A slow or stuck one used to stop it, and with it every player. Saving a journal still waits, up to five seconds, for the one player it belongs to.
- Posting, dropping things, keeping journals and holding connections open have limits that leave room for everyone else. A host can take a notice down.
- A second review of those fixes found ways round some of them, which are closed too.

**Exit:** the new tests fail on the code before this wave and pass after it. Forty connections posting as fast as they can disconnect nobody.

## Where this goes next

At its core this is a place that keeps going while it breaks and changes around you, and lets you see why. More rooms would not make it much better. What is left are questions that code cannot settle:

| Question | What would answer it |
|---|---|
| Do people come back? | A small gathering at a named time, and an honest count of who arrived, how long joining took, and who returned. [How to host one](docs/gatherings.md) |
| Is reader mode pleasant to use? | Someone who uses a screen reader every day |
| Is setup costing us players? | Record where guests stop during the next gathering. Compare successful joins with failed attempts before taking on another network protocol. |

### Joining decision, December 2026

Keep the verified TLS client (`secure` / `remote`) as the default for network play. Classic Telnet (`retro`) remains an optional plaintext experience for local guests. Never forward its port or send credentials over it.

An opt-in `ssh` profile ([#15](https://github.com/pueo-labs/uptimerl/issues/15)) is now available in place of the TLS listener (one socket, `mlkem768x25519-sha256` only, no shell/exec/SFTP/forwarding, verified `known_hosts` setup on first use, privacy-preserving guest join without offering personal keys, live `soft_purge` upgrade/downgrade, and narrow AST audit allowlist limited to five server-side calls in `uptimerl_ssh.erl`). Default TLS profiles never start the `ssh` application. Platform verification is complete on Linux (OpenSSH 10.2p1 joins) and Windows 11 (bundled OpenSSH 9.5p2 refused cleanly at key exchange); macOS hardware client verification and real gathering feedback remain open under [#15](https://github.com/pueo-labs/uptimerl/issues/15). Track [server authentication](https://github.com/pueo-labs/uptimerl/issues/45) separately from the [existing hybrid key exchange](docs/operations.md#what-the-encryption-does-and-does-not-prove).

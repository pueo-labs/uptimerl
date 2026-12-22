# Architecture

uptimerl is a pure Erlang/OTP application where the runtime architecture and the game world are the same thing. Every region is a supervisor, every room is a `gen_server`, every living creature is a `gen_statem`, every player connection is a `transient` process, and every law of physics is a stateless module that can be hot-patched without dropping a single session.

## Supervision tree

```text
uptimerl_sup (rest_for_one, intensity=5, period=30), in this order:
|
+-- uptimerl_store        optional saving: notices, journals, the world's memory
+-- uptimerl_chronicle    uptime, totals, law ledger, history, noticeboard
+-- uptimerl_registry     names to processes (ETS), monitors, broadcasts
|
+-- uptimerl_world_sup (one_for_one, intensity=5, period=60)
|     +-- uptimerl_region_sup (switchyard, intensity=10, period=30)
|     |     +-- uptimerl_room (switchyard_gate, hearth_tavern, archive_hall, relay_tower)
|     |     +-- uptimerl_mob  (mara, wren)
|     +-- uptimerl_region_sup (foundry, intensity=8, period=30)
|     |     +-- uptimerl_room (clockwork_alley, tinker_workshop, market_arcade, sunken_cistern)
|     |     +-- uptimerl_mob  (vex, brass_automaton, paradox_golem)
|     +-- uptimerl_region_sup (cinder_vaults, intensity=6, period=30)
|           +-- uptimerl_room (ash_stair, obsidian_bridge, ember_antechamber, dragon_lair)
|           +-- uptimerl_mob  (cinder_wisp, vaelith)
|
+-- uptimerl_memory       not a process: puts remembered laws and passages back
+-- uptimerl_clock        world ticks, weather, events
+-- uptimerl_session_sup  one transient uptimerl_session for each player
+-- uptimerl_gate         invitations and reports, in memory only
+-- uptimerl_listener     the one listening socket and its acceptors
+-- uptimerl_traces       marks left in rooms, and when somebody last left
+-- uptimerl_vote         the one open proposal in the Law Hall, if any
+-- uptimerl_law_mgr      serialized law changes, probation, reconciliation
```

With `rest_for_one`, a crash restarts everything started after it. The law manager is last, so an interrupted law change never touches a player. The traces and the vote sit just before it: a vote in progress survives a law manager restart, and a crash in either never reaches a player.

## Region blast radius

Each region runs under its own `uptimerl_region_sup` with an explicit `{intensity, period}` restart budget:

- **Switchyard** (`intensity = 10, period = 30`): the safe entry hub, tavern, and law hall. High tolerance so visitors always have a stable anchor.
- **Foundry Quarter** (`intensity = 8, period = 30`): workshop, market, cistern, and the deliberately unstable Paradox Golem. A golem crash storm cannot affect the Switchyard or the Cinder Vaults.
- **Cinder Vaults** (`intensity = 6, period = 30`): boss and combat zone. Tighter fault isolation for endgame encounters.

Because `uptimerl_world_sup` uses `one_for_one`, even exhausting a single region's restart budget isolates the failure to that region while keeping the other regions, the listener, and all connected sessions alive.

## Visible restarts and incarnation tracking

Supervisors in OTP restart crashed children silently by default. uptimerl makes every restart visible in-world:

1. When a room or mob starts in `init/1`, it registers itself with `uptimerl_registry:register_entity/4`.
2. `uptimerl_registry` places an `erlang:monitor(process, Pid)` on the registered process and asks `uptimerl_chronicle` for the entity's incarnation number.
3. On initial node boot, every entity begins at incarnation `#1`.
4. When a room or mob crashes abnormally, its monitor delivers a `'DOWN'` message with a non-`normal` reason to `uptimerl_registry`, which records the pending crash in `uptimerl_chronicle`.
5. When the supervisor starts the replacement process, it registers under the same logical ID. `uptimerl_chronicle` increments the entity's incarnation counter (`#2`, `#3`, ...), increments the region and global restart counters, appends a chronicle entry, and broadcasts an in-world reconstruction announcement to the affected room (and region-wide for notable entities).

Nothing returns silently. Players standing in the Tinker's Workshop see the seam of phosphor static and watch the Paradox Golem reassemble at incarnation `#2`.

## Session lifecycle and leaving

- `uptimerl_listener` accepts incoming TCP connections on a single socket bound to `{ip, {127,0,0,1}}` by default.
- For each accepted socket, `uptimerl_listener` asks `uptimerl_session_sup` to start a child `uptimerl_session` and transfers socket ownership via `gen_tcp:controlling_process/2`.
- `uptimerl_session` uses `restart => transient`.
- Typing `quit` (or closing the TCP socket cleanly) leaves the current room, announces the departure, closes the socket, and returns `{stop, normal, State}`.
- Because the exit reason is `normal`, `uptimerl_session_sup` never restarts the session. Choice to leave is final.

## Law upgrade protocol

All world physics live in stateless `law_*` modules (`law_gravity`, `law_weather`, `law_combat`, `law_economy`, `law_speech`, `law_time`). Each law module exports:

- `vsn/0` returning a positive integer version number.
- `profile/0` returning an atom naming the active variant (for example `normal`, `low_g`, `heavy_g`).
- `describe/0` returning a short plain-text description of the active law.
- Pure domain functions (such as `law_gravity:fall_damage/2` or `law_combat:resolve_strike/4`).

Upgrades are coordinated through `uptimerl_law_mgr`:

1. **Refuse rather than kill.** Before loading new bytecode, `uptimerl_law_mgr` checks `code:soft_purge(Module)`. If `soft_purge/1` returns `false`, processes are lingering in old code. The manager scans `processes()` with `erlang:check_process_code(Pid, Module)` to identify the exact lingering PIDs and returns `{error, {lingering_processes, Pids}}`. It **never** calls `code:purge/1`.
2. **Two upgrade paths:**
   - `uptimerl:upgrade_law(Module)` reloads a freshly compiled `law_*.beam` from disk (after verifying `soft_purge/1`).
   - `uptimerl:shift_law(Module, Preset)` generates a fresh Erlang AST for `Module` with the next unused `vsn/0` and the selected preset behavior, compiles it in memory using standard OTP `compile:forms/2`, checks `code:soft_purge/1`, and loads it via `code:load_binary/3`.
3. **Tried first, undone once.** `uptimerl_law` runs every candidate under another module name against a list of promises, and refuses it if one is broken. For a minute after loading, the first call that crashes or breaks a promise brings the previous version back. The world therefore asks laws through `uptimerl_law:call/3`; the audit rejects direct calls to anything but a law's labels (`vsn`, `profile`, `describe`, `condition`). Details in [law-upgrades.md](law-upgrades.md#a-new-law-has-to-prove-itself).
4. **World notification.** On success, `uptimerl_law_mgr` logs the transition `(Module, OldVsn -> NewVsn, Profile)` in `uptimerl_chronicle`, notifies all rooms and mobs of the law shift, and broadcasts the in-world sensory announcement ("The air feels lighter. Gravity is now version 2 (low_g).").

## Stateful process upgrades (`code_change/3`)

Rooms (`uptimerl_room`), mobs (`uptimerl_mob`), and sessions (`uptimerl_session`) store their state in versioned maps carrying a `schema_vsn` integer:

- Version 1 room state holds `{schema_vsn => 1, id, region, title, desc, exits, items, players, mobs, fixtures, lit, tags}`.
- Version 2 room state adds structured `ambience` metadata and `visit_count`.
- `code_change/3` handles both upward (`1 -> 2`) and downward (`{down, _}`) migrations without dropping connected players or losing room contents.
- `uptimerl_upgrade` moves a running installation to another release through OTP's release handler, or refuses ([operations.md](operations.md#release-upgrades)). Upgrade instructions may use `soft_purge` only, never `brutal_purge`, and the auditor checks this.

## Concurrency, safety, and limits

- **No global world lock.** Rooms process commands independently in parallel. Movement between rooms uses a deterministic leave-then-enter protocol with monitor-backed cleanup if a session vanishes mid-step.
- **Input bounds.** Sessions enforce a maximum input line length (512 bytes) and a maximum chained command count per line (8 commands) so runaway clients or agents cannot flood mailboxes.
- **Private talk.** What players say travels as its own message, so it can be labelled and muted. `uptimerl_log` removes messages, state and arguments from crash reports before they reach a log.
- **Pure OTP storage.** ETS tables owned by `uptimerl_registry` and `uptimerl_chronicle` provide fast read concurrency for `who`, `map`, `uptime`, and `loom`. Optional disk persistence uses OTP `dets` in `data/` when enabled in `sys.config`, keeping noticeboard posts and player journals across host restarts while always resetting the node uptime clock honestly to zero. What makes it the same world (`uptimerl_memory`) is one checksummed file replaced as a whole. Starting and recovering are the same path: a step in the supervision tree, after the rooms and before the listener, puts laws and passages back.

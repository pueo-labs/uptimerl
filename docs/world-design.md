# World design: The Kiln and the Loom

A small world that never goes down beats a large one that does. This one is 12 connected rooms, one more that does not exist until somebody turns a valve, and seven residents. What they say lives in `uptimerl_story.erl`. The rooms and things are in `uptimerl_world_data.erl`.

## The story

They built a telephone exchange and told it never to stop. Then the phones went away, and nobody came back to tell it that it could. It is still on, and over the years a town has grown inside it.

Anything in the town that breaks is thrown out and replaced at once, with a new number and no memory. The residents treat this the way people treat a bad commute. **It is a workplace comedy about a place that is not allowed to close.**

Everyone wants one thing, and the way the world really works is what stops them:

| Who | Wants | But |
|---|---|---|
| **Mara**, barkeep | To close. One night. She has a sign, still in its wrapper. | Nothing here stops, and the door has no lock. |
| **Wren**, archivist | To see a crash. She has recorded every one. | She is always writing down the one before. |
| **Vex**, tinkerer | For the golem not to be broken | It divides by zero. |
| **The Paradox Golem** | To finish the sum. It has a good feeling about this one. | It is new every time, and thinks the number on its chest is its score. |
| **The Brass Automaton** | A crime | Its beat is two rooms long. |
| **The Cinder Wisp** | The last word | It is an argument about code that has been deleted. |
| **Vaelith**, dragon | For somebody to ask how she is | They bring swords. |

One thing leads to the next, always by *but* or *therefore* and never by *and then*:

1. Something under the tavern hums, **therefore** Mara cannot rest, **therefore** she sends you for the coil.
2. Vex only has one mold, **therefore** the coil becomes a key. It is stamped OFF. He says that is the maker.
3. The key turns off everything, **but** nobody has ever asked what it opens, **therefore** you walk the only off switch in the world past the one person who would have used it.
4. Vaelith leaves the lock where you can see it, because giving the key back only counts if you could have turned it. **Therefore** the town is still on.
5. **But** you can turn it. Her process really stops, her supervisor really starts another, and the world tells everyone how many milliseconds it was off.

Then everyone you walked past has an opinion.

## How it is written

- **Every joke is about something the engine really does.** The golem's number is its incarnation. The time the Kiln was off is measured. A resident who forgets you is a new process.
- **The residents are never in on it.** They mean every word. The player is the sane one.
- **Instructions survive the joke.** Whoever sends you somewhere says what to type, and `hint` stays plain.
- **The most particular true thing wins.** What you did last comes before what you did earlier, and that comes before a greeting. Lines move on as you come back and then settle.
- **Nothing is explained twice.** If a line needs a second one to be funny, cut the first.
- **Kind underneath.** Nobody is the butt of a joke for being who they are, and somebody always minds about the golem.
- **Rare.** A resident does something small about every three minutes, so nobody has to scroll past the scenery.

A line has to survive being read again by someone else on another day. If it only makes the writer laugh, it goes.

## Topology map

```text
                        [relay_tower] (up)
                              |
                              u/d
                              |
[hearth_tavern] --e/w-- [switchyard_gate] --e/w-- [archive_hall]
                              |
                             s/n
                              |
[tinker_workshop] -e/w- [clockwork_alley] --e/w-- [market_arcade]
                              |
                             d/u
                              |
                       [sunken_cistern]

                        (from market_arcade south)
                              |
                             s/n
                              |
                         [ash_stair]
                              |
                             d/u
                              |
                       [obsidian_bridge]
                              |
                             s/n
                              |
                      [ember_antechamber]
                              |
                             s/n
                              |
                        [dragon_lair]
```

## Regions and rooms

### Region 1: The Switchyard (`switchyard`)

High-stability entry hub (`intensity = 10, period = 30`). Safe from combat.

1. **`switchyard_gate` - The Brass Gate**
   - Spawn point for every new human and agent connection.
   - Fixtures: the **Uptime Monolith** (`examine monolith` displays live node uptime, law upgrades absorbed, and total reconstructions) and the **Switchyard Noticeboard** (`board`, `post`, `read <id>`).
   - Receives items dropped from the parapet of `relay_tower` above, damaged according to `law_gravity:fall_damage/2`.
2. **`hearth_tavern` - The Hearth and Relay Tavern**
   - Warm lantern-lit hall west of the Brass Gate.
   - Home of **Barkeep Mara** (`mara`).
   - Fixtures: **Tavern Bell** (`ring bell` chimes across the Switchyard), **Warm Hearth** (restores player vigor when resting).
3. **`archive_hall` - The Law Hall**
   - Quiet limestone gallery east of the Brass Gate lined with brass law tablets.
   - Home of **Archivist Wren** (`wren`).
   - Fixtures: **Codex Pedestals** (`read codex` lists every live `law_*` module, its version, and active profile).
4. **`relay_tower` - The Relay Tower**
   - Open-air copper watchtower above `switchyard_gate`.
   - Exposed directly to `law_weather` and `law_gravity`.
   - Special interaction: `drop <item> parapet` drops an item down to `switchyard_gate` and computes real fall impact via `law_gravity`.

### Region 2: The Foundry Quarter (`foundry`)

Bustling mechanical district (`intensity = 8, period = 30`).

5. **`clockwork_alley` - Clockwork Alley**
   - Cobblestone lane south of `switchyard_gate`, humming with steam conduits.
   - Patrolled by the **Brass Automaton** (`brass_automaton`).
6. **`tinker_workshop` - The Tinker's Workshop**
   - Cluttered bench-lined shop west of `clockwork_alley`.
   - Home of **Tinkerer Vex** (`vex`) and the famously unstable **Paradox Golem** (`paradox_golem`).
   - Special interaction: `poke golem` sends a paradox input to the golem, triggering a genuine runtime exception so players can witness supervised crash recovery live.
7. **`market_arcade` - The Amber Arcade**
   - Vaulted bazaar east of `clockwork_alley`, connecting south to the Cinder Vaults.
   - Prices fluctuate live with `law_economy`.
   - Fixtures: **Gravity Scales** (`weigh <item>` measures apparent weight under current `law_gravity`).
8. **`sunken_cistern` - The Sunken Cistern**
   - Flooded acoustic chamber beneath `clockwork_alley`.
   - Dark by default: players need a lit **Brass Lantern** (`light lantern`) to search clearly.
   - Acoustics governed by `law_speech` (speech echoes through the stone arches).
   - Holds the **Resonant Coil**, which hums.

### Region 3: The Cinder Vaults (`cinder_vaults`)

Deep subterranean dungeon (`intensity = 6, period = 30`). Combat active; isolated blast radius.

9. **`ash_stair` - The Ash Stair**
   - Steep basalt steps south of `market_arcade`.
   - Heavy encumbrance under high `law_gravity` warns travelers and drains stamina.
10. **`obsidian_bridge` - The Obsidian Span**
    - Narrow stone arch over the Chasm of Old Code, beneath `ash_stair`.
    - Exposed to subterranean updrafts from `law_weather`.
    - Patrolled by the **Cinder Wisp** (`cinder_wisp`).
11. **`ember_antechamber` - The Ember Antechamber**
    - Pillared hall glowing with dull amber vents south of `obsidian_bridge`.
    - A waiting room. The **Brass Plaque** has something scratched under it.
12. **`dragon_lair` - The Furnace Crown**
    - Domed cavern at the heart of the Kiln, south of `ember_antechamber`.
    - Home of **Vaelith, the Old Dragon** (`vaelith`), who lies in front of the **lock**. `turn key` turns it.

## The six live laws

Every law is a stateless `law_*` module hot-patched through `uptimerl:upgrade_law/1` or `uptimerl:shift_law/2`:

| Module | What it governs | Built-in live presets |
|---|---|---|
| `law_gravity` | Fall damage, apparent weight, encumbrance limit, jump/parapet drops | `normal`, `low_g`, `heavy_g` |
| `law_weather` | Weather state, outdoor visibility, storm ambience, lantern draft risk | `clear`, `amber_fog`, `static_storm` |
| `law_combat` | Hit chance, damage rolls, critical strikes, flee odds, dragon breath | `classic`, `brutal`, `gentle` |
| `law_economy` | Shop buy/sell price multipliers, repair cost, ale and oil pricing | `steady`, `boom`, `scarcity` |
| `law_speech` | Echo behavior, shout reach across adjacent rooms, whisper framing | `clear`, `cavern_echo`, `whisper_hush` |
| `law_time` | Day/night phase progression, lantern oil burn rate, tick cadence flavor | `standard`, `twilight`, `swift` |

## Living mobs (`gen_statem`)

Every creature is an autonomous supervised `gen_statem` process:

- **Barkeep Mara (`mara`, `hearth_tavern`)**: trades supplies (`list`, `buy <item>`, `sell <item>`), starts *The Barkeep's Delivery*, reacts when `law_economy` or `law_time` changes.
- **Archivist Wren (`wren`, `archive_hall`)**: explains the Loom and the laws, just misses every change of law, starts *Witness the Seam*, awards the **Uptime Scroll** when a player reports a real reconstruction or law shift.
- **Tinkerer Vex (`vex`, `tinker_workshop`)**: forges the **Harmonic Key** when given a **Resonant Coil** (`give coil vex`), and is asked about the golem more than he would like.
- **Brass Automaton (`brass_automaton`, patrols Foundry)**: walks between `clockwork_alley` and `market_arcade` on clock ticks, and now and then notes the gravity, the weather and the absence of suspects.
- **Paradox Golem (`paradox_golem`, `tinker_workshop`)**: a deliberately fragile clockwork construct. Poking it triggers a real Erlang crash (`badarith`), causing `foundry` supervisor to restart it visibly and increment the global restart counter.
- **Cinder Wisp (`cinder_wisp`, patrols Cinder Vaults)**: moves between `obsidian_bridge` and `ember_antechamber`, heckles in a fight, and drops an **Ember Shard**.
- **Vaelith, the Old Dragon (`vaelith`, `dragon_lair`)**: multi-state boss (`slumbering`, `roused`, `breathing`, `yielding`). Knows her number and nothing about how she got it. Beat her or give her the **Harmonic Key** (`give key vaelith`) for the **Signet of Uptime**. `turn key` stops her process instead, uses up the key, and leaves the quest open.

## Items, equipment, and lighting

- Players have an inventory, coin purse (copper marks), vigor (HP), and equipment slots (`weapon`, `armor`, `light`, `trinket`).
- **Brass Lantern**: equipable light source consuming oil charges on `law_time` ticks. Lights dark rooms like `sunken_cistern`. Refillable with **Lamp Oil** from Mara.
- **Starter & shop gear**: Copper Dagger, Iron Wrench, Relay Blade, Leather Apron, Brass Vest, Phosphor Ale (heals vigor), Lamp Oil, Copper Rations.
- **Quest artifacts**: Resonant Coil, Harmonic Key, Uptime Scroll, Ember Shard, Signet of Uptime.

## Quests

All three quests work cleanly for human players and scripted text agents using the exact same plain-text commands:

1. **The Barkeep's Delivery (Tavern Quest)**
   - Talk to Mara (`talk mara`) or buy a **Brass Lantern** (`buy lantern`), light it (`light lantern`), descend to `sunken_cistern`, `get coil`, bring it to Tinkerer Vex (`give coil vex`) to receive the **Harmonic Key**.
2. **Witness the Seam**
   - Talk to Archivist Wren (`talk wren`), then witness either a live supervisor restart (such as `poke golem` in `tinker_workshop`) or a live law upgrade, and return to Wren (`talk wren`) to receive the **Uptime Scroll**.
3. **The Furnace Crown**
   - Enter `dragon_lair` and either defeat Vaelith in combat (`attack vaelith`) or give her the **Harmonic Key** (`give key vaelith`) to earn the **Signet of Uptime** and the title *Keeper of the Loom*.
   - Or `turn key`, for the title *The One Who Tried the Switch* and nothing else. Another coil makes another key.

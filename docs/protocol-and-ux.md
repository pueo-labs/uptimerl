# Protocol and Terminal UX

uptimerl speaks one plain-text line protocol on one socket. The default profile carries it inside verified TLS 1.3, and the `retro` profile leaves it as classic Telnet on the same machine, and the `ssh` profile carries it over SSH ([operations.md](operations.md)). It then layers thoughtful modern ergonomics on top without breaking plain clients or creating a separate agent protocol.

## Telnet transport

- **RFC 854 (Telnet NVT):** every session runs an incremental byte-level Telnet parser (`uptimerl_telnet`) that strips and responds politely to `IAC` (`255`) commands:
  - 2-byte commands (`IAC NOP`, `IAC GA`, etc.) are consumed cleanly.
  - 3-byte option negotiations (`WILL`/`WONT`/`DO`/`DONT`) are handled safely; unknown options receive polite `WONT`/`DONT` refusals so clients do not stall waiting for negotiation.
  - Subnegotiations (`IAC SB ... IAC SE`) are parsed with proper doubled-`IAC` (`255 255`) unescaping.
  - Line endings accept `\r\n`, `\n`, or `\r\0` (standard NVT CR-NUL).
- **RFC 1073 (NAWS, option 31):** on connect, the server offers `IAC DO NAWS` (`255 253 31`). Clients that support NAWS reply with `IAC SB 31 <W1> <W0> <H1> <H0> IAC SE`, updating the session's live terminal width and height. Clients that ignore NAWS (such as `nc` or minimal scripts) silently default to `80x24`.
- **Word wrapping:** prose descriptions wrap cleanly to the session's current column width (clamped to `40..120` columns).

## SSH terminal

The `ssh` profile sends and accepts no Telnet bytes. The game text is the same.

- **With a terminal,** the client sends each key as it is pressed, so the world echoes the line and handles Backspace and Ctrl-U. Ctrl-C and Ctrl-D leave, like `quit`. Arrow and function keys are ignored. The width follows the window, also when it is resized.
- **Without one** (`ssh -T`), nothing is echoed and input is read line by line, for programs and pipes. End of input leaves.
- `resume` with no key opens the journal owned by the SSH key the player connected with.

## Phosphor palettes and modes

Principles rule: optional ANSI color is strictly limited to green or amber on black; plain text always works; no neon, no magenta.

| Theme | Command | ANSI palette |
|---|---|---|
| Plain | `theme plain` | Zero ANSI escape codes. Pure 7-bit ASCII text. Safe for logs, screen readers, and automated agents. |
| Green phosphor | `theme green` | Classic P1/P31 monochrome terminal palette: normal green (`32`), bright green (`92`), dim green (`2;32`), bold (`1;32`). |
| Amber phosphor | `theme amber` | Classic P3 monochrome terminal palette: normal amber (`33`), bright amber (`93`), dim amber (`2;33`), bold (`1;33`). |

Display modes:

- `mode standard` (default): framed room headers, aligned exit bars, atmospheric descriptions.
- `mode compact`: strips decorative ASCII borders and emits crisp, single-line tagged output (`ROOM: ...`, `EXITS: ...`, `MOBS: ...`, `ITEMS: ...`) while staying 100% human-readable plain text. Live messages say who is speaking: `WORLD: ` for the world, `CHAT: ` for what players say, emote or shout, and `TELL: ` for private messages. A notice read from the board is labelled `CHAT: ` too. Player text is printable ASCII on one line, so it cannot imitate a tag. Anyone (human or agent) can toggle it with `mode compact`.

- `mode reader`: for screen readers. Short sentences, no boxes, rules, columns, drawings or colour, and what changes most is said first. The map becomes a list of rooms and where their exits lead. It can be typed at the first prompt, and it turns on by itself when a client reports a screen reader ([MTTS](https://tintin.mudhalla.net/protocols/mtts/) bit 64). Other players cannot see who uses it. Tests check that nothing is drawn and no facts are lost. Nobody who uses a screen reader has reviewed it yet ([#13](https://github.com/pueo-labs/uptimerl/issues/13)).

## Modern command ergonomics in a retro shell

- **Short aliases built in:**
  - Movement: `n`, `s`, `e`, `w`, `u`, `d` (full names `north`..`down` also work).
  - Common actions: `l` (`look`), `i` (`inventory`), `ex` (`examine`), `g` (`get`), `eq` (`equip`), `'` (`say`), `:` (`emote`), `?` (`help`), `q` (`quit`).
- **Command chaining:** separate commands with `;` on one line (for example `e; look; read codex`), capped at 8 chained commands per line.
- **History:** `history` lists recent commands; `!!` repeats the previous command.
- **Custom player aliases:** `alias <name> <expansion>`, `unalias <name>`, and `alias` to list your personal aliases.
- **Typo suggestions:** unknown commands are compared against the command table using pure-Erlang Levenshtein edit distance (threshold <= 2):
  ```text
  Unknown command "exmine". Did you mean: examine?
  ```
- **Plain phrases:** small words are ignored (`look at the monolith`, `talk to vex`, `pick up the dagger`), a question finds its topic (`ask vex about the harmonic key`, or just `ask prices` when someone here knows), and naming something in the room looks at it. A refusal says what would work: which exits there are, who is here, what an item still needs, or a name that would be accepted.
- **The first walk:** `hint` leads a newcomer from any room to the Paradox Golem, says how to break it on arrival, and explains the restart right after it happens.
- **Dynamic ASCII minimap (`map`):** generated live from the current room processes' exit graphs in the player's region, marking `[YOU]` at the player's current room and showing exits cleanly. If a room exit is patched live, `map` reflects it immediately.
- **Process Sight (`loom`):** inspects the live OTP supervision subtree of your current region, showing each room and mob process's logical name, live Erlang PID, incarnation count, restart count, and message queue length, plus all active law versions.

## Command reference

| Category | Commands |
|---|---|
| Navigation | `look` (`l`), `north`/`south`/`east`/`west`/`up`/`down` (`n/s/e/w/u/d`), `map`, `where` |
| Social | `say <text>` (`'`), `emote <action>` (`:`), `shout <text>`, `who`, `mute <player>`, `unmute <player>`, `report <player> <why>`, `board`, `post <title> \| <body>`, `read <id\|codex\|monolith\|plaque>` |
| Items and gear | `inventory` (`i`), `get <item>` (`g`), `drop <item> [parapet]`, `examine <target>` (`ex`), `equip <item>` (`eq`), `unequip <slot>`, `use <item>`, `light <item>`, `extinguish <item>`, `weigh <item>` |
| NPCs and quests | `talk <mob>`, `give <item> <mob>`, `list`, `buy <item>`, `sell <item>`, `quests`, `poke <target>`, `ring bell`, `rest` |
| Combat | `attack <mob>`, `flee`, `status` |
| World and OTP | `uptime`, `chronicle`, `laws`, `inspect <law>`, `propose <law> <preset>`, `vote <yes or no>`, `withdraw`, `loom` |
| Traces | `leave <a few words>`, `erase [number]` |
| Journal | `journal`, `journal keep`, `journal forget`, and `resume <key> [new name]` at the name prompt |
| Hosts only | `invite [people] [hours]`, `invites`, `revoke <number>`, `kick <player>`, `reports` |
| Ergonomics | `theme <plain\|green\|amber>`, `mode <standard\|compact\|reader>`, `alias`, `unalias`, `history`, `!!`, `help [topic]`, `quit` |

## Plain-text grammar for agents (`help agents`)

Humans and agents share the same socket and commands. Typing `help agents` prints a compact, deterministic guide inside the world itself:

- Connect with the bundled client (or Telnet in the `retro` profile), enter your invitation code if asked, enter a name (1-20 alphanumeric/underscore/hyphen characters) on the first prompt, and wait for the `> ` prompt.
- Optional: send `theme plain` and `mode compact` for borderless ASCII output.
- One command per line (terminated by `\n` or `\r\n`), or semicolon-chained up to 8 commands. Words for others (`say`, `tell`, `post`, `leave` and the like) run to the end of the line, semicolons included.
- Inspect exits with `look`, check active goals with `quests`, list every command with `help all`, and exit cleanly with `quit` (which closes the session normally and is never restarted).

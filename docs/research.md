# OTP research

Facts read from the linked Erlang/OTP documentation on Dec 7, 2026 (PT). Scratch checks ran the same day on OTP 27.3 (the version available in the scratch environment); the project pins OTP 29.1.3, and Stage 1 reruns every check there.

## Versions

| item | value | source |
|---|---|---|
| Latest Erlang/OTP | 29.1.3, Nov 24, 2026 (GitHub marks a 27.3 maintenance patch as "latest" by date; the highest release tag is 29.1.3) | [erlang/otp releases](https://github.com/erlang/otp/releases) |
| Latest rebar3 | 3.28.1, Dec 7, 2026 | [erlang/rebar3 releases](https://github.com/erlang/rebar3/releases) |

## Code loading and the two-version limit

- Two variants of a module can exist: current and old. "If a third instance of the module is loaded, the code server removes (purges) the old code and any processes lingering in it are terminated." ([code loading](https://www.erlang.org/doc/system/code_loading.html), [code](https://www.erlang.org/doc/apps/kernel/code.html))
- "Fully qualified function calls always refer to current code." A process moves to new code only by making a fully qualified call. ([code loading](https://www.erlang.org/doc/system/code_loading.html))
- `code:soft_purge/1` "Returns `false` if the module cannot be purged because of processes lingering in old code, otherwise `true`." Since OTP 20, a process lingers only if it has direct references to the code. ([code](https://www.erlang.org/doc/apps/kernel/code.html))
- **Scratch check:** v1 loop process kept answering with v1 after v2 loaded; `soft_purge` returned `false`; loading v3 killed it (`killed`).

How uptimerl lives with this: [law-upgrades.md](law-upgrades.md).

## Supervision

- Restart types: `permanent` always restarts, `temporary` never, `transient` "only if it terminates abnormally, that is, with another exit reason than `normal`, `shutdown`, or `{shutdown,Term}`". ([supervisor](https://www.erlang.org/doc/apps/stdlib/supervisor.html))
- Restart intensity: more than `intensity` restarts within `period` seconds terminates the supervisor and its children; defaults are 1 and 5. ([supervisor](https://www.erlang.org/doc/apps/stdlib/supervisor.html))
- `auto_shutdown` and `significant` children (OTP 24+) can shut a supervisor down when key children end; uptimerl leaves the default `never`.
- **Scratch check:** a transient child exiting `normal` stayed down; the same child killed with `crash` was restarted and a supervisor report was logged.

## Stateful code change

- `sys:suspend/1`, `sys:change_code/4,5` and `sys:resume/1` drive `code_change` for OTP behavior processes. ([sys](https://www.erlang.org/doc/apps/stdlib/sys.html))
- Release upgrades and appup instructions order these steps for a whole release. ([release handling](https://www.erlang.org/doc/system/release_handling.html), [appup cookbook](https://www.erlang.org/doc/system/appup_cookbook.html))

## Networking

- `gen_tcp:listen/2` option `{ip, Address}`: "If the host has many IP addresses, this option specifies which one to listen on." ([gen_tcp](https://www.erlang.org/doc/apps/kernel/gen_tcp.html))
- **Scratch check:** `gen_tcp:listen(0, [{ip,{127,0,0,1}}, {packet,line}])` reported `{ok,{{127,0,0,1},Port}}` from `inet:sockname/1`.
- Telnet: RFC 854 defines the Network Virtual Terminal and option negotiation; command bytes are introduced by IAC (255), with WILL 251, WON'T 252, DO 253, DON'T 254. Port 23 is the assigned server port; uptimerl uses an unprivileged port. ([RFC 854](https://www.rfc-editor.org/rfc/rfc854))

## Process capacity

- A new process uses 327 words including a 233-word heap. ([efficiency guide: processes](https://www.erlang.org/doc/system/eff_guide_processes.html))
- Default process limit 1,048,576; `+P` accepts 1,024 to 134,217,727. ([erl](https://www.erlang.org/doc/apps/erts/erl_cmd.html))
- A world of thousands of rooms and mobs is far below these limits; the figures matter only to show that "every mob is a process" costs kilobytes, not megabytes.

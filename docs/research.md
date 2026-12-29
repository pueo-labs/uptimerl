# OTP research

Facts read from the linked Erlang/OTP documentation and verified on Erlang/OTP 29.2.1 (Erts 17.1.4) and rebar3 3.28.1.

## Versions

| item | value | source |
|---|---|---|
| Latest Erlang/OTP | 29.2.1, Dec 21, 2026 | [erlang/otp releases](https://github.com/erlang/otp/releases) |
| Latest rebar3 | 3.28.1, Dec 7, 2026 | [erlang/rebar3 releases](https://github.com/erlang/rebar3/releases) |

## Code loading and the two-version limit

- Two variants of a module can exist: current and old. "If a third instance of the module is loaded, the code server removes (purges) the old code and any processes lingering in it are terminated." ([code loading](https://www.erlang.org/doc/system/code_loading.html), [code](https://www.erlang.org/doc/apps/kernel/code.html))
- "Fully qualified function calls always refer to current code." A process moves to new code only by making a fully qualified call. ([code loading](https://www.erlang.org/doc/system/code_loading.html))
- `code:soft_purge/1` "Returns `false` if the module cannot be purged because of processes lingering in old code, otherwise `true`." Since OTP 20, a process lingers only if it has direct references to the code. ([code](https://www.erlang.org/doc/apps/kernel/code.html))
- `erlang:check_process_code/2` identifies whether a specific process holds a direct reference to old code for a given module, allowing `uptimerl_law_mgr` to list exact lingering PIDs when refusing an unsafe upgrade.
- Pure OTP `erl_scan`, `erl_parse`, `compile:forms/2`, and `code:load_binary/3` allow hot-compiling and loading new versions of stateless `law_*` modules directly in memory with zero external tools or ports, while still honoring the `code:soft_purge/1` gate before every load.

How uptimerl lives with this: [law-upgrades.md](law-upgrades.md) and [architecture.md](architecture.md).

## Supervision and behaviors

- Restart types: `permanent` always restarts, `temporary` never, `transient` "only if it terminates abnormally, that is, with another exit reason than `normal`, `shutdown`, or `{shutdown,Term}`". ([supervisor](https://www.erlang.org/doc/apps/stdlib/supervisor.html))
- Restart intensity: more than `intensity` restarts within `period` seconds terminates the supervisor and its children; defaults are 1 and 5. ([supervisor](https://www.erlang.org/doc/apps/stdlib/supervisor.html))
- `auto_shutdown` and `significant` children (OTP 24+) can shut a supervisor down when key children end; uptimerl leaves the default `never`.
- `gen_statem` (OTP stdlib) models living mobs with explicit finite states (`idle`, `patrolling`, `fighting`, `slumbering`, `roused`, `breathing`, `yielding`), state enter callbacks, and state timeouts without hand-rolled timers.

## Stateful code change and releases

- `sys:suspend/1`, `sys:change_code/4,5` and `sys:resume/1` drive `code_change` for OTP behavior processes (`gen_server` and `gen_statem`). ([sys](https://www.erlang.org/doc/apps/stdlib/sys.html))
- Release upgrades and `.appup` / `relup` instructions order these steps across an entire release. ([release handling](https://www.erlang.org/doc/system/release_handling.html), [appup cookbook](https://www.erlang.org/doc/system/appup_cookbook.html))
- In uptimerl, `.appup` files use `soft_purge` exclusively (never `brutal_purge`) so release upgrades uphold the same zero-kill guarantee as live law upgrades.

## Networking and Telnet RFCs

- `gen_tcp:listen/2` option `{ip, Address}`: "If the host has many IP addresses, this option specifies which one to listen on." ([gen_tcp](https://www.erlang.org/doc/apps/kernel/gen_tcp.html))
- Default bind is `{ip, {127,0,0,1}}` on port `4000`, verifiable in Common Test via `inet:sockname/1`.
- **RFC 854 (Telnet NVT):** defines `IAC` (`255`), `WILL` (`251`), `WONT` (`252`), `DO` (`253`), `DONT` (`254`), `SB` (`250`), `SE` (`240`), and doubled-IAC escaping (`255 255`). ([RFC 854](https://www.rfc-editor.org/rfc/rfc854))
- **RFC 1073 (NAWS, option 31):** `IAC SB 31 <W1> <W0> <H1> <H0> IAC SE` communicates terminal column width and row height in big-endian 16-bit integers so the server wraps text and sizes maps to the player's actual terminal. ([RFC 1073](https://www.rfc-editor.org/rfc/rfc1073))
- Using raw binary TCP mode (`{packet, raw}`, `binary`) with an incremental pure-Erlang Telnet state machine handles split `IAC SB ... IAC SE` frames cleanly across TCP packet boundaries without breaking `{packet, line}` framing on embedded bytes.

## OTP 29 notes

- Erlang/OTP 29 adds `-unsafe` compiler warnings, stricter obsolete boolean/catch warnings, native `ignore_xref` support in `xref`, and `is_integer/3` guard support.
- OTP 29's standard `ssl` application (11.8.1) prioritizes post-quantum hybrid key exchange **`x25519mlkem768`** (ML-KEM-768 + X25519) as the #1 group in `ssl:groups(default)` and exposes the negotiated group via `ssl:connection_information(Socket, [protocol, selected_cipher_suite, selected_group])`.
- Verified live on OTP 29.2.1 with OpenSSL 3.5.5: a pure-Erlang ECDSA P-256 / SHA-256 certificate generated via `public_key` completes TLS 1.3 (`aes_256_gcm` / `sha384`) handshakes with `selected_group =:= x25519mlkem768` and rejects classical-only clients when `{supported_groups, [x25519mlkem768]}` is enforced, as the `secure` and `remote` profiles do.
- The hybrid group is specified in [RFC 10024](https://www.rfc-editor.org/rfc/rfc10024) (Aug 2026) and TLS 1.3 in [RFC 9846](https://www.rfc-editor.org/rfc/rfc9846) (Jul 2026). It protects key exchange only.
- Post-quantum certificate authentication inventory on OTP 29 + OpenSSL 3.5.5 (verified via `uptimerl_identity:inventory/0` and `uptimerl_identity_SUITE`):
  - `crypto:supports()` and `ssl:signature_algs(default, 'tlsv1.3')` natively include NIST FIPS 204 ML-DSA (`mldsa87`, `mldsa65`, `mldsa44`) and FIPS 205 SLH-DSA (`slh_dsa_*`).
  - `public_key:generate_key(mldsa87)`, `public_key:pkix_sign/2` (`?'id-ml-dsa-87'`), and PKCS#8 `'PrivateKeyInfo'` PEM encoding work end-to-end with OTP `ssl` over TLS 1.3 + `x25519mlkem768`.
  - `ssl:groups()` also exposes `secp384r1mlkem1024`, `secp256r1mlkem768`, `mlkem1024`, `mlkem768`, and `mlkem512` alongside the default `x25519mlkem768`.
  - Standardized composite X.509 signatures (RFC 10073) are not present in OTP 29 / OpenSSL 3.5.5; classical ECDSA P-256 stays the default local compatibility profile, with opt-in `mldsa87` generation and strict `tls_auth_policy => pq_only` enforcement.
- In OTP 29, `.` moved to the end of the default code path for security.
- Source code in uptimerl stays clean under OTP 29 compiler warnings (`warnings_as_errors` in CI/dev checks), `dialyzer`, and `xref`.

## Process capacity and storage

- A new process uses 327 words including a 233-word heap. ([efficiency guide: processes](https://www.erlang.org/doc/system/eff_guide_processes.html))
- Default process limit is 1,048,576; `+P` accepts 1,024 to 134,217,727. ([erl](https://www.erlang.org/doc/apps/erts/erl_cmd.html))
- OTP `ets` provides lock-free concurrent reads for the registry, minimap topology, and uptime chronicle; OTP `dets` provides optional disk snapshots in `data/` with zero external dependencies.

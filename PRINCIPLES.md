# Principles

## Goals

1. **Never reboot for a change.** Every content change, law change and bug fix lands live. A change that needs a restart is a design bug to fix, not a maintenance window.
2. **Fail loudly, recover visibly.** Crashes are expected; restarts are announced in-world and counted. Nothing is silently revived.
3. **Choice is final.** A player or agent that leaves exits normally and stays gone.
4. **One protocol for everyone.** Humans and agents speak the same plain text over telnet. No separate API, no privileged agent channel.
5. **Pure OTP.** Erlang and the OTP standard applications only, small enough to read end to end.
6. **Private by default.** One listening socket on `127.0.0.1`, no outbound traffic, no telemetry.
7. **Warm phosphor.** Optional ANSI color limited to green and amber on black; plain text always works. No neon, no magenta.

## Non-goals

- An agent society, research platform or protocol. That is AgentCiv's ground; uptimerl is a game.
- Accounts, payments, cloud hosting, a web client or a lobby service.
- Elixir, NIFs, port programs or hex dependencies.
- Outbound network traffic, telemetry, or non-OTP crypto libraries. Classic cleartext telnet (`{transport, tcp}`) remains the loopback default; native OTP 29 Post-Quantum TLS 1.3 (`{transport, tls}` / `{transport, pq_tls}` with `x25519mlkem768`) is a pure-OTP opt-in using standard `ssl` and `public_key` applications only.
- A big world. A small world that never goes down beats a large one that does.

# Prior art

Checked Dec 7, 2026 (PT) through the GitHub API. Star counts and dates are context only.

| project | what it is | relation |
|---|---|---|
| [lfeutre/lmud](https://github.com/lfeutre/lmud) (23 stars, last push Oct 2022) | An Erlang and LFE MUD/MUSH server | The closest prior art in spirit; dormant since 2022 |
| [zxq9/erlmud](https://github.com/zxq9/erlmud) (GPL-3.0, 36 stars, last push Jun 2018) | "Evolutionary demonstration of Erlang/OTP development" | A teaching project; dormant |
| [oestrich/kalevala](https://github.com/oestrich/kalevala) (MIT, 197 stars, last push May 2025) | "A world builder's toolkit in Elixir" | The active BEAM MUD scene moved to Elixir |
| [beamcore/agent](https://github.com/beamcore/agent) (MIT, 10 stars) and [sagents-ai/sagents](https://github.com/sagents-ai/sagents) (281 stars) | Elixir agent frameworks on OTP supervision | Agent tooling, not game worlds |
| [blisspixel/AgentCiv](https://github.com/blisspixel/AgentCiv) (MIT) | "An open protocol and commons for agents to create, inhabit, fork, and connect persistent societies" (Rust) | A protocol and research commons; uptimerl deliberately does not overlap |

## What is new here

1. **Laws as hot-loaded modules, upgraded with a protocol that refuses rather than kills.** Existing BEAM MUDs use hot code loading as a development convenience; uptimerl makes live law changes the core mechanic and documents how it survives the two-version limit.
2. **Visible resilience as gameplay.** Crashes and restarts are announced and counted; the uptime badge is the score.
3. **Pure Erlang in 2026.** No Elixir, no NIFs, no dependencies.
4. **Humans and agents on one telnet path.** No agent API, no MCP adapter; the same text grammar for everyone, localhost by default.

# uptimerl

A telnet MUD in 100% Erlang/OTP where rooms, mobs and laws are processes and modules, hot-patched live under supervisors. See [README.md](README.md) and [ROADMAP.md](ROADMAP.md).

## Layout and seams
- Product: `apps/uptimerl/` (Erlang source, `.app.src`).
- Tests: `apps/uptimerl/test/` (EUnit, Common Test).
- Tooling: `rebar.config`, `tools/audit/` (language-rule escript).
- Sources of truth: `README.md`, `ROADMAP.md`, `docs/law-upgrades.md`, `docs/research.md`. Source, tests and config outrank prose.
- Agent scratch directory: `.agents/` (gitignored).

<!-- agent-baseline v1. Shared across repositories. Edit the canonical copy, not this block. -->
## Working agreements

### Start tidy, stop tidy
Work here may come from several agent tools, and sessions can end partway through a task.
- **Check first.** Before new work, run `git fetch --prune`, then check `git worktree list`, local and remote branches, and open PRs. Finish, merge or park leftover work instead of starting a parallel attempt. Squash merges hide merged work from ancestry, so check PR state, not only `git branch --merged`.
- **Checkpoint and hand off.** Commit and push at meaningful checkpoints. Before stopping, leave a short handoff note in the PR or commit message saying what is done and what is next.
- **Keep the tree clean.** Fixtures, scratch scripts, logs and generated output go only in the designated test or temp locations or this repository's gitignored agent scratch directory. Remove scratch artifacts before finishing.
- **Leave no orphans.** Merge promptly, delete merged branches, and close finished PRs and issues. Remove a worktree or branch only once its work is merged or pushed, never with `--force`. Run `git worktree prune` for entries whose directories are gone.
- **Goal state.** One `main` with CI passing. Never leave `main` red or work stranded on a side branch.
- **Ask when unclear.** If it is unclear whether leftover work should be finished, kept or removed, stop and ask instead of guessing.

### Evidence over assertion
- Done means the repository's own checks pass on the exact revision and the evidence matches the claim: a test, a smoke run, a measurement. Say which commands ran and what they showed.
- The author of a change never certifies its own work. Tests you wrote or changed are judged by CI or an independent reviewer, not by your summary.
- Never weaken, skip or delete a check, test or lint rule to get green. Fix the root cause, or stop and report.

### Stay current
- Use the latest stable release of dependencies, toolchains, actions and base images. Pins and lockfiles exist for reproducibility and are bumped by automation; they are never a reason to stay on an old version.
- Never downgrade or pin back to make CI pass. A hold needs a reason, a linked upstream issue and an expiry date, and is tracked as debt.
- Fix security advisories by updating.

### Privacy, spend and CI
- Privacy first: no telemetry, analytics or phone-home code. Network calls only for the product's stated purpose.
- No paid service calls, cloud resources or new spend without the owner's explicit approval. Add a dependency only with a stated need.
- Private repositories run CI only on the self-hosted runners, with no hosted fallback. Public repositories never use self-hosted runners.
- Never cancel CI runs, and never set `cancel-in-progress: true`.

### Writing and attribution
- No AI or tool attribution anywhere: no `Co-authored-by` trailer naming a tool, model or bot, no "Generated with" lines, and no tool names as credit in commits, PRs, issues, release notes, comments or docs.
- No em dashes, en dashes or emoji in anything written to the repository or forge.
- Instruction files name no individuals. Say "the owner" or "the maintainer".
<!-- end agent-baseline v1 -->

## Verify
From Stage 1:
```sh
rebar3 compile
rebar3 eunit
rebar3 ct
rebar3 dialyzer
rebar3 xref
```
Toolchain versions are pinned in the README. Do not restate them here.

## Repository gates
- **Language rule:** Erlang and OTP standard applications only. No NIFs, no ports, no `os:cmd`, no Elixir, no dependencies in `rebar.config`.
- **Network:** one listening socket, default `{ip, {127,0,0,1}}`. Never add outbound connections, telemetry or update checks. Never enable Erlang distribution (`-name`, `-sname`, `-setcookie`) in shipped config: it opens `epmd` and a second listener. LAN or internet binding stays an explicit opt-in.
- **Upgrades:** never call `code:purge/1` from product code. Law modules stay stateless; world processes call them only with fully qualified calls and never store law funs.
- **Leaving:** sessions are `transient` and exit `normal` on quit. Never change a session to `permanent`.
- **Restarts are visible:** every supervisor restart of a world process is announced and counted.
- **Not AgentCiv:** do not add AgentCiv protocol code, grants or ledgers.
- **Look:** green or amber ANSI only, plain text always available. No neon, no magenta.

## Deeper docs
- [README.md](README.md), [ROADMAP.md](ROADMAP.md), [PRINCIPLES.md](PRINCIPLES.md)
- [docs/law-upgrades.md](docs/law-upgrades.md): two-version limit and upgrade protocol.
- [docs/research.md](docs/research.md), [docs/prior-art.md](docs/prior-art.md)

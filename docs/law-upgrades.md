# Law upgrades without killing anyone

## The constraint

OTP keeps at most two versions of a module: **current** and **old**. From the [code loading guide](https://www.erlang.org/doc/system/code_loading.html): "If a third instance of the module is loaded, the code server removes (purges) the old code and any processes lingering in it are terminated." Fully qualified calls (`Module:Function(...)`) always go to current code, and "to change from old code to current code, a process must make a fully qualified function call."

A scratch check on Dec 7, 2026 (PT) confirmed the behavior on OTP 27.3 (the version in the scratch environment; the project pins 29.1.3): a process looping with a local call stayed on version 1 after version 2 loaded, `code:soft_purge/1` returned `false` while it lingered, and loading version 3 killed it with reason `killed`.

For a world that never reboots, that third load is the danger: a sysop who ships two quick law fixes in a row could kill every room that was still executing the first version.

## The rules that make it safe

1. **Laws are pure modules.** A `law_*` module holds no processes and no state. It exports functions such as `law_gravity:fall_damage(Height, Mass)` and a `vsn/0`. Rooms, mobs and sessions ask a law through `uptimerl_law:call/3`, which makes a fully qualified call, so the next call after an upgrade already runs the new code.
2. **No law funs in state.** World processes never store a fun created inside a law module, and never loop inside law code. A fun keeps a reference to the code that created it, which would make the holder linger in old code. A Stage 1 xref or source check rejects `fun law_...` captures stored in state.
3. **Upgrade only from a clean slate.** The sysop command `uptimerl:upgrade_law(Module)` does this, in order:
   1. Call `code:soft_purge(Module)`. It returns `false` "if the module cannot be purged because of processes lingering in old code" ([code](https://www.erlang.org/doc/apps/kernel/code.html)). If old code exists and someone lingers, the upgrade **refuses** and lists the lingering processes. It never calls `code:purge/1`, which kills them.
   2. Try the new version before it can touch the world. See [A new law has to prove itself](#a-new-law-has-to-prove-itself).
   3. Load it. It becomes current, the previous one becomes old.
   4. Announce the change in every room, with the old and new `vsn`.
4. **Stateful processes migrate with code_change.** Rooms and mobs are `gen_server` or `gen_statem` processes. When their own module changes shape, the upgrade suspends them, calls `code_change/3` and resumes them, as `sys:suspend/1`, `sys:change_code/4` and `sys:resume/1` allow, and as appup instructions automate in a release ([release handling](https://www.erlang.org/doc/system/release_handling.html), [appup cookbook](https://www.erlang.org/doc/system/appup_cookbook.html)).
5. **Releases for big changes.** Changes that touch many modules ship as a release upgrade with an appup file, so the release handler orders suspend, load and resume for the whole set.

## Why this cannot kill a player

A player's session process calls law code only through fully qualified calls that return quickly, and never loops inside a law module. Between any two calls it is executing session code, not law code. So by the time a second upgrade arrives, the soft purge succeeds unless something broke rule 1 or 2, and in that case the upgrade refuses instead of killing. Refusal is visible, logged and safe; the sysop investigates and tries again.

## A new law has to prove itself

A law can load perfectly and still be wrong. Without a guard, every room and session that called it would fail together, and a supervisor restart would call the same bad code again.

**Before it loads.** The candidate is compiled under another module name and asked a fixed set of questions in a process with three seconds and limited memory. Every function must exist, return and keep its promise: damage is never negative, a price is never zero, a phase is one of the four, a notice is one printable line. The promises are listed in `uptimerl_law.erl`. If one is broken, the upgrade is refused, the reason goes to the caller and the chronicle, and the law in force is not touched.

**After loading.** The new law is on probation (`law_probation_ms`, 60000 by default). The timer marks recent changes. Even after it expires, if a call crashes or breaks a promise, the law manager loads the version before it, announces that and records why. The call that failed is then answered by the good version, so the player who hit the problem keeps their session. `inspect <law>` shows the time left.

The way back follows the same rules as the way forward:

- `code:soft_purge/1` only. If a process is still inside the version before, going back would kill it, so the new law stays and the chronicle says so.
- Once. The manager consumes the single return attempt before loading the previous version, even if the timer has expired.
- A restart of the law manager keeps the probation, and finishes a return that was interrupted.
- Version numbers are not used twice. If version 5 is undone, the next change is version 6.

Limits: this catches crashes and broken promises, not poor taste. A law that is valid but unpleasant stays until someone changes it. A candidate needs `debug_info`, which this project's builds include; without it the upgrade is refused, because the code cannot be tried under another name. A candidate is still code chosen by the operator: the checks guard against mistakes, not against malice.

## Players can change a law together

In the Law Hall, `propose gravity low_g` names a preset that ships. Players never supply code or numbers. The room sees what would differ, worked out by running the law in force and the candidate on the same examples, and then has 60 seconds for `vote yes` or `vote no`. Players elsewhere are told that a vote is open, at most once a minute.

- The proposer counts as agreeing. It passes if at least two people agree and they outnumber those against. It closes early once everyone present has voted.
- Only people still in the hall count. Walking out or disconnecting takes a vote away.
- A change that passes is the ordinary upgrade above, probation included. It stands for a minute (`law_vote_settle_ms`), and then anyone can propose the way back. After a proposal that led nowhere, its proposer waits a minute before the next.
- Totals are announced; who voted for what is not. The vote lives in memory, is forgotten when it ends, and leaves nothing in the chronicle but the law change itself.
- In an invite-only world guests may vote, although `attune` is kept for hosts. A host can `withdraw` any proposal. The operator can switch votes off with `uptimerl:votes(false)`, or from the start with `{law_votes, false}`.

Limit: each session has one vote, and nothing stops a person from opening several. That is fine among invited guests and not for a world open to strangers, where votes should be switched off.

## Leaving and restarts

- Sessions, mobs and rooms run under supervisors. A **transient** child "is restarted only if it terminates abnormally, that is, with another exit reason than `normal`, `shutdown`, or `{shutdown,Term}`" ([supervisor](https://www.erlang.org/doc/apps/stdlib/supervisor.html)).
- `quit` makes a session exit with reason `normal`, so it is never restarted. The scratch check confirmed that a transient child exiting `normal` stayed down, and one killed with reason `crash` was restarted.
- A crashed session cannot be revived in any case, because its TCP socket dies with it; the player reconnects. Mobs and rooms that crash are restarted, and every restart is announced in-world and counted on the uptime badge. Nothing returns silently.
- Supervisors have a restart intensity: more than `intensity` restarts in `period` seconds (defaults 1 and 5) shuts the supervisor down. uptimerl sets these explicitly per subtree so a crash loop in one mob cannot take down a region.

## What "never reboots" means, honestly

The uptime counter measures the life of one BEAM node. If the host machine restarts, the counter goes back to zero.

With saving on, the world itself goes on, and says how old it is in a second number beside the first: "World age: 12 days and 1 hour, interrupted 3 times, dark for 2 hours in all." The two are never added together. After a restart the chronicle opens with what happened: "The Loom was dark for 4 minutes. Interruption 3 since this world began." See [saving](operations.md#saving-off-by-default).

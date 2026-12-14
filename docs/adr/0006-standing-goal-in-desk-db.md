# 0006. The standing goal is one row in desk.db, and every day is judged against it

**Status:** Accepted, 2026-12-14

## Context

[Issue #10](https://github.com/mjspeck/uplift-connect/issues/10) asks for standing goals that the menu-bar app, the CLI, and the MCP server all read, with progress shown in each. A goal is a setting, not usage data, so it doesn't belong in the `segments` log. The issue left two questions open: where the goal lives, and whether a changed goal re-judges past days or keeps the goal each day was judged against. The user chose to re-judge.

## Decision

The goal is one row (`id = 1`) of a `standing_goal` table in `desk.db`. The row holds the preset key, `daily_standing_min`, `standing_share` (a fraction), and `sitting_limit_min`, with NULL for a target the goal doesn't set, plus `set_at`. `UsageStore` creates the table. `goals.write_goal` creates it too, along with `desk.db` itself when the app hasn't run yet. Every client reads the row fresh and never caches it across a menu open or a report.

Every day is judged against the current goal. A day meets the goal when it reaches the standing time and the standing share. The sitting limit drives the app's reminder and doesn't judge days. Clearing the goal deletes the row.

The row stores the targets, not only the preset key. A reader judges a day without the preset table, and a later change to a preset's values changes only goals set afterwards.

## Alternatives

- **A JSON file next to `desk.db`.** Python and Swift would both need atomic writes and a rule for simultaneous writers. SQLite already gives `desk.db` locking, a busy timeout, and transactions.
- **`UserDefaults`.** The Python CLI and MCP server can't read it.
- **A history of goals, each day judged by the goal in effect when it ended.** It keeps old verdicts stable, but it needs an append-only table and a lookup per day. Days before the first goal would also have no verdict. The user chose re-judging.
- **The goal in each `segments` row.** It mixes settings into the usage log.

## Consequences

- A goal set in any client shows in the others at their next read. The app rereads it when its menu or history window opens. While reminders are on, the recording copy also rereads it every 30 seconds.
- Changing the goal rewrites every past verdict in the history views, `uplift report`, and `get_desk_usage`.
- The presets are defined twice, in `StandingGoal.presets` (Swift) and `goals.PRESETS` (Python), and must be kept in step, as the protocol is.
- The Python CLI now writes to `desk.db`, which it used to only read. Its write is one short transaction with a 2-second busy timeout.

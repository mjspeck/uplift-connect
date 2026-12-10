# 0003. A heartbeat in the saved time-at-height clock makes a killed recorder's downtime a break

**Status:** Accepted, 2026-12-09

## Context

The time at height (`HeightDwell`) restarts when the user comes back from a break of at least 15 minutes (`breakLength`). Quitting the app records the start of an absence (`awaySince`) in the saved clock, so the next launch judges the break from it. A recorder killed with `SIGKILL` or crashing never runs that code; [ADR 0002](0002-lock-elected-usage-recorder.md) notes that coding agents kill development builds this way. The next recorder then continued the saved clock through the downtime and showed hours at one height.

ADR 0002 has a new recorder continue the clock the previous recorder saved. That stays right for a handover, where the previous recorder ran until seconds before, and is wrong after a long downtime.

## Decision

The saved clock carries `aliveAt`, the last time the recorder was running. The recorder sets it on every save and every 30 seconds, on the timer that refreshes the menu bar.

A copy that becomes the recorder calls `recoverAfterRelaunch` before applying the current presence. If the clock records no absence and `aliveAt` is at least `breakLength` old, the clock restarts at that moment. A recorded absence takes precedence: `setPresent` judges the break from `awaySince` as before. A clock saved by a build without the heartbeat (no `aliveAt`) is continued, as ADR 0002 specifies.

## Alternatives

- **Restart a clock without `aliveAt` whose stretch began at least 15 minutes ago.** It would fix a kill that happened before the upgrade, but a stretch's start says nothing about when its recorder stopped. It restarts an unbroken stretch when a development build without the heartbeat hands the lock to an updated installed app, and any long stretch across a quick kill and relaunch.
- **Take the downtime from `desk.db`, the end of the killed recorder's last segment.** Segments are open only while the user is present and the height is known, so the last end is not the time the recorder stopped, and the clock would depend on the usage log's writer queue.
- **Record the absence when the process is told to stop.** `SIGKILL` can't be caught.

## Consequences

- A recorder that is killed and not replaced within 15 minutes leaves a break: the next recorder starts a new stretch. Replaced sooner (a handover or a quick relaunch), the stretch continues and includes the downtime, as a short absence does.
- The recorder writes the clock to `UserDefaults` every 30 seconds.
- A clock saved by a build without the heartbeat continues through a kill once; from the first save by this version on, the heartbeat applies.
- A build without the heartbeat doesn't update `aliveAt`, and its saves drop it. If such a development build takes over from a killed recorder and records for 15 minutes or more without saving the clock, the next recorder with the heartbeat finds the killed recorder's `aliveAt` and restarts the stretch. Rebuild development builds that predate this record.

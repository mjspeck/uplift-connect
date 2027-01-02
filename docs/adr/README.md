# Architecture decision records

Each file records one architecture decision: the context, the decision, the alternatives rejected, and the consequences. An accepted record doesn't change; a later decision supersedes it with a new record. See [0001](0001-record-architecture-decisions.md) for the format.

| ADR                                                 | Decision                                                                                                  | Status             |
| --------------------------------------------------- | --------------------------------------------------------------------------------------------------------- | ------------------ |
| [0001](0001-record-architecture-decisions.md)       | Record architecture decisions                                                                             | Accepted           |
| [0002](0002-lock-elected-usage-recorder.md)         | The installed app and a development build run side by side; a file lock elects the one that records usage | Accepted           |
| [0003](0003-dwell-heartbeat-restarts-after-kill.md) | A heartbeat in the saved time-at-height clock makes a killed recorder's downtime a break                  | Accepted           |
| [0004](0004-icon-composer-app-icon.md)              | The app icon is an Icon Composer document that build-app.sh compiles with actool                          | Accepted           |
| [0005](0005-app-intents-metadata-from-build-app.md) | build-app.sh generates the App Intents metadata that Siri and Shortcuts read                              | Accepted           |
| [0006](0006-standing-goal-in-desk-db.md)            | The standing goal is one row in desk.db, and every day is judged against it                               | Accepted           |
| [0007](0007-update-through-install-script.md)       | The app updates itself by running install.sh for the latest release                                       | Superseded by 0008 |
| [0008](0008-update-quits-before-replacing.md)       | A menu update stays visible until install.sh quits the app                                                | Accepted           |

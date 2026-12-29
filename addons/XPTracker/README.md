# XPTracker

Track how much XP you earn per session and per instance run, with XP/hour and an estimated time to your next level.

![XPTracker window mockup](../../docs/xptracker.svg)

## Features

- **Session stats:** time played, XP gained (including levels gained), XP/hour, and the XP and estimated time left to the next level at your current rate.
- **Level bar:** shows progress through the current level, with rested XP as a blue overlay.
- **Instance runs:** a run starts when you enter a delve, dungeon, scenario or raid and ends when you leave. Each finished run is printed to chat (`312.0k XP in 11m 04s (1.69M/hr)`) and stored in a history of the last 25 runs, with the 6 most recent shown in the window.
- **Pause:** pause manually, or let it pause on its own while you're flagged AFK. Paused time and XP don't count toward the session or the current run. Gaining XP while paused resumes tracking automatically.
- **Safe reset:** the Reset button asks for confirmation first. Run history is kept.
- **Survives reloads:** the session and the current run persist through `/reload` and logout (per character). Time only counts while you're logged in.

## Commands

| Command | What it does |
|---|---|
| `/xpt` | Show or hide the window |
| `/xpt reset` | Reset the session immediately (no confirmation) |
| `/xpt pause` | Pause or resume tracking |
| `/xpt afk` | Turn auto-pause while AFK on or off (on by default) |
| `/xpt runs` | Print the last 10 instance runs to chat |
| `/xpt clearruns` | Clear the run history |
| `/xpt resetpos` | Move the window back to its default position |

## Notes

- XP/hour and time to level use the whole session's average, so press Reset when you start a new activity for a sharper estimate.
- The ~5 idle minutes before the game marks you AFK still count, because the addon can't see them.
- Delves are detected by difficulty ID 208 and shown as "(Delve)". Other instances show their difficulty name (Normal, Heroic, ...).
- Runs shorter than 20 seconds with no XP are discarded.
- Data is saved per character in `WTF/Account/<account>/<realm>/<character>/SavedVariables/XPTracker.lua`.

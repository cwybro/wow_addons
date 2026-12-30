# Working on these addons

For coding agents, and anyone else changing this repo. Each folder in `addons/` is one World of Warcraft (retail) addon. Unit tests are in `tests/`, and README images in `docs/`.

## Before you call a change done

1. `tools/check.sh` passes. It runs luacheck, which must report no warnings, and the unit tests.
2. You've added tests for what you changed.
3. You've considered what the change costs while someone is playing (see [Performance](#performance)).
4. The addon's `README.md` matches its behavior.
5. You've said what was only simulated and what still needs checking in the game. Never report something as working in game unless someone saw it there.

GitHub runs the same script on every pull request. The first run downloads and builds fixed versions of Lua 5.1 and luacheck into `.tools/`, so it needs `curl` and a C compiler (on macOS: `xcode-select --install`). To change a version, update its URL and checksum in the script and delete `.tools/`.

## Style

Match the addon you're in. `addons/UseItOrLoseIt/UseItOrLoseIt.lua` is the reference for new ones.

- One Lua file per addon, no libraries, 4-space indents, lines up to 140 characters.
- Divide the file into sections with comment banners: helpers, logic, UI, slash commands, events.
- Keep everything `local`. The only globals are the saved data (`<Addon>DB`), `SLASH_*` names and functions named in the `.toc`.
- Name functions and saved keys for what they mean. Comment on why, not what.
- Set defaults for saved data in `ADDON_LOADED`, and keep existing players' data working when its shape changes.
- Create windows the first time they're opened. Reuse rows instead of creating new ones on each refresh.
- Prefer the simplest thing that works. Don't add options, abstractions or fallbacks nobody asked for.

## Working with the game

- **Check the API, don't guess.** It changes between patches. Blizzard's [generated API docs](https://github.com/Gethe/wow-ui-source/tree/live/Interface/AddOns/Blizzard_APIDocumentationGenerated) are more reliable than wikis or memory.
- **Data loads late.** Items, spells and bank tabs can be empty or partial at first. Wait for them, and never overwrite good saved data with a half-loaded read.
- **Combat and matches restrict addons.** Some values are hidden ("secret") and some actions are blocked. Put off work until it's allowed.
- **IDs change each season.** Prefer something stable, such as tooltip wording, and say so when it only works in English.
- **Only list game versions in the `.toc` that the addon supports.**

## Tests

Tests run outside the game, against a fake client. Each `tests/<Addon>_spec.lua` defines the game API its addon uses, loads the real addon file, and drives it with events, clicks and slash commands. `tests/support.lua` has the test runner and stand-in frames.

- Test what the player would notice: what's listed, printed or saved.
- For a bug fix, first write a test that fails without the fix.
- Cover the awkward cases: late or missing data, combat, another character, a new season.
- Make the fake client behave like the real one, including when it's inconvenient. If the game proves it wrong, fix the fake too.
- XPTracker, SoundProfiles and ColorSequence have no tests yet. Add some when you change them.

A passing test only shows the logic works against our idea of the game. Layout, event timing and real data need a check in game.

## Performance

Addons share the game's frame time, so cost matters most in code that runs often.

- React to events. Avoid `OnUpdate` and repeating timers unless something is visible or being dragged, and stop them afterwards.
- Group bursts of events, such as bag updates, into one delayed pass.
- Don't rebuild a window that's hidden.
- Where cost can be counted, test it. See "scans once for a burst of bag events" in the UseItOrLoseIt spec.

Real timing can only be measured in game. After playing for a while, run these with the addon's folder name:

```text
/dump C_AddOnProfiler.GetAddOnMetric("UseItOrLoseIt", Enum.AddOnProfilerMetric.RecentAverageTime)
/dump C_AddOnProfiler.GetAddOnMetric("UseItOrLoseIt", Enum.AddOnProfilerMetric.PeakTime)
/dump C_AddOnProfiler.GetAddOnMetric("UseItOrLoseIt", Enum.AddOnProfilerMetric.CountTimeOver5Ms)
```

The first two are in milliseconds; the third counts slow frames. All three reset on `/reload`, and clicks and mouseovers aren't measured. As a rule of thumb, the average should be close to zero when nothing is happening. If the slow-frame count keeps climbing while you play, find out why. Agents can't run these, so ask the user for the numbers when a change could affect them.

## Git

- One topic per branch and pull request. Leave unrelated changes out.
- Don't merge unless the user asks. After a merge, delete the branch locally and on GitHub.
- The game may load addons straight from a checkout through symlinks. Don't switch its branch or discard changes there without checking first; use a separate worktree.

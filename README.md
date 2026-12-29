# wow_addons

Small World of Warcraft (retail) addons, one per folder. Each folder has its own README.

## [XPTracker](XPTracker/)

Session and per-instance XP tracking: XP/hour, time to next level, a summary of each delve or dungeon run, and auto-pause while AFK. `/xpt`

<a href="XPTracker/"><img src="docs/xptracker.svg" alt="XPTracker" width="620"></a>

## [SoundProfiles](SoundProfiles/)

Saves your sound settings per audio output device and applies them when you switch devices. `/sndp`

<a href="SoundProfiles/"><img src="docs/soundprofiles.svg" alt="SoundProfiles" width="620"></a>

## [ColorSequence](ColorSequence/)

Four customizable color buttons that build a left-to-right color sequence, made for the Azta'rec memory phases in the Venomfall Deeps delve. `/cseq`

<a href="ColorSequence/"><img src="docs/colorsequence.svg" alt="ColorSequence" width="470"></a>

## [UseItOrLoseIt](UseItOrLoseIt/)

Finds season-limited and exchangeable items (Medal of Conquest, Finery Funds, Ascendant Venomstone) across your characters, and reminds you before they go to waste. `/uiol`

<a href="UseItOrLoseIt/"><img src="docs/useitorloseit.svg" alt="UseItOrLoseIt" width="620"></a>

## [ClimbRate](ClimbRate/)

Compares your Solo Shuffle and Battleground Blitz season across characters and specs: rating, win rate, rating per match and distance to the next rank. `/climb`

> Images are mockups drawn to match each addon's layout, not in-game screenshots.

## Installing

Copy (or symlink) the addon folders you want into your AddOns folder:

- macOS: `/Applications/World of Warcraft/_retail_/Interface/AddOns/`
- Windows: `C:\Program Files (x86)\World of Warcraft\_retail_\Interface\AddOns\`

Symlinking keeps the game in sync with this repo, so edits are live after `/reload` (macOS, from the repo root):

```bash
for a in XPTracker ColorSequence SoundProfiles UseItOrLoseIt ClimbRate; do ln -s "$PWD/$a" "/Applications/World of Warcraft/_retail_/Interface/AddOns/$a"; done
```

If Git then shows addon files as modified when you haven't edited them, it's probably file permissions changing. To ignore that in your clone, run `git config core.fileMode false`.

Only copy the addon folders. `docs/` holds the README images and `tests/` the unit tests; neither is an addon.

## Developing

[AGENTS.md](AGENTS.md) covers style, tests, linting and performance, for people as well as coding agents. GitHub runs `luacheck .` and `lua tests/run.lua` on every pull request.

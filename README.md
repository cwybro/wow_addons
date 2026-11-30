# wow_addons

Personal World of Warcraft (retail) addons, one per subdirectory.

| Addon | Slash | Description |
|---|---|---|
| [XPTracker](XPTracker/) | `/xpt` | Session and per-instance XP tracking, XP/hour, time to level, AFK pause |
| [ColorSequence](ColorSequence/) | `/cseq` | Four customizable color buttons that build a left-to-right color sequence |
| [SoundProfiles](SoundProfiles/) | `/sndp` | Saves sound settings per audio output device and applies them when the device changes |

## Installing

Each subdirectory is symlinked into the game's AddOns folder, so edits here are live after `/reload`:

```bash
for a in XPTracker ColorSequence SoundProfiles; do ln -s "$PWD/$a" "/Applications/World of Warcraft/_retail_/Interface/AddOns/$a"; done
```

# Sound Profiles

Save WoW sound settings per audio output device, and apply them automatically when you switch devices.

![SoundProfiles window mockup](../../docs/soundprofiles.svg)

## Install

See the [repo README](../../README.md#installing), or copy the `SoundProfiles` folder into:

- macOS: `/Applications/World of Warcraft/_retail_/Interface/AddOns/`
- Windows: `C:\Program Files (x86)\World of Warcraft\_retail_\Interface\AddOns\`

If WoW marks the addon "out of date", check your client's interface number in game with
`/dump select(4, GetBuildInfo())` and add it to the `## Interface:` line in `SoundProfiles.toc`.

## Use

Open the window with `/sndp` (or `/soundprofiles`, or the addon compartment button by the minimap).

1. In Game Menu → Options → Audio, pick your output device and set your volumes and toggles.
2. Click **Save**. If this device already has a profile, you're asked to confirm the overwrite.
3. Do the same for each other device (headphones, speakers, etc.).

With **Auto-detect** on, switching the output device (in WoW's settings, or by plugging something in) applies that device's saved profile.

**Revert** throws away unsaved changes:
- If the device has a saved profile, it goes back to that profile.
- If it doesn't, it goes back to the settings you had when the device was detected.

The window shows "N unsaved changes" while your current settings differ from the profile.

**Delete** removes the current device's profile.

### Slash commands

| Command | What it does |
|---|---|
| `/sndp` | Show or hide the window |
| `/sndp save` | Save or overwrite the current device's profile (no confirmation) |
| `/sndp revert` | Revert |
| `/sndp auto [on\|off]` | Turn auto-detect on or off, or toggle it |
| `/sndp list` | List saved profiles |
| `/sndp delete [device name]` | Delete a profile (defaults to the current device) |

## What gets saved

These are saved: master, SFX, music, ambience, dialog, and encounter-warning volumes, plus the sound toggles (enable sound, SFX, music, ambience, dialog, error speech, emotes, pet sounds, sound in background, reverb, and similar). The output device itself is the profile's key, so it isn't stored as a setting. Voice chat devices and volumes aren't included.

## Caveat: "System Default"

Profiles are keyed by the device name WoW reports. If WoW's output is set to **System Default**, WoW reports that name no matter which physical device your OS is using, so every device shares one profile. For per-device profiles, pick the actual device in WoW's audio settings.

Profiles are saved account-wide in `WTF/Account/<account>/SavedVariables/SoundProfiles.lua`.

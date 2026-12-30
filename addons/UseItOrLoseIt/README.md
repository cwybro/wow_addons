# Use It or Lose It

Finds warbound and season items that are easy to forget until their season or expansion is over, such as Medal of Conquest, Finery Funds and Ascendant Venomstone, and shows which of your characters has them.

![Use It or Lose It window mockup](../../docs/useitorloseit.svg)

## Install

See the [repo README](../../README.md#installing), or copy the `UseItOrLoseIt` folder into:

- macOS: `/Applications/World of Warcraft/_retail_/Interface/AddOns/`
- Windows: `C:\Program Files (x86)\World of Warcraft\_retail_\Interface\AddOns\`

## Use

Log in to each character once, and open a bank on each to include its bank and the Warband Bank. Then click the pocket watch on the minimap to open the window (or use `/uiol`, `/useitorloseit`, or the addon compartment). Drag the button to move it around the minimap, or hover over it to see what needs using.

| Section | What's in it |
|---|---|
| Use before the season ends | Warbound items whose tooltip names a season ("Must be used during Midnight Season 2") |
| Soulbound season items | Soulbound items labelled with a season, such as upgrade materials. Shows how many uses you have ready when the tooltip says "Consume 10..." |
| Exchange at a vendor | Warbound items whose tooltip says they can be exchanged |
| Pinned | Anything else you pinned |
| Left over from past seasons, Other warbound items, Ignored | Hidden unless "Show other, past and ignored items" is on |

Left-click an item to pin it, shift-click to mute it (still listed, no reminders), or right-click to ignore it. Click again to undo.

The **All**, **Current expansion** and **Current season** buttons narrow the list, and your choice is remembered. They don't affect reminders. "Current expansion" goes by the expansion the game assigns to each item, which can be surprising (Mark of Honor counts as Midnight).

The search box matches item names, seasons and character names, including in the hidden sections. It searches within the selected filter.

Reminders appear in chat, listing pinned items first, then items with a season deadline, then exchange tokens. The minimap button's tooltip uses the same order. At login, each item gets one line: the total across your characters, and how many the one you're playing has or, if none, who does. `/uiol list` prints the full breakdown.
- **At login:** current season items, exchange tokens from the current expansion, and pinned items, on any character.
- **Once a week:** soulbound season items, on any character that has enough to use.
- **At the bank:** the same kinds of items as at login that this character is carrying, once per session.

### Slash commands

| Command | What it does |
|---|---|
| `/uiol` | Show or hide the window |
| `/uiol find text` | Open the window and search |
| `/uiol list` | Print tracked items in chat |
| `/uiol remind` | Turn reminders on or off |
| `/uiol minimap` | Show or hide the minimap button |
| `/uiol chars` | List scanned characters |
| `/uiol forget Name-Realm` | Remove a deleted or renamed character |

## Limits

- Items are recognised by English tooltip text. On other clients, pin items by hand.
- Counts for other characters are from the last time you played them. Mail isn't scanned.
- Equippable gear is left out, and so are soulbound items with no season on their tooltip.
- "Season over" compares the item's season with the one in the Mythic+ window title. If the game doesn't report one, it goes by the PvP season number changing since the item was first seen.

Data is saved account-wide in `WTF/Account/<account>/SavedVariables/UseItOrLoseIt.lua`.

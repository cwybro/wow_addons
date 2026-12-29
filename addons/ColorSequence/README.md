# ColorSequence

Four customizable color buttons that build a left-to-right color sequence.

Built for [Azta'rec](https://www.wowhead.com/guide/midnight/delves-season-2-nemesis-boss-aztarec), the Midnight Season 2 Nemesis boss in Venomfall Deeps on the Coiled Isle. Each intermission shows a sequence of colored safe spots (5, then 6, then 7) that you have to repeat later. Click the colors as they appear, then read the sequence back. Other addons exist for this fight; this one aims to be the simplest: four buttons, a row of swatches, and a Reset.

![ColorSequence window mockup](../../docs/colorsequence.svg)

## Use

- **Left-click** a color button to add that color to the end of the sequence.
- **Right-click** a color button to pick a new color for it. Swatches already in the sequence update to match.
- **Right-click** a swatch in the sequence to remove it.
- **Reset** clears the sequence.

The sequence wraps onto new rows of 10, and the window grows to fit. Drag the window to move it; its position, visibility and button colors are saved account-wide.

## Commands

| Command | What it does |
|---|---|
| `/cseq` | Show or hide the window (also `/colorsequence`) |
| `/cseq reset` | Clear the sequence |
| `/cseq resetcolors` | Restore the default red, blue, green and yellow |
| `/cseq resetpos` | Move the window back to its default position |

The sequence itself isn't saved, so it starts empty after a `/reload` or logout.

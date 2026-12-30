# Climb Rate

Compares your rated PvP season across characters and specs, in Solo Shuffle, Battleground Blitz, 2v2 and 3v3: rating, win rate, how fast the rating is moving, and how far away the next rank is.

## Install

See the [repo README](../../README.md#installing), or copy the `ClimbRate` folder into:

- macOS: `/Applications/World of Warcraft/_retail_/Interface/AddOns/`
- Windows: `C:\Program Files (x86)\World of Warcraft\_retail_\Interface\AddOns\`

## Use

Log in to each character, and switch once to each spec you play: the game only gives solo ratings for the spec you're in. 2v2 and 3v3 have one rating per character, so any spec will do. After that, matches are recorded as you play.

Click the banner on the minimap to open the window (or use `/climb`, `/climbrate`, or the addon compartment). The character you're on is at the top, starting with the spec you're in. Below that, each bracket lists all your characters, with a gold bar beside the one you're on.

Click a column title to sort the bracket lists, hover over a row for details, and click a row for its graph. The arrows by the season name show earlier seasons.

## What the numbers mean

| Number | Meaning |
|---|---|
| Rating | Current rating for that character and bracket, and for the spec in the solo brackets |
| Rank | Current rank, and the rating still needed for the next one, as the game reports them |
| Matches | Rated matches this season. A Solo Shuffle of six rounds is one match |
| Win rate | Solo Shuffle: rounds won out of rounds played. Other brackets: matches won out of matches played |
| Rating per match | Average rating change over the last 10 shuffles or 20 matches in other brackets |

To avoid reading too much into a few games:

- **Win rate** is grey under 60 rounds of Solo Shuffle or 20 matches in other brackets. The tooltip gives the range the true rate probably lies in (95% Wilson interval).
- **Rating per match** needs at least 5 shuffles, or 10 matches in other brackets, recorded by the addon. It says climbing or falling only when the change is bigger than normal ups and downs (two standard errors). Otherwise it says steady. In simulated coin-flip matches, luck alone was still called a trend in 3 to 9% of cases.
- **Matches to the next rank** appears in the tooltip only while climbing, and assumes the pace holds. It usually won't for long, since rating slows as it nears your matchmaking rating.

Compare rows within a bracket, not between brackets. Matchmaking pulls everyone towards a 50% win rate, so rating says more about how a character is doing than win rate does. In 2v2 and 3v3, both also depend on who you play with.

### Slash commands

| Command | What it does |
|---|---|
| `/climb` | Show or hide the window |
| `/climb list` | Print the season in chat |
| `/climb raw` | Print what the game reports for the current spec |
| `/climb minimap` | Show or hide the minimap button |
| `/climb chars` | List recorded characters |
| `/climb forget Name-Realm` | Remove a deleted or renamed character from every season |

## Limits

- The game doesn't give addons ratings from past seasons. Comparisons start with the first season recorded here.
- Rating history starts when you install the addon. Season totals from before that are included, but not how you got there.
- Matches played without the addon count towards the totals, and show as one step in the history.
- Nothing is recorded between seasons, so log in to each character before a season ends.
- Matchmaking rating comes from the final scoreboard, so it's missing if you leave before that appears. 2v2 and 3v3 don't show it, because the game only gives a team average there.
- 10v10 rated battlegrounds aren't tracked.

Data is saved account-wide in `WTF/Account/<account>/SavedVariables/ClimbRate.lua`.

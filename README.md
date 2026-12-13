# Grind Matrix

A session tracker for **WoW: Forever**, with a green Matrix-style window and falling code in the header.

Grind Matrix watches one play session at a time and shows what it got you: XP per hour, how long until your next level, how many more kills that is, and everything you picked up, crafted and learned along the way. It keeps your last 20 sessions and your personal records across them.

## What it tracks

- **XP**: total, per hour, the rate over the last 10 minutes, quest XP compared with kill XP, rested XP
- **Levelling**: time to level at your current rate, kills to level, how long each level took (logged in time, kept per character)
- **Quests**: turned in (with XP and money), objectives completed, quests accepted
- **Kills**: every kill that gave XP, grouped by mob
- **Ammo**: shots fired, per kill and per hour (hunters and anyone with a ranged weapon)
- **Money**: earned, spent and net, with quest money shown separately
- **Loot**: item count, vendor value, grey junk value, materials by type (Leather, Herb, Cloth, Metal & Stone and so on), top items by value
- **Crafting**: items you made
- **Skills**: skill ups in every profession and weapon skill, with progress bars
- **Class quirks**: fun counters for each class (pockets picked, sheep made, totems dropped, blessings handed out and more), forms and stances, your most cast spells
- **Good samaritan**: helpful spells you cast on strangers in the wild, and on your group inside and outside dungeons
- **Travel and deaths**: flight paths learned, deaths
- **Personal records**: best XP per hour, most kills, most loot value, longest session and more, flagged NEW when you beat one

## Commands

| Command | What it does |
|---|---|
| `/grind` | Open or close the window |
| `/grind now`, `quests`, `kills`, `loot`, `skills`, `class`, `bests`, `history` | Open the window on that tab |
| `/grind new` | Start a fresh session (the current one goes to History) |
| `/grind report` | Print a summary to your chat window (only you see it) |
| `/grind bar` | Show or hide the summary bar |
| `/grind lock`, `/grind unlock` | Lock or unlock the summary bar (Shift drag always moves it) |
| `/grind resume N` | A login within N minutes of your last logout carries the session on (default 15, 0 to always start fresh) |
| `/grind clear yes` | Delete every past session |

`/grindmatrix` works the same as `/grind`.

Left click the summary bar to open the window, right click it for past sessions.

## Sessions

A session starts when you log in. A `/reload` keeps it running, and so does logging back in within 15 minutes (time spent logged out is not counted as play time). Logging in later starts a new session and files the old one under History, unless it was empty.

## Privacy

Everything stays on your computer. Grind Matrix sends nothing to anyone. It saves its data per character in your `WTF` folder (`SavedVariables\GrindMatrix.lua`), and `/grind report` prints only to your own chat window.

## Install

Install it with the CurseForge app or the Wago app, or download the zip from a site or from [GitHub releases](https://github.com/BCKGeo/grind-matrix/releases) and extract the `GrindMatrix` folder into `World of Warcraft\_forever_\Interface\AddOns`.

## Development

The offline tests run `Core.lua` in Lua 5.1 against stubs of the Forever API:

```
pip install "lupa>=2.8"
python tests/test_grind_matrix.py
```

Releases are built by the [BigWigs packager](https://github.com/BigWigsMods/packager) when an annotated tag is pushed.

## License

MIT, see [LICENSE](LICENSE).

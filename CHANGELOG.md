# Changelog

What changed in each version of mod-item-affixes, newest first. Each version also has its own
page under [Releases](https://github.com/Nevaden/mod-item-affixes/releases); watch the repo with
*Watch → Custom → Releases* to be notified of new ones.

**Upgrade notes** list what a server owner has to do when updating to that version. Read them for
every version you skip over, not just the newest.

## [Unreleased]

### Upgrade notes
1. **Get the new version** (`git pull`) and **rebuild the worldserver**: the Reforge Master's
   menu options now come from the database, and Reforge options are picked differently.
2. **Run the update script** (`scripts\update\update-all.bat`, Linux: `scripts/update/all.sh`).
   It now re-applies `reforge_master_npc.sql`, which carries the translations. A Reforge Master
   you already placed with `.npc add` stays where it is.

### Added
- **The Reforge Master speaks your language:** name, greeting and menu options in German,
  Simplified Chinese and Traditional Chinese (machine drafts, corrections welcome).

### Fixed
- **Reforge no longer offers the same option twice** (seen often on gems, which have a small
  stat pool). A stat shows up again only with a higher value, crits included, so each stat
  reads in rising order. When the pool runs out, the window shows one option fewer instead.

## [1.2.0] - 2026-12-25

### Upgrade notes
Do these in order. Your `scripts/config.bat` (Linux: `scripts/config.sh`) and your
`mod_item_affixes.conf` are kept.

1. **Get the new version.** In your `modules/mod-item-affixes` folder run `git pull`
   (or `git fetch --tags` then `git checkout v1.2.0`). Without git: download *Source code* from the
   release page and replace the folder's contents, then put your `scripts/config.bat` (or
   `config.sh`) back.
2. **Stop the worldserver, then rebuild and reinstall it.** This version changes the C++ code. No
   new core patches.
3. **No update script this time.** There are no database, affix data or client patch changes, and
   no new config options.
4. **Start the worldserver.**
5. **Give your players the new client addon** (`addon/ItemAffixes`, or the addon zip on the release
   page). It adds a file, so players need to restart the game, not just `/reload`. The
   `ItemAffixesToast` addon is unchanged.

### Added
- **Roll your bots' gear yourself** (mod-playerbots). Target a bot you command and type
  `/affixroll`, or right-click the minimap button → *Roll target's gear*. A window lists the bot's
  gear that still has affixes to roll; click an item to roll it with the same windows and rules as
  your own gear:
  - the options suit the bot's class and spec, and extra options and rerolls come from the bot's
    own Player Progression.
  - if your own gear is on Auto, the item is rolled for you, D3-style.
  - Progression XP from the roll goes to the bot's account, as if its owner had rolled it. Rolling
    a random bot's gear earns you nothing.
  - Only bots you command, on the same map, can be rolled. Needs `ItemAffixes.Playerbots.Enable = 1`.
- **The item you're rolling is shown** at the top of both roll windows, with its icon, name and
  tooltip.

## [1.1.0] - 2026-12-25

### Upgrade notes
Do these in order. Your `scripts/config.bat` (Linux: `scripts/config.sh`) and your
`mod_item_affixes.conf` are kept; they are not part of the repo.

1. **Get the new version.** In your `modules/mod-item-affixes` folder run `git pull`
   (or `git fetch --tags` then `git checkout v1.1.0`). Without git: download *Source code* from the
   release page and replace the folder's contents, then put your `scripts/config.bat` (or
   `config.sh`) back.
2. **Stop the worldserver, then rebuild and reinstall it** from your AzerothCore build folder.
   This version changes the C++ code. No new core patches this time.
3. **Run the update script:** `scripts\update\update-all.bat` (Linux: `scripts/update/all.sh`).
   - Required: it regenerates the affix data, which has new columns. Without it the worldserver
     stops at startup with `Unknown column 'display_spell'`.
   - On Windows it also rebuilds the client patch files in your `CLIENT_DATA_DIR`. Linux can't
     build them: run `scripts\update\client-patch.bat` on a Windows machine.
   - Non-English clients: install Python 3 first, so the client patches get every language; see
     [Installation](README.md#installation).
4. **Check the new options** in `conf/mod_item_affixes.conf.dist` and copy any you want to change
   into your `mod_item_affixes.conf`. The defaults:
   ```
   ItemAffixes.AllowPlayerRollMode = 1          # players may pick Manual or Auto for their own gear
   ItemAffixes.Playerbots.Enable = 1            # 0 leaves bots out of the affix system entirely
   ItemAffixes.Playerbots.UnownedBotsRoll = 1   # random bots nobody commands roll their gear
   ItemAffixes.Playerbots.BotsRollDefault = 1   # starting value of each player's "My bots roll" option
   ItemAffixes.SlotCountHeirloom  = 3
   ItemAffixes.HeirloomStatValuePct = 85
   ItemAffixes.HeirloomStatsOnly = 1
   ```
5. **Start the worldserver.** The new characters table `character_affix_settings` (player options)
   is created automatically.
6. **Give your players both:**
   - the new client addons (`addon/ItemAffixes` and `addon/ItemAffixesToast`, or the addon zip on
     the release page). Older addons can't read the new server messages and show raw codes
     starting with `#` instead of affix text.
   - the client patch files rebuilt in step 3. Some affix names were corrected in this version,
     and the patches now carry every language.
7. **Tell your players** the command `/roll` is now **`/affixroll`**, so it no longer clashes with
   the game's own `/roll`.

### Added
- **Your language.** The addon shows affixes, windows and chat notices in the player's client
  language. Included: English, German, Simplified Chinese and Traditional Chinese (the last three
  are machine drafts). Native speakers are welcome to correct them or add a language; see
  [Translating](README.md#translating).
- **Player options** (*Interface → AddOns → Item Affixes*, or `/affixes options`):
  - *Rolling affixes on my gear*: server default, Manual or Auto. Servers can lock this with
    `AllowPlayerRollMode = 0`.
  - *My bots roll affixes on their gear* (mod-playerbots): whether the bots you command roll
    affixes, suited to their own class and spec. Based on work by Rykaerdoe.
- **Minimap button.** Left-click opens Player Progression, right-click opens a menu with
  Progression, Reforge Master and Options. Drag it to move it; hide it in the options.
- **Heirloom affixes,** with their own slot count and stat scaling.
- GM commands `.affix botroll bot <name>`, `.affix botroll group` and `.affix botroll raid`.
- Talent affix ranks in DragonUI's talent frame.
- `patches/core.patch`: the core changes as a git patch, for Linux servers without PowerShell.

### Fixed
Most of these come from the Kainodyn fork, by Hallvar.
- Many class and talent affixes used the wrong spell masks or values, so they did nothing or
  boosted the wrong spell. All were checked against the game data.
- DoT and HoT talent affixes did nothing.
- Primary stat affixes now apply like stats on gear. Move Speed and pet Health affixes were being
  overwritten by the core.
- Imprints cast max-rank spells at low level; Arcane Shot variants did the same.
- Feral Spirit's Alpha wolf stayed after unequipping; `.imprint extract` gave the item back after a
  relog; disenchanting an imprinted item with full bags lost the Rune.
- The Hurricane damage affix could never roll.
- Low item levels found no stat affix to roll.
- Affix lines disappeared from Shift-compare tooltips.
- A SQL injection in the auction house peek, and gear inspection with no range limit.
- Crashes from affix state shared between map threads.
- Builds against cores with SpellHistory (AzerothCore #28578).
- `reset_item_affixes.sql` no longer runs automatically; it is now in `data/sql/manual`.

### Removed
- `SPELLS_REFERENCE.csv` (extracted game data) is no longer shipped.

## [1.0.0] - 2026-09-05

First tagged version: the state of the mod before version numbers were used. Includes D3-style and
Manual loot modes, class, stat and talent affixes, the Reforge Master, Player Progression,
Imprints, and the ItemAffixes and ItemAffixesToast addons.

[Unreleased]: https://github.com/Nevaden/mod-item-affixes/compare/v1.2.0...HEAD
[1.2.0]: https://github.com/Nevaden/mod-item-affixes/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/Nevaden/mod-item-affixes/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/Nevaden/mod-item-affixes/releases/tag/v1.0.0

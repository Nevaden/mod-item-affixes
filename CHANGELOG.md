# Changelog

What changed in each version of mod-item-affixes, newest first. Each version also has its own
page under [Releases](https://github.com/Nevaden/mod-item-affixes/releases); watch the repo with
*Watch → Custom → Releases* to be notified of new ones.

**Upgrade notes** list what a server owner has to do when updating to that version. Read them for
every version you skip over, not just the newest.

## [1.1.0] - 2026-12-25

### Upgrade notes
1. **Stop the worldserver and rebuild it.** This version changes the C++ code.
2. **Run the update script:** `scripts\update\update-all.bat` (Linux: `scripts/update/all.sh`).
   Required: it regenerates the affix data with new columns. Without it the worldserver stops at
   startup with `Unknown column 'display_spell'`.
3. **The new characters table `character_affix_settings`** (player options) is created
   automatically when the worldserver starts.
4. **New options in `mod_item_affixes.conf.dist`.** Copy any you want to change into your
   `mod_item_affixes.conf`; the defaults are shown:
   ```
   ItemAffixes.AllowPlayerRollMode = 1          # players may pick Manual or Auto for their own gear
   ItemAffixes.Playerbots.Enable = 1            # 0 leaves bots out of the affix system entirely
   ItemAffixes.Playerbots.UnownedBotsRoll = 1   # random bots nobody commands roll their gear
   ItemAffixes.Playerbots.BotsRollDefault = 1   # starting value of each player's "My bots roll" option
   ItemAffixes.SlotCountHeirloom  = 3
   ItemAffixes.HeirloomStatValuePct = 85
   ItemAffixes.HeirloomStatsOnly = 1
   ```
5. **Give your players the new client addon** (`addon/ItemAffixes`, or the addon zip on the
   release page). Older addons can't read the new server messages and show raw codes such as
   `#S,4,25` instead of affix text.
6. **Non-English clients:** install Python 3 so the patch scripts can fill in every language; see
   [Installation](README.md#installation). The command `/roll` is now **`/affixroll`**, so it no
   longer clashes with the game's own `/roll`.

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

[1.1.0]: https://github.com/Nevaden/mod-item-affixes/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/Nevaden/mod-item-affixes/releases/tag/v1.0.0

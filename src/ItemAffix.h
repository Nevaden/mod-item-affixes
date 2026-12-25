#pragma once

#include "Common.h"
#include "DataMap.h"
#include "Player.h"     // SpellModifier, SpellModType (107=FLAT, 108=PCT), SpellModOp
#include "SpellDefines.h" // SpellModOp enum values
#include "Util.h"
#include <mutex>
#include <set>
#include <atomic>
#include <shared_mutex>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

// Version of the text protocol the server speaks to the addon, sent in CONFIG.
// 1 = finished English text; 2 = language-neutral tokens the addon renders per
// locale (addon/ItemAffixes/AffixText.lua, docs/I18N_PLAN.md).
constexpr uint32 AFFIX_TEXT_PROTOCOL = 2;

// SpellModOp: SPELLMOD_CASTING_TIME=10  (from SpellDefines.h)
// SpellModType: SPELLMOD_FLAT=107, SPELLMOD_PCT=108  (from Player.h — these equal aura type IDs)

enum AffixType : uint8
{
    AFFIX_TYPE_SPELLMOD  = 0,  // allocates SpellModifier* per effect
    AFFIX_TYPE_STAT      = 1,  // calls HandleStatFlatModifier / ApplyRatingMod / etc.
    AFFIX_TYPE_SPELL_SWAP = 2, // replaces a base spell with a custom variant on equip
};

// D3 loot mode only (ItemAffixes.LootMode=1) — which bucket an affix rolls
// into. Manual mode ignores this entirely. 0=auto lets the default-by-type
// rule decide (SPELLMOD/SPELL_SWAP -> prefix, STAT -> suffix); the JSON
// "loot_bucket" field can force either bucket per-affix for later curation.
enum AffixLootBucket : uint8
{
    AFFIX_LOOT_BUCKET_AUTO   = 0,
    AFFIX_LOOT_BUCKET_PREFIX = 1,
    AFFIX_LOOT_BUCKET_SUFFIX = 2,
};

// One talent affix definition loaded from talent_affix_def (world DB).
struct TalentAffixDef
{
    uint32      id;
    std::string name;
    uint32      classMask;      // bit (1 << (classId-1)); 0 = any class
    int8        specTree;       // -1 = any spec; 0/1/2 = required dominant tree
    uint8       maxRank;        // talent's max rank in the game
    uint8       spellFamily;    // SpellFamilyName enum value
    uint32      familyFlags[3]; // SpellClassOptions.SpellClassMask
    uint32      carrierSpell;   // a real spell from this family (for IsAffectedBySpellMod)
    uint8       spellmodOp;     // SpellModOp value
    uint8       spellmodType;   // SpellModType: 107=SPELLMOD_FLAT, 108=SPELLMOD_PCT
    int32       valuePerRank;   // spellmod magnitude per rolled rank (e.g. -100 ms)
    uint8       itemCategory;   // AffixItemCategory — 0=any; 8=DAGGER (daggers + non-weapons)
    // i18n (issue #1): what the addon names this talent with, instead of `name`.
    // talentSpellId = rank-1 spell of the talent (client localizes it via GetSpellInfo);
    // qualifierSpellId narrows it ("Blood Spatter (Garrote)"); displayLabel = addon
    // LABEL_ key for talents that do not exist under that name. All empty = send `name`.
    uint32      talentSpellId    = 0;
    uint32      qualifierSpellId = 0;
    std::string displayLabel;
};

// Item category filter for stat affixes (determines which item types can roll the affix).
// ITEM_CAT_WEAPON covers both WEAPON_1H and WEAPON_2H in ItemMatchesCategory().
enum AffixRoleGroup : uint8
{
    AFFIX_ROLE_ANY      = 0,   // rolls for any role (default)
    AFFIX_ROLE_CASTER   = 1,
    AFFIX_ROLE_PHYSICAL = 2,
    AFFIX_ROLE_TANK     = 4,
    AFFIX_ROLE_HEALER   = 8,
    AFFIX_ROLE_RANGED   = 16,  // physical ranged (Hunter + custom ranged classes)
};

enum AffixItemCategory : uint8
{
    ITEM_CAT_ANY        = 0,  // rolls on any equippable item
    ITEM_CAT_WEAPON_1H  = 1,  // one-handed weapons (INVTYPE_WEAPON/WEAPONMAINHAND/WEAPONOFFHAND/SHIELD)
    ITEM_CAT_WEAPON_2H  = 2,  // two-handed weapons and ranged (INVTYPE_2HWEAPON/RANGED)
    ITEM_CAT_WEAPON     = 3,  // any weapon (1H or 2H — matched by ItemMatchesCategory)
    ITEM_CAT_ARMOR      = 4,  // head/shoulder/chest/waist/legs/feet/hands/wrist/back/cloak/holdable (includes boots)
    ITEM_CAT_JEWELRY    = 5,  // neck/finger/trinket
    ITEM_CAT_WAND       = 6,  // INVTYPE_RANGEDRIGHT (wand slot)
    ITEM_CAT_BOOTS      = 7,  // boots only (INVTYPE_FEET) — subset of ARMOR
    ITEM_CAT_DAGGER     = 8,  // daggers only when weapon; non-weapon items always pass through
};

enum GenericStatOp : uint8
{
    GSTAT_STAMINA          = 0,
    GSTAT_STRENGTH         = 1,
    GSTAT_AGILITY          = 2,
    GSTAT_INTELLECT        = 3,
    GSTAT_SPIRIT           = 4,
    GSTAT_ATTACK_POWER     = 5,
    GSTAT_RANGED_AP        = 6,
    GSTAT_SPELL_POWER      = 7,
    GSTAT_MP5              = 8,
    GSTAT_ARMOR            = 9,
    GSTAT_CRIT_RATING      = 10,  // fans out to CR_CRIT_MELEE + RANGED + SPELL
    GSTAT_HASTE_RATING     = 11,  // fans out to CR_HASTE_MELEE + RANGED + SPELL
    GSTAT_HIT_RATING       = 12,  // fans out to CR_HIT_MELEE + RANGED + SPELL
    GSTAT_DODGE_RATING     = 13,
    GSTAT_DEFENSE_RATING   = 14,
    GSTAT_PARRY_RATING     = 15,
    GSTAT_EXPERTISE_RATING = 16,
    GSTAT_ARMOR_PEN_RATING = 17,
    GSTAT_MOVE_SPEED       = 18,  // flat percent bonus to run speed (value=10 → +10%)
    GSTAT_LIFE_LEECH            = 19,  // reserved — not yet implemented in ApplyGenericStat
    GSTAT_HP5                   = 20,  // health regeneration per 5 seconds
    GSTAT_DAMAGE_REDUCTION_PCT  = 21,  // % reduction to all incoming damage (tracked in _damageReductionPct)
    // Pet-focused stats — applied to the player's active summon
    GSTAT_PET_COOLDOWN_PCT      = 22,  // % reduction to pet ability cooldowns (OnAllCreatureUpdate)
    GSTAT_PET_HEALTH_PCT        = 23,  // % increase to pet max health
    GSTAT_PET_DAMAGE_PCT        = 24,  // % increase to all pet damage dealt (UnitScript hook)
    GSTAT_PET_DMGRED_PCT        = 25,  // % reduction to all damage taken by pet (UnitScript hook)
    GSTAT_PET_ATTACKSPEED_PCT   = 26,  // % increase to pet attack speed (faster attacks)
    GSTAT_MAX_HEALTH            = 27,  // flat bonus to max health (Player Progression's Flat HP node)
};

enum ItemAffixLootMode : uint8
{
    LOOT_MODE_MANUAL = 0,  // current behavior: items drop UNROLLED, player picks via the roll UI
    LOOT_MODE_D3     = 1,  // items arrive fully rolled and APPLIED on pickup, no player interaction
};

// A player's own roll-mode choice (character_affix_settings.roll_mode).
enum AffixRollPref : uint8
{
    ROLL_PREF_SERVER = 0,  // follow ItemAffixes.LootMode
    ROLL_PREF_MANUAL = 1,  // pick from options in the roll UI
    ROLL_PREF_AUTO   = 2,  // roll and apply on pickup (spec-aware, same as LootMode=1)
};

enum AffixRollState : uint8
{
    AFFIX_ROLL_UNROLLED = 0,   // slot exists, not yet rolled
    AFFIX_ROLL_PENDING  = 1,   // options sent to client, awaiting pick
    AFFIX_ROLL_APPLIED  = 2,   // affix chosen and active
};

struct AffixEffect
{
    uint8        op;    // SpellModOp value; 255 = inactive slot
    SpellModType type;
    int32        value;
};

struct AffixDefinition
{
    uint32      id;
    std::string name;
    uint32      weight;
    uint32      minQuality;       // ITEM_QUALITY_NORMAL=1, ITEM_QUALITY_UNCOMMON=2, etc.
    uint32      spellFamily;      // SpellFamilyName enum value
    uint32      spellFamilyFlags[3];
    uint32      carrierSpellId;   // real spell so IsAffectedBySpellMod resolves family
    AffixEffect effects[4];       // [0]=primary; op==255 marks slot inactive
    // -- stat affix fields --
    AffixType   affixType;        // AFFIX_TYPE_SPELLMOD or AFFIX_TYPE_STAT
    uint8       statOp;           // GenericStatOp (only used when affixType==STAT)
    uint8       itemCategory;     // AffixItemCategory (ITEM_CAT_ANY=0 = rolls on anything)
    uint8       specTree;         // 255=no restriction; 0/1/2=dominant talent tree required
    uint8       roleMask;         // AffixRoleGroup bitmask; 0=any role
    uint32      classMask;        // (1<<(classId-1)) bitmask; 0 = any class
    AffixLootBucket lootBucket;   // D3 loot mode only; AFFIX_LOOT_BUCKET_AUTO by default
    // SPELL_SWAP chain scaling: index = chainCount-1, pair = (soloSpell, comboSpell).
    // Loaded from spell_swap_chain_spells. Empty = use effects[0]/[1] only (no scaling).
    std::vector<std::pair<uint32, uint32>> chainSwapSpells;
    // i18n (issue #1): the addon renders "<display name>: <effect phrases>" itself.
    // displaySpell (else carrierSpellId) is shown by its client-localized name, or
    // displayLabel names an addon LABEL_ key instead. displayKeys holds one phrase key
    // per active effect in effects[] order ("-" = not shown). Empty = send `name` as is.
    uint32                   displaySpell = 0;
    std::string              displayLabel;
    std::vector<std::string> displayKeys;
};

struct ActiveStatMod
{
    uint8 statOp;   // GenericStatOp — which stat
    int32 value;    // magnitude that was applied (needed for removal)
};

// Per-player transient state: tracks active SpellModifiers and stat mods keyed by item GUID.
// Cleared automatically when the DataMap is destroyed (session end).
struct ItemAffixPlayerData : public DataMap::Base
{
    // item GUID (GetGUID().GetRawValue()) -> SpellModifiers currently applied
    std::unordered_map<uint64, std::vector<SpellModifier*>> activeMods;
    // item GUID -> generic stat mods currently applied
    std::unordered_map<uint64, std::vector<ActiveStatMod>>  activeStatMods;
    // item GUID -> talent affix SpellModifiers currently applied
    std::unordered_map<uint64, std::vector<SpellModifier*>> activeTalentMods;
    // gear item GUID -> stat mods from socketed gem affixes
    std::unordered_map<uint64, std::vector<ActiveStatMod>>  activeGemStatMods;

    // --- Imprint system ---
    // item GUID -> imprintId for all currently equipped items that carry an Imprint
    std::unordered_map<uint64, uint32>                      activeImprints;
    // item GUID -> SpellModifiers allocated by an Imprint effect on equip
    std::unordered_map<uint64, std::vector<SpellModifier*>> activeImprintMods;

    // Feral Spirit: Alpha — GUID of the permanent alpha wolf, for cleanup on unequip
    ObjectGuid feralAlphaWolfGuid;
    // Eternal Elemental — GUID of the permanent Water Elemental, for cleanup on unequip
    ObjectGuid eternalElementalGuid;
    // Ancient Tiger — GUID of the permanent spirit tiger, for cleanup on unequip
    ObjectGuid ancientTigerGuid;

    // --- Spell-swap system ---
    // base spell ID -> variant spell ID currently taught to the player.
    // Populated by CollectAndApplySpellSwaps; cleared by RemoveSpellSwaps.
    std::unordered_map<uint32, uint32> activeSpellSwaps;

    // OnPlayerUpdate countdown for CheckEquipmentConsistency (ms).
    uint32 equipCheckTimer = 0;
};

// Persisted affix record: one row in item_affix table (applied affixes only)
struct ItemAffixRecord
{
    uint32 affixId;
    int32  rolledValue;  // 0 for spellmod affixes; rolled stat magnitude for AFFIX_TYPE_STAT
};

// affixId values >= IMPRINT_OPT_OFFSET encode an Imprint roll option rather than a normal affix.
// Real affix IDs are small sequential integers that will never reach this value.
static constexpr uint32 IMPRINT_OPT_OFFSET = 100000u;

// One option in a pending roll — id + the value already rolled for it.
// Stored as "id:val:crit,..." in pending_opts so the exact value is
// displayed to the player and applied without re-rolling.
struct PendingOpt
{
    uint32 affixId;
    int32  rolledValue;  // STAT: magnitude; SPELLMOD: 0=plain, 150=2H, 200=crit, 250=2H+crit
    bool   isCrit;       // true if this option landed a crit roll (drives ! prefix in OPTS)

    bool   IsImprint()    const { return affixId >= IMPRINT_OPT_OFFSET; }
    uint32 GetImprintId() const { return affixId - IMPRINT_OPT_OFFSET; }
};

// Full per-slot state including unrolled/pending slots
struct AffixSlotInfo
{
    uint8                   rollState;             // AffixRollState
    uint32                  affixId     = 0;       // 0 if not yet applied
    int32                   rolledValue = 0;
    std::vector<PendingOpt> pendingOpts;           // populated when PENDING
    uint8                   rerollsRemaining = 0;  // rerolls left for this pending slot
    uint8                   lockedMask       = 0;  // bitmask: bit N = option N is locked
    int8                    pendingSpec      = -1; // spec tree from addon at roll time; -1=dominant tree
    bool                    isCrit           = false; // true if rolledValue came from a crit roll (persisted -- see item_affix.is_crit)
};

// Output of BuildEligibleAffixPools -- the three candidate buckets RollAffixId
// picks from, and also what the Reforge preview panel enumerates directly
// (no picking) instead of rolling. See ItemAffix.h::BuildEligibleAffixPools.
struct EligibleAffixPools
{
    std::vector<uint32> knownSpecClass;  // class affixes for the resolved spec (or specTree=255), spell known
    std::vector<uint32> knownOtherSpec;  // class affixes for other specs of the same class, spell known
    std::vector<uint32> knownGeneric;    // stat/generic affixes, always usable
};

// Reforge NPC lock-in state for one item (item_reforge_state). See
// docs/REFORGE_PLAN.md.
struct ReforgeState
{
    bool   exists      = false;  // false = item never reforged; any currently-APPLIED prefix/suffix slot is eligible
    uint8  lockedSlot   = 0;      // only meaningful when exists=true
    uint32 rerollCount  = 0;      // times already reforged; only meaningful when exists=true
};

enum class ReforgeRollResult : uint8
{
    OK = 0,
    ERR_NOT_APPLIED,          // affixSlot isn't a currently-APPLIED prefix/suffix slot
    ERR_WRONG_SLOT,           // item is already locked to a different slot
    ERR_INSUFFICIENT_GOLD,
};

enum class ReforgePickResult : uint8
{
    OK = 0,
    ERR_NO_PENDING,           // no candidates on file (never rolled, or already picked)
    ERR_WRONG_SLOT,           // affixSlot doesn't match the item's locked slot
    ERR_INVALID_INDEX,        // optIdx out of range for the persisted candidate list
};

class ItemAffixMgr
{
public:
    static ItemAffixMgr* instance();

    void LoadAffixTemplates();

    // Initialize affix slots for a newly acquired item (all start UNROLLED).  No-op if already initialized.
    void InitItemSlots(Player* player, Item* item);
    void Upgrade2HSlots(Player* player, Item* item);     // adds the extra 2H slot to one pre-existing item
    void UpgradeAll2HSlots(Player* player);              // iterates all player items and calls Upgrade2HSlots
    void RescaleHeirloomItem(Player* player, Item* item);      // re-derives one heirloom's applied stat affixes for the player's current level
    void RescaleAllEquippedHeirlooms(Player* player);          // calls RescaleHeirloomItem for every equipped item, then syncs once

    // Roll a talent affix at first-roll time.  specOverride: 0/1/2=explicit tree, -1=use dominant.
    // No-op if item quality < rare, talent affix already assigned, or no eligible defs exist.
    // Blues: 50% chance.  Purple+: 100% chance.
    void InitTalentAffix(Player* player, Item* item, int8 specOverride = -1, uint8 affixSlot = 0,
                          bool includeOtherSpecWeighted = false, uint32 ownSpecWeight = 1);

    // Send CONFIG message to client with server-side feature toggle flags.
    void SendConfig(Player* player);

    // ---- Per-player options (character_affix_settings, addon options panel) ----
    // Loaded on login, dropped on logout. Bots never load any: their behavior
    // follows the player commanding them (see BotMayRoll).
    void  LoadPlayerSettings(Player* player);
    void  ForgetPlayerSettings(uint64 playerGuid);
    // SETTINGS|rollPref|effectiveLootMode|botsRoll|botOptionShown|rollPrefAllowed
    void  SendSettings(Player* player);
    // Client "SET|<key>|<value>": key rollmode (0 server default, 1 manual, 2 auto)
    // or botsroll (0/1).
    void  HandleSettingChange(Player* player, std::string const& key, std::string const& value);
    // LOOT_MODE_MANUAL or LOOT_MODE_D3 for this player right now: the player's own
    // choice if they made one (and AllowPlayerRollMode is on), else ItemAffixes.LootMode.
    // Bots: D3 when BotMayRoll, else MANUAL (slots stay UNROLLED until allowed).
    uint8 GetEffectiveLootMode(Player* player) const;

    // ---- Playerbots ----
    // A bot is any character without a real client (headless session) --
    // mod-playerbots random and alt bots alike. No mod-playerbots dependency.
    static bool IsBot(Player* player);
    // ItemAffixes.Playerbots.Enable = 0: bots skip every affix hook entirely.
    bool  IsExcludedBot(Player* player) const;
    bool  IsPlayerbotsEnabled() const { return _playerbotsEnable; }
    // The real player commanding a bot (mod-playerbots master, else the leader
    // of its group if that is a real player), or nullptr for an unowned bot.
    static Player* GetBotOwner(Player* bot);
    // Whether this bot's gear may roll affixes: its owner's "bots roll" option,
    // or ItemAffixes.Playerbots.UnownedBotsRoll for a bot nobody commands.
    bool  BotMayRoll(Player* bot) const;
    // Roll every UNROLLED slot of an item right away (APPLIED), same rolls as
    // auto mode. PENDING/APPLIED slots are never touched. Returns slots rolled.
    // Idea and first version: Rykaerdoe (.affix botroll).
    uint8 RollUnrolledSlots(Player* player, Item* item);
    // RollUnrolledSlots on everything equipped and in bags. Returns items rolled.
    uint32 RollAllUnrolledItems(Player* player);
    // After a player turns "bots roll" on: roll the bots they command now.
    // Only bots in their group on their own map (same map thread).
    uint32 RollBotsOwnedBy(Player* owner);
    // A bot joined a group: remember it, and roll its UNROLLED gear on its own
    // next update (RollQueuedBot, called from OnPlayerUpdate) -- the group hook
    // can run on another map's thread. Non-bots are dropped when consumed.
    void  QueueBotRoll(ObjectGuid guid);
    void  RollQueuedBot(Player* player);

    // Damage reduction % tracking for GSTAT_DAMAGE_REDUCTION_PCT affixes.
    void  ApplyDamageReduction(uint64 guid, int32 value, bool apply);
    int32 GetDamageReductionPct(uint64 guid) const;

    // Pet stat buff tracking for GSTAT_PET_* affixes.
    void  ApplyPetStatBuff(uint64 ownerGuid, uint8 statOp, int32 value, bool apply);
    void  ApplyPetStatDelta(Creature* pet, GenericStatOp statOp, int32 value, bool apply);
    void  ApplyBuffsToPet(Creature* pet, Player* owner);
    int32 GetPetDamagePct(uint64 ownerGuid) const;
    int32 GetPetDmgRedPct(uint64 ownerGuid) const;
    int32 GetPetCooldownPct(uint64 ownerGuid) const;

    // Apply talent affix SpellMods for this item.  Called on equip (via ReapplyAllEquipped).
    void ApplyTalentAffixes(Player* player, Item* item);

    // Remove talent affix SpellMods for this item.  Called on unequip (via SyncAffixes).
    void RemoveTalentAffixes(Player* player, Item* item);

    // Apply SpellMods/stats for all affixes on this item.  Called on equip.
    void ApplyAffixes(Player* player, Item* item);

    // Remove and free SpellMods/stats for this item.  Called on unequip.
    void RemoveAffixes(Player* player, Item* item);

    // Apply/remove gem-transferred stat bonuses for a gear item.  Called on equip/unequip
    // and immediately after gem socketing.
    void ApplyGemAffixes(Player* player, Item* gearItem);
    void RemoveGemAffixes(Player* player, Item* gearItem);

    // Called by the OnPlayerSocketGem script hook just before the gem item is destroyed.
    void OnSocketGem(Player* player, Item* gearItem, Item* gemItem, uint8 socketSlot);

    // Reapply mods for every currently equipped item.  Called on login.
    // excludeGuid: skip this item during both apply and spell-swap phases (used by unequip hook).
    void ReapplyAllEquipped(Player* player, ObjectGuid excludeGuid = ObjectGuid::Empty);

    // Remove all active mods for a player.  Called before logout.
    void RemoveAllActiveMods(Player* player);

    // Remove ALL active mods then reapply for every currently equipped item.
    // excludeGuid: passed to ReapplyAllEquipped to exclude the item being unequipped.
    void SyncAffixes(Player* player, ObjectGuid excludeGuid = ObjectGuid::Empty);

    // Full resync of affixes, imprints and progression SP after an equipment
    // change that did not go through OnPlayerEquip/OnPlayerUnequip.
    void ResyncEquipment(Player* player);

    // OnPlayerUpdate: once per second, resync if any tracked item GUID is no
    // longer equipped. OnPlayerUnequip only fires from Player::SwapItem, so an
    // equipped item moved by the bag-button autostore opcode or destroyed
    // would otherwise keep its mods until the next equip or relog.
    void CheckEquipmentConsistency(Player* player, uint32 diff);

    AffixDefinition const* GetAffixDef(uint32 id) const;

    // Apply/remove one generic stat value directly on a player, independent of any
    // item — used by PlayerProgressionMgr for permanent talent-granted stat bonuses.
    // apply=false must be called with the exact same value that was applied; see
    // ApplyGenericStat (ItemAffix.cpp) for per-statOp behavior.
    void ApplyPlayerStat(Player* player, uint8 statOp, int32 value, bool apply);

    // Addon message protocol entry point.  Called from OnPlayerBeforeSendChatMessage.
    void HandleAddonMessage(Player* player, std::string const& payload);
    // BOT|<botGuidLow>|<cmd>|...: the owner rolls a bot's gear with the normal
    // roll flow (docs/BOT_ROLL_PLAN.md). <cmd> = ITEMS (list the bot's gear with
    // open slots) or ROLL/PICK/REROLL/LOCK/DATA, run with the bot as the roller;
    // the replies go to the owner between BOTCTX|<low>|<name> and BOTCTX|0.
    void HandleBotCommand(Player* owner, std::vector<std::string_view> const& parts);
    void SendBotItems(Player* owner, Player* bot);

    // Generic "send this raw payload as an AFXM addon message" helper. Public
    // so external scripts (e.g. the Reforge NPC's gossip handler) can push a
    // client-bound message without duplicating the addon-message plumbing.
    void SendAddonMsg(Player* player, std::string const& payload);
    // A chat line the addon renders in the player's language: MSG|#E,<code>[,args].
    // Args never contain ',' or '|'; I<id> = imprint name, N<entry> = item name.
    void SendNotice(Player* player, std::string const& token);

    // Push current affix slot state for one item to the client.
    void SendItemStatus(Player* player, Item* item, std::string const& extraTalentLine = "");

    // Re-sends DATA for every equipped/bagged item with affix slots — used so
    // client-cached hints that depend on Player Progression state (currently:
    // classSkillsBlocked) update live on invest/respec instead of only at next
    // login. Called from PlayerProgressionMgr's INVEST/RESPEC handlers.
    void RefreshAllItemStatus(Player* player);

    // --- Reforge NPC (docs/REFORGE_PLAN.md). Stage 1: core engine (done).
    // Stage 2: network protocol, below IsClassAffixesBlocked-adjacent code
    // in ItemAffixScripts-style HandleAddonMessage dispatch. ---

    // Reads item_reforge_state for this item. exists=false means never
    // reforged -- any currently-APPLIED prefix/suffix slot is eligible.
    ReforgeState GetReforgeState(uint64 itemGuid) const;

    // cost = baseCost{itemQuality} * (1 + timesAlreadyReforged * 0.5).
    uint32 GetReforgeCost(uint32 itemQuality, uint32 timesAlreadyReforged) const;

    // The paid, committing step (see "Cost & commit timing" in the plan
    // doc). Charges GetReforgeCost, then creates/updates item_reforge_state
    // (locks the slot on first call, increments reroll_count on later
    // calls), then generates and persists candidate options (current value
    // first, then fresh rolls from the same bucket) to
    // item_reforge_state.pending_opts -- also returned via outOptions so
    // the protocol layer doesn't need a second query to report them.
    // Non-OK results charge nothing and change nothing.
    ReforgeRollResult RollReforgeOptions(Player* player, Item* item, uint8 affixSlot,
                                          std::vector<PendingOpt>* outOptions = nullptr);

    // The only step that writes a new value to item_affix. Reads back the
    // candidates RollReforgeOptions persisted, verifies affixSlot matches
    // the locked slot and optIdx is in range (never trusts a
    // client-supplied affix_id/value directly), writes the chosen
    // candidate, clears pending_opts. If this is never called at all,
    // item_affix simply keeps its current value -- no separate cancel
    // path needed.
    ReforgePickResult CommitReforgePick(Player* player, Item* item, uint8 affixSlot, uint32 optIdx);

    // Stage 5 (preview panel): every affix eligible for this slot's bucket
    // (wantPrefix=true = class/spellmod bucket, false = stat/generic bucket)
    // given this exact player+item context right now -- deduped, no
    // picking, no rolling, no cost, no side effects. Resolves spec/role/
    // mainStat/classAffixesBlocked the same way RollReforgeOptions does
    // (including the ignoreClassAffixMaxPerItem bypass) so the preview
    // always matches what a real reroll of this slot could actually
    // produce.
    std::vector<uint32> GetEligibleAffixesForPreview(Player* player, Item* item, bool wantPrefix);

    // Reset all affix rows for an item and re-initialize with UNROLLED slots.
    // Called by .affix reroll command.
    void RerollItem(Player* player, Item* item);

    // Mark/clear "pending reroll" mode: next ROLL message rerolls the item instead of rolling.
    void  SetPendingReroll(uint64 playerGuid);
    bool  IsPendingReroll(uint64 playerGuid) const;
    void  ClearPendingReroll(uint64 playerGuid);

    // Mark/clear "mid quest-reward" state, driven by the core's
    // OnPlayerBeforeQuestReward (set) / OnPlayerQuestComputeXP (clear) hooks --
    // see ItemAffixScripts.cpp. Lets InitItemSlots tell a quest-reward item
    // apart from any other newly-stored item, for D3ExcludeQuestRewards.
    void SetQuestRewardInProgress(uint64 playerGuid, bool inProgress);
    bool IsQuestRewardInProgress(uint64 playerGuid) const;

private:
    // Roll N distinct affix IDs for a pending slot; sets row to PENDING and sends OPTS.
    void HandleRollRequest(Player* player, Item* item, uint8 affixSlot,
                           uint8 type = 0, int8 spec = -1, uint8 role = 0, uint8 mainStat = 0);

    // Re-roll all unlocked options in the current pending slot; decrements rerolls_remaining.
    // type: 0=any, 1=stats-only, 2=class-skills-only  (same semantics as HandleRollRequest)
    void HandleRerollRequest(Player* player, Item* item, int8 spec,
                             uint8 type = 0, uint8 role = 0, uint8 mainStat = 0);

    // Toggle the lock bit for one pending option; re-sends OPTS with updated lockedMask.
    void HandleLockToggle(Player* player, Item* item, uint8 optIdx, bool locked);

    // Apply a chosen option from a PENDING slot; sets row to APPLIED.
    void HandlePickOption(Player* player, Item* item, uint8 affixSlot, uint8 optIdx);

    uint32 RollAffixId(uint32 itemQuality, Player* player, Item* item,
                       bool genericsOnly = false, uint8 classBoost = 0,
                       bool classOnly = false,
                       uint8 preferredRole = 0, uint8 preferredMainStat = 0,
                       int8 spec = -1, uint32 ownSpecWeight = 1,
                       bool ignoreClassAffixMaxPerItem = false);

    // Eligibility-filtering core shared by RollAffixId (which then picks one)
    // and the Reforge preview panel (which lists all of them). resolvedSpec
    // and classAffixesBlocked are pre-resolved by the caller (RollAffixId
    // already does this itself before calling in; the preview panel does the
    // same resolution independently) rather than re-derived here, so this
    // function has no player-state-resolution side effects of its own.
    EligibleAffixPools BuildEligibleAffixPools(uint32 itemQuality, Player* player, Item* item,
                       bool genericsOnly, bool classOnly,
                       uint8 preferredRole, uint8 preferredMainStat,
                       int8 resolvedSpec, bool classAffixesBlocked);

    // LootMode=1 only -- called from InitItemSlots. Rolls and APPLIES every
    // new slot in [existingCount, numSlots) immediately, split into a
    // prefix/suffix bucket. See docs/D3_LOOT_MODE_PLAN.md.
    void AutoRollD3Item(Player* player, Item* item, uint8 existingCount, uint8 numSlots, bool isGem);
    // Shared source of truth for both RollAffixId's own filtering and the DATA packet's
    // "classSkillsBlocked" flag, so the addon can hide the dead-end Class Skills selector
    // before the player ever picks it. item may be null (only the ProgressionGateClassAffixes
    // check applies then).
    bool IsClassAffixesBlocked(Player* player, Item* item, bool ignoreMaxPerItem = false);
    float GetQualityFraction(uint32 quality) const;
    std::vector<AffixSlotInfo>  LoadAffixSlots(uint64 itemGuid);
    std::vector<ItemAffixRecord> LoadItemAffixes(uint64 itemGuid);
    void PersistAffix(uint64 itemGuid, uint8 slot, uint32 affixId, int32 rolledValue);

    std::string BuildAffixDisplayString(AffixDefinition const* def, int32 rolledValue);
    std::string BuildTalentDisplayString(TalentAffixDef const& def, int32 ranks) const;
    void SendRollOptions(Player* player, Item* item, uint8 affixSlot, std::vector<PendingOpt> const& opts,
                         uint8 rerolls, uint8 lockedMask);

    // Appends slot entries, talent affix lines, and imprint to msg for any read-only
    // affix query (PEEK / PEEKUNIT / PEEKAUCTION / PEEKUNITALL / TRADEGUID).
    // slots must already be loaded via LoadAffixSlots(rawGuid).
    void AppendAffixPayload(std::string& msg, uint64 rawGuid,
                            std::vector<AffixSlotInfo> const& slots);

    // Scan all equipped items for SPELL_SWAP affixes and apply the correct variant.
    // Called as a post-pass from ReapplyAllEquipped so the full equipped state is visible.
    // excludeGuid: skip this item during the scan (used when the hook fires before slot vacates).
    void CollectAndApplySpellSwaps(Player* player, ObjectGuid excludeGuid = ObjectGuid::Empty);

    // Restore original spells for all active swaps. No longer called automatically; kept for
    // internal use by ForceReapplySpellSwaps.
    void RemoveSpellSwaps(Player* player, ItemAffixPlayerData* data);

    // Hard-reset: strip all known variants unconditionally, then re-apply from current gear.
    // Equivalent to old Phase 0 + reapply.  Call for ".affix reapply" or GM correction.
    void ForceReapplySpellSwaps(Player* player);

    // Base-spell restore after a swap variant goes away: highest rank for the
    // player's level (never the max-rank carrier). Returns the rank now known.
    uint32 RestoreBaseRank(Player* player, uint32 baseSpell);
    // Drops base-chain ranks above the player's level (repairs old max-rank restores).
    void RemoveRanksAboveLevel(Player* player, uint32 baseSpell);

    void LoadTalentAffixDefs();
    TalentAffixDef const* GetEligibleTalentAffix(Player* player, Item const* item, int8 specOverride = -1,
                                                  bool includeOtherSpecWeighted = false, uint32 ownSpecWeight = 1);

    std::unordered_map<uint32, AffixDefinition>  _defs;
    std::unordered_map<uint32, TalentAffixDef>   _talentDefs;
    std::vector<uint32> _pool;
    std::unordered_set<uint64> _pendingReroll;  // player GUIDs awaiting a reroll on next ROLL msg
    std::unordered_set<uint64> _questRewardInProgress;  // player GUIDs currently mid-RewardQuest

    struct PlayerAffixSettings
    {
        uint8 rollPref = 0;      // ROLL_PREF_*
        bool  botsRoll = true;
    };
    std::unordered_map<uint64, PlayerAffixSettings> _playerSettings;  // raw player GUID -> options (_stateLock)
    PlayerAffixSettings GetPlayerSettings(uint64 playerGuid) const;
    bool  _allowPlayerRollMode      = true;  // ItemAffixes.AllowPlayerRollMode
    bool  _playerbotsEnable         = true;  // ItemAffixes.Playerbots.Enable
    bool  _playerbotsUnownedRoll    = true;  // ItemAffixes.Playerbots.UnownedBotsRoll
    bool  _playerbotsBotsRollDefault = true; // ItemAffixes.Playerbots.BotsRollDefault
    std::unordered_set<uint64> _botRollQueue;      // raw GUIDs waiting for RollQueuedBot (_stateLock)
    std::atomic<bool> _botRollQueued{ false };     // cheap "queue may be non-empty" check per update

    // Auto-roll (D3) the given slots of an item; numSlots is the item's total
    // slot count (decides which slots are prefixes). Returns slots rolled.
    uint8 AutoRollD3Slots(Player* player, Item* item, std::vector<uint8> const& slots, uint8 numSlots, bool isGem);

    bool  _enableClassSkillAffixes          = true;   // when false, only stat affixes roll
    bool  _enableClassSkillAffixSelection   = false;  // when false, type selector hidden; class affixes still roll at Any weight
    bool  _enableTalentAffixes              = true;   // when false, talent affix rows never roll
    bool  _enableTalentAffixSelection       = false;  // when false, spec selector hidden; talent rolls use dominant tree
    uint32 _classAffixChance                = 20;    // % chance (0-100) each roll option is a class affix rather than a stat affix
    // Player Progression integration: when gated, class affixes only roll for a
    // character that has invested NODE_UNLOCK_CLASS_AFFIXES. Independent of the
    // per-item cap below — an admin can combine either, neither, or both. Gate
    // defaults false and cap defaults 0 so servers not opting into progression
    // see zero behavior change.
    bool   _progressionGateClassAffixes     = false;
    uint32 _classAffixMaxPerItem            = 0;     // 0 = unlimited (no cap); N = block once N class/spellmod affixes are APPLIED
    uint32 _badLuckStreakProtection         = 0;     // consecutive non-class options before next is forced class; 0 = disabled
    std::unordered_map<uint64, uint32> _optionStreak; // item GUID → consecutive non-class options seen this session
    uint32 LoadOptionStreak(uint64 itemGuid) const;
    void   StoreOptionStreak(uint64 itemGuid, uint32 value);
    // Guards _optionStreak, _pendingReroll and _questRewardInProgress: they are
    // touched from player opcode handlers on several map threads.
    mutable std::mutex _stateLock;
    uint32 _talentAffixChanceGreen          = 10;    // % chance (0-100) an uncommon item rolls a talent affix
    uint32 _talentAffixChanceBlue           = 50;    // % chance (0-100) a rare item rolls a talent affix
    uint32 _talentAffixChancePurple         = 50;    // % chance (0-100) an epic item rolls a talent affix
    uint32 _talentAffixChanceLegendary      = 100;   // % chance (0-100) a legendary+ item rolls a talent affix
    bool  _enableRoleSelection      = false;  // when false, role selector hidden; rolls from full eligible pool
    uint8 _enableMainStatSelection  = 0;      // 0=hidden, 1=selective (ambiguous specs), 2=all classes
    std::set<std::pair<uint8,uint8>> _mainStatSelectorSpecs; // (classId, specTree) pairs shown when mode=1
    std::unordered_map<uint64, int32> _damageReductionPct;   // playerGuid → total % damage reduction from affixes

    struct PetStatBuff {
        int32 cooldownPct    = 0;
        int32 healthPct      = 0;
        int32 damagePct      = 0;
        int32 dmgRedPct      = 0;
        int32 attackSpeedPct = 0;
    };
    std::unordered_map<uint64, PetStatBuff> _petStatBuffs;  // ownerGuid → accumulated pet stat buffs
    // Guards _damageReductionPct and _petStatBuffs: read from damage hooks and
    // creature updates on every map thread, written on equip/unequip.
    mutable std::shared_mutex _statLock;
    uint8 _twoHanderBonusSlots      = 1;     // extra affix slots granted to 2H weapons (0 = no bonus)
    // Configurable option counts and reroll counts per quality tier
    uint8 _optionsCountGreen        = 1;     // how many options offered for green-quality items
    uint8 _optionsCountBlue         = 2;     // how many options offered for blue-quality items
    uint8 _optionsCountPurple       = 3;     // how many options offered for purple (epic) items
    uint8 _optionsCountLegendary    = 5;     // how many options offered for legendary+ items
    uint8 _rerollsGreen             = 0;     // player rerolls allowed for green items
    uint8 _rerollsBlue              = 2;     // player rerolls allowed for blue items
    uint8 _rerollsPurple            = 3;     // player rerolls allowed for purple (epic) items
    uint8 _rerollsLegendary         = 7;     // player rerolls allowed for legendary+ items
    uint8 _slotCountGreen           = 1;     // affix slots granted to uncommon (green) items
    uint8 _slotCountBlue            = 2;     // affix slots granted to rare (blue) items
    uint8 _slotCountPurple          = 3;     // affix slots granted to epic (purple) items
    uint8 _slotCountLegendary       = 4;     // affix slots granted to legendary+ items
    uint8 _slotCountHeirloom        = 3;     // affix slots granted to heirloom items (checked before the
                                              // Legendary-tier bucket below, since Heirloom > Legendary
                                              // numerically in ItemQualities)
    uint8 _lootMode                 = 0;     // 0=Manual (current, player picks), 1=D3-style auto-roll on pickup
    uint32 _d3DominantSpecWeight    = 0;     // D3 mode only: how many EXTRA times the player's dominant-spec
                                              // pool is counted vs. other-spec, for both prefix affixes and
                                              // talent affixes. 0 = fully random (default; every spec equally
                                              // likely); 1 = dominant spec counted twice (2x), 2 = 3x, etc.
    bool  _d3ExcludeQuestRewards    = true;  // D3 mode only: quest reward items stay Manual-mode (UNROLLED)
                                              // instead of auto-rolling, so turning in a quest still feels
                                              // like picking a reward. Default true (this was the original ask).
    bool  _d3OverrideClassAffixMaxPerItem = false;  // D3 mode only. false (default) = ClassAffixMaxPerItem
                                              // and the Progression class-affix gate both still cap prefix
                                              // rolls exactly like manual mode, so extra prefix slots beyond
                                              // the cap fall back to suffix. true = the prefix/suffix formula
                                              // in AutoRollD3Item is authoritative instead; the item always
                                              // gets its full prefixCount regardless of the manual-mode cap.
    // Reforge NPC (docs/REFORGE_PLAN.md). cost = base * (1 + timesAlreadyReforged * 0.5).
    uint32 _reforgeBaseCostGreen     = 5000;    // 50s
    uint32 _reforgeBaseCostBlue      = 20000;   // 2g
    uint32 _reforgeBaseCostPurple    = 75000;   // 7g50s
    uint32 _reforgeBaseCostLegendary = 250000;  // 25g
    // WotLK item budget fractions — share of total item budget allocated to one affix roll
    float _budgetFractionGreen      = 0.18f;  // green quality     (1 affix)
    float _budgetFractionBlue       = 0.13f;  // blue quality      (2 affixes)
    float _budgetFractionPurple     = 0.10f;  // epic quality      (3 affixes)
    float _budgetFractionLegendary  = 0.09f;  // legendary quality (4 affixes)
    float  _budgetMinRoll        = 0.75f;  // minimum roll as fraction of max (variance floor)
    float  _statMultiplier       = 1.0f;   // global stat scaler (>1 = power fantasy, <1 = conservative)
    uint32 _imprintRollChance    = 30;     // % chance an Imprint option replaces the last roll option
    bool   _critRollEnabled      = true;   // whether crit rolls can fire at all
    uint32 _critRollChance       = 10;     // % chance each roll option lands a crit (0–100)
    // Heirlooms scale their stat affixes deterministically off character level instead of
    // using the normal random budget roll (see GetBudgetItemLevel and ComputeHeirloomStatValue) --
    // this is the fraction of that level's max stat value they're allowed to reach. Kept below
    // 1.0 so a max-level heirloom still leaves room for real endgame gear to be an upgrade.
    float  _heirloomStatValuePct = 0.85f;
    // When true, heirlooms never roll a class affix, SpellMod affix, Imprint, or Talent
    // affix -- every slot is forced to the generic stat pool instead (see heirloomStatsOnly
    // in AutoRollD3Item/HandleRollRequest/HandleRerollRequest/RollReforgeOptions).
    bool   _heirloomStatsOnly    = true;
};

#define sItemAffixMgr ItemAffixMgr::instance()

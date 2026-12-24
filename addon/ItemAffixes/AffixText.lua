-- AffixText.lua
-- Turns the server's language-neutral affix tokens into text in the player's language.
--
-- The server sends tokens instead of finished English sentences (docs/I18N_PLAN.md);
-- every wording lives in Locales/*.lua. Spell and talent names are not translated by us
-- at all: GetSpellInfo() returns them in the client's own language.
--
-- Token grammar (comma-separated, never contains "|"):
--   #M,<spellId|@LABEL>,<scalePct>,<FX>,<v>[,<FX>,<v>...]   spell-modifier affix
--   #S,<statOp>,<v>            stat affix          #R,<statOp>,<min>,<max>   stat range
--   #T,<ranks>,<talentSpellId|@LABEL>[,<qualifierSpellId>]  talent affix
--   #I,<imprintId>             imprint name        #D,<imprintId>[,args]     imprint tooltip
--   #E,<code>[,args]           error / notice message; an arg I<id> is shown as that
--                              imprint's name and N<itemId> as that item's name
-- A leading "!" (crit roll) or "~" (imprint option) is kept in front of the output.
-- Anything that is not a token is returned unchanged, so an older server still works.

local L = ItemAffixes_L

-- Protocol version this addon understands (server reports its own in CONFIG).
ItemAffixes_PROTOCOL = 2

local function Split(s)
    local out = {}
    for field in (s .. ","):gmatch("([^,]*),") do out[#out + 1] = field end
    return out
end

-- 5 -> "5", 1.5 -> "1.5", 2.25 -> "2.3"
local function Num(n)
    if n == math.floor(n) then return tostring(n) end
    return (string.format("%.1f", n):gsub("%.0$", ""))
end

local function SpellName(id)
    local name = GetSpellInfo(tonumber(id) or 0)
    return name or ("#" .. tostring(id))
end

-- "@KEY" -> L.LABEL_KEY, otherwise a spell id -> its localized name.
local function NameOf(ref)
    if ref:sub(1, 1) == "@" then
        return L["LABEL_" .. ref:sub(2)]
    end
    return SpellName(ref)
end

-- Effect phrases (FX_* in Locales): raw spellmod value -> displayed magnitude divisor.
-- Every phrase shows abs(value) / divisor; the sign lives in the phrase template.
local FX_DIVISOR = {
    CAST_S       = 1000,
    COOLDOWN_S   = 1000,
    COOLDOWN_MIN = 60000,
    DURATION_S   = 1000,
    CHANNEL_S    = 1000,
}

-- 2H / crit-roll scaling: 150 -> x1.5, 225 -> x2.25, rounded up like the server always did.
local function ScaledValue(fx, raw, scalePct)
    local base = math.abs(raw) / (FX_DIVISOR[fx] or 1)
    if scalePct == 100 then return base end
    return math.ceil(base * scalePct / 100 - 1e-9)
end

-- GenericStatOp (ItemAffix.h) -> locale key of the stat name, or of a whole-line template
-- for the percentage stats whose wording is not "+N <stat>".
local STAT_NAME = {
    [0]  = "STAT_STAMINA",        [1]  = "STAT_STRENGTH",       [2]  = "STAT_AGILITY",
    [3]  = "STAT_INTELLECT",      [4]  = "STAT_SPIRIT",         [5]  = "STAT_ATTACK_POWER",
    [6]  = "STAT_RANGED_AP",      [7]  = "STAT_SPELL_POWER",    [8]  = "STAT_MP5",
    [9]  = "STAT_ARMOR",          [10] = "STAT_CRIT_RATING",    [11] = "STAT_HASTE_RATING",
    [12] = "STAT_HIT_RATING",     [13] = "STAT_DODGE_RATING",   [14] = "STAT_DEFENSE_RATING",
    [15] = "STAT_PARRY_RATING",   [16] = "STAT_EXPERTISE_RATING", [17] = "STAT_ARMOR_PEN_RATING",
    [19] = "STAT_LIFE_LEECH",     [20] = "STAT_HP5",            [27] = "STAT_MAX_HEALTH",
}
local STAT_LINE = {
    [18] = "STATFX_MOVE_SPEED",
    [21] = "STATFX_DAMAGE_TAKEN",
    [22] = "STATFX_PET_COOLDOWNS",
    [23] = "STATFX_PET_HEALTH",
    [24] = "STATFX_PET_DAMAGE",
    [25] = "STATFX_PET_DAMAGE_TAKEN",
    [26] = "STATFX_PET_ATTACK_SPEED",
}

local function StatText(op, valueText)
    op = tonumber(op)
    if STAT_LINE[op] then
        return L:F(STAT_LINE[op], valueText)
    end
    return L:F("STAT_LINE", valueText, L[STAT_NAME[op] or "STAT_UNKNOWN"])
end

-- Keyed formatter with "unknown key" fallback, for families of keys (ERR_x, IMPRINT_DESC_x).
local function KeyedText(prefix, id, unknownKey, ...)
    local key = prefix .. tostring(id)
    if L:Has(key) then return L:F(key, ...) end
    return L:F(unknownKey, id)
end

-- #E argument -> display text.
local function ArgText(a)
    local imprint = a:match("^I(%d+)$")
    if imprint then return KeyedText("IMPRINT_NAME_", imprint, "IMPRINT_NAME_UNKNOWN") end
    local item = a:match("^N(%d+)$")
    if item then return (GetItemInfo(tonumber(item))) or L:F("ITEM_UNKNOWN", item) end
    return a
end

local RENDER = {
    M = function(f)
        local name     = NameOf(f[2])
        local scalePct = tonumber(f[3]) or 100
        local parts = {}
        for i = 4, #f - 1, 2 do
            local fx, raw = f[i], tonumber(f[i + 1]) or 0
            parts[#parts + 1] = L:F("FX_" .. fx, Num(ScaledValue(fx, raw, scalePct)))
        end
        if #parts == 0 then return name end
        return L:F("AFFIX_LINE", name, table.concat(parts, L.LIST_SEP))
    end,
    S = function(f)
        return StatText(f[2], tostring(tonumber(f[3]) or 0))
    end,
    R = function(f)
        local lo, hi = tonumber(f[3]) or 0, tonumber(f[4]) or 0
        return StatText(f[2], lo == hi and tostring(lo) or (lo .. "-" .. hi))
    end,
    T = function(f)
        local name = NameOf(f[3])
        if f[4] and f[4] ~= "" then
            name = L:F("TALENT_QUALIFIED", name, SpellName(f[4]))
        end
        return L:F("TALENT_LINE", tonumber(f[2]) or 0, name)
    end,
    I = function(f)
        return KeyedText("IMPRINT_NAME_", f[2], "IMPRINT_NAME_UNKNOWN")
    end,
    D = function(f)
        return KeyedText("IMPRINT_DESC_", f[2], "IMPRINT_DESC_UNKNOWN", unpack(f, 3))
    end,
    E = function(f)
        local args = {}
        for i = 3, #f do args[#args + 1] = ArgText(f[i]) end
        return KeyedText("ERR_", f[2], "ERR_UNKNOWN_CODE", unpack(args))
    end,
}

function ItemAffixes_Render(raw)
    if type(raw) ~= "string" or raw == "" then return raw end
    local mark = ""
    local first = raw:sub(1, 1)
    if first == "!" or first == "~" then
        mark, raw = first, raw:sub(2)
    end
    if raw:sub(1, 1) ~= "#" then return mark .. raw end

    local f = Split(raw:sub(2))
    local renderer = RENDER[f[1]]
    if not renderer then return mark .. raw end
    -- A malformed token or a broken translation must never break a tooltip.
    local ok, out = pcall(renderer, f)
    if ok and type(out) == "string" then return mark .. out end
    return mark .. raw
end

-- True when every item a notice names (N<itemId> args) is in the client's item cache,
-- so it can be printed with real item names. GetItemInfo asks the server for any that
-- are not; the caller retries for a moment before printing anyway.
function ItemAffixes_ItemsCached(raw)
    for id in (raw or ""):gmatch(",N(%d+)") do
        if not GetItemInfo(tonumber(id)) then return false end
    end
    return true
end

-- Talent affix -> (bonusRanks, localized talent name) for the talent-frame overlay, or nil.
-- Qualified ("Blood Spatter (Garrote)") and label talents only apply to part of a talent,
-- so they are not shown as whole extra ranks. Also accepts the old English "+N to Name".
function ItemAffixes_ParseTalent(raw)
    if type(raw) ~= "string" then return nil end
    if raw:sub(1, 3) == "#T," then
        local f = Split(raw:sub(2))
        if (f[4] and f[4] ~= "") or f[3]:sub(1, 1) == "@" then return nil end
        local name = GetSpellInfo(tonumber(f[3]) or 0)
        local ranks = tonumber(f[2])
        if name and ranks then return ranks, name end
        return nil
    end
    local bonus, name = raw:match("^%+(%d+) to (.+)$")
    return tonumber(bonus), name
end

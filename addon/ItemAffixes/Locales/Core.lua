-- Locales/Core.lua
-- Localization registry for ItemAffixes (and its companion ItemAffixesToast).
--
-- Every player-visible string the addon shows lives in Locales/<locale>.lua as
--     KEY = "text"
-- enUS.lua is the reference: it holds every key. A translation file only needs
-- the keys it translates -- anything missing falls back to English, and an
-- unknown key falls back to the key itself (so a typo is visible, not a crash).
--
-- To add a language: copy enUS.lua to Locales/<locale>.lua (zhCN, zhTW, deDE,
-- frFR, esES, esMX, ruRU, koKR), change the Register call's first argument,
-- translate the right-hand sides, and add the file to ItemAffixes.toc after
-- Core.lua. Keep every %s / %d placeholder and |c...|r colour code intact, and
-- keep placeholders in the same order as English (no %1$s-style reordering).
-- "%%" is a literal percent sign.
--
-- Usage elsewhere:   local L = ItemAffixes_L
--                    label:SetText(L.REFORGE)
--                    label:SetText(L:F("REROLL_N", 3))      -- string.format

local base   = {}  -- enUS strings
local active = {}  -- strings for the client's locale, if a file registered them

local clientLocale = GetLocale()

local L = setmetatable({}, {
    __index = function(_, key)
        local v = active[key]
        if v == nil then v = base[key] end
        if v == nil then v = key end
        return v
    end,
})

-- Formats a localized string. A bad translation (wrong placeholder count/type)
-- falls back to the English template instead of throwing inside a tooltip hook.
function L:F(key, ...)
    local ok, s = pcall(string.format, self[key], ...)
    if ok then return s end
    ok, s = pcall(string.format, base[key] or key, ...)
    return ok and s or key
end

-- True if any loaded locale (client's or enUS) defines key.
function L:Has(key)
    return active[key] ~= nil or base[key] ~= nil
end

-- Registers a string table. enUS always loads (it is the fallback); any other
-- locale is kept only when it matches the client. enGB clients report "enGB"
-- and simply use the enUS base.
function ItemAffixes_RegisterLocale(locale, strings)
    local target
    if locale == "enUS" then
        target = base
    elseif locale == clientLocale then
        target = active
    else
        return
    end
    for k, v in pairs(strings) do target[k] = v end
end

ItemAffixes_L = L

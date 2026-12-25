-- BotRollUI.lua
-- Roll the gear of a bot in your group exactly like your own (docs/BOT_ROLL_PLAN.md).
--
-- Target the bot, then /affixroll (with no bag item under the mouse) or the
-- minimap menu's "Roll target's gear". The server checks the bot is yours, then
-- lists its items that still have open slots; click one to roll it with the
-- normal roll windows (ItemAffixRollUI.lua, with a target). Options are rolled
-- for the bot's class and spec. If your own gear auto-rolls, so does the bot's.
--
--   client -> BOT|<botLow>|ITEMS          BOT|<botLow>|ROLL/PICK/REROLL/LOCK/DATA|...
--   server -> BOTCTX|<botLow>|<name>  ...item messages about the bot...  BOTCTX|0
--             (inside: BOTITEM|bag|slot|entry, DATA, OPTS, APPLY, BOTITEMS_END|count)

local AFXM = _G["AFXM"]
local L = ItemAffixes_L

-- bots[low] = { name, items = { ["bag:slot"] = { bag, slot, entry, data } } }
local bots = {}

local function Key(bag, slot) return bag .. ":" .. slot end

local function Bot(ctx)
    local b = bots[ctx.low]
    if not b then
        b = { items = {} }
        bots[ctx.low] = b
    end
    b.name = ctx.name
    return b
end

-- Unrolled slot count and whether any slot waits for a pick.
local function OpenSlots(data)
    local unrolled, pending = 0, false
    if data and data.slots then
        for _, s in ipairs(data.slots) do
            if s.state == "U" then unrolled = unrolled + 1 end
            if s.state == "P" then pending = true end
        end
    end
    return unrolled, pending
end

local function TargetOf(low, item)
    return { low = low, name = bots[low].name, entry = item.entry }
end

function AFXM:AddBotAffixLines(tooltip, low, bag, slot)
    local b = bots[low]
    local item = b and b.items[Key(bag, slot)]
    if item and item.data then
        -- Callers have just refilled the tooltip with SetHyperlink, which our
        -- hooks don't reset the duplicate-lines guard for on GameTooltip.
        tooltip._affixLinesKey = nil
        AFXM:RenderAffixData(tooltip, item.data, "bot:" .. low .. ":" .. Key(bag, slot), L.BOTROLL_HINT)
    end
end

-- ---------------------------------------------------------------------------
-- Asking for the target's gear
-- ---------------------------------------------------------------------------

-- Low 32 bits of a unit's GUID ("0x0000000000001234" in 3.3.5) = the character's
-- guid counter the server looks it up by.
local function UnitLow(unit)
    local guid = UnitGUID(unit)
    return guid and tonumber(guid:sub(-8), 16)
end

-- Sends BOT|<low>|ITEMS for the target if it is another player in your group.
-- Returns true if sent. quiet = don't print a hint when there's no such target.
function AFXM:RollTargetGear(quiet)
    local unit = "target"
    if not UnitExists(unit) or not UnitIsPlayer(unit) or UnitIsUnit(unit, "player")
        or not (UnitInParty(unit) or UnitInRaid(unit)) then
        if not quiet then print("|cff44DDFF[ItemAffixes]|r " .. L.BOTROLL_TARGET_FIRST) end
        return false
    end
    local low = UnitLow(unit)
    if not low then return false end
    bots[low] = { name = UnitName(unit), items = {} }  -- fresh list
    AFXM:SendToServer("BOT|" .. low .. "|ITEMS")
    return true
end

-- ---------------------------------------------------------------------------
-- "Gear to roll" window: the bot's items with open slots
-- ---------------------------------------------------------------------------

local ICON, GAP, PER_ROW = 37, 6, 8
local listFrame
local buttons = {}

local function RollItem(low, item)
    local unrolled, pending = OpenSlots(item.data)
    local target = TargetOf(low, item)
    if unrolled > 0 and AFX_CFG_LOOTMODE ~= 1 then
        -- Manual: the normal roll menu, for the bot's item
        AFXM:ShowRollMenu(item.bag, item.slot, unrolled, item.data.isGem, item.data.classSkillsBlocked, target)
    elseif unrolled > 0 or pending then
        -- Auto/D3 (the server rolls it right away), or re-show waiting options
        AFXM:SendToServer("BOT|" .. low .. "|ROLL|" .. item.bag .. "|" .. item.slot)
    end
end

local function BuildList()
    local f = CreateFrame("Frame", "AFFXBotRollFrame", UIParent)
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetBackdrop({
        bgFile   = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    f:SetBackdropColor(0, 0, 0, 1)

    f._title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    f._title:SetPoint("TOP", f, "TOP", 0, -14)
    f._title:SetText(L.BOTROLL_TITLE)

    f._owner = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f._owner:SetPoint("TOP", f._title, "BOTTOM", 0, -4)

    f._hint = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f._hint:SetPoint("TOP", f._owner, "BOTTOM", 0, -4)
    f._hint:SetTextColor(0.65, 0.65, 0.65)
    f._hint:SetText(L.BOTROLL_HINT)

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)

    tinsert(UISpecialFrames, "AFFXBotRollFrame")  -- Escape closes it
    return f
end

local function ItemButton(i)
    local btn = buttons[i]
    if btn then return btn end
    btn = CreateFrame("Button", nil, listFrame)
    btn:SetSize(ICON, ICON)
    btn._tex = btn:CreateTexture(nil, "ARTWORK")
    btn._tex:SetAllPoints(btn)
    btn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    btn._count = btn:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
    btn._count:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2, 2)
    btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetHyperlink("item:" .. self._item.entry .. ":0:0:0:0:0:0:0")
        AFXM:AddBotAffixLines(GameTooltip, self._low, self._item.bag, self._item.slot)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    btn:SetScript("OnClick", function(self) RollItem(self._low, self._item) end)
    buttons[i] = btn
    return btn
end

-- Rebuilds the window from bots[low]. Hides it when nothing is left to roll.
local function RefreshList(low)
    local b = bots[low]
    local items = {}
    if b then
        for _, item in pairs(b.items) do
            local unrolled, pending = OpenSlots(item.data)
            if unrolled > 0 or pending then items[#items + 1] = item end
        end
    end
    -- Equipment first (bag 255), then bags in order.
    table.sort(items, function(a, c)
        local ba = a.bag == 255 and -1 or a.bag
        local bc = c.bag == 255 and -1 or c.bag
        if ba ~= bc then return ba < bc end
        return a.slot < c.slot
    end)

    if #items == 0 then
        if listFrame and listFrame._low == low then listFrame:Hide() end
        return 0
    end

    listFrame = listFrame or BuildList()
    listFrame._low = low
    listFrame._owner:SetText(L:F("ROLLING_FOR", b.name))

    local cols = math.min(#items, PER_ROW)
    local rows = math.ceil(#items / PER_ROW)
    local gridW = cols * ICON + (cols - 1) * GAP
    local w = math.max(gridW + 40, 300)
    listFrame:SetSize(w, 78 + rows * (ICON + GAP) + 16)

    for i, item in ipairs(items) do
        local btn = ItemButton(i)
        btn._low, btn._item = low, item
        local _, _, _, _, _, _, _, _, _, texture = GetItemInfo(item.entry)
        btn._tex:SetTexture(texture or (GetItemIcon and GetItemIcon(item.entry))
            or "Interface\\Icons\\INV_Misc_QuestionMark")
        local unrolled = OpenSlots(item.data)
        btn._count:SetText(unrolled > 0 and unrolled or "")
        local r, c = math.floor((i - 1) / PER_ROW), (i - 1) % PER_ROW
        btn:ClearAllPoints()
        btn:SetPoint("TOPLEFT", listFrame, "TOPLEFT", (w - gridW) / 2 + c * (ICON + GAP), -78 - r * (ICON + GAP))
        btn:Show()
    end
    for i = #items + 1, #buttons do buttons[i]:Hide() end
    return #items
end

-- ---------------------------------------------------------------------------
-- Server messages about a bot's item (called from AFXM:OnServerMsg inside a
-- BOTCTX bracket). Returns true when handled.
-- ---------------------------------------------------------------------------

function AFXM:OnBotMsg(ctx, cmd, parts)
    local b = Bot(ctx)

    if cmd == "BOTITEM" then
        local bag, slot, entry = tonumber(parts[2]), tonumber(parts[3]), tonumber(parts[4])
        if bag and slot and entry then
            b.items[Key(bag, slot)] = { bag = bag, slot = slot, entry = entry }
        end
        return true

    elseif cmd == "BOTITEMS_END" then
        if RefreshList(ctx.low) > 0 then
            listFrame:ClearAllPoints()
            listFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 120)
            listFrame:Show()
            listFrame:Raise()
        else
            print("|cff44DDFF[ItemAffixes]|r " .. L:F("BOTROLL_NONE", ctx.name))
        end
        return true

    elseif cmd == "DATA" then
        local bag, slot, slotCount = tonumber(parts[2]), tonumber(parts[3]), tonumber(parts[4])
        if not bag or not slot or not slotCount then return true end
        local item = b.items[Key(bag, slot)]
        if not item then return true end  -- not one we listed
        item.data = { slotCount = slotCount, slots = {}, talentTexts = {}, gemTexts = {}, isGem = false }
        AFXM.ParseAffixFields(item.data, parts, 5)
        if listFrame and listFrame:IsShown() and listFrame._low == ctx.low then RefreshList(ctx.low) end
        return true

    elseif cmd == "OPTS" then
        local bag, slot = tonumber(parts[2]), tonumber(parts[3])
        local affixSlot, rerolls, lockedMask = tonumber(parts[4]), tonumber(parts[5]), tonumber(parts[6])
        local item = bag and slot and b.items[Key(bag, slot)]
        if not item or affixSlot == nil then return true end
        local options = {}
        for i = 7, #parts do options[#options + 1] = ItemAffixes_Render(parts[i]) end
        AFXM:ShowRollFrame(bag, slot, affixSlot, options, rerolls or 0, lockedMask or 0,
            item.data and item.data.classSkillsBlocked, TargetOf(ctx.low, item))
        return true

    elseif cmd == "APPLY" then
        local bag, slot = tonumber(parts[2]), tonumber(parts[3])
        local f = AFFXRollFrame
        if f and f:IsShown() and f.target and f.target.low == ctx.low and f.bag == bag and f.slot == slot then
            f:Hide()
        end
        return true  -- the DATA that follows updates the list
    end

    return false  -- ERR etc.: shown as usual
end

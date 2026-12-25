-- ItemAffixRollUI.lua
-- Roll frame: built entirely in Lua so we don't depend on BasicFrameTemplate.
-- AFX_DEBUG is declared in ItemAffixes.lua (the shared global).
-- Set AFX_DEBUG = true in ItemAffixes.lua to enable verbose logging for both files.

local L = ItemAffixes_L

-- Talent tree names for the player's class, straight from the client so they are
-- already in the player's language ("Arms"/"武器"/"Waffen"...). A bot's class
-- trees aren't known to the client: "Tree 1/2/3" (target = the bot, see Cmd).
local function GetSpecNames(target)
    local names = {}
    for i = 1, 3 do
        names[i] = (not target and GetTalentTabInfo and GetTalentTabInfo(i)) or L:F("TREE_N", i)
    end
    return names
end

-- Primary stat button label: Blizzard's own localized SPELL_STATn_NAME global
-- (1=Strength 2=Agility 3=Stamina 4=Intellect 5=Spirit), ours as a fallback.
local function PrimaryStatName(blizzIndex, key)
    return _G["SPELL_STAT" .. blizzIndex .. "_NAME"] or L[key]
end

-- Creates a mutually-exclusive toggle button inside a parent frame.
-- group: shared table; clicking any button refreshes all others.
-- prefVar: global name (string) whose value is set to `value` on click.
local function BuildToggleBtn(parent, label, w, group, value, prefVar)
    local btn = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    btn:SetSize(w, 26)
    btn._label   = label
    btn._value   = value
    btn._prefVar = prefVar
    btn._group   = group
    table.insert(group, btn)
    local function Refresh(self)
        if _G[self._prefVar] == self._value then
            self:SetText("|cffFFD700" .. self._label .. "|r")
        else
            self:SetText("|cffAAAAAA" .. self._label .. "|r")
        end
    end
    btn.Refresh = Refresh
    btn:SetScript("OnClick", function(self)
        _G[self._prefVar] = self._value
        for _, b in ipairs(self._group) do b:Refresh(b) end
    end)
    Refresh(btn)
    return btn
end

-- Disables (and visually greys) the "Class Skills" toggle button in a type-selector
-- group when the server says class affixes are currently unavailable for this item
-- (ProgressionGateClassAffixes not unlocked, or ClassAffixMaxPerItem already
-- reached — see ItemAffix.cpp's IsClassAffixesBlocked). Falls the preference back
-- to Stats if it was pointed at Class Skills when that stopped being a valid
-- choice, since rolling with zero eligible class affixes would otherwise close
-- the window with nothing to show.
local function ApplyClassSkillsBlocked(typeGroup, blocked)
    for _, btn in ipairs(typeGroup) do
        if btn._value == 2 then
            if blocked then
                btn:Disable()
                btn:SetText("|cff555555" .. btn._label .. "|r")
                if AFX_PREF_TYPE == 2 then
                    AFX_PREF_TYPE = 1
                    for _, b in ipairs(typeGroup) do b:Refresh(b) end
                end
            else
                btn:Enable()
                btn:Refresh(btn)
            end
        end
    end
end

-- ============================================================================
-- Item header: the item being rolled, at the top of both roll windows
-- (icon + name in its quality colour + the normal tooltip on hover), so the
-- player can see which piece they're rolling. bag 255 = equipment slot.
-- ============================================================================

local ITEM_HEADER_H = 44  -- vertical space the header takes, including its gap

local function ItemLinkAt(bag, slot)
    if bag == 255 then return GetInventoryItemLink("player", slot) end
    return GetContainerItemLink(bag, slot)
end

local function ItemTextureAt(bag, slot)
    if bag == 255 then return GetInventoryItemTexture("player", slot) end
    return (GetContainerItemInfo(bag, slot))
end

-- target = nil for the player's own item, or { low, name, entry } for a bot's
-- (BotRollUI.lua). Commands about a bot's item go out as BOT|<low>|<cmd>.
local function Cmd(target, s)
    return target and ("BOT|" .. target.low .. "|" .. s) or s
end

local function CreateItemHeader(parent)
    local h = CreateFrame("Frame", nil, parent)
    h:SetSize(380, 36)

    local icon = CreateFrame("Button", nil, h)
    icon:SetSize(36, 36)
    icon:SetPoint("LEFT", h, "LEFT", 0, 0)
    local tex = icon:CreateTexture(nil, "ARTWORK")
    tex:SetAllPoints(icon)
    icon._tex = tex
    icon:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")

    local name = h:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    name:SetPoint("RIGHT", h, "RIGHT", 0, 0)
    name:SetJustifyH("LEFT")

    -- "Rolling for: <bot>", only shown for a bot's item
    local owner = h:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    owner:SetPoint("TOPLEFT", icon, "RIGHT", 8, -2)
    owner:SetJustifyH("LEFT")

    -- Own item: the same calls a real bag/equipment slot makes, so the affix
    -- tooltip hooks fire (SetHyperlink would show the bare item without our
    -- lines). A bot's item isn't in our bags: the bare item plus its affix lines.
    local function ShowTooltip(self)
        if h.target then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetHyperlink("item:" .. h.target.entry .. ":0:0:0:0:0:0:0")
            if AFXM.AddBotAffixLines then AFXM:AddBotAffixLines(GameTooltip, h.target.low, h.bag, h.slot) end
            GameTooltip:Show()
            return
        end
        if not h.bag or not ItemLinkAt(h.bag, h.slot) then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if h.bag == 255 then
            GameTooltip:SetInventoryItem("player", h.slot)
        else
            GameTooltip:SetBagItem(h.bag, h.slot)
        end
        GameTooltip:Show()
    end
    icon:SetScript("OnEnter", ShowTooltip)
    icon:SetScript("OnLeave", function() GameTooltip:Hide() end)

    function h:SetItem(bag, slot, target)
        self.bag, self.slot, self.target = bag, slot, target
        name:ClearAllPoints()
        name:SetPoint("RIGHT", h, "RIGHT", 0, 0)
        local itemName, quality, texture
        if target then
            itemName, _, quality, _, _, _, _, _, _, texture = GetItemInfo(target.entry)
            texture = texture or (GetItemIcon and GetItemIcon(target.entry))
            name:SetPoint("BOTTOMLEFT", icon, "RIGHT", 8, 2)
            owner:SetText(L:F("ROLLING_FOR", target.name))
            owner:Show()
        else
            local link = ItemLinkAt(bag, slot)
            if not link then
                self:Hide()
                return
            end
            itemName, _, quality = GetItemInfo(link)
            itemName = itemName or link
            texture = ItemTextureAt(bag, slot)
            name:SetPoint("LEFT", icon, "RIGHT", 8, 0)
            owner:Hide()
        end
        icon._tex:SetTexture(texture or "Interface\\Icons\\INV_Misc_QuestionMark")
        name:SetText(itemName or L:F("ITEM_UNKNOWN", target and target.entry or "?"))
        if quality then
            local r, g, b = GetItemQualityColor(quality)
            name:SetTextColor(r, g, b)
        else
            name:SetTextColor(1, 1, 1)
        end
        self:Show()
    end

    return h
end

-- Called from AFXM:OnServerMsg when an OPTS message arrives.
-- rerolls    = number of rerolls remaining (0 = no reroll button shown)
-- lockedMask = bitmask: bit N set means option N is locked
-- classSkillsBlocked = true if the server says Class Skills isn't a valid reroll type for this item
function AFXM:ShowRollFrame(bag, slot, affixSlot, options, rerolls, lockedMask, classSkillsBlocked, target)
    rerolls    = rerolls    or 0
    lockedMask = lockedMask or 0
    if AFX_DEBUG then
        print("|cff44DDFF[AFX]|r ShowRollFrame: bag=" .. tostring(bag)
              .. " slot=" .. tostring(slot) .. " opts=" .. tostring(#options)
              .. " rerolls=" .. tostring(rerolls) .. " locked=" .. tostring(lockedMask))
    end
    local f = AFFXRollFrame
    if not f then
        print("|cff44DDFF[AFX]|r ERROR: AFFXRollFrame is nil")
        return
    end
    f.bag       = bag
    f.target    = target  -- nil = the player's own item; else a bot's (Cmd)
    f.slot      = slot
    f.affixSlot = affixSlot

    local MAX_OPTS = 6

    -- One-time frame build
    if not f._built then
        f._built = true
        f:SetSize(420, 260)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", function(self) self:StartMoving() end)
        f:SetScript("OnDragStop",  function(self) self:StopMovingOrSizing() end)
        f:SetBackdrop({
            bgFile   = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 32,
            insets = { left = 11, right = 12, top = 12, bottom = 11 },
        })
        f:SetBackdropColor(0, 0, 0, 1)

        -- Title
        f._title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        f._title:SetPoint("TOP", f, "TOP", 0, -14)
        f._title:SetTextColor(1, 0.82, 0)
        f._title:SetJustifyH("CENTER")
        f._title:SetWidth(380)

        -- The item being rolled, under the title
        f._itemHeader = CreateItemHeader(f)
        f._itemHeader:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -42)

        -- Close button
        local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
        closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
        closeBtn:SetScript("OnClick", function() f:Hide() end)

        -- Pre-build MAX_OPTS option rows: each row = lock toggle button + option button
        f._optRows = {}
        for i = 1, MAX_OPTS do
            local lockBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
            lockBtn:SetSize(36, 36)

            local optBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
            optBtn:SetSize(334, 36)

            local glow = optBtn:CreateTexture(nil, "OVERLAY")
            glow:SetAllPoints(optBtn)
            glow:SetTexture(1, 0.84, 0, 0)
            glow:SetAlpha(0)
            optBtn._glow      = glow
            optBtn._glowing   = false
            optBtn._glowTimer = 0
            optBtn:SetScript("OnUpdate", function(self, elapsed)
                if not self._glowing then return end
                self._glowTimer = self._glowTimer + elapsed
                self._glow:SetAlpha(0.30 + 0.15 * math.sin(self._glowTimer * 4))
            end)

            lockBtn:Hide()
            optBtn:Hide()
            f._optRows[i] = { lockBtn = lockBtn, optBtn = optBtn }
        end

        -- Preference sections shown below options when rerolls > 0.
        -- Each section: label + row of BuildToggleBtn buttons.
        local MARGIN_L = 20

        -- Type section (any / stats / class skills)
        local ts = CreateFrame("Frame", nil, f)
        ts:SetSize(380, 44)
        ts._height = 44
        local tLbl = ts:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        tLbl:SetPoint("TOPLEFT", ts, "TOPLEFT", 0, 0)
        tLbl:SetText(L.ROLL_TYPE_LABEL)
        tLbl:SetTextColor(0.9, 0.9, 0.6)
        local tg = {}
        local typeInfo = {{L.ANY, 0, 60}, {L.STATS, 1, 60}, {L.CLASS_SKILLS, 2, 100}}
        local prevB
        for i, info in ipairs(typeInfo) do
            local b = BuildToggleBtn(ts, info[1], info[3], tg, info[2], "AFX_PREF_TYPE")
            if i == 1 then b:SetPoint("TOPLEFT", tLbl, "BOTTOMLEFT", 0, -4)
            else            b:SetPoint("LEFT", prevB, "RIGHT", 4, 0) end
            prevB = b
        end
        ts._group = tg
        -- Type buttons also trigger a layout refresh to show/hide role + main sections.
        for _, tb in ipairs(tg) do
            local origClick = tb:GetScript("OnClick")
            tb:SetScript("OnClick", function(self)
                origClick(self)
                f:RefreshRerollLayout()
            end)
        end
        f._typeSection = ts

        -- Spec section
        local ss = CreateFrame("Frame", nil, f)
        ss:SetSize(380, 78)
        ss._height = 78
        local sLbl = ss:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        sLbl:SetPoint("TOPLEFT", ss, "TOPLEFT", 0, 0)
        sLbl:SetText(L.SPEC_LABEL)
        sLbl:SetTextColor(0.9, 0.9, 0.6)
        local sDesc1 = ss:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        sDesc1:SetPoint("TOPLEFT", sLbl, "BOTTOMLEFT", 0, -2)
        sDesc1:SetText(L.SPEC_DESC1)
        sDesc1:SetTextColor(0.65, 0.65, 0.65)
        local sDesc2 = ss:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        sDesc2:SetPoint("TOPLEFT", sDesc1, "BOTTOMLEFT", 0, -1)
        sDesc2:SetText(L.SPEC_DESC2)
        sDesc2:SetTextColor(0.65, 0.65, 0.65)
        local sg = {}
        local specBtns = {}
        specBtns[1] = BuildToggleBtn(ss, L.ANY, 52, sg, 255, "AFX_PREF_SPEC")
        specBtns[1]:SetPoint("TOPLEFT", sDesc2, "BOTTOMLEFT", 0, -4)
        for i = 2, 4 do
            specBtns[i] = BuildToggleBtn(ss, "?", 86, sg, i - 2, "AFX_PREF_SPEC")
            specBtns[i]:SetPoint("LEFT", specBtns[i - 1], "RIGHT", 4, 0)
        end
        ss._group    = sg
        ss._specBtns = specBtns
        f._specSection = ss

        -- Stat-family / role section
        local rs = CreateFrame("Frame", nil, f)
        rs:SetSize(380, 44)
        rs._height = 44
        local rLbl = rs:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        rLbl:SetPoint("TOPLEFT", rs, "TOPLEFT", 0, 0)
        rLbl:SetText(L.STAT_FAMILY_LABEL)
        rLbl:SetTextColor(0.9, 0.9, 0.6)
        local rg = {}
        local roleInfo = {{L.ANY,0,48},{L.ROLE_TANK,4,52},{L.ROLE_PHYSICAL,2,68},{L.ROLE_CASTER,1,58},
                          {L.ROLE_HEALER,8,58},{L.ROLE_RANGED,16,62}}
        prevB = nil
        for i, info in ipairs(roleInfo) do
            local b = BuildToggleBtn(rs, info[1], info[3], rg, info[2], "AFX_PREF_ROLE")
            if i == 1 then b:SetPoint("TOPLEFT", rLbl, "BOTTOMLEFT", 0, -4)
            else            b:SetPoint("LEFT", prevB, "RIGHT", 4, 0) end
            prevB = b
        end
        rs._group = rg
        f._roleSection = rs

        -- Main stat section
        local ms = CreateFrame("Frame", nil, f)
        ms:SetSize(380, 44)
        ms._height = 44
        local mLbl = ms:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        mLbl:SetPoint("TOPLEFT", ms, "TOPLEFT", 0, 0)
        mLbl:SetText(L.MAIN_STAT_LABEL)
        mLbl:SetTextColor(0.9, 0.9, 0.6)
        local mg = {}
        local mainInfo = {{L.ANY,0,48},{PrimaryStatName(1, "STAT_STRENGTH"),1,74},{PrimaryStatName(2, "STAT_AGILITY"),2,68},
                          {PrimaryStatName(4, "STAT_INTELLECT"),3,78},{PrimaryStatName(5, "STAT_SPIRIT"),4,62}}
        prevB = nil
        for i, info in ipairs(mainInfo) do
            local b = BuildToggleBtn(ms, info[1], info[3], mg, info[2], "AFX_PREF_MAIN")
            if i == 1 then b:SetPoint("TOPLEFT", mLbl, "BOTTOMLEFT", 0, -4)
            else            b:SetPoint("LEFT", prevB, "RIGHT", 4, 0) end
            prevB = b
        end
        ms._group = mg
        f._mainSection = ms

        -- RefreshRerollLayout: positions visible sections below option rows and resizes frame.
        -- Reads f._numOpts and f._rerolls set in the update path below.
        f.RefreshRerollLayout = function(self)
            local ROW_H    = 36
            local ROW_GAP  = 8
            local SECT_GAP = 8
            local nOpts    = self._numOpts or 0
            local nRolls   = self._rerolls or 0

            -- First pixel below last option row (title + item header + option rows + 14px gap)
            local rowsTop    = 50 + ITEM_HEADER_H
            local sectionTop = rowsTop + math.max(nOpts - 1, 0) * (ROW_H + ROW_GAP) + ROW_H + 14
            if nOpts == 0 then sectionTop = rowsTop end

            local contentH   = sectionTop
            local nextPx     = sectionTop
            local classSkills = (AFX_PREF_TYPE == 2)
            local showCtrls   = (nRolls > 0)

            local function placeSection(sec, show)
                if show then
                    sec:ClearAllPoints()
                    sec:SetPoint("TOPLEFT", self, "TOPLEFT", MARGIN_L, -nextPx)
                    nextPx   = nextPx   + (sec._height or 44) + SECT_GAP
                    contentH = contentH + (sec._height or 44) + SECT_GAP
                    sec:Show()
                else
                    sec:Hide()
                end
            end

            placeSection(self._typeSection, showCtrls and AFX_CFG_TYPE == 1)
            placeSection(self._specSection, showCtrls and AFX_CFG_SPEC == 1)
            placeSection(self._roleSection, showCtrls and AFX_CFG_ROLE == 1 and not classSkills)
            placeSection(self._mainSection, showCtrls and AFX_CFG_MAIN == 1 and not classSkills)

            if nRolls > 0 then contentH = contentH + 34 + 20 end  -- reroll button + gap
            contentH = contentH + 20                                -- bottom margin
            self:SetSize(420, math.max(contentH, 180))
        end

        -- Reroll button (anchored at frame bottom; frame resizes to keep it visible)
        f._rerollBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        f._rerollBtn:SetSize(140, 34)
        f._rerollBtn:SetPoint("BOTTOM", f, "BOTTOM", 0, 16)
        f._rerollBtn:Hide()
    end  -- end one-time build

    f._title:SetText(L.CHOOSE_AN_AFFIX)
    f._itemHeader:SetItem(bag, slot, target)
    f._numOpts = #options
    f._rerolls = rerolls

    -- Layout constants
    local MARGIN_L = 20
    local LOCK_W   = 36
    local OPT_GAP  = 10
    local ROW_H    = 36
    local ROW_GAP  = 8
    local TOP_Y    = -(50 + ITEM_HEADER_H)  -- Y offset of first option row from frame TOP

    local function IsBitSet(mask, b)
        return math.floor(mask / (2 ^ b)) % 2 ~= 0
    end

    local numOpts = #options

    local anyUnlocked = false
    for i = 0, numOpts - 1 do
        if not IsBitSet(lockedMask, i) then anyUnlocked = true; break end
    end

    -- Configure and position each option row
    for i = 1, MAX_OPTS do
        local row = f._optRows[i]
        if options[i] then
            local yOff   = TOP_Y - (i - 1) * (ROW_H + ROW_GAP)
            local optIdx = i - 1

            row.lockBtn:ClearAllPoints()
            row.lockBtn:SetPoint("TOPLEFT", f, "TOPLEFT", MARGIN_L, yOff)
            row.optBtn:ClearAllPoints()
            row.optBtn:SetPoint("TOPLEFT", f, "TOPLEFT", MARGIN_L + LOCK_W + OPT_GAP, yOff)

            local isLocked = IsBitSet(lockedMask, optIdx)
            row.lockBtn:SetText(isLocked and "|cffFFD700[L]|r" or "|cff888888[ ]|r")
            local capturedLocked = isLocked
            local capturedIdx    = optIdx
            row.lockBtn:SetScript("OnClick", function()
                local newState = capturedLocked and "0" or "1"
                AFXM:SendToServer(Cmd(target, "LOCK|" .. bag .. "|" .. slot .. "|" .. capturedIdx .. "|" .. newState))
            end)

            local prefix    = options[i]:sub(1, 1)
            local isImprint = prefix == "~"
            local isCrit    = prefix == "!"
            local dispText  = (isImprint or isCrit) and options[i]:sub(2) or options[i]
            if isImprint then
                row.optBtn:SetText("|cffA335EE" .. L.IMPRINT_TAG .. " " .. dispText .. "|r")
                row.optBtn._glowing = false
                row.optBtn._glow:SetAlpha(0)
            elseif isCrit then
                row.optBtn:SetText("|cffFFD700** " .. dispText .. " **|r")
                row.optBtn._glowing   = true
                row.optBtn._glowTimer = 0
                row.optBtn._glow:SetAlpha(0.30)
            else
                row.optBtn:SetText("|cff44DDFF" .. dispText .. "|r")
                row.optBtn._glowing = false
                row.optBtn._glow:SetAlpha(0)
            end
            local capturedOptIdx = optIdx
            row.optBtn:SetScript("OnClick", function()
                AFXM:SendToServer(Cmd(target, "PICK|" .. bag .. "|" .. slot .. "|" .. capturedOptIdx))
                f:Hide()
            end)

            row.lockBtn:Show()
            row.optBtn:Show()
        else
            row.lockBtn:Hide()
            row.optBtn:Hide()
        end
    end

    -- Update spec button labels for this character's class
    local specs = GetSpecNames(target)
    local sb = f._specSection._specBtns
    for i = 1, 3 do
        sb[i + 1]._label = specs[i]
        sb[i + 1]:Refresh(sb[i + 1])
    end

    -- Refresh all toggle button visuals from current preference globals
    for _, b in ipairs(f._typeSection._group) do b:Refresh(b) end
    ApplyClassSkillsBlocked(f._typeSection._group, classSkillsBlocked)
    for _, b in ipairs(f._specSection._group) do b:Refresh(b) end
    for _, b in ipairs(f._roleSection._group) do b:Refresh(b) end
    for _, b in ipairs(f._mainSection._group) do b:Refresh(b) end

    -- Position preference sections and resize the frame
    f:RefreshRerollLayout()

    -- Configure reroll button
    if rerolls > 0 then
        f._rerollBtn:SetText(L:F("REROLL_N", rerolls))
        if anyUnlocked then
            f._rerollBtn:Enable()
            f._rerollBtn:SetAlpha(1.0)
        else
            f._rerollBtn:Disable()
            f._rerollBtn:SetAlpha(0.5)
        end
        f._rerollBtn:SetScript("OnClick", function()
            if not anyUnlocked then return end
            local roleVal = AFX_CFG_ROLE == 1 and AFX_PREF_ROLE or 255
            local mainVal = AFX_CFG_MAIN == 1 and AFX_PREF_MAIN or 255
            if AFX_DEBUG then
                print("|cff44DDFF[AFX]|r REROLL sending:"
                    .. " spec=" .. AFX_PREF_SPEC .. " (cfg=" .. AFX_CFG_SPEC .. ")"
                    .. " type=" .. AFX_PREF_TYPE .. " (cfg=" .. AFX_CFG_TYPE .. ")"
                    .. " role=" .. roleVal .. " (cfg=" .. AFX_CFG_ROLE .. ")"
                    .. " main=" .. mainVal .. " (cfg=" .. AFX_CFG_MAIN .. ")")
            end
            AFXM:SendToServer(Cmd(target, "REROLL|" .. bag .. "|" .. slot .. "|" .. AFX_PREF_SPEC
                .. "|" .. AFX_PREF_TYPE .. "|" .. roleVal .. "|" .. mainVal))
        end)
        f._rerollBtn:Show()
    else
        f._rerollBtn:Hide()
    end

    f:ClearAllPoints()
    f:SetPoint("CENTER", UIParent, "CENTER")
    f:SetAlpha(1)
    f:Show()
    f:Raise()
    if AFX_DEBUG then
        print("|cff44DDFF[AFX]|r Frame shown, size=" .. f:GetWidth() .. "x" .. f:GetHeight())
    end
end

-- Refresh tooltip when the roll frame is closed without picking.
AFFXRollFrame:SetScript("OnHide", function(self)
    if GameTooltip:IsVisible() then
        GameTooltip:Hide()
        GameTooltip:Show()
    end
end)

-- ============================================================================
-- Roll Menu frame: preference landing page shown before rolling
-- ============================================================================

-- classSkillsBlocked = true if the server says Class Skills isn't a valid roll type for this item
function AFXM:ShowRollMenu(bag, slot, rollsLeft, isGem, classSkillsBlocked, target)
    if AFX_DEBUG then
        print("|cff44DDFF[AFX]|r ShowRollMenu bag=" .. tostring(bag)
            .. " slot=" .. tostring(slot) .. " rolls=" .. tostring(rollsLeft))
        print("|cff44DDFF[AFX]|r   CFG type=" .. tostring(AFX_CFG_TYPE)
            .. " spec=" .. tostring(AFX_CFG_SPEC)
            .. " role=" .. tostring(AFX_CFG_ROLE)
            .. " main=" .. tostring(AFX_CFG_MAIN))
        print("|cff44DDFF[AFX]|r   FrameExists=" .. tostring(_G["AFFXRollMenuFrame"] ~= nil))
    end

    -- One-time frame construction
    if not _G["AFFXRollMenuFrame"] then
        if AFX_DEBUG then print("|cff44DDFF[AFX]|r   Building AFFXRollMenuFrame...") end
        local f = CreateFrame("Frame", "AFFXRollMenuFrame", UIParent)
        f:SetMovable(true)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", function(self) self:StartMoving() end)
        f:SetScript("OnDragStop",  function(self) self:StopMovingOrSizing() end)
        f:SetFrameStrata("DIALOG")
        f:SetBackdrop({
            bgFile   = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 32,
            insets = { left = 11, right = 12, top = 12, bottom = 11 },
        })
        f:SetBackdropColor(0, 0, 0, 1)

        f._title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        f._title:SetPoint("TOP", f, "TOP", 0, -14)
        f._title:SetTextColor(1, 0.82, 0)
        f._title:SetText(L.CHOOSE_YOUR_AFFIX)

        f._subtitle = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        f._subtitle:SetPoint("TOP", f._title, "BOTTOM", 0, -4)
        f._subtitle:SetTextColor(0.7, 0.7, 0.7)

        -- The item being rolled, under "Rolls remaining"
        f._itemHeader = CreateItemHeader(f)
        f._itemHeader:SetWidth(420)
        f._itemHeader:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -60)

        local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
        closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
        closeBtn:SetScript("OnClick", function() f:Hide() end)

        -- Section 1: Affix type
        local ts = CreateFrame("Frame", nil, f)
        ts:SetSize(420, 52)
        f._typeSection = ts
        local tLbl = ts:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        tLbl:SetPoint("TOPLEFT", ts, "TOPLEFT", 0, 0)
        tLbl:SetText(L.WHAT_TO_ROLL)
        tLbl:SetTextColor(0.9, 0.9, 0.6)
        local tg = {}
        local typeInfo = {{L.ANY, 0, 65}, {L.STATS, 1, 65}, {L.CLASS_SKILLS, 2, 115}}
        local prevB
        for i, info in ipairs(typeInfo) do
            local b = BuildToggleBtn(ts, info[1], info[3], tg, info[2], "AFX_PREF_TYPE")
            if i == 1 then b:SetPoint("TOPLEFT", tLbl, "BOTTOMLEFT", 0, -4)
            else            b:SetPoint("LEFT", prevB, "RIGHT", 4, 0) end
            prevB = b
        end
        ts._group = tg
        ts._height = 52

        -- Type buttons control role/main section visibility.
        -- We hook after BuildToggleBtn wires its own OnClick.
        for _, tb in ipairs(tg) do
            local origClick = tb:GetScript("OnClick")
            tb:SetScript("OnClick", function(self)
                origClick(self)
                if _G["AFFXRollMenuFrame"] then
                    _G["AFFXRollMenuFrame"]:RefreshLayout()
                end
            end)
        end

        -- Section 2: Talent tree
        local ss = CreateFrame("Frame", nil, f)
        ss:SetSize(420, 84)
        f._specSection = ss
        local sLbl = ss:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        sLbl:SetPoint("TOPLEFT", ss, "TOPLEFT", 0, 0)
        sLbl:SetText(L.TALENT_TREE_LABEL)
        sLbl:SetTextColor(0.9, 0.9, 0.6)
        local sDesc1 = ss:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        sDesc1:SetPoint("TOPLEFT", sLbl, "BOTTOMLEFT", 0, -2)
        sDesc1:SetText(L.SPEC_DESC1)
        sDesc1:SetTextColor(0.65, 0.65, 0.65)
        local sDesc2 = ss:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        sDesc2:SetPoint("TOPLEFT", sDesc1, "BOTTOMLEFT", 0, -1)
        sDesc2:SetText(L.SPEC_DESC2)
        sDesc2:SetTextColor(0.65, 0.65, 0.65)
        local sg = {}
        local specBtns = {}
        specBtns[1] = BuildToggleBtn(ss, L.ANY, 60, sg, 255, "AFX_PREF_SPEC")
        specBtns[1]:SetPoint("TOPLEFT", sDesc2, "BOTTOMLEFT", 0, -4)
        for i = 2, 4 do
            specBtns[i] = BuildToggleBtn(ss, "Spec"..i, 95, sg, i-2, "AFX_PREF_SPEC")
            specBtns[i]:SetPoint("LEFT", specBtns[i-1], "RIGHT", 4, 0)
        end
        ss._group = sg
        ss._specBtns = specBtns
        ss._height = 84

        -- Section 3: Stat family / role
        local rs = CreateFrame("Frame", nil, f)
        rs:SetSize(420, 52)
        f._roleSection = rs
        local rLbl = rs:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        rLbl:SetPoint("TOPLEFT", rs, "TOPLEFT", 0, 0)
        rLbl:SetText(L.STAT_FAMILY_Q)
        rLbl:SetTextColor(0.9, 0.9, 0.6)
        local rg = {}
        local roleInfo = {{L.ANY,0,55},{L.ROLE_TANK,4,60},{L.ROLE_PHYSICAL,2,80},{L.ROLE_CASTER,1,65},
                          {L.ROLE_HEALER,8,65},{L.ROLE_RANGED,16,75}}
        prevB = nil
        for i, info in ipairs(roleInfo) do
            local b = BuildToggleBtn(rs, info[1], info[3], rg, info[2], "AFX_PREF_ROLE")
            if i == 1 then b:SetPoint("TOPLEFT", rLbl, "BOTTOMLEFT", 0, -4)
            else            b:SetPoint("LEFT", prevB, "RIGHT", 4, 0) end
            prevB = b
        end
        rs._group = rg
        rs._height = 52

        -- Section 4: Main stat preference
        local ms = CreateFrame("Frame", nil, f)
        ms:SetSize(420, 52)
        f._mainSection = ms
        local mLbl = ms:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        mLbl:SetPoint("TOPLEFT", ms, "TOPLEFT", 0, 0)
        mLbl:SetText(L.MAIN_STAT_Q)
        mLbl:SetTextColor(0.9, 0.9, 0.6)
        local mg = {}
        local mainInfo = {{L.ANY,0,55},{PrimaryStatName(1, "STAT_STRENGTH"),1,85},{PrimaryStatName(2, "STAT_AGILITY"),2,80},
                          {PrimaryStatName(4, "STAT_INTELLECT"),3,90},{PrimaryStatName(5, "STAT_SPIRIT"),4,70}}
        prevB = nil
        for i, info in ipairs(mainInfo) do
            local b = BuildToggleBtn(ms, info[1], info[3], mg, info[2], "AFX_PREF_MAIN")
            if i == 1 then b:SetPoint("TOPLEFT", mLbl, "BOTTOMLEFT", 0, -4)
            else            b:SetPoint("LEFT", prevB, "RIGHT", 4, 0) end
            prevB = b
        end
        ms._group = mg
        ms._height = 52

        -- RefreshLayout: show/hide sections based on config flags, type preference,
        -- and gem mode (gems: only stat family selector is shown).
        f.RefreshLayout = function(self)
            local gemMode         = self._isGem
            local classSkillsMode = (AFX_PREF_TYPE == 2) and not gemMode
            local SECT_GAP = 10
            local MARGIN_L = 20
            local topOff   = 62 + ITEM_HEADER_H  -- below title + subtitle + item header

            local function placeSection(sec, show)
                if show then
                    sec:ClearAllPoints()
                    sec:SetPoint("TOPLEFT", self, "TOPLEFT", MARGIN_L, -topOff)
                    topOff = topOff + (sec._height or 52) + SECT_GAP
                    sec:Show()
                else
                    sec:Hide()
                end
            end

            -- Gems show stat family (role) + main stat selectors; type and spec are hidden.
            placeSection(self._typeSection, AFX_CFG_TYPE == 1 and not gemMode)
            placeSection(self._specSection, AFX_CFG_SPEC == 1 and not gemMode)
            placeSection(self._roleSection, AFX_CFG_ROLE == 1 and not classSkillsMode)
            placeSection(self._mainSection, AFX_CFG_MAIN == 1 and not classSkillsMode)

            local frameH = topOff + 14 + 34 + 20
            self:SetSize(460, math.max(frameH, 150))
        end

        -- Roll Affix button (always shown at bottom)
        f._rollBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        f._rollBtn:SetSize(140, 34)
        f._rollBtn:SetText(L.ROLL_AFFIX)
        f._rollBtn:SetPoint("BOTTOM", f, "BOTTOM", 0, 16)

        f:SetScript("OnHide", function()
            if GameTooltip:IsVisible() then GameTooltip:Hide(); GameTooltip:Show() end
        end)
        if AFX_DEBUG then print("|cff44DDFF[AFX]|r   Build complete.") end
    end -- end one-time build

    local f = _G["AFFXRollMenuFrame"]
    if AFX_DEBUG then
        print("|cff44DDFF[AFX]|r   Sections exist: type=" .. tostring(f._typeSection ~= nil)
            .. " spec=" .. tostring(f._specSection ~= nil)
            .. " role=" .. tostring(f._roleSection ~= nil)
            .. " main=" .. tostring(f._mainSection ~= nil))
    end
    f._bag   = bag
    f._slot  = slot
    f._target = target
    f._isGem = isGem or false

    f._subtitle:SetText(L:F("ROLLS_REMAINING", rollsLeft))
    f._itemHeader:SetItem(bag, slot, target)

    -- Populate spec button labels for this character's class
    local specs = GetSpecNames(target)
    local sb = f._specSection._specBtns
    for i = 1, 3 do
        sb[i+1]._label = specs[i]
        sb[i+1]:Refresh(sb[i+1])
    end

    -- Refresh all toggle visuals from current globals
    for _, b in ipairs(f._typeSection._group) do b:Refresh(b) end
    ApplyClassSkillsBlocked(f._typeSection._group, classSkillsBlocked and not isGem)
    for _, b in ipairs(f._specSection._group) do b:Refresh(b) end
    for _, b in ipairs(f._roleSection._group) do b:Refresh(b) end
    for _, b in ipairs(f._mainSection._group) do b:Refresh(b) end

    -- Show/hide sections and re-anchor; role/main hidden when Class Skills is selected.
    f:RefreshLayout()

    -- Rewire Roll Affix click with fresh bag/slot capture.
    -- For gems: force type=stats-only, spec=any; main stat preference still applies.
    f._rollBtn:SetScript("OnClick", function()
        local typeVal = f._isGem and 1   or AFX_PREF_TYPE
        local specVal = f._isGem and 255 or AFX_PREF_SPEC
        local roleVal = AFX_CFG_ROLE == 1 and AFX_PREF_ROLE or 255
        local mainVal = AFX_CFG_MAIN == 1 and AFX_PREF_MAIN or 255
        if AFX_DEBUG then
            print("|cff44DDFF[AFX]|r ROLL sending:"
                .. " type=" .. typeVal .. " (cfg=" .. AFX_CFG_TYPE .. ")"
                .. " spec=" .. specVal .. " (cfg=" .. AFX_CFG_SPEC .. ")"
                .. " role=" .. roleVal .. " (cfg=" .. AFX_CFG_ROLE .. ")"
                .. " main=" .. mainVal .. " (cfg=" .. AFX_CFG_MAIN .. ")")
        end
        AFXM:SendToServer(Cmd(f._target, "ROLL|" .. f._bag .. "|" .. f._slot .. "|"
            .. typeVal .. "|" .. specVal .. "|" .. roleVal
            .. "|" .. mainVal))
        f:Hide()
    end)

    f:ClearAllPoints()
    f:SetPoint("CENTER", UIParent, "CENTER")
    f:SetAlpha(1)
    f:Show()
    f:Raise()

    if AFX_DEBUG then
        print("|cff44DDFF[AFX]|r ShowRollMenu bag=" .. bag .. " slot=" .. slot
            .. " rolls=" .. rollsLeft .. " h=" .. f:GetHeight())
        -- Position of first section and its first button (sanity check)
        local sec = f._typeSection
        if sec and sec:IsVisible() then
            local sx, sy = sec:GetCenter()
            print("|cff44DDFF[AFX]|r   typeSection center=(" .. tostring(sx) .. "," .. tostring(sy)
                .. ") w=" .. sec:GetWidth() .. " h=" .. sec:GetHeight())
            local bg = f._typeSection._group
            if bg and bg[1] then
                local bx, by = bg[1]:GetCenter()
                print("|cff44DDFF[AFX]|r   typeBtn1 center=(" .. tostring(bx) .. "," .. tostring(by)
                    .. ") vis=" .. tostring(bg[1]:IsVisible()))
            end
        else
            print("|cff44DDFF[AFX]|r   typeSection IsVisible=false (check parent)")
        end
    end
end

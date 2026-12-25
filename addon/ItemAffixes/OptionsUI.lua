-- OptionsUI.lua
-- Item Affixes options: Interface > AddOns > Item Affixes, or /affixes options.
--
-- Settings live on the server (character_affix_settings), not in SavedVariables,
-- so they follow the character and the server can act on them (it rolls the
-- loot). The panel only shows what the server last sent and asks it to change:
--   server -> SETTINGS|rollPref|effectiveLootMode|botsRoll|botOptionShown|rollPrefAllowed
--   client -> SET|rollmode|0..2   SET|botsroll|0..1   SETTINGS (request)

local AFXM = _G["AFXM"]

local L = ItemAffixes_L  -- Locales/Core.lua; strings are the OPT_* keys

local state = nil   -- last SETTINGS from the server, nil until it arrives

local panel = CreateFrame("Frame", "ItemAffixesOptionsPanel", UIParent)
panel.name = L.OPT_TITLE

local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
title:SetPoint("TOPLEFT", 16, -16)
title:SetText(L.OPT_TITLE)

local subtitle = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
subtitle:SetText(L.OPT_SUBTITLE)

local waiting = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
waiting:SetPoint("TOPLEFT", subtitle, "BOTTOMLEFT", 0, -8)
waiting:SetText(L.OPT_WAITING)

local function Header(text, anchor, yOff)
    local fs = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    fs:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, yOff)
    fs:SetText(text)
    return fs
end

local function Note(anchor, yOff, xOff)
    local fs = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    fs:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", xOff or 0, yOff)
    fs:SetWidth(540)
    fs:SetJustifyH("LEFT")
    return fs
end

-- Roll mode: three radio buttons, values match ROLL_PREF_* on the server.
local rollHeader = Header(L.OPT_ROLL_HEADER, waiting, -16)
local radios = {}
local function Radio(value, anchor, yOff)
    local rb = CreateFrame("CheckButton", nil, panel, "UIRadioButtonTemplate")
    rb:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, yOff)
    rb.text = rb:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    rb.text:SetPoint("LEFT", rb, "RIGHT", 4, 0)
    rb.value = value
    rb:SetScript("OnClick", function(self)
        self:SetChecked(true)
        if state and state.rollPref ~= self.value then
            AFXM:SendToServer("SET|rollmode|" .. self.value)
        end
        AFXM:RefreshOptionsPanel()
    end)
    radios[#radios + 1] = rb
    return rb
end
local rbServer = Radio(0, rollHeader, -6)
local rbManual = Radio(1, rbServer, -4)
local rbAuto   = Radio(2, rbManual, -4)
rbManual.text:SetText(L.OPT_ROLL_MANUAL)
rbAuto.text:SetText(L.OPT_ROLL_AUTO)
local rollHelp = Note(rbAuto, -8)
rollHelp:SetText(L.OPT_ROLL_AUTO_HELP .. "\n" .. L.OPT_ROLL_CHANGE)

-- Playerbots
local botsHeader = Header(L.OPT_BOTS_HEADER, rollHelp, -20)
local botsCheck = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
botsCheck:SetPoint("TOPLEFT", botsHeader, "BOTTOMLEFT", -4, -4)
botsCheck.text = botsCheck:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
botsCheck.text:SetPoint("LEFT", botsCheck, "RIGHT", 2, 0)
botsCheck.text:SetText(L.OPT_BOTS_ROLL)
botsCheck:SetScript("OnClick", function(self)
    if state then
        AFXM:SendToServer("SET|botsroll|" .. (self:GetChecked() and 1 or 0))
    end
end)
local botsHelp = Note(botsCheck, -2, 4)
botsHelp:SetText(L.OPT_BOTS_HELP)

-- Minimap button (MinimapButton.lua). Saved on this computer, not the server,
-- so it works before SETTINGS arrives. Anchored under whichever section above
-- is visible (see RefreshOptionsPanel).
local minimapHeader = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
minimapHeader:SetText(L.OPT_MINIMAP_HEADER)
local minimapCheck = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
minimapCheck:SetPoint("TOPLEFT", minimapHeader, "BOTTOMLEFT", -4, -4)
minimapCheck.text = minimapCheck:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
minimapCheck.text:SetPoint("LEFT", minimapCheck, "RIGHT", 2, 0)
minimapCheck.text:SetText(L.OPT_MINIMAP_SHOW)
minimapCheck:SetScript("OnClick", function(self)
    if AFXM.SetMinimapButtonShown then AFXM:SetMinimapButtonShown(self:GetChecked() and true or false) end
end)
local minimapHelp = Note(minimapCheck, -2, 4)
minimapHelp:SetText(L.OPT_MINIMAP_HELP)

-- 3.3.5 frames have no SetShown.
local function Show(frame, shown)
    if shown then frame:Show() else frame:Hide() end
end

local function ModeName(lootMode)
    return lootMode == 1 and L.OPT_MODE_AUTO or L.OPT_MODE_MANUAL
end

function AFXM:RefreshOptionsPanel()
    local ready = state ~= nil
    Show(waiting, not ready)

    -- What "server default" means: the effective mode while following it.
    local serverMode = ready and state.rollPref == 0 and state.lootMode or AFXM._serverLootMode
    rbServer.text:SetText(L:F("OPT_ROLL_SERVER", serverMode and ModeName(serverMode) or "?"))

    for _, rb in ipairs(radios) do
        rb:SetChecked(ready and state.rollPref == rb.value)
        if ready and state.rollAllowed then rb:Enable() else rb:Disable() end
    end
    if ready and not state.rollAllowed then
        rollHelp:SetText(L:F("OPT_ROLL_LOCKED", ModeName(state.lootMode)))
    else
        rollHelp:SetText(L.OPT_ROLL_AUTO_HELP .. "\n" .. L.OPT_ROLL_CHANGE)
    end

    local showBots = ready and state.botOption
    Show(botsHeader, showBots)
    Show(botsCheck, showBots)
    Show(botsHelp, showBots)
    if showBots then botsCheck:SetChecked(state.botsRoll) end

    minimapHeader:ClearAllPoints()
    minimapHeader:SetPoint("TOPLEFT", showBots and botsHelp or rollHelp, "BOTTOMLEFT", showBots and -4 or 0, -20)
    minimapCheck:SetChecked(not AFXM.IsMinimapButtonShown or AFXM:IsMinimapButtonShown())
end

-- SETTINGS|rollPref|effectiveLootMode|botsRoll|botOptionShown|rollPrefAllowed
function AFXM:OnSettings(parts)
    state = {
        rollPref    = tonumber(parts[2]) or 0,
        lootMode    = tonumber(parts[3]) or 0,
        botsRoll    = parts[4] == "1",
        botOption   = parts[5] == "1",
        rollAllowed = parts[6] == "1",
    }
    -- Remember the server-wide mode while the player follows it, so the label
    -- can still name it after they switch to an explicit choice.
    if state.rollPref == 0 then AFXM._serverLootMode = state.lootMode end
    AFXM:RefreshOptionsPanel()
end

function AFXM:OpenOptions()
    InterfaceOptionsFrame_OpenToCategory(panel)
    InterfaceOptionsFrame_OpenToCategory(panel)  -- 3.3.5 needs the second call when the list was collapsed
end

panel:SetScript("OnShow", function()
    AFXM:SendToServer("SETTINGS")
    AFXM:RefreshOptionsPanel()
end)

InterfaceOptions_AddCategory(panel)
AFXM:RefreshOptionsPanel()

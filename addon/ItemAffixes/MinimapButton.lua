-- MinimapButton.lua
-- A button on the minimap edge so players can find the addon's windows without
-- knowing the slash commands:
--   left-click   Player Progression (/prog), click again to close
--   right-click  menu: Progression, Reforge (/reforge), roll target bot's gear
--                (BotRollUI.lua), Options (/affixes options)
--   drag         move it around the minimap edge
-- Position and visibility are per account (SavedVariables ItemAffixes_Minimap),
-- unlike the options panel's other settings, which live on the server.
-- Hide/show: the options panel checkbox or /affixes minimap. Deliberately not in
-- the right-click menu, where it is too easy to hit by accident.

local AFXM = _G["AFXM"]
local L = ItemAffixes_L

local DEFAULT_ANGLE = 215  -- degrees, 0 = east (right of the minimap), counter-clockwise

local button, menuFrame

local function DB()
    if type(ItemAffixes_Minimap) ~= "table" then ItemAffixes_Minimap = {} end
    local db = ItemAffixes_Minimap
    if type(db.angle) ~= "number" then db.angle = DEFAULT_ANGLE end
    return db
end

-- Places the button on the minimap edge at db.angle. A square minimap (some UI
-- replacements report it through GetMinimapShape) gets the button on its edge.
local function UpdatePosition()
    local rad = math.rad(DB().angle)
    local x, y = math.cos(rad), math.sin(rad)
    local radius = (Minimap:GetWidth() / 2) + 10
    local shape = GetMinimapShape and GetMinimapShape() or "ROUND"
    if shape == "SQUARE" then
        local diag = math.sqrt(2 * radius * radius) - 10
        x = math.max(-radius, math.min(x * diag, radius))
        y = math.max(-radius, math.min(y * diag, radius))
    else
        x, y = x * radius, y * radius
    end
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

local function ToggleProgression()
    local f = _G["AFXProgressionFrame"]
    if f and f:IsShown() then
        f:Hide()
    elseif AFXM.ShowProgressionFrame then
        AFXM:ShowProgressionFrame()
    end
end

local function OpenReforge()
    if AFXM.ShowReforgeFrame then AFXM:ShowReforgeFrame() end
end

local function OpenOptions()
    if AFXM.OpenOptions then AFXM:OpenOptions() end
end

local function ShowMenu()
    if not menuFrame then
        menuFrame = CreateFrame("Frame", "ItemAffixesMinimapMenu", UIParent, "UIDropDownMenuTemplate")
    end
    local menu = {
        { text = L.OPT_TITLE, isTitle = true, notCheckable = true },
        { text = L.PROG_TITLE, notCheckable = true, func = function() AFXM:ShowProgressionFrame() end },
        { text = L.REFORGE_MASTER, notCheckable = true, func = OpenReforge },
        { text = L.BOTROLL_MENU, notCheckable = true, func = function() AFXM:RollTargetGear(false) end },
        { text = L.MINIMAP_OPTIONS, notCheckable = true, func = OpenOptions },
        { text = CANCEL, notCheckable = true, func = function() CloseDropDownMenus() end },
    }
    EasyMenu(menu, menuFrame, "cursor", 0, 0, "MENU")
end

local function ShowTooltip(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine(L.OPT_TITLE)
    GameTooltip:AddDoubleLine(L.MINIMAP_LEFT_CLICK, L.PROG_TITLE, 0, 1, 0, 1, 1, 1)
    GameTooltip:AddDoubleLine(L.MINIMAP_RIGHT_CLICK, L.MINIMAP_MENU, 0, 1, 0, 1, 1, 1)
    GameTooltip:AddDoubleLine(L.MINIMAP_DRAG, L.MINIMAP_MOVE, 0, 1, 0, 1, 1, 1)
    GameTooltip:Show()
end

-- Same layout as the Blizzard tracking button: 31x31 with the round border.
local function CreateButton()
    button = CreateFrame("Button", "ItemAffixesMinimapButton", Minimap)
    button:SetWidth(31)
    button:SetHeight(31)
    button:SetFrameStrata("MEDIUM")
    button:SetFrameLevel(8)
    button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:RegisterForDrag("LeftButton")

    local bg = button:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetWidth(20)
    bg:SetHeight(20)
    bg:SetPoint("TOPLEFT", 7, -5)

    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetTexture("Interface\\Icons\\INV_Enchant_EssenceCosmicGreater")
    icon:SetWidth(20)
    icon:SetHeight(20)
    icon:SetPoint("TOPLEFT", 7, -5)
    icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)

    local border = button:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetWidth(53)
    border:SetHeight(53)
    border:SetPoint("TOPLEFT")

    button:SetScript("OnClick", function(self, mouse)
        GameTooltip:Hide()
        if mouse == "RightButton" then ShowMenu() else ToggleProgression() end
    end)
    button:SetScript("OnEnter", ShowTooltip)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)

    button:SetScript("OnDragStart", function(self)
        GameTooltip:Hide()
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            DB().angle = math.deg(math.atan2(cy / scale - my, cx / scale - mx)) % 360
            UpdatePosition()
        end)
    end)
    button:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)

    UpdatePosition()
end

function AFXM:IsMinimapButtonShown()
    return not DB().hide
end

function AFXM:SetMinimapButtonShown(shown)
    DB().hide = not shown
    if shown then
        if not button then CreateButton() end
        button:Show()
    elseif button then
        button:Hide()
        print("|cff44DDFF[ItemAffixes]|r " .. L.MINIMAP_HIDDEN)
    end
    if AFXM.RefreshOptionsPanel then AFXM:RefreshOptionsPanel() end
end

-- SavedVariables are only loaded at ADDON_LOADED, so the button waits for it.
local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
loader:SetScript("OnEvent", function(self, _, name)
    if name ~= "ItemAffixes" then return end
    self:UnregisterEvent("ADDON_LOADED")
    if AFXM:IsMinimapButtonShown() then CreateButton() end
end)

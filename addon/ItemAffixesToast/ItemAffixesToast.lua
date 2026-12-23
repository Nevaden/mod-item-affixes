-- ============================================================================
-- ItemAffixesToast -- optional companion addon for ItemAffixes.
--
-- Adds:
--   1. A toast + sound when you pick a Critical or Imprint roll option.
--   2. A chat alert when you equip an item that still has affix rolls to do.
--
-- Fully self-contained: hooks ItemAffixes' public AFXM table from the outside
-- (hooksecurefunc on AFXM.OnServerMsg) and independently parses the same raw
-- server messages ItemAffixes itself parses. No changes to ItemAffixes' own
-- files are required or made -- disable this addon any time from the AddOns
-- list and ItemAffixes keeps working exactly as it does without it.
-- ============================================================================

if not AFXM then return end  -- ItemAffixes didn't load; nothing to hook
local L = ItemAffixes_L      -- shared locale table (ItemAffixes/Locales)
-- Server tokens -> localized text (ItemAffixes/AffixText.lua); keeps the "!"/"~" marker.
local Render = ItemAffixes_Render

local TOAST_IMPRINT_HDR = "|cffA335EE" .. L.TOAST_IMPRINT .. "|r\n"
local TOAST_CRIT_HDR    = "|cffFFD700" .. L.TOAST_CRIT .. "|r\n"

-- ----------------------------------------------------------------------------
-- Toast notifications
-- ----------------------------------------------------------------------------

local AFX_TOAST_SOUND_ID = 6555  -- shaybells; change if you'd prefer a different sound
local AFX_TOAST_HOLD_SEC = 2.2   -- how long the toast stays fully visible
local AFX_TOAST_FADE_SEC = 0.6   -- fade-out duration after the hold

local toastFrame   = nil
local toastQueue    = {}
local toastShowing  = false
local toastUpdater  = nil

local function GetToastFrame()
    if toastFrame then return toastFrame end

    local f = CreateFrame("Frame", "AFXToastFrame", UIParent)
    f:SetSize(380, 54)
    f:SetPoint("TOP", UIParent, "TOP", 0, -140)
    f:SetFrameStrata("HIGH")
    f:SetBackdrop({
        bgFile   = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    f:SetBackdropColor(0, 0, 0, 0.75)
    f:SetBackdropBorderColor(1, 0.82, 0, 1)

    local text = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    text:SetPoint("CENTER", f, "CENTER", 0, 0)
    text:SetJustifyH("CENTER")
    text:SetWidth(360)
    f._text = text

    f:SetAlpha(0)
    f:Hide()
    toastFrame = f
    return f
end

local function ShowNextToast()
    if toastShowing or #toastQueue == 0 then return end
    toastShowing = true

    local entry = table.remove(toastQueue, 1)
    local f = GetToastFrame()
    f._text:SetText(entry.text)
    f:Show()
    f:SetAlpha(0)
    UIFrameFadeIn(f, 0.35, 0, 1)

    if entry.sound then
        PlaySound(AFX_TOAST_SOUND_ID)
    end

    local elapsed = 0
    local fadeStarted = false
    if not toastUpdater then
        toastUpdater = CreateFrame("Frame")
    end
    toastUpdater:SetScript("OnUpdate", function(self, dt)
        elapsed = elapsed + dt
        if not fadeStarted and elapsed >= AFX_TOAST_HOLD_SEC then
            fadeStarted = true
            UIFrameFadeOut(f, AFX_TOAST_FADE_SEC, 1, 0)
        end
        if elapsed >= (AFX_TOAST_HOLD_SEC + AFX_TOAST_FADE_SEC) then
            self:SetScript("OnUpdate", nil)
            f:Hide()
            toastShowing = false
            ShowNextToast()
        end
    end)
end

local function ShowToast(text, playSound)
    toastQueue[#toastQueue + 1] = { text = text, sound = (playSound ~= false) }
    ShowNextToast()
end

-- ----------------------------------------------------------------------------
-- Independent OPTS parsing -- mirrors ItemAffixes.lua's own parsing of the
-- same raw message, kept in our own private cache so we don't need any
-- access to ItemAffixes' internal (local) state.
--
-- OPTS|bag|slot|affixSlot|rerolls|lockedMask|opt1|opt2|...   (opt text keeps
--   its "~" Imprint / "!" Crit prefix, same as ItemAffixes itself parses)
--
-- We toast the instant a roll produces a Crit or Imprint option -- whether
-- the player ends up picking it is irrelevant, the roll itself is the event.
-- lockedMask tells us which option indices are carried over unchanged from a
-- previous roll (the player locked them before rerolling the rest): those
-- are skipped since they were already toasted for when they first appeared.
-- Only options that are freshly rolled this message -- the entire first
-- roll, or the unlocked slots on a reroll -- get evaluated.
-- ----------------------------------------------------------------------------

local function IsBitSet(mask, b)
    return math.floor(mask / (2 ^ b)) % 2 ~= 0
end

local function ParseOptsMessage(parts)
    local bag        = tonumber(parts[2])
    local slot       = tonumber(parts[3])
    local lockedMask = tonumber(parts[6]) or 0
    if not bag or not slot then return end

    for i = 7, #parts do
        local optIdx = i - 7  -- 0-based, matches lockedMask bit positions
        if not IsBitSet(lockedMask, optIdx) then
            local raw        = parts[i]
            local prefix     = raw:sub(1, 1)
            local isImprint  = prefix == "~"
            local isCrit     = prefix == "!"
            if isImprint or isCrit then
                local dispText = Render(raw):sub(2)
                if isImprint then
                    ShowToast(TOAST_IMPRINT_HDR .. dispText)
                else
                    ShowToast(TOAST_CRIT_HDR .. dispText)
                end
            end
        end
    end
end

-- ----------------------------------------------------------------------------
-- Independent REFORGEOPTS parsing -- Reforge Master's reroll never reused
-- OPTS (different message, no lockedMask concept -- every REFORGE_ROLL
-- generates an entirely fresh candidate set each time, nothing carried over
-- to skip), so it never triggered this addon's OPTS hook at all.
-- REFORGEOPTS|bag|slot|affixSlot|text0|text1|...  (text0 is always the
-- current, carried-over value -- not a fresh roll, so it's skipped the same
-- way OPTS skips locked options: rerolling an already-crit item shouldn't
-- re-toast for the crit it already had.)
-- ----------------------------------------------------------------------------

local function ParseReforgeOptsMessage(parts)
    local bag  = tonumber(parts[2])
    local slot = tonumber(parts[3])
    if not bag or not slot then return end

    for i = 6, #parts do
        local raw       = parts[i]
        local prefix    = raw:sub(1, 1)
        local isImprint = prefix == "~"
        local isCrit    = prefix == "!"
        if isImprint or isCrit then
            local dispText = Render(raw):sub(2)
            if isImprint then
                ShowToast(TOAST_IMPRINT_HDR .. dispText)
            else
                ShowToast(TOAST_CRIT_HDR .. dispText)
            end
        end
    end
end

-- ----------------------------------------------------------------------------
-- Independent D3ROLL parsing -- D3 loot mode's equivalent of an OPTS crit/
-- imprint event. D3 items arrive pre-resolved with no picker step at all, so
-- there's no OPTS message to hook the way manual mode's roll/reroll gets one;
-- the server sends this one purpose-built notification instead, one per
-- crit or Imprint hit, right when AutoRollD3Item resolves the item.
-- D3ROLL|bag|slot|!text (crit) or D3ROLL|bag|slot|~text (imprint)
-- ----------------------------------------------------------------------------

local function ParseD3RollMessage(parts)
    local raw = parts[4]
    if not raw then return end
    local prefix    = raw:sub(1, 1)
    local isImprint = prefix == "~"
    local isCrit    = prefix == "!"
    if not (isImprint or isCrit) then return end

    local dispText = Render(raw):sub(2)
    if isImprint then
        ShowToast(TOAST_IMPRINT_HDR .. dispText)
    else
        ShowToast(TOAST_CRIT_HDR .. dispText)
    end
end

-- ----------------------------------------------------------------------------
-- Independent DATA parsing -- for the "still has rolls to do" equip alert.
-- DATA|bag|slot|slotCount|s0:STATE:text|s1:STATE:text|...
-- ----------------------------------------------------------------------------

-- pendingEquipAlertSlots[slot] = true after PLAYER_EQUIPMENT_CHANGED, until
-- the next DATA message for that equipped slot resolves it one way or another.
local pendingEquipAlertSlots = {}

local function ParseDataMessage(parts)
    local bag  = tonumber(parts[2])
    local slot = tonumber(parts[3])
    if bag ~= 255 or not slot then return end
    if not pendingEquipAlertSlots[slot] then return end
    pendingEquipAlertSlots[slot] = nil

    local hasUnrolled = false
    for i = 5, #parts do
        local state = parts[i]:match("^s%d+:([UPEA%-]):")
        if state == "U" or state == "P" then
            hasUnrolled = true
            break
        end
    end

    if hasUnrolled then
        local link = GetInventoryItemLink("player", slot)
        print("|cffFFD700[Item Affixes]|r " .. L:F("TOAST_STILL_ROLLS", link or L.THIS_ITEM))
    end
end

-- ----------------------------------------------------------------------------
-- Points-gained toast/chat notification.
-- PROG|STATE|xp|pointsAvailable|respecCostCopper|currentTier|totalNodeChunks
--
-- Fires whenever pointsAvailable increases from what we last saw -- covers
-- both passive XP-earned points and a respec refunding spent ones back,
-- since the client has no way to distinguish the two from this message
-- alone (both just look like the same number going up).
-- ----------------------------------------------------------------------------

local lastPointsAvailable = nil  -- nil until the first PROG|STATE arrives, so
                                  -- login/reload syncing in your current total
                                  -- never reads as a false "gain"

local function ParseProgStateMessage(parts)
    local pointsAvailable = tonumber(parts[4])
    if not pointsAvailable then return end

    if lastPointsAvailable and pointsAvailable > lastPointsAvailable then
        local gained = pointsAvailable - lastPointsAvailable
        local chatKey = (gained == 1) and "CHAT_PROG_POINT_ONE" or "CHAT_PROG_POINT_MANY"

        ShowToast("|cff00FF96" .. L.TOAST_PROG_POINT .. "|r\n"
            .. L:F("TOAST_PROG_POINT_BODY", gained, pointsAvailable))
        print("|cff00FF96[Item Affixes]|r " .. L:F(chatKey, gained, pointsAvailable))
    end

    lastPointsAvailable = pointsAvailable
end

-- ----------------------------------------------------------------------------
-- Hook AFXM.OnServerMsg to see every message ItemAffixes itself processes,
-- without needing any access to its internal (local) state.
-- ----------------------------------------------------------------------------

hooksecurefunc(AFXM, "OnServerMsg", function(_, msg)
    if msg:sub(1, 5) == "AFXM\t" then msg = msg:sub(6) end

    local parts = {}
    for part in msg:gmatch("[^|]+") do parts[#parts + 1] = part end
    if #parts == 0 then return end

    local cmd = parts[1]
    if cmd == "OPTS" then
        ParseOptsMessage(parts)
    elseif cmd == "REFORGEOPTS" then
        ParseReforgeOptsMessage(parts)
    elseif cmd == "D3ROLL" then
        ParseD3RollMessage(parts)
    elseif cmd == "DATA" then
        ParseDataMessage(parts)
    elseif cmd == "PROG" then
        if parts[2] == "STATE" then
            ParseProgStateMessage(parts)
        end
    end
end)

-- ----------------------------------------------------------------------------
-- Track equip events independently -- no dependency on ItemAffixes' own
-- PLAYER_EQUIPMENT_CHANGED handling. ItemAffixes' own listener still does the
-- actual work of requesting fresh data from the server; we just also listen
-- for the DATA reply that request produces.
-- ----------------------------------------------------------------------------

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
eventFrame:SetScript("OnEvent", function(self, event, slot)
    if slot then
        pendingEquipAlertSlots[slot] = true
    end
end)

-- ----------------------------------------------------------------------------
-- CharPaneRefresh -- keeps the Character Pane's spell crit % display current.
--
-- The client only recomputes paper-doll stats on a narrow set of events
-- (UNIT_STATS, UNIT_ATTACK, etc.), not on every equipment change. A gear
-- swap that grants crit % without touching a tracked stat -- like a talent
-- affix on a plain bracer -- never triggers that recompute, so the panel
-- shows a stale value until something else happens to touch a tracked stat.
--
-- On PLAYER_EQUIPMENT_CHANGED, wait briefly (the server's own update needs
-- a moment to arrive) then force a recompute via PaperDollFrame_UpdateStats.
-- ----------------------------------------------------------------------------

local CHARPANE_REFRESH_DELAY = 0.1 -- seconds

local charPaneFrame = CreateFrame("Frame")
charPaneFrame:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")

local charPaneRefreshPending = false
local charPaneElapsed = 0

charPaneFrame:SetScript("OnEvent", function()
    charPaneRefreshPending = true
    charPaneElapsed = 0
end)

charPaneFrame:SetScript("OnUpdate", function(self, elapsed)
    if not charPaneRefreshPending then return end
    charPaneElapsed = charPaneElapsed + elapsed
    if charPaneElapsed >= CHARPANE_REFRESH_DELAY then
        charPaneRefreshPending = false
        if PaperDollFrame and PaperDollFrame:IsVisible() and PaperDollFrame_UpdateStats then
            PaperDollFrame_UpdateStats()
        end
    end
end)

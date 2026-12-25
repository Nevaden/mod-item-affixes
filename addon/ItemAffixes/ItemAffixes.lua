-- ItemAffixes.lua
-- Communication, cache management, tooltip hooks, and Alt+Click intercept.

local ADDON_NAME = "ItemAffixes"
local PREFIX = "AFXM"
local AFXM = {}
_G["AFXM"] = AFXM
local L = ItemAffixes_L  -- Locales/Core.lua
local Render = ItemAffixes_Render  -- AffixText.lua: server tokens -> localized text

AFX_DEBUG = false  -- *** set to true and /reload to enable verbose debug prints ***

-- Server-controlled feature toggles (updated by CONFIG message on login)
AFX_CFG_TYPE = 1   -- 1=class skill affixes enabled; shows "Stats vs Class Skills" type selector
AFX_CFG_SPEC = 1   -- 1=show spec tree selector; on when class skills OR talent affixes are enabled
AFX_CFG_ROLE = 1   -- 1=show stat family selector
AFX_CFG_MAIN = 1   -- 1=show main stat selector (Str/Agi/Int/Spirit)
AFX_CFG_LOOTMODE = 0 -- 0=Manual (player picks via roll UI), 1=D3-style auto-roll (no interactive reroll)

-- Per-session roll preferences (persist across frame close, reset on logout)
AFX_PREF_TYPE = 0   -- 0=any 1=stats 2=skills
AFX_PREF_SPEC = 255 -- 255=any; 0/1/2=explicit tree
AFX_PREF_ROLE = 0   -- 0=any 1=caster 2=physical 4=tank 8=healer
AFX_PREF_MAIN = 0   -- 0=any 1=str 2=agi 3=int 4=spirit

if RegisterAddonMessagePrefix then
    RegisterAddonMessagePrefix(PREFIX)
end

-- cache[bag][slot] = { slotCount=N, slots={ {state, text}, ... } }
local cache = {}
local initialized = false
local AddAffixLines  -- forward declaration; real definition is further down
-- imprintDescOverrides[spellId]  = description string  (for SetAction which gives spell ID)
-- imprintDescByName[spellName]   = description string  (for SetSpell which gives spellbook slot)
-- Both populated by IMPRINT_DESC server messages; cleared by IMPRINT_DESC_CLEAR.
local imprintDescOverrides = {}
local imprintDescByName    = {}
-- Tracks in-flight single-slot DATA requests so we don't spam the server.
local pendingDataReq = {}
local DATA_COOLDOWN = 2.0

-- Read-only affix data for items we don't own (auction house).
-- Keyed by the item's uniqueId (low-32 bits from the item link).
local peekCache = {}       -- [uniqueId] = { slotCount, slots, talentTexts }
local pendingPeekReq = {}  -- [uniqueId] = timestamp of last PEEK request sent
local PEEK_COOLDOWN = 2.0  -- seconds before a repeat request for the same uniqueId

-- Read-only affix data for inspected players' equipped items.
-- WoW 3.3.5a inspect links always have uniqueId=0, so we key by "inspect:name:slot" instead.
local inspectCache = {}       -- ["inspect:name:slot"] = { slotCount, slots, talentTexts }
local pendingInspectReq = {}  -- ["inspect:name:slot"] = timestamp of last PEEKUNIT request
local INSPECT_COOLDOWN = 2.0

-- AH affix cache: keyed by "ah:auctionType:index" for per-listing uniqueness.
-- auctionType ("list"/"bidder"/"owner") and index are echoed back by the server so that
-- two instances of the same item template from the same seller never share a cache entry.
local auctionCache = {}       -- ["ah:auctionType:index"] = { slotCount, slots, talentTexts }
local pendingAuctionReq = {}  -- ["ah:auctionType:index"] = timestamp of last PEEKAUCTION request
local auctionGroupOffset = {} -- ["ah:auctionType:index"] = 0-based position within same (owner,itemId,buyout) group
local AUCTION_COOLDOWN = 2.0

-- Trade window affix cache for the partner's items (uid=0, resolved server-side via TRADEPEEK).
-- Keyed by the Lua trade slot number (1-6, matching SetTradeTargetItem/GetTradeTargetItemLink).
-- Wiped when any target slot changes or the trade window closes.
local tradeGuidCache    = {}  -- [tradeSlot] = uint32 counter for partner's items (TRADEGUID)
local selfTradeGuidCache = {} -- [tradeSlot] = uint32 counter for own items (MYTRADEGUID)
local pendingTradeReq   = {}  -- [tradeSlot] = timestamp of last TRADEPEEK/MYTRADEPEEK sent
local pendingSelfReq    = {}  -- [tradeSlot] = timestamp of last MYTRADEPEEK sent
local TRADE_COOLDOWN    = 2.0

-- Tracks which inspect tooltip the player is currently hovering so INSPECTDATA can
-- retrigger SetInventoryItem in-place (avoiding the "move off and back" requirement).
local _lastInspectTooltipUnit = nil
local _lastInspectTooltipSlot = nil

-- Tracks the last AH tooltip so AUCTIONDATA can retrigger SetAuctionItem in-place.
local _lastAuctionTooltipType  = nil
local _lastAuctionTooltipIndex = nil

local _inspectFrameHooked = false

-- Tracks the last bag tooltip so DATA can retrigger SetBagItem in-place.
local _lastBagTooltipBag  = nil
local _lastBagTooltipSlot = nil

-- Tracks the last player equipment tooltip so DATA can retrigger SetInventoryItem in-place.
local _lastEquipTooltipSlot = nil

-- Tracks the last trade tooltip so PEEKDATA can retrigger SetTrade*Item in-place.
local _lastTradeTooltipIsPlayer = nil  -- true=player side, false=target side
local _lastTradeTooltipSlot     = nil

-- Extract the uniqueId (low-32 GUID counter) from a WoW 3.3.5a item link.
-- Link format: |Hitem:itemId:enchantId:gem1:gem2:gem3:gem4:suffixFactor:uniqueId:...|h
local function GetItemUniqueId(link)
    if not link then return nil end
    return tonumber(link:match("|Hitem:%-?%d+:%-?%d+:%-?%d+:%-?%d+:%-?%d+:%-?%d+:%-?%d+:(%d+)"))
end

-- Compare tooltips (ShoppingTooltip1/2) reset the render guard in OnTooltipCleared,
-- which fires on every client refill; resetting it again in post-hooks would append
-- the lines twice. Other tooltips keep resetting in their post-hooks as before.
-- (Ported from the coa branch, 2be5e81.)
local function ResetAffixKey(tooltip)
    if not tooltip._affixUsesClearHook then tooltip._affixLinesKey = nil end
end

-- Send a PEEK request for an item, subject to per-item rate limiting.
local function RequestPeek(uniqueId)
    if not uniqueId or uniqueId == 0 then return end
    local now = GetTime()
    local last = pendingPeekReq[uniqueId]
    if last and (now - last) < PEEK_COOLDOWN then
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r PEEK uid=" .. uniqueId .. " throttled")
        end
        return
    end
    pendingPeekReq[uniqueId] = now
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r PEEK sending uid=" .. uniqueId)
    end
    AFXM:SendToServer("PEEK|" .. uniqueId)
end

-- Add read-only affix lines to a tooltip from peekCache.
-- Unrolled/pending slots show a grey placeholder; applied affixes show normally.
local function AddPeekLines(tooltip, uniqueId)
    if not uniqueId or uniqueId == 0 then return end
    local data = peekCache[uniqueId]
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r AddPeekLines uid=" .. uniqueId
            .. " cached=" .. tostring(data ~= nil))
    end
    if not data then
        RequestPeek(uniqueId)
        if tooltip == GameTooltip then
            tooltip:AddLine("|cff888888" .. L.FETCHING .. "|r")
            tooltip:Show()
        end
        return
    end
    -- Only skip entirely if there is genuinely nothing to render.
    -- slotCount==0 alone is not sufficient — the item may still have an imprint or talent affix.
    local hasContent = data.slotCount > 0
        or (data.talentTexts and #data.talentTexts > 0)
        or data.imprintText ~= nil
    if not hasContent then return end
    local renderKey = "peek:" .. uniqueId
    if tooltip._affixLinesKey == renderKey then return end
    tooltip._affixLinesKey = renderKey
    local addedSep = false
    if data.slotCount > 0 then
        for _, s in ipairs(data.slots) do
            if not addedSep then tooltip:AddLine(" "); addedSep = true end
            if s.state == "U" or s.state == "P" then
                tooltip:AddLine("|cff888888" .. L.SLOT_NOT_ROLLED .. "|r")
            elseif s.state == "A" and s.text and s.text ~= "" then
                if s.text:sub(1, 1) == "!" then
                    tooltip:AddLine("|cffFFD700" .. s.text:sub(2) .. "|r", 1, 0.84, 0)
                else
                    tooltip:AddLine("|cff44DDFF" .. s.text .. "|r", 0.27, 0.87, 1)
                end
            end
        end
    end
    if data.talentTexts then
        for _, taText in ipairs(data.talentTexts) do
            if not addedSep then tooltip:AddLine(" "); addedSep = true end
            tooltip:AddLine("|cffd4af37" .. Render(taText) .. "|r", 0.83, 0.69, 0.22)
        end
    end
    if data.imprintText then
        if not addedSep then tooltip:AddLine(" "); addedSep = true end
        local impLine = "|cffA335EE" .. L.IMPRINT_TAG .. " " .. data.imprintText
        if data.imprintCount ~= nil then
            if data.imprintCount > 0 then
                impLine = impLine .. L:F("IMPRINT_REMAINING", data.imprintCount)
            else
                impLine = impLine .. "|r |cffFF4444" .. L.IMPRINT_NONE_REMAINING
            end
        end
        tooltip:AddLine(impLine .. "|r")
    end
    if addedSep then tooltip:Show() end
end

-- Send a PEEKUNIT request for an inspected player's equip slot, rate-limited per slot.
local function RequestPeekUnit(unit, slot)
    local name = UnitName(unit)
    if not name then return end
    local key = "inspect:" .. name .. ":" .. slot
    local now = GetTime()
    local last = pendingInspectReq[key]
    if last and (now - last) < INSPECT_COOLDOWN then
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r PEEKUNIT " .. key .. " throttled")
        end
        return
    end
    pendingInspectReq[key] = now
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r PEEKUNIT sending " .. key)
    end
    AFXM:SendToServer("PEEKUNIT|" .. name .. "|" .. slot)
end

-- Add read-only affix lines for an inspected player's item.
-- Cache is populated by PEEKUNITALL when the inspect window opens (INSPECT_READY event).
-- Hovers are pure cache reads — no network, no flicker.
-- Falls back to a single PEEKUNIT request only when a slot is completely absent from cache.
local function AddInspectLines(tooltip, unit, slot)
    local name = UnitName(unit)
    if not name then return end
    local key = "inspect:" .. name .. ":" .. slot
    local data = inspectCache[key]
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r AddInspectLines " .. key
            .. " cached=" .. tostring(data ~= nil))
    end
    if not data then
        -- Cache miss: inspect window may not have opened yet, or this slot was
        -- somehow missed. Request a single slot as fallback.
        RequestPeekUnit(unit, slot)
        if tooltip == GameTooltip then
            tooltip:AddLine("|cff888888" .. L.FETCHING .. "|r")
            tooltip:Show()
        end
        return
    end
    local hasContent = data.slotCount > 0
        or (data.talentTexts and #data.talentTexts > 0)
        or data.imprintText ~= nil
    if not hasContent then return end
    local renderKey = "inspect:" .. key
    if tooltip._affixLinesKey == renderKey then return end
    tooltip._affixLinesKey = renderKey
    local addedSep = false
    if data.slotCount > 0 then
        for _, s in ipairs(data.slots) do
            if not addedSep then tooltip:AddLine(" "); addedSep = true end
            if s.state == "U" or s.state == "P" then
                tooltip:AddLine("|cff888888" .. L.SLOT_NOT_ROLLED .. "|r")
            elseif s.state == "A" and s.text and s.text ~= "" then
                if s.text:sub(1, 1) == "!" then
                    tooltip:AddLine("|cffFFD700" .. s.text:sub(2) .. "|r", 1, 0.84, 0)
                else
                    tooltip:AddLine("|cff44DDFF" .. s.text .. "|r", 0.27, 0.87, 1)
                end
            end
        end
    end
    if data.talentTexts then
        for _, taText in ipairs(data.talentTexts) do
            if not addedSep then tooltip:AddLine(" "); addedSep = true end
            tooltip:AddLine("|cffd4af37" .. Render(taText) .. "|r", 0.83, 0.69, 0.22)
        end
    end
    if data.imprintText then
        if not addedSep then tooltip:AddLine(" "); addedSep = true end
        local impLine = "|cffA335EE" .. L.IMPRINT_TAG .. " " .. data.imprintText
        if data.imprintCount ~= nil then
            if data.imprintCount > 0 then
                impLine = impLine .. L:F("IMPRINT_REMAINING", data.imprintCount)
            else
                impLine = impLine .. "|r |cffFF4444" .. L.IMPRINT_NONE_REMAINING
            end
        end
        tooltip:AddLine(impLine .. "|r")
    end
    if addedSep then tooltip:Show() end
end

-- Scan the visible AH list and compute a 0-based group offset for each slot.
-- When the same seller lists multiple copies of the same item at the same price the
-- offset distinguishes them: the server uses LIMIT 1 OFFSET N so each slot gets its
-- own physical item instance rather than always the first DB match.
local function RebuildAuctionGroupOffsets(auctionType)
    if not GetNumAuctionItems then return end
    local count = GetNumAuctionItems(auctionType)
    if count == 0 then return end
    local seen = {}  -- "owner:itemId:buyout" -> count seen so far
    for i = 1, count do
        local _, _, _, _, _, _, _, _, buyout, _, _, owner = GetAuctionItemInfo(auctionType, i)
        local link = GetAuctionItemLink and GetAuctionItemLink(auctionType, i)
        local itemId = link and tonumber(link:match("|Hitem:(%d+):"))
        if owner and itemId then
            local groupKey = owner .. ":" .. itemId .. ":" .. (buyout or 0)
            local n = seen[groupKey] or 0
            auctionGroupOffset["ah:" .. auctionType .. ":" .. i] = n
            seen[groupKey] = n + 1
        end
    end
end

-- Send a PEEKAUCTION request. auctionType ("list"/"bidder"/"owner") and index
-- are included so the server can echo them back, letting the client key the response
-- cache by listing slot rather than by item template (which is not unique enough).
-- groupOffset is the 0-based position within same (owner,itemId,buyout) groups so
-- the server can use LIMIT 1 OFFSET N to return the correct physical item instance.
local function RequestPeekAuction(owner, itemId, buyout, auctionType, index)
    if not owner or not itemId or not auctionType or not index then return end
    local key = "ah:" .. auctionType .. ":" .. index
    local now = GetTime()
    local last = pendingAuctionReq[key]
    if last and (now - last) < AUCTION_COOLDOWN then
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r PEEKAUCTION " .. key .. " throttled")
        end
        return
    end
    pendingAuctionReq[key] = now
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r PEEKAUCTION sending key=" .. key)
    end
    local groupOffset = auctionGroupOffset["ah:" .. auctionType .. ":" .. index] or 0
    AFXM:SendToServer("PEEKAUCTION|" .. owner .. "|" .. itemId .. "|" .. (buyout or 0)
        .. "|" .. auctionType .. "|" .. index .. "|" .. groupOffset)
end

-- Add read-only affix lines for an AH item.
-- Keyed by auctionType:index so each listing slot gets its own cache entry regardless
-- of whether two listings share the same item template, seller, and price.
local function AddAuctionLines(tooltip, owner, itemId, buyout, auctionType, index)
    if not owner or not itemId or not auctionType or not index then return end
    local key = "ah:" .. auctionType .. ":" .. index
    local data = auctionCache[key]
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r AddAuctionLines key=" .. key
            .. " cached=" .. tostring(data ~= nil))
    end
    RequestPeekAuction(owner, itemId, buyout, auctionType, index)
    if not data then
        if tooltip == GameTooltip then
            tooltip:AddLine("|cff888888" .. L.FETCHING .. "|r")
            tooltip:Show()
        end
        return
    end
    local hasContent = data.slotCount > 0
        or (data.talentTexts and #data.talentTexts > 0)
        or data.imprintText ~= nil
    if not hasContent then return end
    local renderKey = key
    if tooltip._affixLinesKey == renderKey then return end
    tooltip._affixLinesKey = renderKey
    local addedSep = false
    if data.slotCount > 0 then
        for _, s in ipairs(data.slots) do
            if not addedSep then tooltip:AddLine(" "); addedSep = true end
            if s.state == "U" or s.state == "P" then
                tooltip:AddLine("|cff888888" .. L.SLOT_NOT_ROLLED .. "|r")
            elseif s.state == "A" and s.text and s.text ~= "" then
                if s.text:sub(1, 1) == "!" then
                    tooltip:AddLine("|cffFFD700" .. s.text:sub(2) .. "|r", 1, 0.84, 0)
                else
                    tooltip:AddLine("|cff44DDFF" .. s.text .. "|r", 0.27, 0.87, 1)
                end
            end
        end
    end
    if data.talentTexts then
        for _, taText in ipairs(data.talentTexts) do
            if not addedSep then tooltip:AddLine(" "); addedSep = true end
            tooltip:AddLine("|cffd4af37" .. Render(taText) .. "|r", 0.83, 0.69, 0.22)
        end
    end
    if data.imprintText then
        if not addedSep then tooltip:AddLine(" "); addedSep = true end
        local impLine = "|cffA335EE" .. L.IMPRINT_TAG .. " " .. data.imprintText
        if data.imprintCount ~= nil then
            if data.imprintCount > 0 then
                impLine = impLine .. L:F("IMPRINT_REMAINING", data.imprintCount)
            else
                impLine = impLine .. "|r |cffFF4444" .. L.IMPRINT_NONE_REMAINING
            end
        end
        tooltip:AddLine(impLine .. "|r")
    end
    if addedSep then tooltip:Show() end
end

-- Remove all inspect cache entries for a specific player so the next inspect
-- session always gets fresh data from the server.
local function ClearInspectCacheForPlayer(name)
    local prefix = "inspect:" .. name .. ":"
    local plen = #prefix
    for key in pairs(inspectCache) do
        if key:sub(1, plen) == prefix then inspectCache[key] = nil end
    end
    for key in pairs(pendingInspectReq) do
        if key:sub(1, plen) == prefix then pendingInspectReq[key] = nil end
    end
end

-- Hook InspectFrame:OnShow to prefetch affixes for all equipped slots whenever
-- the inspect window opens.  InspectFrame is lazy-loaded (Blizzard_InspectUI),
-- so this is called from Init() AND every ADDON_LOADED event.
local function TryHookInspectFrame()
    if _inspectFrameHooked then return end
    if not InspectFrame then return end
    _inspectFrameHooked = true
    InspectFrame:HookScript("OnShow", function(self)
        local name = (self.unit and UnitName(self.unit)) or UnitName("target")
        if not name or name == UnitName("player") then return end
        ClearInspectCacheForPlayer(name)
        AFXM:SendToServer("PEEKUNITALL|" .. name)
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r InspectFrame:OnShow → PEEKUNITALL|" .. name)
        end
    end)
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r Hooked InspectFrame:OnShow")
    end
end

-- Clears all bag-slot cache entries (bag ~= 255) so stale position-keyed data
-- cannot survive an item move. Equipment slot (255) is managed separately by
-- PLAYER_EQUIPMENT_CHANGED. ALLDATA will repopulate all bag entries.
local function ClearBagCache()
    if AFX_DEBUG then
        local n = 0
        for bag in pairs(cache) do if bag ~= 255 then n = n + 1 end end
        print("|cff44DDFF[ItemAffixes]|r ClearBagCache — clearing " .. n .. " bag(s)")
    end
    for bag in pairs(cache) do
        if bag ~= 255 then cache[bag] = nil end
    end
    pendingDataReq = {}
end

-- ============================================================================
-- Server communication
-- ============================================================================

function AFXM:SendToServer(msg)
    SendAddonMessage(PREFIX, msg, "WHISPER", UnitName("player"))
end

-- Send ALLDATA to server. Callers must clear stale cache entries before calling
-- so that position-keyed data from moved items cannot survive the refresh.
-- No debounce: BAG_UPDATE_DELAYED already fires once per frame (batching multiple
-- BAG_UPDATE events), so duplicate ALLDATA calls within the same event are safe.
function AFXM:RequestAllData()
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r ALLDATA sent")
    end
    AFXM:SendToServer("ALLDATA")
end

-- ============================================================================
-- Spell-swap action-bar updater
-- Queue used when a swap arrives while in combat (action bars are locked).
-- ============================================================================

local pendingSwaps = {}  -- { {old=spellId, new=spellId}, ... }
local worldEntered = false  -- true after PLAYER_ENTERING_WORLD; SWAP messages arriving before this are queued

-- ItemAffixes_SwapBarSlots (SavedVariablesPerCharacter) persists bar positions
-- for swap-variant spells across sessions.  Layout: { [spellId] = {slot,...} }
local function GetSBS()
    if not ItemAffixes_SwapBarSlots then
        ItemAffixes_SwapBarSlots = {}
    end
    return ItemAffixes_SwapBarSlots
end

local function ExecuteActionBarSwap(oldSpellId, newSpellId)
    if not oldSpellId or not newSpellId or oldSpellId == 0 or newSpellId == 0 then return end
    local sbs = GetSBS()

    -- Transfer saved bar slots from old spell to new.  This handles two cases:
    --   1. Variant upgrade (699001 → 699004): sbs[old] carries the slot forward.
    --   2. Relog restore (Phase 0 removes old without a SWAP message, but
    --      sbs[new] was saved before logout and survives the session boundary).
    if sbs[oldSpellId] then
        sbs[newSpellId] = sbs[newSpellId] or sbs[oldSpellId]
        sbs[oldSpellId] = nil
    end

    -- Place the new spell into every saved slot.
    if sbs[newSpellId] and #sbs[newSpellId] > 0 then
        for _, barSlot in ipairs(sbs[newSpellId]) do
            PickupSpell(newSpellId)
            PlaceAction(barSlot)
            ClearCursor()
        end
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r SWAP " .. oldSpellId .. " -> " .. newSpellId
                .. " (restored slot(s): " .. table.concat(sbs[newSpellId], ", ") .. ")")
        end
        return
    end

    -- Fallback for first-ever equip: search by name since we have no saved position.
    -- By the time this fires the old spell is gone from the bar, but a same-named
    -- lower rank (if known) would still be there and will be replaced.
    local oldName = GetSpellInfo(oldSpellId)
    if not oldName then
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r SWAP " .. oldSpellId .. " -> " .. newSpellId .. " (no saved slot)")
        end
        return
    end
    local found = {}
    for slot = 1, 120 do
        local actionType, id = GetActionInfo(slot)
        if actionType == "spell" and id then
            if id == oldSpellId or GetSpellInfo(id) == oldName then
                PickupSpell(newSpellId)
                PlaceAction(slot)
                ClearCursor()
                found[#found + 1] = slot
            end
        end
    end
    if #found > 0 then
        sbs[newSpellId] = found
    end
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r SWAP " .. oldSpellId .. " -> " .. newSpellId
            .. (#found > 0 and " (name-matched slot(s): " .. table.concat(found, ", ") .. ")" or " (no slot found)"))
    end
end

local function SnapshotBarOnLogout()
    local sbs = GetSBS()
    for barSlot = 1, 120 do
        local actionType, id = GetActionInfo(barSlot)
        if actionType == "spell" and id and id > 0 then
            if not sbs[id] then sbs[id] = {} end
            local found = false
            for _, s in ipairs(sbs[id]) do
                if s == barSlot then found = true; break end
            end
            if not found then
                sbs[id][#sbs[id] + 1] = barSlot
            end
        end
    end
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r PLAYER_LOGOUT: bar snapshot saved")
    end
end

-- ============================================================================
-- Incoming message parser
-- ============================================================================

-- Parses one "|"-separated affix field shared by DATA, PEEKDATA, INSPECTDATA,
-- AUCTIONDATA, TRADEGUID and MYTRADEGUID into a cache entry:
--   s<idx>:<state>:<text>   affix slot      ta:<text>        talent affix
--   gem:<text>              gem affix       imprint:<name>:<extractionsLeft>
--   isGem / isRune / classSkillsBlocked     flags
-- Display text is rendered here, once, so every consumer gets the player's language.
-- Talent texts stay raw: RebuildTalentBonuses needs the talent's spell id from the token.
local function ParseAffixField(entry, part)
    local idx, state, text = part:match("^s(%d+):([UPEA%-]):(.*)")
    if idx then
        entry.slots[tonumber(idx) + 1] = { state = state, text = Render(text) }
        return
    end
    local taText = part:match("^ta:(.+)$")
    if taText then
        entry.talentTexts[#entry.talentTexts + 1] = taText
        return
    end
    local gemText = part:match("^gem:(.+)$")
    if gemText then
        entry.gemTexts = entry.gemTexts or {}
        entry.gemTexts[#entry.gemTexts + 1] = Render(gemText)
        return
    end
    if part == "isGem" then
        entry.isGem = true
    elseif part == "isRune" then
        entry.isRune = true
    elseif part == "classSkillsBlocked" then
        entry.classSkillsBlocked = true
    else
        local impName, impCount = part:match("^imprint:(.+):(%d+)$")
        if impName then
            entry.imprintText  = Render(impName)
            entry.imprintCount = tonumber(impCount) or 0
        end
    end
end

local function ParseAffixFields(entry, parts, first)
    for i = first, #parts do ParseAffixField(entry, parts[i]) end
end
AFXM.ParseAffixFields = ParseAffixFields  -- also used for a bot's gear (BotRollUI.lua)

-- Open while the server sends messages about a bot's item (BOTCTX|<low>|<name>
-- ... BOTCTX|0): those go to BotRollUI.lua instead of the player's own cache.
local botCtx = nil

-- Warn once if the server speaks a newer token protocol than this addon renders.
local _protocolWarned = false
local function CheckServerProtocol(serverVersion)
    if serverVersion and serverVersion > ItemAffixes_PROTOCOL and not _protocolWarned then
        _protocolWarned = true
        print("|cffFF4444[ItemAffixes]|r " .. L:F("ADDON_OUTDATED", serverVersion, ItemAffixes_PROTOCOL))
    end
end

function AFXM:OnServerMsg(msg)
    if msg:sub(1, 5) == "AFXM\t" then msg = msg:sub(6) end

    local parts = {}
    for part in msg:gmatch("[^|]+") do parts[#parts + 1] = part end
    if #parts == 0 then return end

    local cmd = parts[1]

    if cmd == "BOTCTX" then
        local low = tonumber(parts[2])
        botCtx = (low and low ~= 0) and { low = low, name = parts[3] or "?" } or nil
        return
    end
    if botCtx and AFXM.OnBotMsg and AFXM:OnBotMsg(botCtx, cmd, parts) then
        return
    end

    if cmd == "DATA" then
        local bag       = tonumber(parts[2])
        local slot      = tonumber(parts[3])
        local slotCount = tonumber(parts[4])
        if not bag or not slot or not slotCount then return end
        cache[bag] = cache[bag] or {}
        cache[bag][slot] = { slotCount = slotCount, slots = {}, talentTexts = {}, gemTexts = {}, isGem = false }
        pendingDataReq[bag .. ":" .. slot] = nil  -- allow re-request if needed
        ParseAffixFields(cache[bag][slot], parts, 5)
        if AFX_DEBUG then
            local stateStrs = {}
            for _, s in ipairs(cache[bag][slot].slots) do
                stateStrs[#stateStrs + 1] = s.state .. (s.text ~= "" and (":" .. s.text) or "")
            end
            print("|cff44DDFF[ItemAffixes]|r DATA bag=" .. bag .. " slot=" .. slot
                .. " slotCount=" .. slotCount .. " [" .. table.concat(stateStrs, ", ") .. "]")
        end
        -- If this is an equipped item, rebuild talent bonus map so the talent tree updates.
        if bag == 255 then
            AFXM:RebuildTalentBonuses()
        end
        if GameTooltip:IsVisible() then
            if bag == _lastBagTooltipBag and slot == _lastBagTooltipSlot then
                pcall(function() GameTooltip:SetBagItem(_lastBagTooltipBag, _lastBagTooltipSlot) end)
            elseif bag == 255 and slot == _lastEquipTooltipSlot then
                pcall(function() GameTooltip:SetInventoryItem("player", _lastEquipTooltipSlot) end)
            end
        end
        -- If a comparison tooltip is open for this equipped slot (data arrived after
        -- the first hover), append affix lines now that the cache is populated.
        if bag == 255 then
            for _, ttName in ipairs({"ShoppingTooltip1", "ShoppingTooltip2"}) do
                local tt = _G[ttName]
                if tt and tt:IsShown() and tt._affixCompareEquipSlot == slot then
                    ResetAffixKey(tt)
                    AddAffixLines(tt, 255, slot)
                end
            end
        end

    elseif cmd == "OPTS" then
        local bag        = tonumber(parts[2])
        local slot       = tonumber(parts[3])
        local affixSlot  = tonumber(parts[4])
        local rerolls    = tonumber(parts[5])
        local lockedMask = tonumber(parts[6])
        if not bag or not slot or (affixSlot == nil) then return end
        local options = {}
        for i = 7, #parts do options[#options + 1] = Render(parts[i]) end
        local classSkillsBlocked = cache[bag] and cache[bag][slot] and cache[bag][slot].classSkillsBlocked
        AFXM:ShowRollFrame(bag, slot, affixSlot, options, rerolls or 0, lockedMask or 0, classSkillsBlocked)

    elseif cmd == "APPLY" then
        local bag       = tonumber(parts[2])
        local slot      = tonumber(parts[3])
        local affixSlot = tonumber(parts[4])
        local text      = Render(parts[5] or "")
        if bag and slot and affixSlot ~= nil then
            cache[bag] = cache[bag] or {}
            local entry = cache[bag][slot]
            if entry and entry.slots then
                local s = entry.slots[affixSlot + 1]
                if s then s.state = "A"; s.text = text end
            end
        end
        if AFFXRollFrame and AFFXRollFrame:IsShown() and not AFFXRollFrame.target then
            if AFFXRollFrame.bag == bag and AFFXRollFrame.slot == slot then
                AFFXRollFrame:Hide()
            end
        end
        if GameTooltip:IsVisible() then GameTooltip:Hide(); GameTooltip:Show() end

    elseif cmd == "SETTINGS" then
        if AFXM.OnSettings then AFXM:OnSettings(parts) end

    elseif cmd == "CONFIG" then
        AFX_CFG_TYPE = tonumber(parts[2]) or 1
        AFX_CFG_SPEC = tonumber(parts[3]) or 1
        AFX_CFG_ROLE = tonumber(parts[4]) or 1
        AFX_CFG_MAIN = tonumber(parts[5]) or 1
        AFX_CFG_LOOTMODE = tonumber(parts[6]) or 0
        -- parts[7]: server's token protocol version (absent = 1, plain English text)
        CheckServerProtocol(tonumber(parts[7]))
        if AFXM.UpdateProgressionFrame then AFXM:UpdateProgressionFrame() end
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r CONFIG type=" .. AFX_CFG_TYPE
                .. " spec=" .. AFX_CFG_SPEC .. " role=" .. AFX_CFG_ROLE
                .. " main=" .. AFX_CFG_MAIN .. " lootMode=" .. AFX_CFG_LOOTMODE)
        end

    elseif cmd == "PROG" then
        local sub = parts[2]
        if sub == "STATE" then
            -- PROG|STATE|xp|pointsAvailable|respecCostCopper|currentTier|totalNodeChunks
            -- Node data itself arrives in separate PROG|NODES chunks (see below) — a single
            -- message with every node inline would blow past WotLK's 255-char chat message
            -- cap once the node count grows large enough, silently dropping whichever nodes
            -- land past the cutoff. Buffer here and commit atomically once every expected
            -- chunk has arrived.
            AFXM._progPending = {
                xp              = tonumber(parts[3]) or 0,
                pointsAvailable = tonumber(parts[4]) or 0,
                respecCost      = tonumber(parts[5]) or 0,
                currentTier     = tonumber(parts[6]) or 1,
                nodes           = {},
            }
            AFXM._progTotalChunks = tonumber(parts[7]) or 0
            AFXM._progChunksSeen  = 0
            if AFXM._progTotalChunks == 0 then
                AFXM.progState = AFXM._progPending
                AFXM._progPending = nil
                if AFXM.UpdateProgressionFrame then
                    AFXM:UpdateProgressionFrame()
                end
            end
        elseif sub == "NODES" then
            -- PROG|NODES|chunkIndex|totalChunks|id:rank:maxRank:unlockTier:valuePerRank:valuePerRankPct|...
            if not AFXM._progPending then return end
            for i = 5, #parts do
                local nodeId, rank, maxRank, unlockTier, valuePerRank, valuePerRankPct =
                    parts[i]:match("^(%d+):(%d+):(%d+):(%d+):([%d%.%-]+):([%d%.%-]+)$")
                if nodeId then
                    AFXM._progPending.nodes[tonumber(nodeId)] = {
                        rank            = tonumber(rank),
                        maxRank         = tonumber(maxRank),
                        unlockTier      = tonumber(unlockTier),
                        valuePerRank    = tonumber(valuePerRank),
                        valuePerRankPct = tonumber(valuePerRankPct),
                    }
                end
            end
            AFXM._progChunksSeen = AFXM._progChunksSeen + 1
            if AFXM._progChunksSeen >= AFXM._progTotalChunks then
                AFXM.progState = AFXM._progPending
                AFXM._progPending = nil
                if AFXM.UpdateProgressionFrame then
                    AFXM:UpdateProgressionFrame()
                end
            end
        elseif sub == "ERR" then
            print("|cffFF4444[ItemAffixes]|r " .. L:F("PROG_ERROR", parts[3] and Render(parts[3]) or L.UNKNOWN_ERROR))
            -- A failed action (e.g. respec with insufficient gold) may have nil'd the
            -- local draft in anticipation of a STATE reply that never came — resync.
            AFXM:SendToServer("PROG|QUERY")
        end

    elseif cmd == "PEEKDATA" then
        local uniqueId  = tonumber(parts[2])
        local slotCount = tonumber(parts[3])
        if not uniqueId or not slotCount then return end
        peekCache[uniqueId] = { slotCount = slotCount, slots = {}, talentTexts = {} }
        ParseAffixFields(peekCache[uniqueId], parts, 4)
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r PEEKDATA uid=" .. uniqueId
                .. " slots=" .. slotCount)
        end
        if GameTooltip:IsVisible() then
            if _lastTradeTooltipIsPlayer ~= nil and _lastTradeTooltipSlot then
                pcall(function()
                    if _lastTradeTooltipIsPlayer then
                        GameTooltip:SetTradePlayerItem(_lastTradeTooltipSlot)
                    else
                        GameTooltip:SetTradeTargetItem(_lastTradeTooltipSlot)
                    end
                end)
            elseif _lastAuctionTooltipType and _lastAuctionTooltipIndex then
                pcall(function()
                    GameTooltip:SetAuctionItem(_lastAuctionTooltipType, _lastAuctionTooltipIndex)
                end)
            end
        end

    elseif cmd == "INSPECTDATA" then
        local playerName = parts[2]
        local luaSlot    = tonumber(parts[3])
        local slotCount  = tonumber(parts[4])
        if not playerName or not luaSlot or not slotCount then return end
        local key = "inspect:" .. playerName .. ":" .. luaSlot
        inspectCache[key] = { slotCount = slotCount, slots = {}, talentTexts = {} }
        ParseAffixFields(inspectCache[key], parts, 5)
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r INSPECTDATA " .. key .. " slots=" .. slotCount)
        end
        -- Retrigger the tooltip in-place if the player is still hovering this item,
        -- so they don't need to move off and back on to see the affix data.
        if GameTooltip:IsVisible() and _lastInspectTooltipUnit and _lastInspectTooltipSlot then
            pcall(function()
                GameTooltip:SetInventoryItem(_lastInspectTooltipUnit, _lastInspectTooltipSlot)
            end)
        end

    elseif cmd == "AUCTIONDATA" then
        -- Format: AUCTIONDATA|owner|itemId|buyout|auctionType|index|slotCount|...
        -- auctionType and index are echoed from the PEEKAUCTION request for unique-per-slot keying.
        local owner       = parts[2]
        local itemId      = tonumber(parts[3])
        local buyout      = tonumber(parts[4])
        local auctionType = parts[5]
        local index       = tonumber(parts[6])
        local slotCount   = tonumber(parts[7])
        if not owner or not itemId or buyout == nil or not auctionType or not index or not slotCount then return end
        local key = "ah:" .. auctionType .. ":" .. index
        auctionCache[key] = { slotCount = slotCount, slots = {}, talentTexts = {} }
        ParseAffixFields(auctionCache[key], parts, 8)
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r AUCTIONDATA key=" .. key .. " slots=" .. slotCount)
        end
        if GameTooltip:IsVisible() and _lastAuctionTooltipType and _lastAuctionTooltipIndex then
            pcall(function()
                GameTooltip:SetAuctionItem(_lastAuctionTooltipType, _lastAuctionTooltipIndex)
            end)
        end

    elseif cmd == "TRADEGUID" then
        -- Server resolved partner's trade slot to item counter + inline affix data.
        -- Populate peekCache directly so AddPeekLines renders without a second request.
        local tradeSlot = tonumber(parts[2])
        local counter   = tonumber(parts[3])
        local slotCount = tonumber(parts[4])
        if not tradeSlot or not counter or counter == 0 then return end
        pendingTradeReq[tradeSlot] = nil
        tradeGuidCache[tradeSlot]  = counter
        peekCache[counter] = { slotCount = slotCount or 0, slots = {}, talentTexts = {} }
        ParseAffixFields(peekCache[counter], parts, 5)
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r TRADEGUID slot=" .. tradeSlot .. " counter=" .. counter
                .. " slotCount=" .. tostring(slotCount))
        end
        if GameTooltip:IsVisible()
                and _lastTradeTooltipIsPlayer == false
                and _lastTradeTooltipSlot == tradeSlot then
            pcall(function() GameTooltip:SetTradeTargetItem(tradeSlot) end)
        end

    elseif cmd == "MYTRADEGUID" then
        -- Server resolved own trade slot to item counter + inline affix data.
        local tradeSlot = tonumber(parts[2])
        local counter   = tonumber(parts[3])
        local slotCount = tonumber(parts[4])
        if not tradeSlot or not counter or counter == 0 then return end
        pendingSelfReq[tradeSlot]      = nil
        selfTradeGuidCache[tradeSlot]  = counter
        peekCache[counter] = { slotCount = slotCount or 0, slots = {}, talentTexts = {} }
        ParseAffixFields(peekCache[counter], parts, 5)
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r MYTRADEGUID slot=" .. tradeSlot .. " counter=" .. counter)
        end
        if GameTooltip:IsVisible()
                and _lastTradeTooltipIsPlayer == true
                and _lastTradeTooltipSlot == tradeSlot then
            pcall(function() GameTooltip:SetTradePlayerItem(tradeSlot) end)
        end

    elseif cmd == "IMPRINT_DESC_CLEAR" then
        imprintDescOverrides = {}
        imprintDescByName    = {}
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r IMPRINT_DESC_CLEAR")
        end

    elseif cmd == "IMPRINT_DESC" then
        local spellId = tonumber(parts[2])
        local desc    = Render(parts[3] or "")
        if spellId then
            if desc ~= "" then
                imprintDescOverrides[spellId] = desc
                -- Also index by spell name so SetSpell (spellbook slot) hook can find it.
                local spellName = GetSpellInfo(spellId)
                if spellName then
                    imprintDescByName[spellName] = desc
                end
            else
                imprintDescOverrides[spellId] = nil
                local spellName = GetSpellInfo(spellId)
                if spellName then imprintDescByName[spellName] = nil end
            end
            if AFX_DEBUG then
                print("|cff44DDFF[ItemAffixes]|r IMPRINT_DESC spellId=" .. spellId
                    .. " desc=" .. (desc ~= "" and desc or "(cleared)"))
            end
        end

    elseif cmd == "MSG" then
        -- MSG|#E,<code>[,args]: a chat line (bot rolls, imprint results) in the player's language.
        if parts[2] then AFXM:ShowNotice(parts[2]) end

    elseif cmd == "ERR" then
        local reason = parts[4] or (parts[2] ~= "0" and parts[2]) or L.UNKNOWN_ERROR
        print("|cff44DDFF[ItemAffixes]|r " .. Render(reason))

    elseif cmd == "SWAP" then
        local oldSpell = tonumber(parts[2])
        local newSpell = tonumber(parts[3])
        if oldSpell and newSpell then
            if InCombatLockdown() or not worldEntered then
                pendingSwaps[#pendingSwaps + 1] = {old = oldSpell, new = newSpell}
                if AFX_DEBUG then
                    print("|cff44DDFF[ItemAffixes]|r SWAP queued (" .. (not worldEntered and "pre-world" or "in combat") .. "): " .. oldSpell .. " -> " .. newSpell)
                end
            else
                ExecuteActionBarSwap(oldSpell, newSpell)
            end
        end

    elseif cmd == "REFORGE_OPEN" then
        AFXM:ShowReforgeFrame()

    elseif cmd == "PROG_OPEN" then
        if AFXM.ShowProgressionFrame then AFXM:ShowProgressionFrame() end

    elseif cmd == "REFORGESTATUS" then
        local bag        = tonumber(parts[2])
        local slot       = tonumber(parts[3])
        local numSlots   = tonumber(parts[4])
        local lockedSlot = tonumber(parts[5])
        local cost       = tonumber(parts[6])
        if bag and slot and numSlots and lockedSlot and cost then
            local lineParts = {}
            for i = 1, numSlots do
                -- s<idx>:<A|X>:<text> -- render the text, keep the prefix ReforgeUI parses
                local p = parts[6 + i]
                local head, text
                if p then head, text = p:match("^(s%d+:[AX]:)(.*)$") end
                lineParts[i] = head and (head .. Render(text)) or p
            end
            AFXM:HandleReforgeStatus(bag, slot, numSlots, lockedSlot, cost, lineParts)
        end

    elseif cmd == "REFORGEOPTS" then
        local bag       = tonumber(parts[2])
        local slot      = tonumber(parts[3])
        local affixSlot = tonumber(parts[4])
        if bag and slot and affixSlot then
            local optionTexts = {}
            for i = 5, #parts do
                optionTexts[#optionTexts + 1] = Render(parts[i])
            end
            AFXM:HandleReforgeOpts(bag, slot, affixSlot, optionTexts)
        end

    elseif cmd == "REFORGEPREVIEW" then
        local bag         = tonumber(parts[2])
        local slot        = tonumber(parts[3])
        local affixSlot   = tonumber(parts[4])
        local totalChunks = tonumber(parts[5])
        if bag and slot and affixSlot and totalChunks then
            AFXM:HandleReforgePreviewHeader(bag, slot, affixSlot, totalChunks)
        end

    elseif cmd == "REFORGEPREVIEWDATA" then
        local bag         = tonumber(parts[2])
        local slot        = tonumber(parts[3])
        local affixSlot   = tonumber(parts[4])
        local chunkIdx    = tonumber(parts[5])
        local totalChunks = tonumber(parts[6])
        if bag and slot and affixSlot and chunkIdx and totalChunks then
            local texts = {}
            for i = 7, #parts do
                texts[#texts + 1] = Render(parts[i])
            end
            AFXM:HandleReforgePreviewData(bag, slot, affixSlot, chunkIdx, totalChunks, texts)
        end
    end
end

-- ============================================================================
-- Notices (MSG): printed like the system messages they replace. One that names an
-- item not yet in the client's cache waits up to 2 s for it, so it shows the name.
-- ============================================================================
local pendingNotices = {}
local noticeFrame = CreateFrame("Frame")
noticeFrame:Hide()

local function PrintNotice(raw)
    local info = ChatTypeInfo["SYSTEM"]
    DEFAULT_CHAT_FRAME:AddMessage(Render(raw), info.r, info.g, info.b)
end

noticeFrame:SetScript("OnUpdate", function(self, elapsed)
    local i = 1
    while pendingNotices[i] do
        local n = pendingNotices[i]
        n.wait = n.wait - elapsed
        if n.wait <= 0 or ItemAffixes_ItemsCached(n.raw) then
            PrintNotice(n.raw)
            table.remove(pendingNotices, i)
        else
            i = i + 1
        end
    end
    if #pendingNotices == 0 then self:Hide() end
end)

function AFXM:ShowNotice(raw)
    -- Keep arrival order: once one notice waits, later ones queue behind it.
    if #pendingNotices == 0 and ItemAffixes_ItemsCached(raw) then
        PrintNotice(raw)
        return
    end
    pendingNotices[#pendingNotices + 1] = { raw = raw, wait = 2 }
    noticeFrame:Show()
end

-- ============================================================================
-- Tooltip helpers
-- ============================================================================

AddAffixLines = function(tooltip, bag, slot)
    -- Bail out if the slot is empty — prevents stale cache data on empty slots.
    if bag == 255 then
        if not GetInventoryItemLink("player", slot) then return end
    else
        if not GetContainerItemLink(bag, slot) then return end
    end
    local data = cache[bag] and cache[bag][slot]
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r tooltip bag=" .. bag .. " slot=" .. slot
            .. " cache=" .. (data and "HIT" or "MISS"))
    end
    if not data or not data.slots then
        -- Item present but no cache entry — pull data on-demand.
        -- The server responds with DATA|bag|slot which updates cache and refreshes tooltip.
        local key = bag .. ":" .. slot
        local now = GetTime()
        if not pendingDataReq[key] or (now - pendingDataReq[key]) > DATA_COOLDOWN then
            pendingDataReq[key] = now
            AFXM:SendToServer("DATA|" .. bag .. "|" .. slot)
        end
        -- Show a placeholder only on the main tooltip; comparison tooltips get lines
        -- appended in-place when the DATA response arrives, so no indicator is needed.
        if tooltip == GameTooltip then
            tooltip:AddLine("|cff888888" .. L.FETCHING .. "|r")
            tooltip:Show()
        end
        return
    end
    AFXM:RenderAffixData(tooltip, data, bag .. ":" .. slot)
end

-- Appends one item's affix lines (data = a cache entry, as DATA fills it) to a
-- tooltip. Shared with items that aren't in the player's bags (a bot's gear,
-- BotRollUI.lua). rollHint replaces the "Alt+Click to roll" line if given.
function AFXM:RenderAffixData(tooltip, data, renderKey, rollHint)
    if not data or not data.slots then return end
    -- Guard: each Set* hook clears tooltip._affixLinesKey before calling us.
    -- If the key already matches, we already added lines for this item since the
    -- last tooltip reset — bail out so we never stack duplicate affix groups.
    if tooltip._affixLinesKey == renderKey then return end
    tooltip._affixLinesKey = renderKey
    local addedSep = false
    for _, s in ipairs(data.slots) do
        if s.state == "U" or s.state == "P" then
            if not addedSep then tooltip:AddLine(" "); addedSep = true end
            tooltip:AddLine("|cffFFFF00" .. (rollHint or L.ALT_CLICK_ROLL) .. "|r", 1, 1, 0)
            break
        elseif s.state == "A" and s.text and s.text ~= "" then
            if not addedSep then tooltip:AddLine(" "); addedSep = true end
            if s.text:sub(1, 1) == "!" then
                tooltip:AddLine("|cffFFD700" .. s.text:sub(2) .. "|r", 1, 0.84, 0)
            else
                tooltip:AddLine("|cff44DDFF" .. s.text .. "|r", 0.27, 0.87, 1)
            end
        end
    end
    -- Imprint name (epic purple)
    if data.imprintText then
        if not addedSep then tooltip:AddLine(" "); addedSep = true end
        local impLine = "|cffA335EE" .. L.IMPRINT_TAG .. " " .. data.imprintText
        if data.imprintCount ~= nil then
            if data.imprintCount > 0 then
                impLine = impLine .. L:F("IMPRINT_REMAINING", data.imprintCount)
            else
                impLine = impLine .. "|r |cffFF4444" .. L.IMPRINT_NONE_REMAINING
            end
        end
        tooltip:AddLine(impLine .. "|r")
    end
    -- Talent affixes (gold/amber, no roll indicator — always applied)
    if data.talentTexts then
        for _, taText in ipairs(data.talentTexts) do
            if not addedSep then tooltip:AddLine(" "); addedSep = true end
            tooltip:AddLine("|cffd4af37" .. Render(taText) .. "|r", 0.83, 0.69, 0.22)
        end
    end
    -- Gem affixes transferred from socketed gems (teal, with "(from gem)" suffix)
    if data.gemTexts then
        for _, gemText in ipairs(data.gemTexts) do
            if not addedSep then tooltip:AddLine(" "); addedSep = true end
            tooltip:AddLine("|cff00CCCC" .. L:F("FROM_GEM", gemText) .. "|r", 0, 0.8, 0.8)
        end
    end
    if addedSep then tooltip:Show() end
end

-- ============================================================================
-- Imprint spell tooltip overlay
-- ============================================================================

-- Append the imprint description line to an already-populated spell tooltip.
local function AppendImprintDesc(tooltip, spellId)
    if not spellId then return end
    local desc = imprintDescOverrides[spellId]
    if not desc or desc == "" then return end
    tooltip:AddLine(" ")
    tooltip:AddLine("|cffd4af37" .. L.IMPRINT_TAG .. " " .. desc .. "|r", 1, 1, 1, true)
    tooltip:Show()
end

-- ============================================================================
-- Roll trigger
-- ============================================================================

local function TryRollBagItem(bag, slot)
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r TryRollBagItem bag=" .. tostring(bag) .. " slot=" .. tostring(slot))
    end
    local data = cache[bag] and cache[bag][slot]
    if not data or not data.slots then
        -- No cache entry yet — request data and wait for next Alt+Click
        AFXM:SendToServer("DATA|" .. bag .. "|" .. slot)
        return
    end
    local hasUnrolled, hasPending, rollsLeft = false, false, 0
    for _, s in ipairs(data.slots) do
        if s.state == "U" then hasUnrolled = true; rollsLeft = rollsLeft + 1 end
        if s.state == "P" then hasPending = true end
    end
    if hasUnrolled then
        AFXM:ShowRollMenu(bag, slot, rollsLeft, data.isGem, data.classSkillsBlocked)
    elseif hasPending then
        -- Re-request existing OPTS (logout recovery)
        AFXM:SendToServer("ROLL|" .. bag .. "|" .. slot)
    end
end

-- ============================================================================
-- Alt+Click detection
-- ============================================================================

-- Approach A: OnMouseDown hook on each item button.
-- OnMouseDown fires on button-press BEFORE the C engine finishes the click,
-- so it sees Alt+Click that OnClick never receives.
local hookedButtons = {}

local function HookButton(btn)
    if not btn or hookedButtons[btn] then return end
    hookedButtons[btn] = true
    pcall(function()
        btn:HookScript("OnMouseDown", function(self, button)
            if button == "LeftButton" and IsAltKeyDown() then
                TryRollBagItem(self:GetParent():GetID(), self:GetID())
            end
        end)
    end)
end

local function HookContainerFrame(frame)
    if not frame then return end
    for i = 1, frame:GetNumChildren() do
        local child = select(i, frame:GetChildren())
        if child then
            local objType = child:GetObjectType()
            if objType == "Button" or objType == "CheckButton" then
                if (child:GetName() or ""):find("Item") then
                    HookButton(child)
                end
            end
        end
    end
end

-- Approach B: OnUpdate poll using IsMouseButtonDown (if available in this build).
local function StartOnUpdateDetector()
    if type(IsMouseButtonDown) ~= "function" then return end
    local wasDown = false
    local detector = CreateFrame("Frame")
    detector:SetScript("OnUpdate", function()
        local down = IsAltKeyDown() and IsMouseButtonDown("LeftButton")
        if down then
            if not wasDown then
                wasDown = true
                local focus = GetMouseFocus()
                if focus then
                    local slot = focus.GetID and focus:GetID()
                    local parent = focus.GetParent and focus:GetParent()
                    local bag = parent and parent.GetID and parent:GetID()
                    if slot and slot > 0 and bag and bag ~= nil and bag >= 0 and bag <= 4 then
                        TryRollBagItem(bag, slot)
                    end
                end
            end
        else
            wasDown = false
        end
    end)
end

-- ============================================================================
-- Talent tree bonus display
-- ============================================================================

AFXM.talentBonuses = {}  -- talentName -> total bonus ranks from all equipped items
local _talentUpdatePending = false
local _talentFramesHooked = {}  -- tracks which frames we've already hooked

-- (bonusRanks, localized talent name) from a raw talent-affix field; see AffixText.lua.
local ParseTalentText = ItemAffixes_ParseTalent

-- Turns a Blizzard format string such as TOOLTIP_TALENT_RANK ("Rank %d/%d",
-- "等级 %d/%d", "Rang %d/%d"...) into a Lua pattern that matches the client's
-- own rendered text in any locale. Every %d / %s becomes a capture.
local function FormatToPattern(fmt)
    local p = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
    p = p:gsub("%%%d?%$?[ds]", "(.-)")
    return "^" .. p .. "$"
end

-- The gold "+N affix bonus" line this addon appends to talent tooltips. Matched
-- by its colour code, not its (translated) wording, so it is skipped when the
-- number-scaling pass runs again over an already-decorated tooltip.
local TALENT_BONUS_COLOR = "|cffd4af37"

-- Returns true if talent buttons are currently visible.
-- In this client the buttons are named PlayerTalentFrameTalent<N>.
function AFXM:IsTalentDisplayActive()
    local btn = _G["PlayerTalentFrameTalent1"]
    return btn ~= nil and btn:IsVisible()
end

-- Schedule UpdateTalentFrame to run on the very next frame render.
-- Guarantees we run AFTER TalentFrame_Update finishes drawing.
function AFXM:ScheduleTalentUpdate()
    if _talentUpdatePending then return end
    _talentUpdatePending = true
    local f = CreateFrame("Frame")
    f:SetScript("OnUpdate", function(self)
        self:SetScript("OnUpdate", nil)
        _talentUpdatePending = false
        AFXM:UpdateTalentFrame()
    end)
end

-- Appends a bonus rank note to the talent tooltip for any talent that has an affix bonus.
-- Shared by the default talent UI and DragonUI: edits the GameTooltip that SetTalent filled.
function AFXM:DecorateTalentTooltip(currentRank, maxRank, bonus)
    if not bonus or bonus <= 0 or not GameTooltip:IsShown() then return end
    local effectiveRank = currentRank + bonus
    -- When currentRank==0 the game previews rank-1 values in the description.
    local displayedRank = (currentRank > 0) and currentRank or 1

    -- 1. Rewrite "Rank X/Y" -> "Rank effectiveRank/Y", using the client's own
    --    localized format so this works on every locale, not just English.
    local rankLine = _G["GameTooltipTextLeft2"]
    if rankLine then
        local txt = rankLine:GetText() or ""
        local rankFmt = TOOLTIP_TALENT_RANK or "Rank %d/%d"
        local _, shownMax = txt:match(FormatToPattern(rankFmt))
        if shownMax then
            rankLine:SetText(string.format(rankFmt, effectiveRank, tonumber(shownMax) or maxRank))
        end
    end

    -- 2. Scale numbers in description lines (linear assumption -- valid for all
    --    current affixes; non-linear talents will use a lookup table once the
    --    user's talent data file is delivered).
    if effectiveRank ~= displayedRank then
        local scale = effectiveRank / displayedRank
        for i = 3, 10 do
            local line = _G["GameTooltipTextLeft" .. i]
            if not line then break end
            local txt = line:GetText()
            if not txt or txt == "" then break end
            if txt:find(TALENT_BONUS_COLOR, 1, true) == 1 then break end
            -- Match decimals first so "0.5" isn't split into "0" + "5".
            local scaled = txt:gsub("%d+%.%d+", function(n)
                local num = tonumber(n)
                if not num then return n end
                local result = num * scale
                if result == math.floor(result) then
                    return tostring(math.floor(result))
                end
                return string.format("%.1f", result)
            end)
            scaled = scaled:gsub("%d+", function(n)
                local num = tonumber(n)
                if not num then return n end
                return tostring(math.floor(num * scale + 0.5))
            end)
            if scaled ~= txt then line:SetText(scaled) end
        end
    end

    -- 3. Append gold bonus note and force tooltip resize.
    GameTooltip:AddLine(TALENT_BONUS_COLOR .. L:F("TALENT_AFFIX_BONUS", bonus, effectiveRank, maxRank) .. "|r")
    GameTooltip:Show()
end

-- GameTooltip:SetTalent is a C method we cannot intercept, so we append AFTER the
-- button's own OnEnter completes (HookScript fires our fn after the original).
-- _affixTipHooked guards against double-hooking when called multiple times.
local function HookTalentButtonTooltips()
    if not PlayerTalentFrame or not GetNumTalents then return end
    local tab = PlayerTalentFrame.selectedTab or 1
    local numTalents = GetNumTalents(tab)
    for idx = 1, numTalents do
        local btn = _G["PlayerTalentFrameTalent" .. idx]
        if not btn then break end
        if not btn._affixTipHooked then
            btn._affixTipHooked = true
            local capturedIdx = idx
            btn:HookScript("OnEnter", function()
                local ctab = PlayerTalentFrame and PlayerTalentFrame.selectedTab or 1
                local name, _, _, _, currentRank, maxRank = GetTalentInfo(ctab, capturedIdx)
                if not name then return end
                local bonus = AFXM.talentBonuses[name] or 0
                AFXM:DecorateTalentTooltip(currentRank, maxRank, bonus)
            end)
        end
    end
end

-- Try to hook OnShow on any known talent frame globals that exist right now.
-- Called at Init time AND on every ADDON_LOADED event (talent UI is lazy-loaded).
function AFXM:TryHookTalentFrames()
    local candidates = { "TalentFrame", "PlayerTalentFrame" }
    for _, name in ipairs(candidates) do
        local f = _G[name]
        if f and not _talentFramesHooked[name] then
            _talentFramesHooked[name] = true
            f:HookScript("OnShow", function()
                AFXM:RebuildTalentBonuses()
                AFXM:ScheduleTalentUpdate()
                HookTalentButtonTooltips()
            end)
            if name == "PlayerTalentFrame" then
                -- Watch selectedTab for tab-switch reactivity while the frame is open.
                local lastTab = f.selectedTab
                f:HookScript("OnUpdate", function()
                    local tab = f.selectedTab
                    if tab and tab ~= lastTab then
                        lastTab = tab
                        AFXM:ScheduleTalentUpdate()
                    end
                end)
            end
            if f:IsShown() then HookTalentButtonTooltips() end
            if AFX_DEBUG then
                print("|cff44DDFF[ItemAffixes]|r Hooked OnShow on " .. name)
            end
        end
    end
    -- Post-hook update functions (try multiple names; this client uses PlayerTalentFrame).
    for _, fname in ipairs({"TalentFrame_Update", "PlayerTalentFrame_Update"}) do
        if not _talentFramesHooked[fname] and _G[fname] then
            _talentFramesHooked[fname] = true
            pcall(function()
                hooksecurefunc(fname, function()
                    AFXM:ScheduleTalentUpdate()
                end)
            end)
            if AFX_DEBUG then
                print("|cff44DDFF[ItemAffixes]|r Hooked " .. fname)
            end
        end
    end
end

-- DragonUI replaces the talent window with its own frames, so the PlayerTalentFrame hooks above
-- never fire there. Our fork of DragonUI exposes TalentModule.RegisterRankBonus for this.
local _dragonUIRegistered = false
function AFXM:TryRegisterDragonUI()
    if _dragonUIRegistered then return end
    local tm = _G.DragonUI and _G.DragonUI.TalentModule
    if not tm or type(tm.RegisterRankBonus) ~= "function" then return end
    _dragonUIRegistered = true
    tm.RegisterRankBonus(function(name)
        return AFXM.talentBonuses[name] or 0
    end, function(name, rank, maxRank, bonus)
        AFXM:DecorateTalentTooltip(rank, maxRank, bonus)
    end)
    if AFX_DEBUG then print("|cff44DDFF[ItemAffixes]|r Registered DragonUI talent rank bonus") end
end

function AFXM:RebuildTalentBonuses()
    self.talentBonuses = {}
    if cache[255] then
        for _, data in pairs(cache[255]) do
            if data.talentTexts then
                for _, text in ipairs(data.talentTexts) do
                    local bonus, name = ParseTalentText(text)
                    if bonus and name then
                        self.talentBonuses[name] = (self.talentBonuses[name] or 0) + bonus
                    end
                end
            end
        end
    end
    if AFX_DEBUG then
        local n = 0
        for k in pairs(self.talentBonuses) do n = n + 1 end
        print("|cff44DDFF[ItemAffixes]|r RebuildTalentBonuses: " .. n .. " bonus(es)")
        for name, bonus in pairs(self.talentBonuses) do
            print("|cff44DDFF[ItemAffixes]|r   +" .. bonus .. " to " .. name)
        end
    end
    self:UpdateTalentFrame()
    local tm = _G.DragonUI and _G.DragonUI.TalentModule
    if tm and tm.RefreshRankBonuses then pcall(tm.RefreshRankBonuses) end
    if AFXM:IsTalentDisplayActive() then
        self:ScheduleTalentUpdate()
    end
end

-- Find the rank FontString on a talent button.
-- Tries the standard $parentRank global name first, then falls back to scanning
-- the button's regions for a FontString that shows "X/Y" (the rank display).
local function GetTalentRankText(btn)
    local name = btn:GetName()
    if name then
        local t = _G[name .. "Rank"]
        if t then return t end
        local t2 = _G[name .. "RankText"]
        if t2 then return t2 end
    end
    -- Fallback: find a FontString region whose text looks like "0/5"
    local ok, n = pcall(btn.GetNumRegions, btn)
    if ok then
        for i = 1, n do
            local r = select(i, btn:GetRegions())
            if r and r.GetObjectType and r:GetObjectType() == "FontString" then
                local txt = r:GetText()
                if txt and txt:find("/") then
                    return r
                end
            end
        end
    end
    return nil
end

function AFXM:UpdateTalentFrame()
    if not AFXM:IsTalentDisplayActive() then
        if AFX_DEBUG then print("|cff44DDFF[ItemAffixes]|r UpdateTalentFrame: buttons not visible") end
        return
    end
    if not GetNumTalentTabs then return end

    -- Buttons are named PlayerTalentFrameTalent<idx> where idx is the talent's
    -- position within the currently shown tree (1-based, reused across all trees).
    -- PlayerTalentFrame.selectedTab holds the currently shown tree index (1/2/3).
    local currentTab = PlayerTalentFrame and PlayerTalentFrame.selectedTab
    if not currentTab or currentTab < 1 then
        -- Fallback: use the tab with the most spent points as the "main" view.
        local best, bestPts = 1, -1
        for t = 1, GetNumTalentTabs() do
            local _, _, pts = GetTalentTabInfo(t)
            if (pts or 0) > bestPts then best = t; bestPts = pts end
        end
        currentTab = best
    end

    local updated = 0
    for idx = 1, GetNumTalents(currentTab) do
        local name, _, _, _, currentRank, maxRank = GetTalentInfo(currentTab, idx)
        local bonus = (name and self.talentBonuses[name]) or 0
        if bonus > 0 then
            local btn = _G["PlayerTalentFrameTalent" .. idx]
            if btn then
                local rankText = GetTalentRankText(btn)
                if AFX_DEBUG then
                    print("|cff44DDFF[ItemAffixes]|r UpdateTalentFrame: tab=" .. currentTab
                        .. " idx=" .. idx .. " name=" .. (name or "?")
                        .. " +" .. bonus .. " rankText=" .. tostring(rankText ~= nil))
                end
                if rankText then
                    -- Show() is required when currentRank == 0 and the talent
                    -- is in the disabled/greyed state — the rank text is hidden
                    -- by default in that state.
                    rankText:Show()
                    rankText:SetAlpha(1)
                    rankText:SetText((currentRank + bonus) .. "/" .. maxRank)
                    rankText:SetTextColor(1, 0.82, 0)
                    updated = updated + 1
                end
            end
        end
    end
    -- Hook tooltip on any buttons that appeared after a tab switch.
    HookTalentButtonTooltips()
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r UpdateTalentFrame: tab=" .. currentTab .. " updated=" .. updated)
    end
end

-- ============================================================================
-- Character sheet crit display patch
-- ============================================================================

-- Maps talent names → raw crit units per bonus rank (100 units = 1% crit).
-- Synced with CRIT_CHANCE entries in talent_affixes.json.
-- Add a line here whenever a new CRIT_CHANCE talent is added to the JSON.
local AFXM_CRIT_DATA = {
    ["Improved Overpower"]           = 25,   -- 0.25% per rank (Overpower-specific)
    ["Conviction"]                   = 100,  -- 1.00% per rank (all Paladin spells)
    ["Lethal Shots"]                 = 100,  -- 1.00% per rank (all Hunter spells)
    ["Malice"]                       = 100,  -- 1.00% per rank (all Rogue spells)
    ["Puncturing Wounds"]            = 1000, -- 10.00% per rank (Backstab + Mutilate combined)
}

local function GetBonusCritChance()
    local total = 0
    for name, perRankRaw in pairs(AFXM_CRIT_DATA) do
        local ranks = AFXM.talentBonuses[name] or 0
        if ranks > 0 then
            total = total + (ranks * perRankRaw / 100.0)
        end
    end
    return total
end

-- Find the numeric-value FontString in a paper doll stat frame.
-- In 3.3.5a, Blizzard's PaperDollFrame_Set* functions write to statFrame.rightText
-- (a direct table field), not a globally-named child, so we check fields first.
local _lastCritStatFrame = nil  -- stored for /affixes crit frame dump

local function GetStatFrameValueText(statFrame)
    if not statFrame then return nil end

    -- 1. Direct table fields — Blizzard 3.3.5a uses statFrame.rightText
    for _, field in ipairs({ "rightText", "rightLabel", "value", "stat", "text2", "text" }) do
        local fs = statFrame[field]
        if fs and type(fs) == "table" and fs.GetText then return fs end
    end

    -- 2. Global named children
    local name = statFrame:GetName() or ""
    for _, suffix in ipairs({ "RightText", "Right", "Value", "Stat", "Text2", "Text" }) do
        local fs = name ~= "" and _G[name .. suffix]
        if fs and fs.GetText then return fs end
    end

    -- 3. Scan regions (relaxed: any FontString containing digits + "%" is a candidate)
    local ok, n = pcall(statFrame.GetNumRegions, statFrame)
    if ok then
        for i = 1, n do
            local r = select(i, statFrame:GetRegions())
            if r and r.GetObjectType and r:GetObjectType() == "FontString" then
                local txt = r:GetText() or ""
                if txt:find("%%") and txt:match("%d") then return r end
            end
        end
    end

    -- 4. Scan immediate children's regions
    local ok2, n2 = pcall(statFrame.GetNumChildren, statFrame)
    if ok2 then
        for i = 1, n2 do
            local child = select(i, statFrame:GetChildren())
            if child then
                local ok3, n3 = pcall(child.GetNumRegions, child)
                if ok3 then
                    for j = 1, n3 do
                        local r = select(j, child:GetRegions())
                        if r and r.GetObjectType and r:GetObjectType() == "FontString" then
                            local txt = r:GetText() or ""
                            if txt:find("%%") and txt:match("%d") then return r end
                        end
                    end
                end
            end
        end
    end

    return nil
end

-- Patch percentage numbers in tooltip lines for the crit bonus.
-- Replaces "X.XX%" with "(X+bonus).XX%" for values in a plausible crit range.
local function PatchCritTooltipLines()
    local bonus = GetBonusCritChance()
    if bonus == 0 then return end
    for i = 1, 10 do
        local line = _G["GameTooltipTextLeft" .. i]
        if not line then break end
        local t = line:GetText()
        if not t then break end
        local patched = t:gsub("(%d+%.%d+)%%", function(n)
            local v = tonumber(n)
            if v and v > 0 and v < 100 then
                return string.format("%.2f", v + bonus) .. "%"
            end
            return n .. "%"
        end)
        if patched ~= t then line:SetText(patched) end
    end
    GameTooltip:Show()
end

-- Called by the hooksecurefunc callback after WoW updates a crit stat frame.
-- Reads the value WoW just wrote and adds our SpellMod bonus on top.
-- Also hooks the frame's OnEnter once so the hover tooltip shows the correct value.
local function PatchCritStatFrame(statFrame)
    local bonus = GetBonusCritChance()
    if bonus == 0 then return end
    local valueText = GetStatFrameValueText(statFrame)
    if not valueText then return end
    local txt = valueText:GetText() or ""
    local val = tonumber(txt:match("([%d%.]+)"))
    if val then
        valueText:SetText(string.format("%.2f%%", val + bonus))
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r CritPatch: +"
                .. string.format("%.2f", bonus) .. "% → "
                .. string.format("%.2f%%", val + bonus))
        end
    end
    -- One-time OnEnter hook so the tooltip shows the corrected value on hover.
    if not statFrame._affixCritTipHooked then
        statFrame._affixCritTipHooked = true
        pcall(function()
            statFrame:HookScript("OnEnter", PatchCritTooltipLines)
        end)
    end
end

local _critHooksRegistered = false
local _critHookFired       = false  -- diagnostic flag

local function TryHookCritDisplay()
    if _critHooksRegistered then return end
    for _, fname in ipairs({
        "PaperDollFrame_SetMeleeCritChance",
        "PaperDollFrame_SetRangedCritChance",
        "PaperDollFrame_SetSpellCritChance",
        "PaperDollFrame_SetMeleeCrit",
        "PaperDollFrame_SetCrit",
    }) do
        if _G[fname] then
            _critHooksRegistered = true
            pcall(function()
                hooksecurefunc(fname, function(statFrame, unit)
                    if unit and unit ~= "player" then return end
                    _critHookFired = true
                    _lastCritStatFrame = statFrame
                    PatchCritStatFrame(statFrame)
                end)
            end)
            if AFX_DEBUG then
                print("|cff44DDFF[ItemAffixes]|r Hooked crit fn: " .. fname)
            end
        end
    end
end

-- ============================================================================
-- Comparison tooltip hooks
-- ============================================================================

-- Given an item link, find the equipped slot (1-19) whose link shares the same
-- uniqueId.  Returns nil if no match.  Used by the SetHyperlink path to map a
-- comparison tooltip back to a cache[255][slot] entry without a server round-trip.
local function FindEquippedSlotByLink(link)
    local uid = GetItemUniqueId(link)
    if not uid or uid == 0 then return nil end
    for slot = 1, 19 do
        local elink = GetInventoryItemLink("player", slot)
        if elink and GetItemUniqueId(elink) == uid then
            return slot
        end
    end
    return nil
end

-- Hook all three tooltip entry-points on a comparison tooltip frame.
-- Guards against double-hooking with a flag on the frame itself.
local function HookComparisonTooltip(tt)
    if not tt or tt._affixCompareHooked then return end
    if tt == GameTooltip then return end  -- already fully hooked in Init(); never double-hook
    tt._affixCompareHooked = true
    -- Path 1: SetInventoryItem("player", slot) — direct slot reference.
    pcall(function()
        hooksecurefunc(tt, "SetInventoryItem", function(self, unit, slot)
            ResetAffixKey(self)
            if unit == "player" then
                AddAffixLines(self, 255, slot)
            elseif UnitIsPlayer(unit) then
                AddInspectLines(self, unit, slot)
            end
        end)
    end)
    -- Path 2: SetBagItem(bag, slot) — comparison against another bag item.
    pcall(function()
        hooksecurefunc(tt, "SetBagItem", function(self, bag, slot)
            ResetAffixKey(self)
            AddAffixLines(self, bag, slot)
        end)
    end)
    -- Path 3: SetHyperlink(link) — WoW 3.3.5a comparison often uses the item
    -- link rather than a unit+slot reference.  Match back to equipped slot by
    -- uniqueId so we can use the already-cached bag=255 data.
    pcall(function()
        hooksecurefunc(tt, "SetHyperlink", function(self, link)
            ResetAffixKey(self)
            if not link then return end
            local slot = FindEquippedSlotByLink(link)
            if slot then
                AddAffixLines(self, 255, slot)
            else
                -- Not an equipped item link — fall back to PEEK by uniqueId.
                local uid = GetItemUniqueId(link)
                if uid and uid ~= 0 then
                    -- Guard: if the link's uid matches the bag item currently
                    -- shown in GameTooltip, this is the Shift+B case where WoW
                    -- passes the hovered bag item's link to the comparison frame
                    -- instead of an equipped counterpart.  Skip to avoid echoing
                    -- the same affix lines on both frames.
                    if _lastBagTooltipBag and _lastBagTooltipSlot then
                        local bagLink = GetContainerItemLink(_lastBagTooltipBag, _lastBagTooltipSlot)
                        if bagLink and GetItemUniqueId(bagLink) == uid then return end
                    end
                    AddPeekLines(self, uid)
                end
            end
        end)
    end)
    -- Path 4: the client refills ShoppingTooltip1/2 while the compare modifier
    -- is held, not always through GameTooltip_ShowCompareItem, which wiped the
    -- appended lines after a moment.  OnTooltipSetItem fires on every refill and
    -- OnTooltipCleared resets the guard, so each refill gets the lines exactly
    -- once.  (Ported from the coa branch, 2be5e81.)
    if tt ~= ItemRefTooltip and tt.HookScript then
        pcall(function()
            tt:HookScript("OnTooltipCleared", function(self)
                self._affixLinesKey = nil
            end)
            tt:HookScript("OnTooltipSetItem", function(self)
                local _, link = self:GetItem()
                if not link then return end
                local slot = FindEquippedSlotByLink(link)
                if not slot and (GetItemUniqueId(link) or 0) == 0 then
                    -- No uniqueId in the link: match the equipped item by itemId.
                    local itemId = link:match("item:(%d+)")
                    for s = 1, 19 do
                        local elink = GetInventoryItemLink("player", s)
                        if elink and elink:match("item:(%d+)") == itemId then slot = s break end
                    end
                end
                if not slot then return end
                self._affixCompareEquipSlot = slot
                AddAffixLines(self, 255, slot)
            end)
            tt._affixUsesClearHook = true
        end)
    end
    if AFX_DEBUG then
        local name = (tt.GetName and tt:GetName()) or "(unnamed)"
        print("|cff44DDFF[ItemAffixes]|r Hooked comparison tooltip: " .. name)
    end
end

-- Maps WoW INVTYPE strings to Lua equipment slot number(s).
-- Rings and trinkets occupy two slots; weapons can compare both hands.
local INVTYPE_TO_SLOTS = {
    INVTYPE_HEAD           = {1},
    INVTYPE_NECK           = {2},
    INVTYPE_SHOULDER       = {3},
    INVTYPE_BODY           = {4},
    INVTYPE_CHEST          = {5},
    INVTYPE_ROBE           = {5},
    INVTYPE_WAIST          = {6},
    INVTYPE_LEGS           = {7},
    INVTYPE_FEET           = {8},
    INVTYPE_WRIST          = {9},
    INVTYPE_HAND           = {10},
    INVTYPE_FINGER         = {11, 12},
    INVTYPE_TRINKET        = {13, 14},
    INVTYPE_CLOAK          = {15},
    INVTYPE_2HWEAPON       = {16},
    INVTYPE_WEAPON         = {16, 17},
    INVTYPE_SHIELD         = {17},
    INVTYPE_WEAPONMAINHAND = {16},
    INVTYPE_WEAPONOFFHAND  = {17},
    INVTYPE_HOLDABLE       = {17},
    INVTYPE_RANGED         = {18},
    INVTYPE_RANGEDRIGHT    = {18},
    INVTYPE_THROWN         = {18},
    INVTYPE_RELIC          = {18},
    INVTYPE_TABARD         = {19},
}

-- Called after GameTooltip_ShowCompareItem runs (ShoppingTooltip1/2 are already
-- populated by the C ShowCompareItem call at that point).  Appends affix lines for
-- the equipped item(s) being compared.  Handles three hover sources:
--   bag item    → derive equip slot(s) from INVTYPE of the hovered bag item
--   trade item  → same, but link comes from GetTradePlayerItemLink / GetTradeTargetItemLink
--   inspect     → comparison slot is exactly _lastInspectTooltipSlot (same slot, your gear)
local function AddCompareTooltipAffixes()
    local invSlots

    if _lastBagTooltipBag and _lastBagTooltipSlot then
        local link = GetContainerItemLink(_lastBagTooltipBag, _lastBagTooltipSlot)
        if not link then return end
        local _, _, _, _, _, _, _, _, equipSlot = GetItemInfo(link)
        if not equipSlot or equipSlot == "" then return end
        invSlots = INVTYPE_TO_SLOTS[equipSlot]
    elseif _lastTradeTooltipSlot then
        local link
        if _lastTradeTooltipIsPlayer then
            link = GetTradePlayerItemLink(_lastTradeTooltipSlot)
        else
            link = GetTradeTargetItemLink(_lastTradeTooltipSlot)
        end
        if not link then return end
        local _, _, _, _, _, _, _, _, equipSlot = GetItemInfo(link)
        if not equipSlot or equipSlot == "" then return end
        invSlots = INVTYPE_TO_SLOTS[equipSlot]
    elseif _lastInspectTooltipUnit and _lastInspectTooltipSlot then
        -- Inspect window: derive equip slot(s) from the inspected item's INVTYPE.
        -- This ensures rings (INVTYPE_FINGER) always populate both ShoppingTooltip1
        -- and ShoppingTooltip2 in canonical order (slot 11, slot 12), regardless of
        -- which ring slot was hovered on the inspected player.
        local link = GetInventoryItemLink(_lastInspectTooltipUnit, _lastInspectTooltipSlot)
        if not link then return end
        local _, _, _, _, _, _, _, _, equipSlot = GetItemInfo(link)
        if not equipSlot or equipSlot == "" then return end
        invSlots = INVTYPE_TO_SLOTS[equipSlot]
    elseif _lastAuctionTooltipType and _lastAuctionTooltipIndex then
        -- Auction house hover: derive equip slots from the AH item's INVTYPE.
        local link = GetAuctionItemLink(_lastAuctionTooltipType, _lastAuctionTooltipIndex)
        if not link then return end
        local _, _, _, _, _, _, _, _, equipSlot = GetItemInfo(link)
        if not equipSlot or equipSlot == "" then return end
        invSlots = INVTYPE_TO_SLOTS[equipSlot]
    end

    if not invSlots then return end

    -- When slot is empty, fall back to its weapon-hand companion.
    -- Example: hovering a shield (invSlot=17) while wielding a 2H (slot 16 occupied,
    -- slot 17 empty) — WoW shows the 2H weapon in ShoppingTooltip1, so we must look
    -- up slot 16's affixes instead of slot 17's (which has nothing).
    local function ResolveEquippedSlot(invSlot)
        if GetInventoryItemLink("player", invSlot) then return invSlot end
        if invSlot == 17 and GetInventoryItemLink("player", 16) then return 16 end
        if invSlot == 16 and GetInventoryItemLink("player", 17) then return 17 end
        return nil
    end

    local ttNames = { "ShoppingTooltip1", "ShoppingTooltip2" }
    for i, invSlot in ipairs(invSlots) do
        local tt = _G[ttNames[i]]
        if tt and tt:IsShown() then
            local resolvedSlot = ResolveEquippedSlot(invSlot)
            if resolvedSlot then
                tt._affixCompareEquipSlot = resolvedSlot
                ResetAffixKey(tt)
                AddAffixLines(tt, 255, resolvedSlot)
            end
        end
    end
end

local _shoppingTooltipsHooked  = false
local _compareItemFnHooked     = false

local function TryHookShoppingTooltips()
    -- Try all known frame names for the comparison tooltip in WoW 3.3.5a.
    -- ShoppingTooltip1/2 is the common name; GameTooltipCompareItem1/2 appears in
    -- some builds.  We hook any we find and mark done once at least one is found.
    local candidates = {
        "ShoppingTooltip1", "ShoppingTooltip2",
        "GameTooltipCompareItem1", "GameTooltipCompareItem2",
    }
    for _, name in ipairs(candidates) do
        local tt = _G[name]
        if tt then
            HookComparisonTooltip(tt)
            _shoppingTooltipsHooked = true
        end
    end

    -- GameTooltip_ShowCompareItem is the Lua wrapper that ends with a call to
    -- GameTooltip:ShowCompareItem() (C method), which populates ShoppingTooltip1/2
    -- entirely in C.  Hook the Lua wrapper so we can append affix lines after it
    -- finishes, and also discover any tooltip frames passed as arguments.
    if not _compareItemFnHooked and _G["GameTooltip_ShowCompareItem"] then
        _compareItemFnHooked = true
        pcall(function()
            hooksecurefunc("GameTooltip_ShowCompareItem", function(...)
                for i = 1, select('#', ...) do
                    local tt = select(i, ...)
                    if type(tt) == "table" and tt.AddLine then
                        HookComparisonTooltip(tt)
                    end
                end
                -- GameTooltip:ShowCompareItem() (C method) populates ShoppingTooltip1/2
                -- entirely in C, bypassing any Lua hooksecurefunc on SetInventoryItem /
                -- SetHyperlink on those frames.  After the Lua wrapper returns the
                -- tooltips are already populated, so we can safely append affix lines.
                AddCompareTooltipAffixes()
            end)
        end)
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r Hooked GameTooltip_ShowCompareItem")
        end
    end
end

-- ============================================================================
-- Imprint rune apply mechanic
-- ============================================================================
-- Right-clicking a rune item in a bag enters apply mode (dismisses context menu,
-- shows a cursor-following icon indicator).  Left-clicking any other bag item
-- sends IMPRINT_APPLY.  Right-clicking or clicking the rune itself cancels.
--
-- Rune detection: uses the server-provided isRune flag when available (requires
-- rebuild).  Falls back to the heuristic slotCount==0 + imprintText which is
-- reliable because rune items are not gear and never have affix slots.

local _applyRuneBag  = nil
local _applyRuneSlot = nil

-- Cursor-following indicator frame (lazy-created)
local _applyIndicator = nil

local function GetOrCreateApplyIndicator()
    if _applyIndicator then return _applyIndicator end
    local f = CreateFrame("Frame", "AFXImprintApplyIndicator", UIParent)
    f:SetFrameStrata("TOOLTIP")
    f:SetSize(36, 36)
    f:EnableMouse(false)
    f:SetClampedToScreen(false)

    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetTexture("Interface\\Buttons\\UI-Quickslot2")
    bg:SetVertexColor(0.64, 0.21, 0.93, 0.9)

    local icon = f:CreateTexture(nil, "ARTWORK")
    icon:SetPoint("TOPLEFT",     f, "TOPLEFT",     4, -4)
    icon:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -4, 4)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    f._icon = icon

    f:SetScript("OnUpdate", function(self)
        local x, y = GetCursorPosition()
        local s = UIParent:GetEffectiveScale()
        self:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x/s + 14, y/s + 2)
    end)

    f:Hide()
    _applyIndicator = f
    return f
end

local function ShowApplyIndicator(bag, slot)
    local f = GetOrCreateApplyIndicator()
    local texture = GetContainerItemInfo(bag, slot)
    if texture then f._icon:SetTexture(texture) end
    f:Show()
end

local function HideApplyIndicator()
    if _applyIndicator then _applyIndicator:Hide() end
end

local function IsRuneItem(data)
    if not data then return false end
    if data.isRune then return true end
    return data.slotCount == 0 and data.imprintText ~= nil and not data.isGem
end

-- Full-screen click interceptor shown during apply mode.
-- Sits above all bag buttons at FULLSCREEN_DIALOG strata so its OnClick fires
-- BEFORE the underlying bag item receives the click — preventing equip/use.
-- Right-click: cancels apply mode (click consumed, nothing below fires).
-- Left-click: uses IsMouseOver() to identify which bag slot is under the cursor
--             and processes it as apply/cancel without the click reaching the item.
--
-- Order matters for Lua upvalue scoping: HideApplyOverlay and CancelImprintApplyMode
-- are declared before GetOrCreateApplyOverlay so the SetScript closure can capture them.

local _applyOverlay = nil

local function HideApplyOverlay()
    if _applyOverlay then _applyOverlay:Hide() end
end

local function CancelImprintApplyMode()
    if not _applyRuneBag then return end
    _applyRuneBag  = nil
    _applyRuneSlot = nil
    HideApplyIndicator()
    HideApplyOverlay()
    UIErrorsFrame:AddMessage("|cffA335EE" .. L.IMPRINT_TAG .. "|r " .. L.IMPRINT_APPLY_CANCELLED)
end

local function FindHoveredBagSlot()
    -- Method 1: Blizzard-named frames + IsMouseOver (works for default/skinned bags).
    for bag = 0, 4 do
        local numSlots = GetContainerNumSlots(bag)
        for m = 1, numSlots do
            local btn = _G["ContainerFrame" .. (bag + 1) .. "Item" .. m]
            if btn and btn:IsVisible() and btn:IsMouseOver() then
                return bag, btn:GetID()
            end
        end
    end

    -- Method 2: full frame-list scan via EnumerateFrames — geometric like
    -- Method 1 (not blocked by our overlay), and doesn't require knowing
    -- ElvUI's (or any other bag addon's) specific frame naming scheme.
    local f2 = EnumerateFrames()
    while f2 do
        if f2:IsVisible() and f2:IsMouseOver() then
            local slot   = f2.GetID and f2:GetID()
            local parent = f2.GetParent and f2:GetParent()
            local bag    = parent and parent.GetID and parent:GetID()
            if slot and slot > 0 and bag and bag >= 0 and bag <= 4 then
                return bag, slot
            end
        end
        f2 = EnumerateFrames(f2)
    end
    return nil, nil
end

local function GetOrCreateApplyOverlay()
    if _applyOverlay then return _applyOverlay end
    local f = CreateFrame("Button", "AFXImprintApplyOverlay", UIParent)
    f:SetFrameStrata("FULLSCREEN_DIALOG")
    f:SetAllPoints(UIParent)
    f:EnableMouse(true)
    f:Hide()

    -- Bag items require a matching Down+Up pair to trigger their OnClick; since our
    -- overlay consumes the Down event, the bag item never sees a paired Up and cannot
    -- fire its equip/use action.
f:SetScript("OnMouseDown", function(self, button)
    if button == "RightButton" then
        CancelImprintApplyMode()
        CloseDropDownMenus()

    elseif button == "LeftButton" then
        local targetBag, targetSlot = FindHoveredBagSlot()

        if not targetBag then
            CancelImprintApplyMode()
            return
        end

        if targetBag == _applyRuneBag and targetSlot == _applyRuneSlot then
            CancelImprintApplyMode()
        else
            local rb, rs = _applyRuneBag, _applyRuneSlot
            _applyRuneBag, _applyRuneSlot = nil, nil
            HideApplyIndicator()
            self:Hide()
            AFXM:SendToServer("IMPRINT_APPLY|" .. rb .. "|" .. rs
                .. "|" .. targetBag .. "|" .. targetSlot)
        end
    end
end)
    -- Synthesize item tooltips while in apply mode.
    -- The overlay blocks bag item OnEnter events, so we drive GameTooltip manually
    -- via SetBagItem.  Our existing SetBagItem hook then appends affix lines as normal.
    f:SetScript("OnUpdate", function(self)
        local foundBag, foundSlot = nil, nil
        for bag = 0, 4 do
            local numSlots = GetContainerNumSlots(bag)
            for m = 1, numSlots do
                local btn = _G["ContainerFrame" .. (bag + 1) .. "Item" .. m]
                if btn and btn:IsVisible() and btn:IsMouseOver() then
                    foundBag  = bag
                    foundSlot = btn:GetID()
                    break
                end
            end
            if foundBag then break end
        end

        if foundBag then
            if self._ttBag ~= foundBag or self._ttSlot ~= foundSlot then
                self._ttBag  = foundBag
                self._ttSlot = foundSlot
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetBagItem(foundBag, foundSlot)
                GameTooltip:Show()
            end
        else
            if self._ttBag then
                self._ttBag  = nil
                self._ttSlot = nil
                GameTooltip:Hide()
            end
        end
    end)

    _applyOverlay = f
    return f
end

local function ShowApplyOverlay()
    GetOrCreateApplyOverlay():Show()
end

local function EnterImprintApplyMode(bag, slot, imprintName)
    _applyRuneBag  = bag
    _applyRuneSlot = slot
    ShowApplyIndicator(bag, slot)
    ShowApplyOverlay()
    UIErrorsFrame:AddMessage("|cffA335EE" .. L:F("IMPRINT_TAG_NAMED", imprintName or "?") .. "|r "
        .. L.IMPRINT_APPLY_PROMPT)
end

-- Only enter apply mode here (right-click rune when NOT in apply mode).
-- All in-mode actions are handled by the overlay which intercepts clicks
-- before they reach bag buttons, preventing accidental equip/use.
hooksecurefunc("ContainerFrameItemButton_OnClick", function(self, button)
    if button == "RightButton" and not _applyRuneBag then
        local bag  = self:GetParent():GetID()
        local slot = self:GetID()
        local data = cache[bag] and cache[bag][slot]
        if IsRuneItem(data) then
            EnterImprintApplyMode(bag, slot, data.imprintText)
            CloseDropDownMenus()
        end
    end
end)

-- ============================================================================
-- Initialization
-- ============================================================================

local function Init()
    if initialized then return end
    initialized = true

    -- Imprint spell tooltip overlay — single code path for all tooltip sources.
    --
    -- SetSpell (spellbook) is debug-logged here for diagnostics only; the actual
    -- append happens in OnShow so that Bartender4 and any other action-bar addon
    -- is supported without caring about their internal slot/action numbering.
    -- BT4's .action field is its own index, NOT a WoW action slot, so
    -- GetActionInfo(button.action) returns the wrong spell — we use the tooltip's
    -- first line (already the spell name) instead.
    hooksecurefunc(GameTooltip, "SetSpell", function(self, slot, bookType)
        if not AFX_DEBUG then return end
        local spellName = GetSpellInfo(slot, bookType)
        print("|cff44DDFF[ItemAffixes]|r SetSpell slot=" .. tostring(slot)
            .. " bookType=" .. tostring(bookType)
            .. " name=" .. tostring(spellName)
            .. " hasDesc=" .. tostring(spellName and imprintDescByName[spellName] ~= nil))
    end)

    -- GameTooltip:Show fires after all content is set, for every source.
    -- Read line 1 (the spell name WoW already placed there) and append the
    -- imprint desc if it matches a known override.  The _inImprintAppend guard
    -- prevents the self:Show() resize call from recursing back into this handler.
    local _inImprintAppend = false
    GameTooltip:HookScript("OnShow", function(self)
        if _inImprintAppend then return end
        local line1 = _G["GameTooltipTextLeft1"]
        local spellName = line1 and line1:GetText()
        local desc = spellName and imprintDescByName[spellName]
        if AFX_DEBUG then
            local owner = self:GetOwner()
            local ownerName = owner and (owner:GetName() or "(unnamed)") or "(nil)"
            print("|cff44DDFF[ItemAffixes]|r OnShow owner=" .. ownerName
                .. " line1=" .. tostring(spellName)
                .. " hasDesc=" .. tostring(desc ~= nil))
        end
        if not desc or desc == "" then return end
        self:AddLine(" ")
        self:AddLine("|cffd4af37" .. L.IMPRINT_TAG .. " " .. desc .. "|r", 1, 1, 1, true)
        _inImprintAppend = true
        self:Show()
        _inImprintAppend = false
    end)

    hooksecurefunc(GameTooltip, "SetBagItem", function(self, bag, slot)
        self._affixLinesKey       = nil
        _lastBagTooltipBag        = bag
        _lastBagTooltipSlot       = slot
        _lastEquipTooltipSlot     = nil
        _lastTradeTooltipIsPlayer = nil
        _lastTradeTooltipSlot     = nil
        _lastInspectTooltipUnit   = nil
        _lastInspectTooltipSlot   = nil
        _lastAuctionTooltipType   = nil
        _lastAuctionTooltipIndex  = nil
        AddAffixLines(self, bag, slot)
    end)
    hooksecurefunc(GameTooltip, "SetInventoryItem", function(self, unit, slot)
        self._affixLinesKey = nil
        if unit == "player" then
            _lastEquipTooltipSlot     = slot
            _lastBagTooltipBag        = nil
            _lastBagTooltipSlot       = nil
            _lastInspectTooltipUnit   = nil
            _lastInspectTooltipSlot   = nil
            _lastAuctionTooltipType   = nil
            _lastAuctionTooltipIndex  = nil
            _lastTradeTooltipIsPlayer = nil
            _lastTradeTooltipSlot     = nil
            AddAffixLines(self, 255, slot)
        elseif UnitIsPlayer(unit) then
            -- Inspecting another player's item. WoW 3.3.5a inspect links have uniqueId=0,
            -- so we use PEEKUNIT (name+slot) instead of PEEK (uniqueId).
            _lastInspectTooltipUnit   = unit
            _lastInspectTooltipSlot   = slot
            _lastBagTooltipBag        = nil
            _lastBagTooltipSlot       = nil
            _lastTradeTooltipIsPlayer = nil
            _lastTradeTooltipSlot     = nil
            _lastAuctionTooltipType   = nil
            _lastAuctionTooltipIndex  = nil
            if AFX_DEBUG then
                print("|cff44DDFF[ItemAffixes]|r SetInventoryItem inspect unit="
                    .. tostring(unit) .. " slot=" .. tostring(slot)
                    .. " name=" .. tostring(UnitName(unit)))
            end
            AddInspectLines(self, unit, slot)
        else
            if AFX_DEBUG then
                print("|cff44DDFF[ItemAffixes]|r SetInventoryItem unit=" .. tostring(unit)
                    .. " UnitIsPlayer=" .. tostring(UnitIsPlayer(unit)) .. " (skipped)")
            end
        end
    end)

    -- Auction house item tooltips.
    -- WoW 3.3.5a AH protocol strips item instance GUIDs so links always have uid=0.
    -- Fall back to PEEKAUCTION (seller name + item template) for the lookup.
    local auctionHookOk, auctionHookErr = pcall(function()
        hooksecurefunc(GameTooltip, "SetAuctionItem", function(self, auctionType, index)
            self._affixLinesKey       = nil
            _lastAuctionTooltipType   = auctionType
            _lastAuctionTooltipIndex  = index
            _lastBagTooltipBag        = nil
            _lastBagTooltipSlot       = nil
            _lastEquipTooltipSlot     = nil
            _lastTradeTooltipIsPlayer = nil
            _lastTradeTooltipSlot     = nil
            _lastInspectTooltipUnit   = nil
            _lastInspectTooltipSlot   = nil
            local link = GetAuctionItemLink(auctionType, index)
            local uid  = GetItemUniqueId(link)
            if AFX_DEBUG then
                print("|cff44DDFF[ItemAffixes]|r SetAuctionItem type=" .. tostring(auctionType)
                    .. " idx=" .. tostring(index) .. " uid=" .. tostring(uid))
            end
            if uid and uid ~= 0 then
                AddPeekLines(self, uid)
            else
                -- uid=0: use owner name + item template ID + buyout price for server-side lookup.
                -- buyout disambiguates multiple listings of the same template by the same seller.
                -- WoW 3.3.5a GetAuctionItemInfo returns 13 values:
                --   name,texture,count,quality,canUse,level,minBid,minIncrement,
                --   buyoutPrice,bidAmount,highBidder,owner,saleStatus
                -- owner=12, buyoutPrice=9; itemId is not returned, extract from link.
                local info = {GetAuctionItemInfo(auctionType, index)}
                local owner  = info[12]
                local buyout = info[9] or 0
                local itemId = link and tonumber(link:match("|Hitem:(%d+):"))
                if AFX_DEBUG then
                    print("|cff44DDFF[ItemAffixes]|r SetAuctionItem owner=" .. tostring(owner)
                        .. " itemId=" .. tostring(itemId) .. " buyout=" .. tostring(buyout))
                end
                if owner and itemId then
                    AddAuctionLines(self, owner, itemId, buyout, auctionType, index)
                end
            end
        end)
    end)
    if AFX_DEBUG then
        print("|cff44DDFF[ItemAffixes]|r SetAuctionItem hook: ok=" .. tostring(auctionHookOk)
            .. (auctionHookOk and "" or (" err=" .. tostring(auctionHookErr))))
    end

    -- Trade window tooltips.
    --
    -- WoW 3.3.5a trade links often carry uniqueId=0 (the trade protocol strips
    -- GUIDs).  For the player's own offered items the item is still locked in a
    -- bag slot, so we scan for a locked bag item with the matching template ID as
    -- a fallback.  For the partner's items uniqueId=0 means we cannot identify the
    -- specific instance client-side; a server-side TRADEPEEK command would be needed.

    -- Scan all bag slots for a locked item whose template ID matches itemId.
    -- Returns bag, slot on first match; nil, nil if not found.
    local function FindLockedItemInBags(itemId)
        for bag = 0, 4 do
            for slot = 1, GetContainerNumSlots(bag) do
                local _, _, locked = GetContainerItemInfo(bag, slot)
                if locked then
                    local link = GetContainerItemLink(bag, slot)
                    local tid  = link and tonumber(link:match("|Hitem:(%d+):"))
                    if tid == itemId then
                        return bag, slot
                    end
                end
            end
        end
        return nil, nil
    end

    local function AddTradeLines(self, link, isPlayer, tradeSlot)
        _lastTradeTooltipIsPlayer = isPlayer
        _lastTradeTooltipSlot     = tradeSlot
        _lastBagTooltipBag        = nil
        _lastBagTooltipSlot       = nil
        _lastEquipTooltipSlot     = nil
        _lastInspectTooltipUnit   = nil
        _lastInspectTooltipSlot   = nil
        _lastAuctionTooltipType   = nil
        _lastAuctionTooltipIndex  = nil
        if not tradeSlot then return end
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r AddTradeLines isPlayer=" .. tostring(isPlayer)
                .. " slot=" .. tostring(tradeSlot)
                .. " link=" .. tostring(link))
        end
        -- Never use the item link's uid field to key into peekCache for trade items.
        -- For WoW random-enchant items ("of the Monkey" etc.) the link's uniqueId
        -- field holds the suffix/enchant FACTOR, not the item's GUID counter.
        -- Always resolve via the trade slot itself (MYTRADEPEEK / TRADEPEEK) so
        -- the server looks up the item by actual slot pointer, not by uid.
        if isPlayer then
            local counter = selfTradeGuidCache[tradeSlot]
            if counter then
                AddPeekLines(self, counter)
            else
                local now  = GetTime()
                local last = pendingSelfReq[tradeSlot]
                if not last or (now - last) > TRADE_COOLDOWN then
                    pendingSelfReq[tradeSlot] = now
                    AFXM:SendToServer("MYTRADEPEEK|" .. tradeSlot)
                    if AFX_DEBUG then
                        print("|cff44DDFF[ItemAffixes]|r MYTRADEPEEK sent slot=" .. tradeSlot)
                    end
                end
            end
        elseif link then
            -- Partner's item — always uid=0 in 3.3.5a, use TRADEPEEK.
            local counter = tradeGuidCache[tradeSlot]
            if counter then
                AddPeekLines(self, counter)
            else
                local now  = GetTime()
                local last = pendingTradeReq[tradeSlot]
                if not last or (now - last) > TRADE_COOLDOWN then
                    pendingTradeReq[tradeSlot] = now
                    AFXM:SendToServer("TRADEPEEK|" .. tradeSlot)
                    if AFX_DEBUG then
                        print("|cff44DDFF[ItemAffixes]|r TRADEPEEK sent slot=" .. tradeSlot)
                    end
                end
            end
        end
    end
    pcall(function()
        hooksecurefunc(GameTooltip, "SetTradePlayerItem", function(self, tradeSlot)
            self._affixLinesKey = nil
            AddTradeLines(self, GetTradePlayerItemLink(tradeSlot), true, tradeSlot)
        end)
    end)
    pcall(function()
        hooksecurefunc(GameTooltip, "SetTradeTargetItem", function(self, tradeSlot)
            self._affixLinesKey = nil
            AddTradeLines(self, GetTradeTargetItemLink(tradeSlot), false, tradeSlot)
        end)
    end)

    -- Comparison tooltips (Shift+hover shows equipped item alongside hovered item).
    -- ShoppingTooltip1/2 may be lazy-loaded; TryHookShoppingTooltips is also called on ADDON_LOADED.
    TryHookShoppingTooltips()

    local numFrames = NUM_CONTAINER_FRAMES or 5
    for i = 1, numFrames do
        local cf = _G["ContainerFrame" .. i]
        if cf then
            HookContainerFrame(cf)
            cf:HookScript("OnShow", function(self)
                HookContainerFrame(self)
            end)
        end
    end

    StartOnUpdateDetector()

    -- Hook talent frame(s) for gold rank overlay display.
    -- Talent UI may be lazy-loaded; TryHookTalentFrames is also called on every
    -- ADDON_LOADED event so hooks are set up whenever the frames become available.
    AFXM:TryHookTalentFrames()
    AFXM:TryRegisterDragonUI()

    -- Hook character sheet crit display to show SpellMod crit bonus.
    -- CharacterFrame may also be lazy-loaded; TryHookCritDisplay is called on every
    -- ADDON_LOADED event as well.
    TryHookCritDisplay()

    -- Hook InspectFrame:OnShow to prefetch affixes on every inspect window open.
    -- Blizzard_InspectUI is lazy-loaded; also retried on every ADDON_LOADED.
    TryHookInspectFrame()

end

-- ============================================================================
-- Event frame
-- ============================================================================

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("BAG_UPDATE_DELAYED")
frame:RegisterEvent("ITEM_LOCK_CHANGED")
frame:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
frame:RegisterEvent("INSPECT_READY")
frame:RegisterEvent("TRADE_TARGET_ITEM_CHANGED")
frame:RegisterEvent("TRADE_CLOSED")
frame:RegisterEvent("AUCTION_HOUSE_CLOSED")
frame:RegisterEvent("AUCTION_ITEM_LIST_UPDATE")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:RegisterEvent("PLAYER_LOGOUT")
frame:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        local name = ...
        if name == ADDON_NAME then Init() end
        -- Retry hooking talent frames on every addon load — the talent UI is
        -- lazy-loaded (Blizzard_TalentUI or similar) and won't exist until then.
        AFXM:TryHookTalentFrames()
        TryHookCritDisplay()
        TryHookInspectFrame()
        TryHookShoppingTooltips()
        AFXM:TryRegisterDragonUI()

    elseif event == "CHAT_MSG_ADDON" then
        local pfx, msg = ...
        if pfx == PREFIX then AFXM:OnServerMsg(msg) end

    elseif event == "PLAYER_ENTERING_WORLD" then
        cache = {}
        inspectCache = {}
        pendingInspectReq = {}
        auctionCache       = {}
        pendingAuctionReq  = {}
        auctionGroupOffset = {}
        AFXM:SendToServer("CONFIG")
        AFXM:SendToServer("SETTINGS")
        AFXM:SendToServer("ALLDATA")
        worldEntered = true
        if #pendingSwaps > 0 then
            for _, swap in ipairs(pendingSwaps) do
                ExecuteActionBarSwap(swap.old, swap.new)
            end
            pendingSwaps = {}
        end

    elseif event == "BAG_UPDATE_DELAYED" then
        -- Clear bag cache then send ALLDATA.  BAG_UPDATE_DELAYED fires once per
        -- frame after each confirmed server move, so this always runs at the
        -- correct time (post-swap, post-equip).  A swap triggers two fires:
        -- one at pickup (pre-swap state, stale) and one at drop (post-swap, correct).
        -- ITEM_LOCK_CHANGED clears the cache between those two fires so the stale
        -- ALLDATA response cannot persist when the correct response arrives.
        if AFX_DEBUG then print("|cff44DDFF[ItemAffixes]|r EVENT: BAG_UPDATE_DELAYED") end
        ClearBagCache()
        AFXM:RequestAllData()

    elseif event == "ITEM_LOCK_CHANGED" then
        -- Fires on both pickup (item locked) and drop (item unlocked).
        -- We don't send ALLDATA here — BAG_UPDATE_DELAYED handles that.
        -- We DO clear the bag cache immediately so stale position data from a
        -- previous ALLDATA response cannot show while the swap is in progress.
        if AFX_DEBUG then
            local bag2, slot2 = ...
            print("|cff44DDFF[ItemAffixes]|r EVENT: ITEM_LOCK_CHANGED bag=" .. tostring(bag2) .. " slot=" .. tostring(slot2))
        end
        ClearBagCache()

    elseif event == "INSPECT_READY" then
        -- Backup trigger: InspectFrame:OnShow is the primary trigger, but
        -- INSPECT_READY fires after server data loads and is a reliable fallback.
        -- Also use it to ensure InspectFrame hook is set up (frame may just have loaded).
        TryHookInspectFrame()
        local name = (InspectFrame and InspectFrame.unit and UnitName(InspectFrame.unit))
            or UnitName("target")
        if not name or name == UnitName("player") then return end
        -- Only send if InspectFrame:OnShow didn't already send (it fires first).
        -- Sending again is harmless — the server replies and the client caches.
        AFXM:SendToServer("PEEKUNITALL|" .. name)
        if AFX_DEBUG then
            print("|cff44DDFF[ItemAffixes]|r INSPECT_READY → PEEKUNITALL|" .. name)
        end

    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        -- Clear the changed equip slot and ALL bag entries: both the bag slot
        -- that the newly equipped item vacated and the slot the old equipped
        -- item moved to need fresh data. ALLDATA handles both after the clear.
        local slot = ...
        if AFX_DEBUG then print("|cff44DDFF[ItemAffixes]|r EVENT: PLAYER_EQUIPMENT_CHANGED slot=" .. tostring(slot)) end
        if slot and cache[255] then
            cache[255][slot] = nil
        end
        ClearBagCache()
        AFXM:RebuildTalentBonuses()
        AFXM:RequestAllData()

    elseif event == "TRADE_TARGET_ITEM_CHANGED" then
        -- Partner swapped an item in or out of a trade slot.  Clear that slot's
        -- cached affix data so the next hover re-requests from the server.
        -- The argument is the 1-based slot (1-6); if absent, wipe all slots.
        local slot = ...
        if AFX_DEBUG then print("|cff44DDFF[ItemAffixes]|r EVENT: TRADE_TARGET_ITEM_CHANGED slot=" .. tostring(slot)) end
        if type(slot) == "number" then
            tradeGuidCache[slot]    = nil
            selfTradeGuidCache[slot] = nil
            pendingTradeReq[slot]   = nil
            pendingSelfReq[slot]    = nil
        else
            tradeGuidCache    = {}
            selfTradeGuidCache = {}
            pendingTradeReq   = {}
            pendingSelfReq    = {}
        end

    elseif event == "TRADE_CLOSED" then
        if AFX_DEBUG then print("|cff44DDFF[ItemAffixes]|r EVENT: TRADE_CLOSED") end
        tradeGuidCache    = {}
        selfTradeGuidCache = {}
        pendingTradeReq   = {}
        pendingSelfReq    = {}

    elseif event == "AUCTION_ITEM_LIST_UPDATE" then
        -- AH list refreshed: recompute per-slot group offsets and flush stale cache so
        -- each slot sends a fresh PEEKAUCTION with the correct OFFSET for this listing.
        auctionGroupOffset = {}
        auctionCache       = {}
        pendingAuctionReq  = {}
        RebuildAuctionGroupOffsets("list")
        RebuildAuctionGroupOffsets("bidder")
        RebuildAuctionGroupOffsets("owner")
        if AFX_DEBUG then print("|cff44DDFF[ItemAffixes]|r EVENT: AUCTION_ITEM_LIST_UPDATE") end

    elseif event == "AUCTION_HOUSE_CLOSED" then
        -- AH listing slot indexes are no longer valid after the window closes.
        -- Clear so the next open session gets fresh requests with the new slot positions.
        if AFX_DEBUG then print("|cff44DDFF[ItemAffixes]|r EVENT: AUCTION_HOUSE_CLOSED") end
        auctionCache       = {}
        pendingAuctionReq  = {}
        auctionGroupOffset = {}
        -- Also cancel any in-progress imprint apply mode (user left context).
        CancelImprintApplyMode()

    elseif event == "PLAYER_REGEN_ENABLED" then
        -- Out of combat: flush any spell-swap action bar updates that were queued
        -- while combat lockdown prevented placing spells on action bars.
        if #pendingSwaps > 0 then
            for _, swap in ipairs(pendingSwaps) do
                ExecuteActionBarSwap(swap.old, swap.new)
            end
            pendingSwaps = {}
        end

    elseif event == "PLAYER_LOGOUT" then
        -- Snapshot all bar spell positions before the session ends. This seeds
        -- ItemAffixes_SwapBarSlots so relog can restore swap-spell slots even
        -- though WoW clears action bars before any Lua event fires on login.
        worldEntered = false
        SnapshotBarOnLogout()
    end
end)

-- ============================================================================
-- Key bindings
-- ============================================================================

BINDING_HEADER_ITEMAFFIXES    = "Item Affixes"
BINDING_NAME_ITEMAFFIXES_ROLL = "Roll Item Affix (hover item + use key)"

-- ============================================================================
-- /affixroll — hover a bag item then type /affixroll (not /roll: that is WoW's built-in random roll)
-- ============================================================================

SLASH_ROLLAFFIX1 = "/affixroll"
-- With no bag item under the mouse, /affixroll rolls the gear of the targeted
-- bot in your group instead (BotRollUI.lua).
SlashCmdList["ROLLAFFIX"] = function()
    local focus = GetMouseFocus()
    local name = focus and focus:GetName() or ""
    if name:find("^ContainerFrame%d+Item") then
        TryRollBagItem(focus:GetParent():GetID(), focus:GetID())
        return
    end
    if AFXM.RollTargetGear and AFXM:RollTargetGear(true) then
        return
    end
    if name ~= "" and name ~= "WorldFrame" then
        print("|cff44DDFF[ItemAffixes]|r " .. L:F("ROLL_NOT_BAG_ITEM", name))
    else
        print("|cff44DDFF[ItemAffixes]|r " .. L.ROLL_HOVER_FIRST)
    end
end

-- ============================================================================
-- /prog — open the Player Progression frame
-- ============================================================================

SLASH_AFXPROGRESSION1 = "/prog"
SlashCmdList["AFXPROGRESSION"] = function()
    if AFXM.ShowProgressionFrame then
        AFXM:ShowProgressionFrame()
    end
end

-- ============================================================================
-- /reforge — open the Reforge Master frame from anywhere, no NPC visit needed
-- ============================================================================

SLASH_AFXREFORGE1 = "/reforge"
SlashCmdList["AFXREFORGE"] = function()
    if AFXM.ShowReforgeFrame then
        AFXM:ShowReforgeFrame()
    end
end

-- ============================================================================
-- /affixes status command
-- ============================================================================

SLASH_ITEMAFFIXES1 = "/affixes"
SlashCmdList["ITEMAFFIXES"] = function(msg)
    if msg == "options" or msg == "config" then
        if AFXM.OpenOptions then AFXM:OpenOptions() end
        return

    elseif msg == "minimap" then
        if AFXM.SetMinimapButtonShown then AFXM:SetMinimapButtonShown(not AFXM:IsMinimapButtonShown()) end
        return

    elseif msg == "debug" then
        AFX_DEBUG = not AFX_DEBUG
        print("|cff44DDFF[ItemAffixes]|r Debug " .. (AFX_DEBUG and "ON" or "OFF"))
        return

    elseif msg == "crit" then
        print("|cff44DDFF[ItemAffixes]|r === Crit Bonus Diagnostics ===")
        local bonus = GetBonusCritChance()
        print("|cff44DDFF[ItemAffixes]|r  Total bonus: +" .. string.format("%.2f", bonus) .. "%")
        for name, perRankRaw in pairs(AFXM_CRIT_DATA) do
            local ranks = AFXM.talentBonuses[name] or 0
            if ranks > 0 then
                local contrib = ranks * perRankRaw / 100.0
                print("|cff44DDFF[ItemAffixes]|r  " .. name
                    .. " +" .. ranks .. "r × " .. string.format("%.2f", perRankRaw/100.0)
                    .. "% = +" .. string.format("%.2f", contrib) .. "%")
            end
        end
        print("|cff44DDFF[ItemAffixes]|r  Hook registered: " .. tostring(_critHooksRegistered))
        print("|cff44DDFF[ItemAffixes]|r  Hook fired: " .. tostring(_critHookFired))
        local fns = {}
        for _, fn in ipairs({ "PaperDollFrame_SetMeleeCritChance", "PaperDollFrame_SetRangedCritChance",
                              "PaperDollFrame_SetSpellCritChance", "PaperDollFrame_SetMeleeCrit",
                              "PaperDollFrame_SetCrit" }) do
            if _G[fn] then fns[#fns+1] = fn end
        end
        print("|cff44DDFF[ItemAffixes]|r  Available fns: "
            .. (#fns > 0 and table.concat(fns, ", ") or "NONE"))
        if CharacterFrame then
            print("|cff44DDFF[ItemAffixes]|r  CharFrame shown: " .. tostring(CharacterFrame:IsShown()))
        else
            print("|cff44DDFF[ItemAffixes]|r  CharacterFrame: NIL")
        end
        -- Dump the last statFrame the hook received so we can identify the value FontString.
        local sf = _lastCritStatFrame
        if sf then
            local sfname = sf:GetName() or "(no name)"
            print("|cff44DDFF[ItemAffixes]|r  lastStatFrame: " .. sfname)
            -- Direct table fields
            for _, field in ipairs({ "rightText", "rightLabel", "value", "stat", "text2", "text" }) do
                local v = sf[field]
                if v and type(v) == "table" and v.GetText then
                    print("|cff44DDFF[ItemAffixes]|r    ." .. field .. " text='" .. tostring(v:GetText()) .. "'")
                end
            end
            -- Global named children
            for _, suffix in ipairs({ "RightText", "Right", "Value", "Stat", "Text2", "Text" }) do
                local fs = sfname ~= "(no name)" and _G[sfname .. suffix]
                if fs and fs.GetText then
                    print("|cff44DDFF[ItemAffixes]|r    global[" .. sfname .. suffix .. "] text='" .. tostring(fs:GetText()) .. "'")
                end
            end
            -- Regions
            local ok, n = pcall(sf.GetNumRegions, sf)
            if ok then
                for i = 1, n do
                    local r = select(i, sf:GetRegions())
                    if r and r.GetObjectType then
                        print("|cff44DDFF[ItemAffixes]|r    region " .. i .. " type=" .. r:GetObjectType()
                            .. " text='" .. tostring(r.GetText and r:GetText() or "n/a") .. "'")
                    end
                end
            end
            -- Children
            local ok2, n2 = pcall(sf.GetNumChildren, sf)
            if ok2 then
                for i = 1, n2 do
                    local child = select(i, sf:GetChildren())
                    if child then
                        local cname = child:GetName() or ("child" .. i)
                        local ok3, n3 = pcall(child.GetNumRegions, child)
                        if ok3 then
                            for j = 1, n3 do
                                local r = select(j, child:GetRegions())
                                if r and r.GetObjectType then
                                    print("|cff44DDFF[ItemAffixes]|r    child[" .. cname .. "] region " .. j
                                        .. " type=" .. r:GetObjectType()
                                        .. " text='" .. tostring(r.GetText and r:GetText() or "n/a") .. "'")
                                end
                            end
                        end
                    end
                end
            end
        else
            print("|cff44DDFF[ItemAffixes]|r  lastStatFrame: (none yet — open character sheet first)")
        end
        return

    elseif msg == "talent" then
        -- Diagnostics: show bonus state, frame/button existence, and force-apply.
        print("|cff44DDFF[ItemAffixes]|r === Talent Affix Diagnostics ===")
        -- Bonus data
        local n = 0
        for name, bonus in pairs(AFXM.talentBonuses) do
            print("|cff44DDFF[ItemAffixes]|r  bonus: +" .. bonus .. " to " .. name)
            n = n + 1
        end
        if n == 0 then print("|cff44DDFF[ItemAffixes]|r  bonuses: (none)") end
        -- Frame existence
        for _, fname in ipairs({"TalentFrame", "PlayerTalentFrame", "TalentFrameTalentFrame"}) do
            local f = _G[fname]
            print("|cff44DDFF[ItemAffixes]|r  " .. fname .. ": "
                .. (f and ("exists shown=" .. tostring(f:IsShown())) or "NIL"))
        end
        -- PlayerTalentFrame.selectedTab
        print("|cff44DDFF[ItemAffixes]|r  selectedTab=" .. tostring(
            PlayerTalentFrame and PlayerTalentFrame.selectedTab))
        -- Button existence: PlayerTalentFrameTalent1 (new naming)
        do
            local btn = _G["PlayerTalentFrameTalent1"]
            if btn then
                local rankByName  = _G["PlayerTalentFrameTalent1Rank"]
                local rankByName2 = _G["PlayerTalentFrameTalent1RankText"]
                -- Also check regions for a "X/Y" FontString
                local rankByRegion = nil
                local ok, n = pcall(btn.GetNumRegions, btn)
                if ok then
                    for i = 1, n do
                        local r = select(i, btn:GetRegions())
                        if r and r.GetObjectType and r:GetObjectType() == "FontString" then
                            local txt = r:GetText()
                            print("|cff44DDFF[ItemAffixes]|r  btn region " .. i .. " text=" .. tostring(txt))
                        end
                    end
                end
                print("|cff44DDFF[ItemAffixes]|r  PlayerTalentFrameTalent1: exists visible="
                    .. tostring(btn:IsVisible())
                    .. " Rank=" .. tostring(rankByName ~= nil)
                    .. " RankText=" .. tostring(rankByName2 ~= nil))
            else
                print("|cff44DDFF[ItemAffixes]|r  PlayerTalentFrameTalent1: NIL")
            end
        end
        print("|cff44DDFF[ItemAffixes]|r  IsTalentDisplayActive=" .. tostring(AFXM:IsTalentDisplayActive()))
        -- Force update
        if AFXM:IsTalentDisplayActive() then
            print("|cff44DDFF[ItemAffixes]|r  Forcing update now...")
            AFXM:UpdateTalentFrame()
            AFXM:ScheduleTalentUpdate()
        else
            print("|cff44DDFF[ItemAffixes]|r  Talent buttons not visible — open the talent window (N) first.")
        end
        -- Scan PlayerTalentFrame children for talent-related buttons/frames
        if PlayerTalentFrame then
            local found = {}
            local function ScanChildren(frame, depth)
                if depth > 6 or not frame.GetNumChildren then return end
                local ok, n = pcall(frame.GetNumChildren, frame)
                if not ok then return end
                for i = 1, n do
                    local child = select(i, frame:GetChildren())
                    if child then
                        local name = child:GetName() or ""
                        if name ~= "" then
                            found[#found+1] = name
                        end
                        ScanChildren(child, depth + 1)
                    end
                end
            end
            ScanChildren(PlayerTalentFrame, 0)
            -- Only print names that contain "Talent" (case-insensitive)
            local printed = 0
            for _, n in ipairs(found) do
                if n:lower():find("talent") and printed < 30 then
                    print("|cff44DDFF[ItemAffixes]|r  child: " .. n)
                    printed = printed + 1
                end
            end
            if printed == 0 then
                -- Print all named children up to 20 so we can see what's there
                for i = 1, math.min(20, #found) do
                    print("|cff44DDFF[ItemAffixes]|r  child: " .. found[i])
                end
            end
        end
        -- Raw cache
        if cache[255] then
            for slot, data in pairs(cache[255]) do
                if data.talentTexts and #data.talentTexts > 0 then
                    print("|cff44DDFF[ItemAffixes]|r  equip slot " .. slot .. " ta texts:")
                    for _, t in ipairs(data.talentTexts) do
                        print("|cff44DDFF[ItemAffixes]|r    " .. t)
                    end
                end
            end
        end
        return
    elseif msg == "imprint" then
        print("|cff44DDFF[ItemAffixes]|r === Imprint Tooltip Diagnostics ===")
        -- 1. Check hook preconditions
        print("|cff44DDFF[ItemAffixes]|r ActionButton_OnEnter exists: " .. tostring(ActionButton_OnEnter ~= nil))
        local ab1 = _G["ActionButton1"]
        print("|cff44DDFF[ItemAffixes]|r ActionButton1 exists: " .. tostring(ab1 ~= nil))
        if ab1 then
            print("|cff44DDFF[ItemAffixes]|r ActionButton1.action = " .. tostring(ab1.action))
            print("|cff44DDFF[ItemAffixes]|r ActionButton1._affixBarHooked = " .. tostring(ab1._affixBarHooked))
        end
        -- 2. Dump imprintDescOverrides
        local n = 0
        for k in pairs(imprintDescOverrides) do n = n + 1 end
        print("|cff44DDFF[ItemAffixes]|r imprintDescOverrides entries: " .. n)
        for spellId, desc in pairs(imprintDescOverrides) do
            local name = GetSpellInfo(spellId) or "?"
            print("|cff44DDFF[ItemAffixes]|r  [" .. spellId .. "] " .. name .. " -> " .. desc)
        end
        -- 3. Dump imprintDescByName
        local m = 0
        for k in pairs(imprintDescByName) do m = m + 1 end
        print("|cff44DDFF[ItemAffixes]|r imprintDescByName entries: " .. m)
        for spellName, desc in pairs(imprintDescByName) do
            print("|cff44DDFF[ItemAffixes]|r  [" .. spellName .. "] -> " .. desc)
        end
        -- 4. Scan ALL action slots for spells and flag any with imprint descs
        print("|cff44DDFF[ItemAffixes]|r Action slot scan (all 120 slots, spells only):")
        local foundImprint = false
        for slot = 1, 120 do
            local atype, aid = GetActionInfo(slot)
            if atype == "spell" and aid then
                local sname = GetSpellInfo(aid) or "?"
                local hasDesc = imprintDescOverrides[aid] ~= nil
                if hasDesc then
                    foundImprint = true
                    print("|cff44DDFF[ItemAffixes]|r  *** slot=" .. slot .. " spellId=" .. aid
                        .. " name=" .. sname .. " <-- IMPRINT MATCH")
                elseif AFX_DEBUG then
                    print("|cff44DDFF[ItemAffixes]|r  slot=" .. slot .. " spellId=" .. aid
                        .. " name=" .. sname)
                end
            end
        end
        if not foundImprint then
            print("|cff44DDFF[ItemAffixes]|r  (no imprint spells found on any action slot)")
            print("|cff44DDFF[ItemAffixes]|r  Drag the imprint spell onto a bar then re-run.")
        end
        -- 5. Check what GetMouseFocus sees right now
        local focus = GetMouseFocus and GetMouseFocus()
        if focus then
            local fname = focus:GetName() or "(unnamed)"
            local faction = rawget(focus, "action")
            print("|cff44DDFF[ItemAffixes]|r Mouse focus: " .. fname
                .. " .action=" .. tostring(faction))
        end
        return

    end

    print("|cff44DDFF[ItemAffixes]|r v1.0  initialized=" .. tostring(initialized))
    local count = 0
    for bag, slots in pairs(cache) do
        for slot, _ in pairs(slots) do count = count + 1 end
    end
    print("|cff44DDFF[ItemAffixes]|r " .. count .. " item(s) in cache.")
    for bag, slots in pairs(cache) do
        for slot, data in pairs(slots) do
            local states = {}
            for _, s in ipairs(data.slots or {}) do
                local t = s.state
                if s.text and s.text ~= "" then t = t .. ":" .. s.text end
                states[#states + 1] = t
            end
            print(string.format("  bag=%d slot=%d  %s", bag, slot, table.concat(states, "  ")))
        end
    end
end

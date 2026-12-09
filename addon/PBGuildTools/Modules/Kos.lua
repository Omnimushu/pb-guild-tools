-- Kill on Sight: enemy-faction players the guild wants dead, with optional
-- bounties (gold, silver, copper). The first guild member to land the killing blow claims every
-- bounty on that target; the people who posted them are told who to pay
-- (gold can't be moved by an addon).
--
-- Adding: right-click an enemy player (portrait, target, nameplate menu) ->
-- "Add to KoS", the KoS tab's "Add my target", or /pbgt kos add [name].
--
-- Sharing:
--   * guild addon channel (prefix GLKoS) so online members see changes at once
--   * ns.Emit to the bot (KOS, KOSDEL, KOSKILL), which keeps the master list,
--     decides who killed first, DMs bounty posters and announces in Discord
--   * removals made in Discord come back through the live feed (BKOSX)
-- Saved in PBGuildToolsDB.kos[guild][key] = entry (key = name without spaces/hyphens, lowercase).
local _, ns = ...

local PREFIX = "GLKoS"
local SendAddon = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local RegisterPrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
ns.Try(RegisterPrefix, PREFIX)

local ALERT_EVERY = 120          -- seconds between alerts for the same player
local MAX_BOUNTY = 10000 * 10000 -- copper (10,000 gold)

local Kos = {}
ns.Kos = Kos

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------
-- "Grim Shadow", "Grim-Shadow" and "grimshadow" are the same player.
local function Key(name)
    return (tostring(name or ""):gsub("[%s%-]", ""):lower())
end

local function Guild()
    return IsInGuild() and GetGuildInfo("player") or nil
end

local function List()
    local g = Guild()
    if not g then return nil end
    ns.db.kos = ns.db.kos or {}
    ns.db.kos[g] = ns.db.kos[g] or {}
    return ns.db.kos[g]
end

function Kos.Get(name)
    local list = List()
    return list and list[Key(name)]
end

function Kos.All()
    local out = {}
    for _, e in pairs(List() or {}) do out[#out + 1] = e end
    table.sort(out, function(a, b) return (a.at or 0) > (b.at or 0) end)
    return out
end

-- Bounties are in copper; shown like the auction house (coin icons).
local function BountyTotal(e)
    local n = 0
    for _, b in ipairs(e.bounties or {}) do n = n + (tonumber(b.copper) or 0) end
    return n
end
Kos.BountyTotal = BountyTotal

local function Money(copper)
    copper = math.floor(tonumber(copper) or 0)
    if GetCoinTextureString then
        local ok, text = pcall(GetCoinTextureString, copper)
        if ok and text then return text end
    end
    return ns.FormatMoney and ns.FormatMoney(copper) or (copper .. "c")
end
Kos.Money = Money

local function MyNames()
    local mine = { [Key(ns.PlayerName())] = true }
    for key in pairs(ns.db.chars or {}) do mine[Key((key:gsub("%-[^%-]*$", "")))] = true end
    return mine
end

-- Merge one entry (from the network or Discord). Newer "at" wins for the
-- details; a kill/claim is never undone by older data.
local function Merge(e)
    local list = List()
    if not list or not e or not e.name then return end
    local k = Key(e.name)
    local cur = list[k]
    if e.deleted then
        if cur and (e.at or 0) >= (cur.at or 0) then list[k] = nil end
        return
    end
    if not cur or (e.at or 0) >= (cur.at or 0) then
        local keep = cur
        list[k] = e
        if keep then
            e.kills = math.max(e.kills or 0, keep.kills or 0)
            e.claimedBy = e.claimedBy or keep.claimedBy
            e.guid = e.guid or keep.guid
        end
    else
        cur.kills = math.max(cur.kills or 0, e.kills or 0)
        cur.claimedBy = cur.claimedBy or e.claimedBy
    end
end

---------------------------------------------------------------------------
-- Network (guild addon channel)
---------------------------------------------------------------------------
-- "KIND;k=v;..." (same encoding as everything else)
local function Decode(text)
    local parts = { strsplit(";", text) }
    local f = {}
    for i = 2, #parts do
        local k, v = parts[i]:match("^([^=]+)=(.*)$")
        if k then f[k] = v end
    end
    return parts[1], f
end

local function Broadcast(kind, fields)
    if IsInGuild() then ns.Try(SendAddon, PREFIX, ns.Encode(kind, fields), "GUILD") end
end

local function EntryFields(e)
    local b = {}
    for _, x in ipairs(e.bounties or {}) do b[#b + 1] = (x.by or "?") .. ":" .. (x.copper or 0) end
    return { n = e.name, r = e.reason, l = e.level, c = e.class, ra = e.race, by = e.by, at = e.at,
             k = e.kills, cb = e.claimedBy, b = table.concat(b, ","), id = e.guid }
end

local function EntryFromFields(f)
    local bounties = {}
    for by, copper in tostring(f.b or ""):gmatch("([^:,]+):(%d+)") do
        bounties[#bounties + 1] = { by = by, copper = tonumber(copper) }
    end
    return { name = f.n, reason = f.r ~= "" and f.r or nil, level = tonumber(f.l), class = f.c ~= "" and f.c or nil,
             race = f.ra ~= "" and f.ra or nil, by = f.by, at = tonumber(f.at) or time(), kills = tonumber(f.k) or 0,
             claimedBy = f.cb ~= "" and f.cb or nil, bounties = bounties, guid = f.id ~= "" and f.id or nil }
end

---------------------------------------------------------------------------
-- Alerts
---------------------------------------------------------------------------
local lastAlert = {}

local function Alert(text, sound)
    if RaidNotice_AddMessage and RaidWarningFrame then
        ns.Try(RaidNotice_AddMessage, RaidWarningFrame, text, ChatTypeInfo and ChatTypeInfo.RAID_WARNING or {})
    end
    ns.Print(text)
    if sound and PlaySound and SOUNDKIT and SOUNDKIT.RAID_WARNING then ns.Try(PlaySound, SOUNDKIT.RAID_WARNING) end
end

-- KoS is off in battlegrounds and arenas unless the player turns it on.
local function Active()
    local _, kind = ns.Try(IsInInstance)
    if kind == "pvp" or kind == "arena" then return ns.db.settings.kosInBattlegrounds and true or false end
    return true
end
Kos.Active = Active

local function EntryForUnit(unit)
    if not Active() or not ns.Try(UnitIsPlayer, unit) then return nil end
    local name = ns.Try(ns.UnitNameFull, unit)
    local e = name and Kos.Get(name)
    if e and not e.guid then e.guid = ns.Try(UnitGUID, unit) end
    return e
end

local function CheckUnit(unit)
    local e = EntryForUnit(unit)
    if not e then return end
    local k = Key(e.name)
    if lastAlert[k] and GetTime() - lastAlert[k] < ALERT_EVERY then return end
    lastAlert[k] = GetTime()
    local bounty = BountyTotal(e)
    Alert(string.format("|cffff3333KoS:|r %s%s%s", e.name,
        bounty > 0 and not e.claimedBy and (" |cffffd100(bounty " .. Money(bounty) .. ")|r") or "",
        e.reason and (" - " .. e.reason) or ""), ns.db.settings.kosSound ~= false)
end

---------------------------------------------------------------------------
-- Marks: a red skull over KoS players' nameplates and next to the target
-- portrait. (Our own small frames; Blizzard's frames are only anchored to.)
---------------------------------------------------------------------------
local SKULL = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_8"

local function MakeMark(parent, size)
    local m = CreateFrame("Frame", nil, parent)
    m:SetSize(size, size)
    m:SetFrameStrata("HIGH")
    m.icon = m:CreateTexture(nil, "OVERLAY")
    m.icon:SetTexture(SKULL)
    m.icon:SetVertexColor(1, 0.25, 0.25)
    m.icon:SetAllPoints()
    m.text = m:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    m.text:SetPoint("LEFT", m, "RIGHT", 2, 0)
    m:Hide()
    return m
end

local function SetMark(m, e)
    if not e then m:Hide() return end
    local b = BountyTotal(e)
    m.text:SetText("|cffff3333KoS|r" .. (b > 0 and not e.claimedBy and (" " .. Money(b)) or ""))
    m:Show()
end

local plateMarks = {}               -- [nameplate frame] = mark
local function UpdatePlate(unit)
    if not (C_NamePlate and C_NamePlate.GetNamePlateForUnit) then return end
    local plate = ns.Try(C_NamePlate.GetNamePlateForUnit, unit)
    if not plate then return end
    local e = EntryForUnit(unit)
    local m = plateMarks[plate]
    if not m and e then
        local ok, made = pcall(MakeMark, plate, 22)
        if not ok then return end
        m = made
        m:SetPoint("BOTTOM", plate, "TOP", -14, 2)
        plateMarks[plate] = m
    end
    if m then SetMark(m, e) end
end

local function HidePlate(unit)
    local plate = C_NamePlate and ns.Try(C_NamePlate.GetNamePlateForUnit, unit)
    if plate and plateMarks[plate] then plateMarks[plate]:Hide() end
end

local targetMark
local function UpdateTarget()
    local anchor = _G.TargetFramePortrait or _G.TargetFrame
    if not anchor then return end
    if not targetMark then
        targetMark = MakeMark(UIParent, 26)
        targetMark:SetPoint("BOTTOM", anchor, "TOP", -10, -6)
    end
    SetMark(targetMark, EntryForUnit("target"))
end

-- Enemy nameplates are off by default (V shows them); without them there's
-- nothing above the head to put our skull on.
local function EnemyPlatesOn()
    local v = GetCVar and ns.Try(GetCVar, "nameplateShowEnemies")
    return v == nil or v == "1"
end
Kos.EnemyPlatesOn = EnemyPlatesOn

function Kos.ShowEnemyPlates()
    if InCombatLockdown and InCombatLockdown() then ns.Print("can't change nameplates in combat.") return end
    if SetCVar then ns.Try(SetCVar, "nameplateShowEnemies", "1") end
    ns.Print("enemy nameplates on: KoS players now get a skull above their head (V turns them off).")
    if ns.UI then ns.UI.Refresh("kos") end
end

local platesHinted = false
local function HintPlates()
    if platesHinted or EnemyPlatesOn() then return end
    platesHinted = true
    ns.Print("tip: press |cffffd100V|r to show enemy nameplates, then every KoS player in view gets a red skull "
        .. "above their head (or use the button in " .. ns.SLASH[1] .. " kos).")
end

-- The game's own skull raid marker over a KoS player you target: shows in the
-- world without nameplates, and your party sees it too. Not in raids (the
-- raid leader's marks matter there) and never over someone else's mark.
local function RaidMark(unit)
    if not ns.db.settings.kosRaidMark or not SetRaidTarget or not GetRaidTargetIndex then return end
    if IsInRaid and IsInRaid() then return end
    if ns.Try(GetRaidTargetIndex, unit) then return end
    ns.Try(SetRaidTarget, unit, 8)
end

-- Redraw every mark (list changed, entered/left a battleground).
local function UpdateAllMarks()
    for plate, m in pairs(plateMarks) do m:Hide() end
    for i = 1, 40 do
        local unit = "nameplate" .. i
        if ns.Try(UnitExists, unit) then UpdatePlate(unit) end
    end
    UpdateTarget()
end
Kos.UpdateAllMarks = UpdateAllMarks

ns.On("PLAYER_TARGET_CHANGED", function()
    CheckUnit("target")
    UpdateTarget()
    if EntryForUnit("target") then
        RaidMark("target")
        HintPlates()
    end
end)
ns.On("UPDATE_MOUSEOVER_UNIT", function()
    CheckUnit("mouseover")
    if EntryForUnit("mouseover") then HintPlates() end
end)
ns.On("NAME_PLATE_UNIT_ADDED", function(_, unit)
    CheckUnit(unit)
    UpdatePlate(unit)
end)
ns.On("NAME_PLATE_UNIT_REMOVED", function(_, unit) HidePlate(unit) end)
ns.On("ZONE_CHANGED_NEW_AREA", function() UpdateAllMarks() end)

-- Tooltip line for KoS players.
local function OnTooltip(tooltip)
    local _, unit = tooltip:GetUnit()
    if not unit or not Active() or not ns.Try(UnitIsPlayer, unit) then return end
    local e = Kos.Get(ns.Try(ns.UnitNameFull, unit) or "")
    if not e then return end
    local bounty = BountyTotal(e)
    tooltip:AddLine(string.format("KoS%s%s", e.reason and (": " .. e.reason) or "",
        bounty > 0 and (e.claimedBy and "  (bounty claimed)" or ("  - bounty " .. Money(bounty))) or ""),
        1, 0.2, 0.2)
end
if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, function(tt) pcall(OnTooltip, tt) end)
elseif GameTooltip and GameTooltip.HookScript then
    GameTooltip:HookScript("OnTooltipSetUnit", function(tt) pcall(OnTooltip, tt) end)
end

---------------------------------------------------------------------------
-- Adding, removing, bounties
---------------------------------------------------------------------------
local function Changed()
    if ns.UI then ns.UI.Refresh("kos") end
    if Kos.UpdateAllMarks then pcall(Kos.UpdateAllMarks) end
end

local function IsEnemyPlayer(unit)
    if not unit or not ns.Try(UnitIsPlayer, unit) then return false end
    local theirs, mine = ns.Try(UnitFactionGroup, unit), ns.Try(UnitFactionGroup, "player")
    return theirs and mine and theirs ~= mine
end
Kos.IsEnemyPlayer = IsEnemyPlayer

-- Your own characters and guildmates can never go on the list (for names
-- typed by hand, where the game can't tell us their faction).
local function IsFriendlyName(name)
    local k = Key(name)
    if MyNames()[k] then return true end
    for i = 1, (ns.Try(GetNumGuildMembers) or 0) do
        local member = ns.NormalizeName((ns.Try(GetGuildRosterInfo, i)))
        if member and Key(member) == k then return true end
    end
    return false
end

-- Why name/unit can't be added, or nil if they can. Players already on the
-- list can always get another bounty.
local function CantAdd(name, unit)
    if Kos.Get(name) then return nil end
    if unit and ns.Try(UnitIsPlayer, unit) and not IsEnemyPlayer(unit) then
        return name .. " isn't from the enemy faction."
    end
    if IsFriendlyName(name) then return name .. " is in your guild or one of your characters." end
end

-- copper: bounty to add (0 for none). unit: optional, to read level/class/race/GUID from.
function Kos.Add(name, reason, copper, unit)
    name = ns.NormalizeName(name)
    if not name or name == "" then return false end
    if not Guild() then
        ns.Print("you need to be in a guild to use the KoS list.")
        return false
    end
    local why = CantAdd(name, unit)
    if why then
        ns.Print(why .. " Only enemy players go on the KoS list.")
        return false
    end
    local amount = math.max(0, math.min(MAX_BOUNTY, math.floor(tonumber(copper) or 0)))   -- copper
    reason = reason and reason:gsub("[|;=%^~]", " "):sub(1, 80) or nil
    if reason == "" then reason = nil end
    local e = Kos.Get(name)
    local isNew = not e
    if isNew then
        e = { name = name, by = ns.PlayerName(), kills = 0, bounties = {} }
        if unit then
            e.level = ns.Try(UnitLevel, unit)
            local _, class = ns.Try(UnitClass, unit)
            local _, race = ns.Try(UnitRace, unit)
            e.class, e.race, e.guid = class, race, ns.Try(UnitGUID, unit)
        end
    end
    e.reason = reason or e.reason
    e.at = time()
    if amount > 0 then
        if e.claimedBy then
            e.claimedBy = nil                -- a new bounty reopens a claimed target
        end
        local me = ns.PlayerName()
        local found
        for _, b in ipairs(e.bounties) do if b.by == me then b.copper = b.copper + amount found = true end end
        if not found then e.bounties[#e.bounties + 1] = { by = me, copper = amount } end
    end
    List()[Key(name)] = e
    Broadcast("ADD", EntryFields(e))
    ns.Emit("KOS", { n = e.name, r = reason, cp = amount > 0 and amount or nil, l = e.level, c = e.class, ra = e.race })
    ns.Print(string.format("%s %s the KoS list%s.", e.name, isNew and "added to" or "updated on",
        amount > 0 and (" with a " .. Money(amount) .. " bounty from you") or ""))
    Changed()
    return true
end

function Kos.Remove(name)
    local e = Kos.Get(name)
    if not e then return false end
    local mine = MyNames()[Key(e.by or "")]
    if not mine and not (ns.CanChangeDkp and ns.CanChangeDkp()) then
        ns.Print("only " .. (e.by or "whoever added them") .. " or an officer can remove " .. e.name .. ".")
        return false
    end
    List()[Key(name)] = nil
    Broadcast("DEL", { n = e.name, at = time() })
    ns.Emit("KOSDEL", { n = e.name })
    ns.Print(e.name .. " removed from the KoS list.")
    Changed()
    return true
end

---------------------------------------------------------------------------
-- Kills
---------------------------------------------------------------------------
local function TellPosters(e, killer, gold)
    local mine = MyNames()
    for _, b in ipairs(e.bounties or {}) do
        if mine[Key(b.by)] and Key(b.by) ~= Key(killer) then       -- not "pay yourself"
            Alert(string.format("|cffffd100Bounty:|r %s killed %s. Pay them %s (your bounty).", killer, e.name,
                Money(b.copper)), true)
        end
    end
end

-- A guild member (maybe us) killed a KoS target.
local function OnKill(name, killer)
    local e = Kos.Get(name)
    if not e then return end
    e.kills = (e.kills or 0) + 1
    local bounty = BountyTotal(e)
    if bounty > 0 and not e.claimedBy then
        e.claimedBy = killer
        TellPosters(e, killer, bounty)
        ns.Print(string.format("%s killed KoS target %s and claims the %s bounty!", killer, e.name, Money(bounty)))
    else
        ns.Print(string.format("%s killed KoS target %s (kill #%d).", killer, e.name, e.kills))
    end
    Changed()
end

local function ReportKill(victim)
    local e = Kos.Get(victim)
    if not e or not Active() then return end         -- battleground kills don't count
    local me = ns.PlayerName()
    Broadcast("KILL", { n = e.name, by = me, at = time() })
    ns.Emit("KOSKILL", { n = e.name, z = GetRealZoneText and GetRealZoneText() or nil })
    OnKill(e.name, me)
end

-- Our own killing blows (each killer's addon reports its own).
local function OnCombatLog()
    local _, sub, _, srcGUID, _, _, _, dstGUID, dstName = CombatLogGetCurrentEventInfo()
    if sub ~= "PARTY_KILL" or srcGUID ~= UnitGUID("player") then return end
    for _, e in pairs(List() or {}) do
        if (e.guid and e.guid == dstGUID) then return ReportKill(e.name) end
    end
    if dstName and Kos.Get(ns.NormalizeName(dstName)) then ReportKill(ns.NormalizeName(dstName)) end
end
local haveCombatLog = CombatLogGetCurrentEventInfo and ns.On("COMBAT_LOG_EVENT_UNFILTERED", function()
    pcall(OnCombatLog)             -- quietly: combat log values can be protected on this client
end)
-- Fallback: "X dies, honorable kill" (you were involved, not necessarily the killing blow).
if not haveCombatLog then
    ns.On("CHAT_MSG_COMBAT_HONOR_GAIN", function(_, msg)
        local ok, victim = pcall(string.match, msg, "^(.-) dies")
        if ok and victim and Kos.Get(victim) then ReportKill(victim) end
    end)
end

---------------------------------------------------------------------------
-- Receiving
---------------------------------------------------------------------------
-- Taken off the list in Discord (/kos remove), from the bot's data lines.
function Kos.ApplyRemoved(name)
    if not name or name == "" or not Kos.Get(name) then return end
    Merge({ name = name, deleted = true, at = time() })
    Changed()
end

local requested, answerTimer = false, nil

ns.On("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or channel ~= "GUILD" or type(text) ~= "string" then return end
    local from = ns.NormalizeName(Ambiguate and Ambiguate(sender, "none") or sender)
    if from == ns.PlayerName() then return end
    local kind, f = Decode(text)
    if kind == "ADD" or kind == "ENTRY" then
        Merge(EntryFromFields(f))
        if kind == "ADD" then ns.Print(string.format("%s added %s to the KoS list%s.", f.by or from, f.n or "?",
            (f.b or "") ~= "" and " (bounty)" or "")) end
        Changed()
    elseif kind == "DEL" then
        Merge({ name = f.n, deleted = true, at = tonumber(f.at) or time() })
        Changed()
    elseif kind == "KILL" then
        OnKill(f.n, f.by or from)
    elseif kind == "REQ" then
        -- someone just logged in: one random member answers with the list
        if answerTimer or not next(List() or {}) then return end
        answerTimer = true
        C_Timer.After(2 + math.random() * 8, function()
            if answerTimer == true then
                for _, e in pairs(List() or {}) do Broadcast("ENTRY", EntryFields(e)) end
            end
            answerTimer = nil
        end)
    end
    if kind == "ENTRY" then answerTimer = false end      -- someone else is answering
end)

-- At login: ask online members for anything added while we were away.
ns.On("PLAYER_ENTERING_WORLD", function()
    if requested then return end
    requested = true
    C_Timer.After(6, function() Broadcast("REQ", { at = time() }) end)
end)

---------------------------------------------------------------------------
-- Add dialog
---------------------------------------------------------------------------
local dialog
function Kos.ShowAdd(name, unit)
    name = name or (ns.Try(UnitIsPlayer, "target") and ns.UnitNameFull("target"))
    if not name then
        ns.Print("target an enemy player first (or " .. ns.SLASH[1] .. " kos add <name>).")
        return
    end
    if unit == nil and name == (ns.Try(UnitIsPlayer, "target") and ns.UnitNameFull("target")) then unit = "target" end
    local why = CantAdd(ns.NormalizeName(name), unit)
    if why then
        ns.Print(why .. " Only enemy players go on the KoS list.")
        return
    end
    if not dialog then
        local UI = ns.UI
        dialog = UI.Window("PBGuildToolsKosAdd", 330, 190, "Add to Kill on Sight")
        dialog:SetFrameStrata("DIALOG")
        dialog.who = UI.Label(dialog, "", "GameFontHighlightLarge")
        dialog.who:SetPoint("TOP", 0, -32)
        dialog.who:SetJustifyH("CENTER")
        dialog.reason = UI.EditBox(dialog, 280, false, 80)
        dialog.reason:SetPoint("TOPLEFT", 24, -78)
        UI.Label(dialog, "Reason (optional)"):SetPoint("BOTTOMLEFT", dialog.reason, "TOPLEFT", -4, 2)
        -- bounty: gold / silver / copper, like posting an auction
        dialog.coins = {}
        local x = 24
        for _, c in ipairs({ { "gold", 6, "Interface\\MoneyFrame\\UI-GoldIcon" },
                             { "silver", 2, "Interface\\MoneyFrame\\UI-SilverIcon" },
                             { "copper", 2, "Interface\\MoneyFrame\\UI-CopperIcon" } }) do
            local box = UI.EditBox(dialog, c[1] == "gold" and 56 or 30, true, c[2])
            box:SetPoint("TOPLEFT", x, -120)
            local icon = dialog:CreateTexture(nil, "ARTWORK")
            icon:SetTexture(c[3])
            icon:SetSize(13, 13)
            icon:SetPoint("LEFT", box, "RIGHT", 2, 0)
            dialog.coins[c[1]] = box
            x = x + (c[1] == "gold" and 56 or 30) + 26
        end
        UI.Label(dialog, "Bounty (optional)"):SetPoint("BOTTOMLEFT", dialog.coins.gold, "TOPLEFT", -4, 2)
        UI.Label(dialog, "you pay it to the first guild\nmember who kills them", "GameFontDisableSmall")
            :SetPoint("TOPLEFT", x - 4, -114)
        local ok = UI.Button(dialog, "Add", 100)
        ok:SetPoint("BOTTOMRIGHT", -114, 14)
        ok:SetScript("OnClick", function()
            local c = dialog.coins
            local copper = (tonumber(c.gold:GetText()) or 0) * 10000 + math.min(99, tonumber(c.silver:GetText()) or 0) * 100
                + math.min(99, tonumber(c.copper:GetText()) or 0)
            if Kos.Add(dialog.name, dialog.reason:GetText(), copper, dialog.unit) then dialog:Hide() end
        end)
        local cancel = UI.Button(dialog, "Cancel", 90)
        cancel:SetPoint("BOTTOMRIGHT", -18, 14)
        cancel:SetScript("OnClick", function() dialog:Hide() end)
    end
    dialog.name, dialog.unit = ns.NormalizeName(name), unit
    local e = Kos.Get(name)
    dialog.who:SetText("|cffff3333" .. dialog.name .. "|r")
    dialog.reason:SetText(e and e.reason or "")
    for _, box in pairs(dialog.coins) do box:SetText("") end
    dialog:Show()
    dialog:Raise()
    if dialog.reason.SetFocus then dialog.reason:SetFocus() end
end

-- Right-click menus on enemy players.

ns.OnReady(function()
    if not (Menu and Menu.ModifyMenu) then return end
    local function add(_, root, context)
        local unit = context and context.unit
        if not IsEnemyPlayer(unit) or not Guild() then return end
        local name = ns.Try(ns.UnitNameFull, unit)
        if not name then return end
        root:CreateDivider()
        root:CreateTitle(ns.NAME)
        root:CreateButton(Kos.Get(name) and "KoS: add a bounty" or "Add to KoS", function() Kos.ShowAdd(name, unit) end)
    end
    for _, tag in ipairs({ "MENU_UNIT_ENEMY_PLAYER", "MENU_UNIT_TARGET", "MENU_UNIT_FOCUS", "MENU_UNIT_PLAYER" }) do
        pcall(Menu.ModifyMenu, tag, add)
    end
end)

---------------------------------------------------------------------------
-- KoS tab
---------------------------------------------------------------------------
local selectedKey

ns.UI.AddTab("kos", "KoS", 50, function(p)
    local UI = ns.UI
    p.info = UI.Label(p, "", "GameFontHighlightSmall")
    p.info:SetPoint("TOPLEFT", 18, -6)
    p.info:SetWidth(UI.CW - 40)
    UI.Columns(p, { { "Name", 18 }, { "Lvl", 198 }, { "Bounty", 235 }, { "Kills", 320 }, { "Reason / status", 360 } }, -26)
    p.list = UI.List(p, {
        rows = 20, rowHeight = 20, top = -42,
        build = function(row)
            row.sel = row:CreateTexture(nil, "BACKGROUND")
            row.sel:SetAllPoints()
            row.sel:SetColorTexture(1, 0.2, 0.2, 0.18)
            row.name = UI.Label(row, "", "GameFontHighlightSmall")
            row.name:SetPoint("LEFT", 4, 0)
            row.name:SetWidth(178)
            row.level = UI.Label(row, "", "GameFontHighlightSmall")
            row.level:SetPoint("LEFT", 184, 0)
            row.bounty = UI.Label(row, "", "GameFontHighlightSmall")
            row.bounty:SetPoint("LEFT", 221, 0)
            row.kills = UI.Label(row, "", "GameFontHighlightSmall")
            row.kills:SetPoint("LEFT", 312, 0)
            row.reason = UI.Label(row, "", "GameFontDisableSmall")
            row.reason:SetPoint("LEFT", 346, 0)
            row.reason:SetWidth(185)
            row:SetScript("OnClick", function(self)
                selectedKey = self.item and Key(self.item.name)
                UI.Refresh("kos")
            end)
        end,
        update = function(row, e)
            row.sel:SetShown(selectedKey == Key(e.name))
            row.name:SetText(e.name)
            row.name:SetTextColor(ns.UI.ClassColor(e.class))
            row.level:SetText(e.level and e.level > 0 and e.level or "??")
            local b = BountyTotal(e)
            row.bounty:SetText(b > 0 and (e.claimedBy and "|cff808080claimed|r" or Money(b)) or "-")
            row.kills:SetText(e.kills or 0)
            row.reason:SetText(e.claimedBy and ("claimed by " .. e.claimedBy) or (e.reason or ("added by " .. (e.by or "?"))))
        end,
    })
    local addTarget = UI.Button(p, "Add my target", 120)
    addTarget:SetPoint("BOTTOMLEFT", 14, 12)
    addTarget:SetScript("OnClick", function() Kos.ShowAdd() end)
    local bounty = UI.Button(p, "Add bounty", 110)
    bounty:SetPoint("LEFT", addTarget, "RIGHT", 6, 0)
    bounty:SetScript("OnClick", function()
        local e = selectedKey and (List() or {})[selectedKey]
        if e then Kos.ShowAdd(e.name) else ns.Print("click someone in the list first.") end
    end)
    local remove = UI.Button(p, "Remove", 90)
    remove:SetPoint("LEFT", bounty, "RIGHT", 6, 0)
    remove:SetScript("OnClick", function()
        local e = selectedKey and (List() or {})[selectedKey]
        if e then Kos.Remove(e.name) else ns.Print("click someone in the list first.") end
    end)
    p.plates = UI.Button(p, "Show skulls over heads", 170)
    p.plates:SetPoint("BOTTOMRIGHT", -14, 12)
    p.plates:SetScript("OnClick", function() Kos.ShowEnemyPlates() end)
end, function(p)
    p.plates:SetShown(not EnemyPlatesOn())
    local all = Kos.All()
    local open = 0
    for _, e in ipairs(all) do if BountyTotal(e) > 0 and not e.claimedBy then open = open + 1 end end
    p.info:SetText(Guild() and string.format("%d on the list, %d open bounties.  Right-click an enemy player to add them.",
        #all, open) or "Join a guild to use the KoS list.")
    p.list:SetItems(all)
end)

-- Badge: open bounties.
ns.UI.SetBadge("kos", function()
    local n = 0
    for _, e in ipairs(Kos.All()) do if BountyTotal(e) > 0 and not e.claimedBy then n = n + 1 end end
    return n
end)

---------------------------------------------------------------------------
-- /pbgt kos
---------------------------------------------------------------------------
ns.Command("kos", "[add [name] | remove <name> | plates | debug] - Kill on Sight list and bounties", function(arg)
    local sub, rest = (arg or ""):match("^(%S*)%s*(.-)$")
    sub = (sub or ""):lower()
    if sub == "add" then
        Kos.ShowAdd(rest ~= "" and rest or nil)
    elseif sub == "remove" and rest ~= "" then
        Kos.Remove(rest)
    elseif sub == "plates" then
        Kos.ShowEnemyPlates()
    elseif sub == "debug" then
        local marks, shown = 0, 0
        for _, m in pairs(plateMarks) do marks = marks + 1; if m:IsShown() then shown = shown + 1 end end
        local plates = 0
        for i = 1, 40 do if ns.Try(UnitExists, "nameplate" .. i) then plates = plates + 1 end end
        ns.Print(string.format("KoS marks: enemy nameplates %s, nameplate API %s, %d nameplates in view, "
            .. "%d skulls made (%d showing), raid skull on target %s, active here %s.",
            EnemyPlatesOn() and "on" or "|cffff5555off (press V)|r",
            (C_NamePlate and C_NamePlate.GetNamePlateForUnit) and "yes" or "|cffff5555missing|r",
            plates, marks, shown, ns.db.settings.kosRaidMark and "on" or "off", Active() and "yes" or "no (battleground)"))
        local e = EntryForUnit("target")
        if ns.Try(UnitExists, "target") then
            ns.Print("your target " .. tostring(ns.Try(ns.UnitNameFull, "target")) .. (e and " IS on the KoS list." or " is not on the KoS list."))
        end
    else
        ns.UI.Show("kos")
    end
end)

-- MOTD: a message of the day officers set with /pbgt motd set <text>.
--
-- Shared with the guild's addons (GuildSync.lua) and sent to the bot, which
-- posts it in Discord. ns.Incoming("motd") = { text, at, by }. A new one is shown
-- once (at login or when it arrives); /pbgt motd shows it any time, and officers
-- who can edit the in-game guild MOTD can copy it there with /pbgt motd apply.
local _, ns = ...

local function Motd()
    local m = ns.Incoming("motd")
    if type(m) == "table" and type(m.text) == "string" and m.text ~= "" then return m end
end

local function ShowMotd(m)
    ns.Print("|cffffd100Message of the day:|r " .. m.text
        .. (m.by and m.by ~= "" and ("  |cff999999- " .. m.by .. "|r") or ""))
end

-- Show the MOTD if it's one we haven't seen (at login, and when a new one arrives).
function ns.CheckMotd()
    local m = Motd()
    if not m or (tonumber(m.at) or 0) <= (ns.db.motdSeenAt or 0) then return end
    ns.db.motdSeenAt = tonumber(m.at) or 0
    ShowMotd(m)
    if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo and ChatTypeInfo.RAID_WARNING then
        ns.Try(RaidNotice_AddMessage, RaidWarningFrame, m.text, ChatTypeInfo.RAID_WARNING)
    end
end

local shown = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if shown then return end
    shown = true
    C_Timer.After(6, ns.CheckMotd)
end)

local function CanEdit()
    return CanEditMOTD and ns.Try(CanEditMOTD) or false
end

local function SetGuildMotd(text)
    if C_GuildInfo and C_GuildInfo.SetMOTD then
        return ns.Try(C_GuildInfo.SetMOTD, text) ~= false
    elseif GuildSetMOTD then
        ns.Try(GuildSetMOTD, text)
        return true
    end
    return false
end

ns.Command("motd", "[set <text>|clear|apply] - the guild's message of the day (officers set it; apply copies it to the game's guild MOTD)", function(arg)
    local word, rest = (arg or ""):match("^(%S*)%s*(.-)%s*$")
    word = (word or ""):lower()
    if word == "set" or word == "clear" then
        if not ns.CanChangeDkp() then ns.Print(ns.NotOfficerText("set the message of the day")) return end
        local text = word == "set" and rest:gsub("|", "/"):sub(1, 200) or ""
        if word == "set" and text == "" then ns.Print("usage: " .. ns.SLASH[1] .. " motd set <text>") return end
        ns.db.motdSeenAt = time() + 5
        ns.Feed.SetMotd(text)
        ns.Emit("MO", { t = text }, "mo")
        ns.Print(text ~= "" and "message of the day set for the guild." or "message of the day cleared.")
        return
    end
    local m = Motd()
    if not m then
        ns.Print("no message of the day. Officers set one with " .. ns.SLASH[1] .. " motd set <text>.")
        return
    end
    ShowMotd(m)
    if word == "apply" then
        if not CanEdit() then
            ns.Print("you can't edit the guild message of the day.")
        elseif SetGuildMotd(m.text:sub(1, 255)) then
            ns.Print("guild message of the day updated.")
        else
            ns.Print("couldn't set the guild message of the day on this client.")
        end
    end
end)

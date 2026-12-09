-- DiscordFeed: data from the guild's Discord, without any app.
--
-- The bot posts "[GL1]B..." lines in the Discord channel linked to the guild's
-- "Guild Discord" chat; Blizzard copies them into the game. We read them here,
-- save the data (so it's there next login) and hide the lines (Comm.lua's
-- chat filter). See bot/app/gamefeed.py for the message list.
--
-- At login we ask the bot for anything newer than what we have (SYNC v=...).
-- Saved in PBGuildToolsDB.feed[guild] = { v, at, events = {[id] = ev}, dkp = {rows}, motd, lootRank }.
local _, ns = ...

local TAG = "[GL1]"
local PENDING_GRACE = 5         -- DKP changes sent less than 5 s ago may not be in Discord's numbers yet

local Feed = {}
ns.Feed = Feed

---------------------------------------------------------------------------
-- Saved data
---------------------------------------------------------------------------
local function Store()
    local g = IsInGuild() and GetGuildInfo("player")
    if not g then return nil end
    ns.db.feed = ns.db.feed or {}
    local s = ns.db.feed[g] or { v = 0, at = 0 }
    s.events = s.events or {}
    s.dkp = s.dkp or {}
    ns.db.feed[g] = s
    return s
end
Feed.Store = Store

-- My characters' names, lowercase (to find my own signups in the name lists).
local function MyNames()
    local mine = { [ns.PlayerName():lower()] = true }
    for key in pairs(ns.db.chars or {}) do
        local name = key:match("^(.*)%-[^%-]*$") or key
        mine[name:lower()] = true
    end
    return mine
end

local function Has(list, mine)
    for _, n in ipairs(list or {}) do if mine[n:lower()] then return true end end
end

-- Same shape the old app file had (ns.Incoming in Core.lua reads this first).
function Feed.Data()
    local s = Store()
    if not s or (s.v or 0) == 0 then return nil end
    local mine, events = MyNames(), {}
    for _, ev in pairs(s.events) do
        local copy = {}
        for k, v in pairs(ev) do copy[k] = v end
        copy.me = Has(ev.yes, mine) and "yes" or Has(ev.maybe, mine) and "maybe" or Has(ev.noNames, mine) and "no" or ""
        copy.no = #(ev.noNames or {})
        events[#events + 1] = copy
    end
    return { events = events, dkp = s.dkp, motd = s.motd, lootRank = s.lootRank, app = { seen = s.at } }
end

---------------------------------------------------------------------------
-- Reading the lines
---------------------------------------------------------------------------
local function Decode(payload)
    local kind, rest = payload:match("^(%w+);?(.*)$")
    if not kind then return nil end
    local f = {}
    for part in (rest .. ";"):gmatch("([^;]*);") do
        local k, v = part:match("^([^=]+)=(.*)$")
        if k then f[k] = v end
    end
    return kind, f
end

local function Split(text, sep)
    local out = {}
    for item in ((text or "") .. sep):gmatch("([^" .. sep .. "]*)" .. sep) do
        if item ~= "" then out[#out + 1] = item end
    end
    return out
end

local function DkpRows(d)
    local rows = {}
    for _, e in ipairs(Split(d, "~")) do
        local name, dkp, chars = e:match("^([^%^]*)%^([^%^]*)%^?(.*)$")
        if name and name ~= "" then
            rows[#rows + 1] = { name = name, dkp = tonumber(dkp) or 0, chars = Split(chars, ",") }
        end
    end
    return rows
end

-- Our own DKP changes are now in Discord's numbers: stop adding them on top.
local function PrunePending()
    local list = ns.db.dkpPending
    if not list then return end
    for i = #list, 1, -1 do
        if (list[i].at or 0) < time() - PENDING_GRACE then table.remove(list, i) end
    end
end

local ROLE_CODES = { t = "tank", h = "healer", d = "dps" }

local HANDLERS = {
    BEV = function(s, f)
        local id = tonumber(f.id)
        if not id then return end
        local roles = {}
        for _, e in ipairs(Split(f.r, "~")) do
            local name, r = e:match("^(.*)%^(%a)$")
            if name then roles[name] = ROLE_CODES[r] end
        end
        s.events[id] = { id = id, title = f.t, at = tonumber(f.at) or 0, desc = f.d or "",
                         yes = Split(f.y, "~"), maybe = Split(f.m, "~"), noNames = Split(f.no, "~"),
                         kind = f.k == "raid" and "raid" or "event", size = tonumber(f.sz) or 0,
                         team = f.tm ~= "" and f.tm or nil, cal = f.cal == "1", by = f.by, nonce = f.n,
                         roles = roles, accepted = Split(f.a, "~"), bench = Split(f.b, "~") }
        return "events"
    end,
    BEVX = function(s, f)
        local id = tonumber(f.id)
        if id then s.events[id] = nil end
        return "events"
    end,
    BDKS = function(s, f)
        s.dkp = DkpRows(f.d)
        PrunePending()
        return "dkp"
    end,
    BDKU = function(s, f)
        for _, row in ipairs(DkpRows(f.d)) do
            local found = false
            for i, old in ipairs(s.dkp) do
                if old.name:lower() == row.name:lower() then s.dkp[i] = row found = true break end
            end
            if not found then s.dkp[#s.dkp + 1] = row end
        end
        PrunePending()
        return "dkp"
    end,
    BMOTD = function(s, f)
        s.motd = (f.t and f.t ~= "") and { text = f.t, at = tonumber(f.at) or 0, by = f.by or "" } or nil
        return "motd"
    end,
    BLR = function(s, f)
        s.lootRank = tonumber(f.r) or s.lootRank
    end,
    BKOSX = function(s, f)
        if ns.Kos and ns.Kos.ApplyRemoved then ns.Kos.ApplyRemoved(f.n) end
    end,
    BSNAP = function(s, f)
        s.lootRank = tonumber(f.lr) or s.lootRank
        local keep = {}
        for _, id in ipairs(Split(f.ev, ",")) do keep[tonumber(id) or 0] = true end
        for id in pairs(s.events) do if not keep[id] then s.events[id] = nil end end
        -- A new data id means the bot's data started empty: send ours again.
        if f.d and f.d ~= "" and f.d ~= s.dataId then
            s.dataId = f.d
            C_Timer.After(3, ns.ResendAll)
        end
        return "events"
    end,
}

local function Apply(payload)
    local kind, f = Decode(payload)
    local handler = kind and HANDLERS[kind]
    local s = handler and Store()
    if not s then return end
    local what = handler(s, f)
    s.v = math.max(s.v or 0, tonumber(f.v) or 0)
    s.at = time()
    Feed.lastAt, Feed.count = time(), (Feed.count or 0) + 1
    if ns.UI then
        if what == "events" then ns.UI.Refresh("events") end
        if what == "dkp" then ns.UI.Refresh("dkp") end
        ns.UI.UpdateBadges()
    end
    if what == "motd" and ns.CheckMotd then ns.CheckMotd() end
end
Feed.Apply = Apply

local parts = {}                -- split messages: [id] = { n = total, [i] = piece }

function Feed.OnLine(text)
    if type(text) ~= "string" or text:sub(1, #TAG) ~= TAG then return end
    local body = text:sub(#TAG + 1)
    local first = body:sub(1, 1)
    if first == ">" then
        local id, i, n, piece = body:match("^>(%w+)/(%d+)/(%d+)>(.*)$")
        i, n = tonumber(i), tonumber(n)
        if not id or not i or not n then return end
        local p = parts[id] or { n = n }
        parts[id] = p
        p[i] = piece
        for k = 1, n do if not p[k] then return end end
        parts[id] = nil
        Apply(table.concat(p, "", 1, n))
    elseif first == "B" then
        Apply(body)
    end
end

-- Forever delivers the Guild Discord channel as CHAT_MSG_GUILD_DISCORD (seen
-- 2026-12-09); other clients use CHAT_MSG_COMMUNITIES_CHANNEL. If a client
-- fires both for one line, the second is skipped.
local lastText, lastAt = nil, 0
local function OnChat(_, text)
    if issecretvalue and issecretvalue(text) then return end
    if type(text) ~= "string" then return end
    if text == lastText and GetTime() - lastAt < 1 then return end
    lastText, lastAt = text, GetTime()
    Feed.OnLine(text)
end
ns.On("CHAT_MSG_GUILD_DISCORD", OnChat)
ns.On("CHAT_MSG_COMMUNITIES_CHANNEL", OnChat)

---------------------------------------------------------------------------
-- Catch up at login
---------------------------------------------------------------------------
local asked = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if asked then return end
    asked = true
    C_Timer.After(12, function()
        local s = Store()
        -- Queued like any update: it waits if the Guild Discord channel isn't loaded yet.
        if s then ns.Emit("SYNC", { v = s.v or 0 }, "sync") end
    end)
end)

ns.Command("feed", "- data from Discord: what this character has and when it last updated", function()
    local s = Store()
    if not s then ns.Print("you're not in a guild.") return end
    local n = 0
    for _ in pairs(s.events) do n = n + 1 end
    ns.Print(string.format("Discord data v%d, last update %s: %d events, %d DKP standings, MOTD %s, officer ranks 0-%s.",
        s.v or 0, (s.at or 0) > 0 and date("%a %H:%M", s.at) or "never", n, #s.dkp,
        s.motd and "set" or "none", tostring(s.lootRank or "?")))
    if not (ns.DiscordStream and ns.DiscordStream()) then
        ns.Print("no Guild Discord channel, so nothing arrives. An officer turns it on in Guild Settings -> Discord.")
    end
end)

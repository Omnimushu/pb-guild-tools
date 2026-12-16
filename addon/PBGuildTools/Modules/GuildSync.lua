-- GuildSync: events, signups, raid rosters, DKP, the message of the day and the
-- officer rank, shared between guild members' addons. The game is the source;
-- Discord only shows what the addons send it (Discord can't write into the game).
--
-- Guild addon channel, prefix GLSync. Lists are "a^b^c" entries joined by "~".
--   E  id u t at k sz tm cal by d x    an event (x=1: cancelled). Newest u wins.
--   S  e d=name^st^role^u~...          signups (st yes|maybe|no)
--   R  e d=name^st^u^by~...            raid roster (st in|out|"") - officers
--   D  d=id^t^amount^by^reason^name,name~...   DKP ledger entries - officers
--   M  at by t                         message of the day - officers
--   L  at by r                         highest officer rank index - Guild Master
--   Q  h n lt                          "I just logged in": digest, ledger count, newest ledger time
-- Answers to Q carry a=1. One random member answers; the others stop when they
-- see someone else's answer. Officer checks use the guild roster ("by" must be
-- an officer; a live message's sender must be "by").
--
-- Saved in PBGuildToolsDB.feed[guild] = { v, at, events = {[id] = ev}, ledger = {[id] = entry},
--   dkp = {rows}, motd, lootRank, lootRankAt }.
local _, ns = ...

local PREFIX = "GLSync"
local SendAddon = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local RegisterPrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
ns.Try(RegisterPrefix, PREFIX)

local KEEP_EVENTS = 3 * 86400      -- events this long past are dropped
local LEDGER_OVERLAP = 3 * 86400   -- catch-up resends ledger entries from this long before your newest
local CHUNK = 200                  -- characters of list entries per message
local BURST, PER_SECOND = 8, 1     -- the game throttles addon messages per prefix
local SCHEMA = 2                   -- 1 = data from the old Discord feed (dropped)

local Now = GetServerTime or time

local Feed = {}
ns.Feed = Feed

---------------------------------------------------------------------------
-- Saved data
---------------------------------------------------------------------------
local function Store()
    local g = IsInGuild() and GetGuildInfo("player")
    if not g then return nil end
    ns.db.feed = ns.db.feed or {}
    local s = ns.db.feed[g]
    if not s or s.schema ~= SCHEMA then
        s = { schema = SCHEMA, v = 1, at = 0, motd = s and s.motd }
    end
    s.events = s.events or {}
    s.ledger = s.ledger or {}
    s.dkp = s.dkp or {}
    ns.db.feed[g] = s
    return s
end
Feed.Store = Store

local function Lower(n) return tostring(n or ""):lower() end

-- My characters' names, lowercase (to find my own signups).
local function MyNames()
    local mine = { [Lower(ns.PlayerName())] = true }
    for key in pairs(ns.db.chars or {}) do
        mine[Lower(key:match("^(.*)%-[^%-]*$") or key)] = true
    end
    return mine
end

-- Lists the windows read (yes/maybe/noNames/roles/accepted/bench) from the raw signups.
local function Derive(ev)
    ev.yes, ev.maybe, ev.noNames, ev.roles, ev.accepted, ev.bench = {}, {}, {}, {}, {}, {}
    local list = {}
    for _, su in pairs(ev.signups or {}) do list[#list + 1] = su end
    table.sort(list, function(a, b) return (a.u or 0) < (b.u or 0) end)
    for _, su in ipairs(list) do
        local into = su.st == "yes" and ev.yes or su.st == "maybe" and ev.maybe or su.st == "no" and ev.noNames
        if into then into[#into + 1] = su.name end
        if su.role and su.role ~= "" then ev.roles[su.name] = su.role end
    end
    for _, r in pairs(ev.roster or {}) do
        if r.st == "in" then table.insert(ev.accepted, r.name) elseif r.st == "out" then table.insert(ev.bench, r.name) end
    end
    table.sort(ev.accepted)
    table.sort(ev.bench)
end

local function Standings(s)
    local sum = {}
    for _, e in pairs(s.ledger) do
        for _, n in ipairs(e.names or {}) do sum[n] = (sum[n] or 0) + (e.a or 0) end
    end
    local rows = {}
    for name, dkp in pairs(sum) do rows[#rows + 1] = { name = name, dkp = dkp, chars = {} } end
    table.sort(rows, function(a, b) if a.dkp ~= b.dkp then return a.dkp > b.dkp end return a.name < b.name end)
    s.dkp = rows
end

-- Recompute every derived list (after loading saved data from elsewhere).
function Feed.Rebuild(s)
    for _, ev in pairs(s.events) do
        ev.signups, ev.roster = ev.signups or {}, ev.roster or {}
        Derive(ev)
    end
    Standings(s)
end

local function Prune(s)
    local cutoff = Now() - KEEP_EVENTS
    for id, ev in pairs(s.events) do
        if type(ev) ~= "table" or (ev.at or 0) < cutoff then s.events[id] = nil end
    end
end

-- What ns.Incoming() reads (same shape as the old Discord feed).
function Feed.Data()
    local s = Store()
    if not s then return nil end
    local mine, events = MyNames(), {}
    for _, ev in pairs(s.events) do
        if not ev.x then
            local copy = {}
            for k, v in pairs(ev) do copy[k] = v end
            local me
            for _, su in pairs(ev.signups or {}) do
                if mine[Lower(su.name)] and (not me or (su.u or 0) > me.u) then me = su end
            end
            copy.me = me and me.st or ""
            copy.no = #(ev.noNames or {})
            events[#events + 1] = copy
        end
    end
    return { events = events, dkp = s.dkp, motd = s.motd, lootRank = s.lootRank, app = { seen = s.at } }
end

-- Everything we have, as one string: when two members' digests match there's nothing to send.
local function Digest(s)
    Prune(s)
    local evSum, n = 0, 0
    for _, ev in pairs(s.events) do
        evSum = evSum + (ev.u or 0)
        for _, su in pairs(ev.signups or {}) do evSum = evSum + (su.u or 0) n = n + 1 end
        for _, r in pairs(ev.roster or {}) do evSum = evSum + (r.u or 0) n = n + 1 end
        n = n + 1
    end
    local count, tSum = 0, 0
    for _, e in pairs(s.ledger) do count = count + 1 tSum = tSum + (e.t or 0) + (e.a or 0) end
    return string.format("%x.%x.%x.%x.%x.%x", evSum % 2147483647, n, count, tSum % 2147483647,
        s.motd and s.motd.at or 0, s.lootRankAt or 0), count
end

---------------------------------------------------------------------------
-- Who may do what
---------------------------------------------------------------------------
local ranks, ranksAt = nil, 0

local function RankOf(name)
    if not ranks or GetTime() - ranksAt > 30 then
        ranks, ranksAt = {}, GetTime()
        local total = GetNumGuildMembers and ns.Try(GetNumGuildMembers) or 0
        for i = 1, total do
            local full, _, rankIndex = ns.Try(GetGuildRosterInfo, i)
            if full then ranks[Lower(ns.NormalizeName(full))] = rankIndex end
        end
        if total == 0 then ranks = nil end
    end
    if not ranks then return nil end
    return ranks[Lower(name)] or false
end

-- nil roster (not loaded yet): trust it. Not in the guild: no.
local function IsOfficer(s, name)
    local r = RankOf(name)
    if r == nil then return true end
    return r ~= false and r <= (s.lootRank or 1)
end

-- For other modules: is this guild member an officer (rank 0 up to the officer rank)?
function Feed.IsOfficer(name)
    local s = Store()
    return s ~= nil and IsOfficer(s, name)
end

local function IsGuildMaster(name)
    local r = RankOf(name)
    if r == nil then return true end
    return r == 0
end

---------------------------------------------------------------------------
-- Sending (throttled)
---------------------------------------------------------------------------
local queue, tokens, pumping = {}, BURST, false

local function Pump()
    tokens = math.min(BURST, tokens + PER_SECOND * 0.25)
    while #queue > 0 and tokens >= 1 do
        if not IsInGuild() then wipe(queue) break end
        local result = ns.Try(SendAddon, PREFIX, queue[1], "GUILD")
        -- New clients return a result code; 0/true/nil = sent, 3/9 = throttled.
        if result == 3 or result == 9 then tokens = 0 break end
        table.remove(queue, 1)
        tokens = tokens - 1
    end
    pumping = #queue > 0
    if pumping then C_Timer.After(0.25, Pump) end
end

local function Send(kind, fields)
    queue[#queue + 1] = ns.Encode(kind, fields)
    if not pumping then Pump() end
end
Feed.Send = Send

-- Sends kind with field d = entries joined by "~", split into as many messages as needed.
local function SendList(kind, fields, entries)
    local cur, len = {}, 0
    local function flush()
        local f = {}
        for k, v in pairs(fields) do f[k] = v end
        f.d = table.concat(cur, "~")
        Send(kind, f)
        cur, len = {}, 0
    end
    for _, e in ipairs(entries) do
        if len + #e + 1 > CHUNK and #cur > 0 then flush() end
        cur[#cur + 1] = e
        len = len + #e + 1
    end
    if #cur > 0 then flush() end
end

local function Split(text, sep)
    local out = {}
    for item in ((text or "") .. sep):gmatch("([^" .. sep .. "]*)" .. sep) do
        if item ~= "" then out[#out + 1] = item end
    end
    return out
end

local function Fields(ev)
    return { id = ev.id, u = ev.u, t = ev.title, at = ev.at, k = ev.kind == "raid" and "raid" or nil,
             sz = ev.size and ev.size > 0 and ev.size or nil, tm = ev.team, cal = ev.cal and 1 or nil,
             by = ev.by, d = ev.desc ~= "" and ev.desc or nil, x = ev.x and 1 or nil }
end

local function SignupEntry(su) return ns.Pack(su.name, su.st, su.role or "", su.u or 0) end
local function RosterEntry(r) return ns.Pack(r.name, r.st or "", r.u or 0, r.by or "") end
local function LedgerEntry(e)
    return ns.Pack(e.id, e.t, e.a, e.by or "", e.why or "", table.concat(e.names or {}, ","))
end

---------------------------------------------------------------------------
-- Applying (from us or from other members)
---------------------------------------------------------------------------
local function Changed(what)
    local s = Store()
    if s then s.at = time() end
    if ns.UI then
        ns.UI.Refresh(what)
        if ns.UI.UpdateBadges then ns.UI.UpdateBadges() end
    end
end

local function ApplyEvent(s, f, live, sender)
    local id = f.id
    local u = tonumber(f.u) or 0
    if not id or id == "" or u == 0 then return end
    local old = s.events[id]
    if old and (old.u or 0) >= u then return end
    local allowed = IsOfficer(s, f.by) or (old and old.by == f.by and f.x == "1")
    if not allowed or (live and sender ~= f.by) then return end
    local ev = old or { id = id, signups = {}, roster = {} }
    ev.u, ev.title, ev.at, ev.desc = u, f.t or "?", tonumber(f.at) or 0, f.d or ""
    ev.kind = f.k == "raid" and "raid" or "event"
    ev.size, ev.team = tonumber(f.sz) or 0, (f.tm ~= "" and f.tm) or nil
    ev.cal, ev.by, ev.x = f.cal == "1", (old and old.by) or f.by, f.x == "1" or nil
    s.events[id] = ev
    Derive(ev)
    return true
end

local function ApplySignups(s, f, live, sender)
    local ev = s.events[f.e or ""]
    if not ev then return end
    local changed = false
    for _, item in ipairs(Split(f.d, "~")) do
        local name, st, role, u = strsplit("^", item)
        u = tonumber(u) or 0
        local key = Lower(name)
        local old = ev.signups[key]
        if name and name ~= "" and (st == "yes" or st == "maybe" or st == "no") and (not old or (old.u or 0) < u)
            and not (live and Lower(sender) ~= key) then
            ev.signups[key] = { name = name, st = st, role = role ~= "" and role or (old and old.role) or nil, u = u }
            changed = true
        end
    end
    if changed then Derive(ev) end
    return changed
end

local function ApplyRoster(s, f, live, sender)
    local ev = s.events[f.e or ""]
    if not ev then return end
    local changed = false
    for _, item in ipairs(Split(f.d, "~")) do
        local name, st, u, by = strsplit("^", item)
        u = tonumber(u) or 0
        local key = Lower(name)
        local old = ev.roster[key]
        if name and name ~= "" and (not old or (old.u or 0) < u) and IsOfficer(s, by) and not (live and sender ~= by) then
            ev.roster[key] = { name = name, st = st or "", u = u, by = by }
            changed = true
        end
    end
    if changed then Derive(ev) end
    return changed
end

local function ApplyLedger(s, f, live, sender)
    local changed = false
    for _, item in ipairs(Split(f.d, "~")) do
        local id, t, a, by, why, names = strsplit("^", item)
        if id and id ~= "" and not s.ledger[id] and tonumber(a) and IsOfficer(s, by) and not (live and sender ~= by) then
            s.ledger[id] = { id = id, t = tonumber(t) or 0, a = tonumber(a), by = by, why = why ~= "" and why or nil,
                             names = Split(names, ",") }
            changed = true
        end
    end
    if changed then Standings(s) end
    return changed
end

local function ApplyMotd(s, f, live, sender)
    local at = tonumber(f.at) or 0
    if at <= (s.motd and s.motd.at or 0) or not IsOfficer(s, f.by) or (live and sender ~= f.by) then return end
    s.motd = { text = f.t or "", at = at, by = f.by }
    return true
end

local function ApplyRank(s, f, live, sender)
    local at, r = tonumber(f.at) or 0, tonumber(f.r)
    if not r or at <= (s.lootRankAt or 0) or not IsGuildMaster(f.by) or (live and sender ~= f.by) then return end
    s.lootRank, s.lootRankAt, s.lootRankBy = r, at, f.by
    return true
end

local APPLY = { E = { ApplyEvent, "events" }, S = { ApplySignups, "events" }, R = { ApplyRoster, "events" },
                D = { ApplyLedger, "dkp" }, M = { ApplyMotd, "motd" }, L = { ApplyRank, nil } }

---------------------------------------------------------------------------
-- What this member does (called by Events, DkpWindow, Loot, Motd)
---------------------------------------------------------------------------
local function Me() return ns.PlayerName() end

function Feed.NewId()
    return string.format("%04x%04x", math.random(0, 65535), math.random(0, 65535))
end

-- spec: id, title, at, desc, kind, size, team, cal. Creates or replaces (the creator stays).
function Feed.PutEvent(spec)
    local s = Store()
    if not s then return end
    local old = s.events[spec.id]
    local f = Fields({ id = spec.id, u = math.max(Now(), (old and old.u or 0) + 1), title = spec.title, at = spec.at,
                       kind = spec.kind, size = spec.size, team = spec.team, cal = spec.cal, by = Me(),
                       desc = spec.desc or "" })
    for k, v in pairs(f) do f[k] = tostring(v) end
    if ApplyEvent(s, f, false) then
        Send("E", f)
        Changed("events")
        return s.events[spec.id]
    end
end

-- Officers or the event's creator. The message is signed by whoever cancels.
function Feed.CancelEvent(id)
    local s = Store()
    local ev = s and s.events[id]
    if not ev then return end
    ev.u = math.max(Now(), (ev.u or 0) + 1)
    ev.x = true
    local f = Fields(ev)
    f.by = Me()
    Send("E", f)
    Changed("events")
end

function Feed.Signup(id, st, role)
    local s = Store()
    local ev = s and s.events[id]
    if not ev then return end
    local key = Lower(Me())
    local old = ev.signups[key]
    local su = { name = Me(), st = st, role = role or (old and old.role) or nil, u = math.max(Now(), (old and old.u or 0) + 1) }
    ev.signups[key] = su
    Derive(ev)
    SendList("S", { e = id }, { SignupEntry(su) })
    Changed("events")
end

function Feed.SetRoster(id, name, st)
    local s = Store()
    local ev = s and s.events[id]
    if not ev then return end
    local key = Lower(name)
    local old = ev.roster[key]
    local r = { name = name, st = st or "", u = math.max(Now(), (old and old.u or 0) + 1), by = Me() }
    ev.roster[key] = r
    Derive(ev)
    SendList("R", { e = id }, { RosterEntry(r) })
    Changed("events")
end

-- One DKP change for names. Big raids are split into several entries.
function Feed.AddDkp(amount, names, why)
    local s = Store()
    if not s then return end
    local base, t, entries = Feed.NewId(), Now(), {}
    local cur, len, n = {}, 0, 0
    local function flush()
        n = n + 1
        local e = { id = base .. n, t = t, a = amount, by = Me(), why = why, names = cur }
        s.ledger[e.id] = e
        entries[#entries + 1] = LedgerEntry(e)
        cur, len = {}, 0
    end
    for _, name in ipairs(names) do
        if len + #name + 1 > 150 and #cur > 0 then flush() end
        cur[#cur + 1] = name
        len = len + #name + 1
    end
    if #cur > 0 then flush() end
    Standings(s)
    for _, e in ipairs(entries) do Send("D", { d = e }) end
    Changed("dkp")
end

function Feed.SetMotd(text)
    local s = Store()
    if not s then return end
    s.motd = { text = text, at = math.max(Now(), (s.motd and s.motd.at or 0) + 1), by = Me() }
    Send("M", { at = s.motd.at, by = s.motd.by, t = text })
    Changed("motd")
end

function Feed.SetLootRank(r)
    local s = Store()
    if not s then return end
    s.lootRank, s.lootRankAt, s.lootRankBy = r, math.max(Now(), (s.lootRankAt or 0) + 1), Me()
    Send("L", { at = s.lootRankAt, by = Me(), r = r })
    Changed()
end

---------------------------------------------------------------------------
-- Catching up
---------------------------------------------------------------------------
local answerGen = 0          -- bumped when we start or stop an answer

local function Answer(theirCount, theirNewest)
    local s = Store()
    if not s then return end
    if s.lootRankAt then Send("L", { at = s.lootRankAt, by = s.lootRankBy or "", r = s.lootRank, a = 1 }) end
    if s.motd then Send("M", { at = s.motd.at, by = s.motd.by, t = s.motd.text, a = 1 }) end
    local list = {}
    for _, ev in pairs(s.events) do list[#list + 1] = ev end
    table.sort(list, function(a, b) return (a.at or 0) < (b.at or 0) end)
    for _, ev in ipairs(list) do
        local f = Fields(ev)
        f.a = 1
        Send("E", f)
        local su, ro = {}, {}
        for _, x in pairs(ev.signups or {}) do su[#su + 1] = SignupEntry(x) end
        for _, x in pairs(ev.roster or {}) do ro[#ro + 1] = RosterEntry(x) end
        SendList("S", { e = ev.id, a = 1 }, su)
        SendList("R", { e = ev.id, a = 1 }, ro)
    end
    local mine = 0
    for _ in pairs(s.ledger) do mine = mine + 1 end
    if mine > theirCount then
        local since = theirCount > 0 and (theirNewest - LEDGER_OVERLAP) or 0
        local entries = {}
        for _, e in pairs(s.ledger) do
            if (e.t or 0) >= since then entries[#entries + 1] = e end
        end
        table.sort(entries, function(a, b) return a.t < b.t end)
        local packed = {}
        for i, e in ipairs(entries) do packed[i] = LedgerEntry(e) end
        SendList("D", { a = 1 }, packed)
    end
end

local function NewestLedger(s)
    local newest = 0
    for _, e in pairs(s.ledger) do newest = math.max(newest, e.t or 0) end
    return newest
end

function Feed.Request()
    local s = Store()
    if not s then return end
    local h, n = Digest(s)
    Send("Q", { h = h, n = n, lt = NewestLedger(s) })
end

ns.On("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or channel ~= "GUILD" or type(text) ~= "string" then return end
    local from = ns.NormalizeName(sender)
    if from == Me() then return end
    local s = Store()
    if not s then return end
    local parts = { strsplit(";", text) }
    local kind, f = parts[1], {}
    for i = 2, #parts do
        local k, v = parts[i]:match("^([^=]+)=(.*)$")
        if k then f[k] = v end
    end
    if kind == "Q" then
        local h = Digest(s)
        if f.h == h then return end
        answerGen = answerGen + 1
        local gen = answerGen
        C_Timer.After(1 + math.random() * 6, function()
            if gen == answerGen then
                answerGen = answerGen + 1
                Answer(tonumber(f.n) or 0, tonumber(f.lt) or 0)
            end
        end)
        return
    end
    if f.a == "1" then answerGen = answerGen + 1 end     -- someone else is answering
    local handler = APPLY[kind]
    if handler and handler[1](s, f, f.a ~= "1", from) then
        Changed(handler[2])
        if kind == "M" and ns.CheckMotd then ns.CheckMotd() end
    end
end)

local asked = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if asked then return end
    asked = true
    C_Timer.After(8, Feed.Request)
end)

---------------------------------------------------------------------------
-- /pbgt sync
---------------------------------------------------------------------------
ns.Command("sync", "[now] - guild data shared between addons (now: ask online members again)", function(arg)
    local s = Store()
    if not s then ns.Print("you're not in a guild.") return end
    if (arg or ""):lower() == "now" then
        Feed.Request()
        ns.Print("asked online guild members for anything new.")
        return
    end
    local n, ledger = 0, 0
    for _, ev in pairs(s.events) do if not ev.x then n = n + 1 end end
    for _ in pairs(s.ledger) do ledger = ledger + 1 end
    ns.Print(string.format("%d events, %d DKP entries (%d members), MOTD %s, officer ranks 0-%d. Last change %s.%s",
        n, ledger, #s.dkp, s.motd and s.motd.text ~= "" and "set" or "none", s.lootRank or 1,
        (s.at or 0) > 0 and date("%a %H:%M", s.at) or "never", #queue > 0 and (" Sending " .. #queue .. " messages.") or ""))
end)

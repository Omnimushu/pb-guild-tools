-- Quests: keeps a snapshot of this character's quest log in SavedVariables.
-- Changes go to Discord live (QA/QP/QD/QX/QL), and the Discord bot uses them for:
--   * LFG posts in Discord: "/lfg" autocompletes from the player's own quests
--   * "Who else is on this quest?" matches across the guild
-- Saved under PBGuildToolsDB.chars[charKey].quests[questID].
local _, ns = ...

-- Objectives as compact rows: { text, have, need, done }.
local function Objectives(questID)
    if not (C_QuestLog and C_QuestLog.GetQuestObjectives) then return nil end
    local list = ns.Try(C_QuestLog.GetQuestObjectives, questID)
    if type(list) ~= "table" or #list == 0 then return nil end
    local out = {}
    for i, o in ipairs(list) do
        out[i] = {
            text = o.text,
            have = o.numFulfilled,
            need = o.numRequired,
            done = o.finished and true or nil,
        }
    end
    return out
end

local function IsComplete(questID, info)
    if info and info.isComplete ~= nil then return info.isComplete and true or nil end
    if C_QuestLog and C_QuestLog.IsComplete then
        return ns.Try(C_QuestLog.IsComplete, questID) and true or nil
    end
end

local function IsElite(questID)
    if not (C_QuestLog and C_QuestLog.GetQuestTagInfo) then return nil end
    local tag = ns.Try(C_QuestLog.GetQuestTagInfo, questID)
    if tag and (tag.isElite or (tag.tagName and tag.tagName:find("Elite"))) then return true end
end

-- Forever has both the modern C_QuestLog API and the classic functions;
-- use whichever answers.
local function ReadQuestLog()
    local quests, header = {}, nil

    if C_QuestLog and C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetInfo then
        for i = 1, (ns.Try(C_QuestLog.GetNumQuestLogEntries) or 0) do
            local info = ns.Try(C_QuestLog.GetInfo, i)
            if info then
                if info.isHeader then
                    header = info.title
                elseif info.questID and info.questID > 0 then
                    quests[info.questID] = {
                        title = info.title,
                        level = info.level,
                        group = (info.suggestedGroup or 0) > 0 and info.suggestedGroup or nil,
                        zone = header,
                        elite = IsElite(info.questID),
                        complete = IsComplete(info.questID, info),
                        objectives = Objectives(info.questID),
                    }
                end
            end
        end
        return quests
    end

    if GetNumQuestLogEntries and GetQuestLogTitle then
        for i = 1, (ns.Try(GetNumQuestLogEntries) or 0) do
            local title, level, group, isHeader, _, isComplete, _, id = ns.Try(GetQuestLogTitle, i)
            if isHeader then
                header = title
            elseif id and id > 0 then
                quests[id] = {
                    title = title,
                    level = level,
                    group = (group or 0) > 0 and group or nil,
                    zone = header,
                    elite = IsElite(id),
                    complete = (isComplete == 1 or isComplete == true) or nil,
                    objectives = Objectives(id),
                }
            end
        end
    end
    return quests
end

---------------------------------------------------------------------------
-- Live updates: compare each new snapshot with the previous one and send
-- only what changed (accepted, progress, completed, turned in, abandoned).
---------------------------------------------------------------------------
-- "4/8,1/1": compact objective progress.
local function Progress(q)
    if not q.objectives then return "" end
    local parts = {}
    for i, o in ipairs(q.objectives) do
        local need = o.need and o.need > 0 and o.need or 1
        local have = o.need and o.need > 0 and (o.have or 0) or (o.done and 1 or 0)
        parts[i] = have .. "/" .. need
    end
    return table.concat(parts, ",")
end

local function SendAccepted(id, q)
    ns.Emit("QA", {
        q = id, t = q.title, lvl = q.level, z = q.zone, g = q.group,
        e = q.elite and 1 or nil, c = q.complete and 1 or nil, o = Progress(q),
    })
end

-- Current quest IDs, so the bot can drop anything stale after a login.
local function SendList(quests)
    local ids = {}
    for id in pairs(quests) do ids[#ids + 1] = id end
    table.sort(ids)
    local chunks, chunk = {}, {}
    for _, id in ipairs(ids) do
        chunk[#chunk + 1] = id
        if #chunk == 30 then chunks[#chunks + 1], chunk = chunk, {} end
    end
    if #chunk > 0 or #chunks == 0 then chunks[#chunks + 1] = chunk end
    for i, list in ipairs(chunks) do
        ns.Emit("QL", { ids = table.concat(list, ","), part = i .. "/" .. #chunks }, "ql:" .. i)
    end
end

local function SendChanges(old, new, turnedIn)
    for id, q in pairs(new) do
        local before = old[id]
        if not before then
            SendAccepted(id, q)
        else
            local progress = Progress(q)
            if progress ~= Progress(before) or (q.complete and not before.complete) then
                ns.Emit("QP", { q = id, o = progress, c = q.complete and 1 or nil }, "qp:" .. id)
            end
        end
    end
    local now = time()
    for id in pairs(old) do
        if not new[id] then
            local done = turnedIn and turnedIn[id] and now - turnedIn[id] < 30
            ns.Emit(done and "QD" or "QX", { q = id })
        end
    end
end

local baselineNeeded = true   -- first snapshot after login/reload: send list, not deltas

local function Snapshot()
    local c = ns.db.chars[ns.CharKey()]
    if not c then return end
    if not ns.db.settings.shareQuests then
        c.quests, c.questsAt = nil, nil
        return
    end
    local old = c.quests or {}
    local new = ReadQuestLog()
    c.quests = new
    c.questsAt = time()

    if baselineNeeded then
        baselineNeeded = false
        SendList(new)
        -- Anything picked up since the last saved file goes out in full.
        for id, q in pairs(new) do
            if not old[id] then SendAccepted(id, q) end
        end
    else
        SendChanges(old, new, c.turnedIn)
    end
end

-- The bot's data started empty: every quest in full, not just new ones.
ns.OnResendAll(function()
    local c = ns.db.chars[ns.CharKey()]
    if not c or not ns.db.settings.shareQuests then return end
    local quests = ReadQuestLog()
    c.quests, c.questsAt = quests, time()
    SendList(quests)
    for id, q in pairs(quests) do SendAccepted(id, q) end
end)

ns.On("PLAYER_ENTERING_WORLD", function()
    baselineNeeded = true
    C_Timer.After(3, Snapshot)
end)

-- QUEST_LOG_UPDATE fires in bursts; snapshot once things settle.
local pending = false
ns.On("QUEST_LOG_UPDATE", function()
    if pending then return end
    pending = true
    C_Timer.After(2, function()
        pending = false
        Snapshot()
    end)
end)

-- Turned-in quests let the bot close LFG posts and know who has done what.
ns.On("QUEST_TURNED_IN", function(_, questID)
    local c = ns.db.chars[ns.CharKey()]
    if not c or type(questID) ~= "number" then return end
    c.turnedIn = c.turnedIn or {}
    c.turnedIn[questID] = time()
end)

-- Make sure the file written at logout/reload has the latest quest log
-- (no live messages here: the game is closing).
ns.On("PLAYER_LOGOUT", function()
    local c = ns.db.chars[ns.CharKey()]
    if c and ns.db.settings.shareQuests then
        c.quests = ReadQuestLog()
        c.questsAt = time()
    end
end)

ns.Command("quests", "show how many quests will be shared with Discord", function()
    Snapshot()
    local c = ns.db.chars[ns.CharKey()]
    local n = 0
    for _ in pairs(c and c.quests or {}) do n = n + 1 end
    ns.Print(n .. " quests shared with Discord (live updates: "
        .. (ns.db.settings.liveEnabled and "on" or "off") .. ").")
end)

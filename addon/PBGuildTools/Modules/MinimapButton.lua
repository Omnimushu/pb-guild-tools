-- Minimap button and the commands window.
-- Button (guild logo): left-click opens the main window, right-click the commands window,
-- drag it around the minimap edge. /pbgt minimap on|off hides it.
-- Commands window: every /pbgt command; click one to type it in chat.
-- Position saved in PBGuildToolsDB.minimap = { angle = degrees, hide = bool }.
local _, ns = ...

local RADIUS_PAD = 10            -- how far outside the minimap's edge
local button

local function Settings()
    ns.db.minimap = ns.db.minimap or { angle = 200, hide = false }
    return ns.db.minimap
end

local function Place()
    local angle = math.rad(Settings().angle or 200)
    local x, y = math.cos(angle), math.sin(angle)
    local w = (Minimap:GetWidth() or 140) / 2 + RADIUS_PAD
    local h = (Minimap:GetHeight() or 140) / 2 + RADIUS_PAD
    local shape = GetMinimapShape and ns.Try(GetMinimapShape) or "ROUND"
    if shape == "SQUARE" then
        -- push to the square's edge
        local m = math.max(math.abs(x), math.abs(y))
        x, y = x / m, y / m
    end
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", x * w, y * h)
end

local function OnDragUpdate()
    local mx, my = Minimap:GetCenter()
    local cx, cy = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale() or 1
    cx, cy = cx / scale, cy / scale
    Settings().angle = math.deg(math.atan2(cy - my, cx - mx)) % 360
    Place()
end

local function ShowTooltip(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine((IsInGuild() and GetGuildInfo("player")) or ns.NAME)
    GameTooltip:AddLine("Left-click: open " .. ns.NAME, 1, 1, 1)
    GameTooltip:AddLine("Right-click: commands", 1, 1, 1)
    GameTooltip:AddLine("Drag: move this button", 0.7, 0.7, 0.7)
    GameTooltip:Show()
end

local function Create()
    local b = CreateFrame("Button", "PBGuildToolsMinimapButton", Minimap)
    button = b
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    -- the standard round minimap-button look
    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetSize(20, 20)
    bg:SetPoint("TOPLEFT", 7, -5)
    local icon = b:CreateTexture(nil, "ARTWORK")
    ns.WatchLogo(64, function(path) icon:SetTexture(path) end)       -- guild logo, or the robot
    icon:SetSize(21, 21)
    icon:SetPoint("TOPLEFT", 6, -5)
    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")

    b:SetScript("OnClick", function(_, mouse)
        if mouse == "RightButton" then
            ns.ToggleCommandsWindow()
        elseif ns.UI then
            ns.UI.Toggle()
        end
    end)
    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", OnDragUpdate)
        GameTooltip:Hide()
    end)
    b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    b:SetScript("OnEnter", ShowTooltip)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)

    Place()
    b:SetShown(not Settings().hide)
end

---------------------------------------------------------------------------
-- Commands window
---------------------------------------------------------------------------
local CMD_W, CMD_H, LINE_H = 500, 440, 32
local commandsFrame

-- "<name> <cost> - officers: give loot" -> "<name> <cost>", "officers: give loot"
local function SplitHelp(help)
    help = help or ""
    if help:sub(1, 2) == "- " then return "", help:sub(3) end
    local args, desc = help:match("^(.-)%s+%-%s+(.*)$")
    if args then return args, desc end
    return "", help
end

local function TypeCommand(text)
    if ChatFrame_OpenChat then
        ChatFrame_OpenChat(text)
    elseif ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow() then
        ChatEdit_GetActiveWindow():SetText(text)
    end
end

local function CreateCommandsWindow()
    local f = ns.UI.Window("PBGuildToolsCommandsFrame", CMD_W, CMD_H, ns.NAME .. " v" .. ns.VERSION .. " - Commands")
    commandsFrame = f
    f:ClearAllPoints()
    f:SetPoint("CENTER", 30, -20)
    f:SetFrameStrata("DIALOG")          -- above the main window (HIGH), not mixed with it
    local ok

    local hint = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("TOPLEFT", 18, -32)
    hint:SetWidth(CMD_W - 40)
    hint:SetJustifyH("LEFT")
    if hint.SetWordWrap then hint:SetWordWrap(true) end
    hint:SetText("Click a command to type it in chat.   <fill this in>   [optional]   on | off = pick one")

    local scroll
    ok, scroll = pcall(CreateFrame, "ScrollFrame", "PBGuildToolsCommandsScroll", f, "UIPanelScrollFrameTemplate")
    if not ok or not scroll then scroll = CreateFrame("ScrollFrame", nil, f) end
    scroll:SetPoint("TOPLEFT", hint, "BOTTOMLEFT", -6, -6)
    scroll:SetPoint("BOTTOMRIGHT", -32, 12)
    scroll:EnableMouseWheel(true)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(CMD_W - 50, 10)
    scroll:SetScrollChild(content)
    f.content = content
    f.lines = {}
    f:Hide()
end

local function FillCommandsWindow()
    local f = commandsFrame
    local list = ns.CommandList()
    local y = 0
    for i, c in ipairs(list) do
        local line = f.lines[i]
        if not line then
            line = CreateFrame("Button", nil, f.content)
            line:SetWidth(CMD_W - 50)
            line:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
            line.cmd = line:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            line.cmd:SetPoint("TOPLEFT", 6, -2)
            line.cmd:SetJustifyH("LEFT")
            line.desc = line:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            line.desc:SetPoint("TOPLEFT", 16, -17)
            line.desc:SetWidth(CMD_W - 50 - 20)
            line.desc:SetJustifyH("LEFT")
            line.desc:SetJustifyV("TOP")
            if line.desc.SetWordWrap then line.desc:SetWordWrap(true) end
            line:SetScript("OnClick", function(self)
                commandsFrame:Hide()
                TypeCommand(self.typed)
            end)
            f.lines[i] = line
        end
        local args, desc = SplitHelp(c.help)
        local base = ns.SLASH[1] .. " " .. c.name
        line.cmd:SetText(base .. (args ~= "" and (" |cffffffff" .. args .. "|r") or ""))
        line.desc:SetText(desc)
        line.typed = base .. " "
        -- rows grow to fit descriptions that wrap onto a second line
        local textH = line.desc:GetStringHeight()
        if type(textH) ~= "number" then textH = 0 end
        if textH < 10 then textH = 12 end
        local h = math.max(LINE_H, 17 + textH + 5)
        line:SetHeight(h)
        line:ClearAllPoints()
        line:SetPoint("TOPLEFT", 0, -y)
        y = y + h
        line:Show()
    end
    for i = #list + 1, #f.lines do f.lines[i]:Hide() end
    f.content:SetHeight(math.max(10, y))
end

-- Returns true once shown (Core.lua falls back to chat otherwise).
function ns.ShowCommandsWindow()
    if not commandsFrame then CreateCommandsWindow() end
    FillCommandsWindow()
    commandsFrame:Show()
    commandsFrame:Raise()
    return true
end

function ns.ToggleCommandsWindow()
    if commandsFrame and commandsFrame:IsShown() then
        commandsFrame:Hide()
    elseif not ns.ShowCommandsWindow() then
        SlashCmdList.PBGUILDTOOLS("help chat")
    end
end

ns.OnReady(function() Create() end)

ns.Command("minimap", "on | off - show or hide the minimap button", function(arg)
    arg = (arg or ""):lower()
    if arg == "on" or arg == "off" then
        Settings().hide = (arg == "off")
        if button then button:SetShown(arg == "on") end
    end
    ns.Print("minimap button:", Settings().hide and "hidden" or "shown",
        "(" .. ns.SLASH[1] .. " minimap on|off)")
end)

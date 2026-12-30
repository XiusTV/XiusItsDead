--[[
    Xius Plates — Core
    SavedVariables, secret-safe helpers, client CVars, events, and slash commands.
    Nameplate visuals live in Plates.lua. Settings live in Options.lua.
]]

local addonName, parentNs = ...
parentNs.PlatesNs = parentNs.PlatesNs or {}
local ns = parentNs.PlatesNs
ns.parentNs = parentNs

local pairs = pairs
local type = type
local tonumber = tonumber
local tostring = tostring
local pcall = pcall
local floor = math.floor
local find = string.find
local sub = string.sub
local CreateFrame = CreateFrame
local InCombatLockdown = InCombatLockdown
local unpack = unpack
local GetCVar = GetCVar
local SetCVar = SetCVar
local GetCVarBool = GetCVarBool
local issecretvalue = issecretvalue
local issecrettable = issecrettable

local OnEvent
local unitEventFrames = {}
local UNIT_EVENT_BATCH = 2

ns.Const = {}
ns.State = {
    db = nil,
    ready = false,
    cvarsPending = false,
    active = {},
    playerRole = "NONE",
}
ns.Fn = {}
ns.Plates = {}
ns.Options = {}

local Const = ns.Const
local State = ns.State
local Fn = ns.Fn

Const.ADDON_NAME = addonName
Const.TITLE = "Xius Plates"
Const.VERSION = "1.0.0"
Const.FONT = "Fonts\\ARIALN.TTF"
Const.FONT_FALLBACK = "Fonts\\FRIZQT__.TTF"

Const.DEFAULTS = {
    enabled = true,
    showEnemy = true,
    showFriendly = false,
    showFriendlyNPC = false,
    stackEnemy = true,
    stackFriendly = true,
    hideRealmNames = true,
    classColorNames = true,
    friendlyNameOnly = true,
    viewDistance = 41,
    scale = 1.0,
    width = 124,
    height = 14,
    borderThickness = 1,
    barTexture = "flat",
    fontSize = 10,
    nonTargetAlpha = 0.85,
    outOfRangeAlpha = 0.45,
    threatColors = true,
    threatRole = "auto",
    executeRange = true,
    executeThreshold = 20,
    targetScale = 1.12,
    showQuest = true,
    colorQuestMobs = true,
    showElite = true,
    showClassIcon = false,
    showDebuffs = true,
    showCastBar = true,
    castBarHeight = 8,
}

Const.TEXTURES = {
    flat = "Interface\\Buttons\\WHITE8X8",
    blizzard = "Interface\\TargetingFrame\\UI-StatusBar",
    smooth = "Interface\\RaidFrame\\Raid-Bar-Hp-Fill",
}

local function Wipe(tbl)
    if type(tbl) ~= "table" then
        return
    end
    for k in pairs(tbl) do
        tbl[k] = nil
    end
end
Fn.Wipe = Wipe

function Fn.IsSecret(val)
    if val == nil then
        return false
    end
    if issecretvalue then
        local ok, secret = pcall(issecretvalue, val)
        if not ok or secret then
            return true
        end
    end
    if issecrettable and type(val) == "table" then
        local ok, secret = pcall(issecrettable, val)
        if not ok or secret then
            return true
        end
    end
    return false
end

function Fn.SafeNumber(val, fallback)
    if Fn.IsSecret(val) or type(val) ~= "number" then
        return fallback
    end
    if val ~= val then
        return fallback
    end
    return val
end

function Fn.SafeString(val, fallback)
    if Fn.IsSecret(val) or type(val) ~= "string" then
        return fallback
    end
    return val
end

function Fn.SafeBool(val, fallback)
    if Fn.IsSecret(val) then
        return fallback
    end
    if val == true or val == 1 then
        return true
    end
    if val == false or val == 0 or val == nil then
        return false
    end
    return fallback
end

function Fn.InLockdown()
    if not InCombatLockdown then
        return false
    end
    local ok, locked = pcall(InCombatLockdown)
    if not ok or Fn.IsSecret(locked) then
        return true
    end
    return locked and true or false
end

function Fn.Print(msg)
    local text = "|cffFFD100[Xius Plates]|r " .. tostring(msg or "")
    if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
        DEFAULT_CHAT_FRAME:AddMessage(text)
    end
end

function Fn.CopyDefaults(dst, src)
    for k, v in pairs(src) do
        if dst[k] == nil then
            dst[k] = v
        end
    end
end

function Fn.MigrateLegacyDB(rootDB)
    if type(rootDB) ~= "table" then
        return
    end
    if type(rootDB.plates) ~= "table" then
        rootDB.plates = {}
    end
    if rootDB.platesMigrated ~= true then
        local legacy = _G.XiusPlatesDB
        if type(legacy) == "table" and next(legacy) ~= nil then
            for k, v in pairs(legacy) do
                if rootDB.plates[k] == nil then
                    rootDB.plates[k] = v
                end
            end
            rootDB.platesMigrated = true
        end
    end
end

function Fn.DB()
    local rootDB = (ns.parentNs and ns.parentNs.State and ns.parentNs.State.db) or _G.XiusItsDeadDB
    if type(rootDB) ~= "table" then
        rootDB = {}
        _G.XiusItsDeadDB = rootDB
    end
    if type(rootDB.plates) ~= "table" then
        rootDB.plates = {}
    end
    if State.db ~= rootDB.plates then
        Fn.MigrateLegacyDB(rootDB)
        State.db = rootDB.plates
        Fn.CopyDefaults(State.db, Const.DEFAULTS)
    end
    return State.db
end

function Fn.Clamp(value, lo, hi, fallback)
    local n = tonumber(value)
    if not n then
        return fallback
    end
    if n < lo then
        return lo
    end
    if n > hi then
        return hi
    end
    return n
end

function Fn.SanitizeDB()
    local db = Fn.DB()
    db.viewDistance = Fn.Clamp(db.viewDistance, 20, 60, Const.DEFAULTS.viewDistance)
    db.scale = Fn.Clamp(db.scale, 0.6, 1.6, Const.DEFAULTS.scale)
    db.width = Fn.Clamp(db.width, 70, 180, Const.DEFAULTS.width)
    db.height = Fn.Clamp(db.height, 6, 24, Const.DEFAULTS.height)
    db.borderThickness = Fn.Clamp(db.borderThickness, 1, 3, Const.DEFAULTS.borderThickness)
    db.fontSize = Fn.Clamp(db.fontSize, 7, 14, Const.DEFAULTS.fontSize)
    db.nonTargetAlpha = Fn.Clamp(db.nonTargetAlpha, 0.15, 1, Const.DEFAULTS.nonTargetAlpha)
    db.outOfRangeAlpha = Fn.Clamp(db.outOfRangeAlpha, 0.10, 1, Const.DEFAULTS.outOfRangeAlpha)
    db.executeThreshold = Fn.Clamp(db.executeThreshold, 5, 35, Const.DEFAULTS.executeThreshold)
    db.targetScale = Fn.Clamp(db.targetScale, 1.0, 1.35, Const.DEFAULTS.targetScale)
    db.castBarHeight = Fn.Clamp(db.castBarHeight, 4, 14, Const.DEFAULTS.castBarHeight)
    if db.width == 112 and db.height == 12 then
        db.width = Const.DEFAULTS.width
        db.height = Const.DEFAULTS.height
    end
    if db.fontSize == 9 then
        db.fontSize = Const.DEFAULTS.fontSize
    end
    if not Const.TEXTURES[db.barTexture] then
        db.barTexture = Const.DEFAULTS.barTexture
    end
    if db.threatRole ~= "auto" and db.threatRole ~= "tank" and db.threatRole ~= "dps" and db.threatRole ~= "off" then
        if db.threatColors == false then
            db.threatRole = "off"
        else
            db.threatRole = Const.DEFAULTS.threatRole
        end
    end
    db.threatColors = db.threatRole ~= "off"
    if db.friendlyNameOnly == nil then
        db.friendlyNameOnly = Const.DEFAULTS.friendlyNameOnly
    else
        db.friendlyNameOnly = db.friendlyNameOnly and true or false
    end
end

function Fn.ResetDefaults()
    local db = Fn.DB()
    Wipe(db)
    Fn.CopyDefaults(db, Const.DEFAULTS)
    Fn.SanitizeDB()
    Fn.ApplyCVars()
    if ns.Plates.ApplyEnabled then
        ns.Plates.ApplyEnabled()
    end
    Fn.Print("Settings reset to defaults.")
end

function Fn.TexturePath()
    local key = Fn.DB().barTexture or "flat"
    return Const.TEXTURES[key] or Const.TEXTURES.flat
end

function Fn.CVarExists(name)
    if type(name) ~= "string" or name == "" then
        return false
    end
    if C_CVar and type(C_CVar.GetCVar) == "function" then
        local ok, value = pcall(C_CVar.GetCVar, name)
        if ok and value ~= nil then
            return true
        end
    end
    if type(GetCVar) == "function" then
        local ok, value = pcall(GetCVar, name)
        if ok and value ~= nil then
            return true
        end
    end
    return false
end

function Fn.GetCVarValue(name)
    if C_CVar and type(C_CVar.GetCVar) == "function" then
        local ok, value = pcall(C_CVar.GetCVar, name)
        if ok then
            return value
        end
    end
    if type(GetCVar) == "function" then
        local ok, value = pcall(GetCVar, name)
        if ok then
            return value
        end
    end
    return nil
end

function Fn.GetCVarBoolValue(name)
    if type(GetCVarBool) == "function" then
        local ok, value = pcall(GetCVarBool, name)
        if ok and not Fn.IsSecret(value) then
            return value and true or false
        end
    end
    local raw = Fn.GetCVarValue(name)
    return raw == "1" or raw == 1 or raw == true
end

function Fn.SetCVarValue(name, value)
    if not Fn.CVarExists(name) then
        return false
    end
    if C_CVar and type(C_CVar.SetCVar) == "function" then
        local ok = pcall(C_CVar.SetCVar, name, value)
        if ok then
            return true
        end
    end
    if type(SetCVar) == "function" then
        local ok = pcall(SetCVar, name, value)
        return ok and true or false
    end
    return false
end

function Fn.SetCVarBit(name, index, enabled)
    if not (C_CVar and type(C_CVar.SetCVarBitfield) == "function") then
        return false
    end
    if type(index) ~= "number" then
        return false
    end
    local ok = pcall(C_CVar.SetCVarBitfield, name, index, enabled and true or false)
    return ok and true or false
end

function Fn.ViewDistanceMax()
    return 60
end

local function StackIndex(kind)
    local enumTable = _G.Enum and _G.Enum.NamePlateStackType
    if type(enumTable) == "table" then
        if kind == "friendly" and type(enumTable.Friendly) == "number" then
            return enumTable.Friendly
        end
        if kind == "enemy" and type(enumTable.Enemy) == "number" then
            return enumTable.Enemy
        end
    end
    if kind == "friendly" then
        return 1
    end
    return 0
end

function Fn.SyncCVarsFromClient()
    local db = Fn.DB()
    if Fn.CVarExists("nameplateShowEnemies") then
        db.showEnemy = Fn.GetCVarBoolValue("nameplateShowEnemies")
    end
    if Fn.CVarExists("nameplateShowFriendlyPlayers") then
        db.showFriendly = Fn.GetCVarBoolValue("nameplateShowFriendlyPlayers")
    elseif Fn.CVarExists("nameplateShowFriends") then
        db.showFriendly = Fn.GetCVarBoolValue("nameplateShowFriends")
    end
    if Fn.CVarExists("nameplateShowFriendlyNPCs") then
        db.showFriendlyNPC = Fn.GetCVarBoolValue("nameplateShowFriendlyNPCs")
    elseif Fn.CVarExists("nameplateShowFriendlyNpcs") then
        db.showFriendlyNPC = Fn.GetCVarBoolValue("nameplateShowFriendlyNpcs")
    end
    if C_CVar and type(C_CVar.GetCVarBitfield) == "function" and Fn.CVarExists("nameplateStackingTypes") then
        local okE, enemy = pcall(C_CVar.GetCVarBitfield, "nameplateStackingTypes", StackIndex("enemy"))
        local okF, friendly = pcall(C_CVar.GetCVarBitfield, "nameplateStackingTypes", StackIndex("friendly"))
        if okE and not Fn.IsSecret(enemy) then
            db.stackEnemy = enemy and true or false
        end
        if okF and not Fn.IsSecret(friendly) then
            db.stackFriendly = friendly and true or false
        end
    elseif Fn.CVarExists("nameplateMotion") then
        local stacked = Fn.GetCVarBoolValue("nameplateMotion")
        db.stackEnemy = stacked
        db.stackFriendly = stacked
    end
    if Fn.CVarExists("nameplateUseClassColorForFriendlyPlayerUnitNames") then
        db.classColorNames = Fn.GetCVarBoolValue("nameplateUseClassColorForFriendlyPlayerUnitNames")
    elseif Fn.CVarExists("ShowClassColorInNameplate") then
        db.classColorNames = Fn.GetCVarBoolValue("ShowClassColorInNameplate")
    end
    local dist = tonumber(Fn.GetCVarValue("nameplateMaxDistance"))
    if dist then
        db.viewDistance = Fn.Clamp(dist, 20, Fn.ViewDistanceMax(), Const.DEFAULTS.viewDistance)
    end
end

function Fn.ApplyCVars()
    if Fn.InLockdown() then
        State.cvarsPending = true
        return
    end
    State.cvarsPending = false
    local db = Fn.DB()
    if db.enabled == false then
        return
    end
    Fn.SetCVarValue("nameplateShowEnemies", db.showEnemy and "1" or "0")
    if Fn.CVarExists("nameplateShowFriendlyPlayers") then
        Fn.SetCVarValue("nameplateShowFriendlyPlayers", db.showFriendly and "1" or "0")
    end
    if Fn.CVarExists("nameplateShowFriends") then
        Fn.SetCVarValue("nameplateShowFriends", db.showFriendly and "1" or "0")
    end
    if Fn.CVarExists("nameplateShowFriendlyNPCs") then
        Fn.SetCVarValue("nameplateShowFriendlyNPCs", db.showFriendlyNPC and "1" or "0")
    end
    if Fn.CVarExists("nameplateShowFriendlyNpcs") then
        Fn.SetCVarValue("nameplateShowFriendlyNpcs", db.showFriendlyNPC and "1" or "0")
    end
    if Fn.CVarExists("nameplateStackingTypes") then
        Fn.SetCVarBit("nameplateStackingTypes", StackIndex("enemy"), db.stackEnemy)
        Fn.SetCVarBit("nameplateStackingTypes", StackIndex("friendly"), db.stackFriendly)
    elseif Fn.CVarExists("nameplateMotion") then
        Fn.SetCVarValue("nameplateMotion", (db.stackEnemy or db.stackFriendly) and "1" or "0")
    end
    if Fn.CVarExists("nameplateUseClassColorForFriendlyPlayerUnitNames") then
        Fn.SetCVarValue("nameplateUseClassColorForFriendlyPlayerUnitNames", db.classColorNames and "1" or "0")
    end
    if Fn.CVarExists("ShowClassColorInNameplate") then
        Fn.SetCVarValue("ShowClassColorInNameplate", db.classColorNames and "1" or "0")
    end
    local dist = Fn.Clamp(db.viewDistance, 20, Fn.ViewDistanceMax(), Const.DEFAULTS.viewDistance)
    db.viewDistance = dist
    Fn.SetCVarValue("nameplateMaxDistance", tostring(floor(dist + 0.5)))
    if Fn.CVarExists("nameplateShowAll") then
        Fn.SetCVarValue("nameplateShowAll", "1")
    end
end

function Fn.InBearForm()
    if type(GetShapeshiftFormInfo) == "function" and type(GetShapeshiftForm) == "function" then
        local okForm, form = pcall(GetShapeshiftForm)
        form = okForm and Fn.SafeNumber(form, nil) or nil
        if form and form > 0 then
            local okInfo, _, _, _, spellID = pcall(GetShapeshiftFormInfo, form)
            spellID = okInfo and Fn.SafeNumber(spellID, nil) or nil
            if spellID == 5487 or spellID == 9634 then
                return true
            end
        end
    end
    if type(GetShapeshiftFormID) == "function" then
        local ok, formID = pcall(GetShapeshiftFormID)
        formID = ok and Fn.SafeNumber(formID, nil) or nil
        if formID == 1 or formID == 8 then
            return true
        end
    end
    return false
end

function Fn.IsSolo()
    if type(IsInGroup) == "function" then
        local ok, grouped = pcall(IsInGroup)
        if ok and Fn.SafeBool(grouped, false) then
            return false
        end
    end
    if type(IsInRaid) == "function" then
        local ok, raid = pcall(IsInRaid)
        if ok and Fn.SafeBool(raid, false) then
            return false
        end
    end
    if type(GetNumGroupMembers) == "function" then
        local ok, count = pcall(GetNumGroupMembers)
        count = ok and Fn.SafeNumber(count, 0) or 0
        if count > 1 then
            return false
        end
    end
    return true
end

function Fn.RefreshRole()
    local role = "NONE"
    if type(UnitGroupRolesAssigned) == "function" then
        local ok, value = pcall(UnitGroupRolesAssigned, "player")
        value = ok and Fn.SafeString(value, nil) or nil
        if value and value ~= "" then
            role = value
        end
    end
    State.playerRole = role
end

function Fn.ThreatMode()
    local db = Fn.DB()
    local setting = db.threatRole or "auto"
    if setting == "off" or db.threatColors == false then
        return "off"
    end
    if setting == "tank" then
        return "tank"
    end
    if setting == "dps" then
        return "dps"
    end
    Fn.RefreshRole()
    if (not Fn.IsSolo()) and State.playerRole == "TANK" then
        return "tank"
    end
    return "dps"
end

function Fn.IsNameplateUnit(unit)
    if type(unit) ~= "string" then
        return false
    end
    return find(unit, "nameplate", 1, true) == 1
end

function Fn.FormatUnitName(unit)
    if type(UnitName) ~= "function" then
        return nil
    end
    local ok, name, extra = pcall(UnitName, unit)
    if not ok then
        return nil
    end
    local db = Fn.DB()
    if Fn.IsSecret(name) then
        return name
    end
    name = Fn.SafeString(name, nil)
    if not name or name == "" then
        return nil
    end
    extra = Fn.SafeString(extra, nil)
    if db.hideRealmNames then
        local dash = find(name, "-", 1, true)
        if dash then
            name = sub(name, 1, dash - 1)
        end
        return name
    end
    if extra and extra ~= "" then
        local sep = " "
        local consts = _G.Constants and _G.Constants.CharacterNameSeparatorConsts
        if consts and type(consts.CHARACTERNAME_SURNAME_SEPARATOR) == "string" then
            sep = consts.CHARACTERNAME_SURNAME_SEPARATOR
        elseif find(extra, "-", 1, true) == nil then
            sep = "-"
        end
        return name .. sep .. extra
    end
    return name
end

local classColorCache = {}

function Fn.ClassColor(unit)
    if type(UnitClass) ~= "function" then
        return nil
    end
    local ok, _, classFile = pcall(UnitClass, unit)
    classFile = ok and Fn.SafeString(classFile, nil) or nil
    if not classFile then
        return nil
    end
    local cached = classColorCache[unit]
    if cached and cached.classFile == classFile then
        return cached.r, cached.g, cached.b, classFile
    end
    local colors = _G.CUSTOM_CLASS_COLORS or _G.RAID_CLASS_COLORS
    local row = type(colors) == "table" and colors[classFile] or nil
    if type(row) == "table" then
        local r = Fn.SafeNumber(row.r, nil)
        local g = Fn.SafeNumber(row.g, nil)
        local b = Fn.SafeNumber(row.b, nil)
        if r and g and b then
            classColorCache[unit] = { r = r, g = g, b = b, classFile = classFile }
            return r, g, b, classFile
        end
    end
    return nil
end

function Fn.ApplyLive()
    Fn.SanitizeDB()
    Fn.ApplyCVars()
    if Fn.SyncRuntimeEvents then
        Fn.SyncRuntimeEvents()
    end
    if ns.Plates.ApplyEnabled then
        ns.Plates.ApplyEnabled()
    end
    if ns.Plates.RefreshAll then
        ns.Plates.RefreshAll()
    end
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:RegisterEvent("PLAYER_REGEN_DISABLED")
events:RegisterEvent("PLAYER_TARGET_CHANGED")
events:RegisterEvent("PLAYER_ROLES_ASSIGNED")
events:RegisterEvent("GROUP_ROSTER_UPDATE")
events:RegisterEvent("UPDATE_SHAPESHIFT_FORM")
events:RegisterEvent("NAME_PLATE_UNIT_ADDED")
events:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
events:RegisterEvent("RAID_TARGET_UPDATE")
local function GetUnitEventFrame(index)
    local frame = unitEventFrames[index]
    if frame then
        if OnEvent then
            frame:SetScript("OnEvent", OnEvent)
        end
        return frame
    end
    frame = CreateFrame("Frame")
    if OnEvent then
        frame:SetScript("OnEvent", OnEvent)
    end
    unitEventFrames[index] = frame
    return frame
end

local function RegisterUnitChunk(frame, eventName, units, first, last)
    if type(frame) ~= "table" then
        return false
    end
    local register = frame.RegisterUnitEvent
    if type(register) ~= "function" then
        return false
    end
    if first == last then
        local ok = pcall(register, frame, eventName, units[first])
        return ok and true or false
    end
    local ok, registered = pcall(register, frame, eventName, unpack(units, first, last))
    return ok and registered ~= false
end

local function BindUnitEvents(_, eventName)
    local units = { "target" }
    for i = 1, 40 do
        units[#units + 1] = "nameplate" .. i
    end
    local batchIndex = 0
    local index = 1
    while index <= #units do
        local last = index + UNIT_EVENT_BATCH - 1
        if last > #units then
            last = #units
        end
        batchIndex = batchIndex + 1
        local frame = GetUnitEventFrame(batchIndex)
        if not RegisterUnitChunk(frame, eventName, units, index, last) then
            for n = index, last do
                batchIndex = batchIndex + 1
                RegisterUnitChunk(GetUnitEventFrame(batchIndex), eventName, units, n, n)
            end
        end
        index = last + 1
    end
end

local function UnbindUnitEventFrames()
    for i = 1, #unitEventFrames do
        local frame = unitEventFrames[i]
        if frame then
            frame:UnregisterAllEvents()
        end
    end
end

BindUnitEvents(events, "UNIT_HEALTH")
BindUnitEvents(events, "UNIT_HEALTH_FREQUENT")
BindUnitEvents(events, "UNIT_MAXHEALTH")
events:RegisterEvent("UNIT_NAME_UPDATE")
events:RegisterEvent("UNIT_FACTION")
events:RegisterEvent("UNIT_THREAT_SITUATION_UPDATE")
events:RegisterEvent("UNIT_THREAT_LIST_UPDATE")
BindUnitEvents(events, "UNIT_AURA")
events:RegisterEvent("UNIT_CLASSIFICATION_CHANGED")
events:RegisterEvent("UNIT_LEVEL")
events:RegisterEvent("UNIT_IN_RANGE_UPDATE")
events:RegisterEvent("UNIT_SPELLCAST_START")
events:RegisterEvent("UNIT_SPELLCAST_STOP")
events:RegisterEvent("UNIT_SPELLCAST_FAILED")
events:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
events:RegisterEvent("UNIT_SPELLCAST_DELAYED")
events:RegisterEvent("UNIT_SPELLCAST_CHANNEL_START")
events:RegisterEvent("UNIT_SPELLCAST_CHANNEL_STOP")
events:RegisterEvent("UNIT_SPELLCAST_CHANNEL_UPDATE")
events:RegisterEvent("UNIT_SPELLCAST_INTERRUPTIBLE")
events:RegisterEvent("UNIT_SPELLCAST_NOT_INTERRUPTIBLE")
events:RegisterEvent("QUEST_LOG_UPDATE")
pcall(events.RegisterEvent, events, "UNIT_QUEST_LOG_CHANGED")
events:RegisterEvent("PLAYER_FLAGS_CHANGED")
events:RegisterEvent("PLAYER_LEVEL_UP")
State.runtimeEvents = true

function Fn.SyncRuntimeEvents()
    local on = Fn.DB().enabled ~= false
    if on == State.runtimeEvents then
        return
    end
    State.runtimeEvents = on
    if on then
        events:RegisterEvent("PLAYER_TARGET_CHANGED")
        events:RegisterEvent("PLAYER_ROLES_ASSIGNED")
        events:RegisterEvent("GROUP_ROSTER_UPDATE")
        events:RegisterEvent("UPDATE_SHAPESHIFT_FORM")
        events:RegisterEvent("NAME_PLATE_UNIT_ADDED")
        events:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
        events:RegisterEvent("RAID_TARGET_UPDATE")
        BindUnitEvents(nil, "UNIT_HEALTH")
        BindUnitEvents(nil, "UNIT_HEALTH_FREQUENT")
        BindUnitEvents(nil, "UNIT_MAXHEALTH")
        events:RegisterEvent("UNIT_NAME_UPDATE")
        events:RegisterEvent("UNIT_FACTION")
        events:RegisterEvent("UNIT_THREAT_SITUATION_UPDATE")
        events:RegisterEvent("UNIT_THREAT_LIST_UPDATE")
        BindUnitEvents(nil, "UNIT_AURA")
        events:RegisterEvent("UNIT_CLASSIFICATION_CHANGED")
        events:RegisterEvent("UNIT_LEVEL")
        events:RegisterEvent("UNIT_IN_RANGE_UPDATE")
        events:RegisterEvent("UNIT_SPELLCAST_START")
        events:RegisterEvent("UNIT_SPELLCAST_STOP")
        events:RegisterEvent("UNIT_SPELLCAST_FAILED")
        events:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
        events:RegisterEvent("UNIT_SPELLCAST_DELAYED")
        events:RegisterEvent("UNIT_SPELLCAST_CHANNEL_START")
        events:RegisterEvent("UNIT_SPELLCAST_CHANNEL_STOP")
        events:RegisterEvent("UNIT_SPELLCAST_CHANNEL_UPDATE")
        events:RegisterEvent("UNIT_SPELLCAST_INTERRUPTIBLE")
        events:RegisterEvent("UNIT_SPELLCAST_NOT_INTERRUPTIBLE")
        events:RegisterEvent("QUEST_LOG_UPDATE")
        pcall(events.RegisterEvent, events, "UNIT_QUEST_LOG_CHANGED")
        events:RegisterEvent("PLAYER_FLAGS_CHANGED")
        events:RegisterEvent("PLAYER_LEVEL_UP")
        return
    end
    events:UnregisterEvent("PLAYER_TARGET_CHANGED")
    events:UnregisterEvent("PLAYER_ROLES_ASSIGNED")
    events:UnregisterEvent("GROUP_ROSTER_UPDATE")
    events:UnregisterEvent("UPDATE_SHAPESHIFT_FORM")
    events:UnregisterEvent("NAME_PLATE_UNIT_ADDED")
    events:UnregisterEvent("NAME_PLATE_UNIT_REMOVED")
    events:UnregisterEvent("RAID_TARGET_UPDATE")
    UnbindUnitEventFrames()
    events:UnregisterEvent("UNIT_HEALTH")
    events:UnregisterEvent("UNIT_HEALTH_FREQUENT")
    events:UnregisterEvent("UNIT_MAXHEALTH")
    events:UnregisterEvent("UNIT_NAME_UPDATE")
    events:UnregisterEvent("UNIT_FACTION")
    events:UnregisterEvent("UNIT_THREAT_SITUATION_UPDATE")
    events:UnregisterEvent("UNIT_THREAT_LIST_UPDATE")
    events:UnregisterEvent("UNIT_AURA")
    events:UnregisterEvent("UNIT_CLASSIFICATION_CHANGED")
    events:UnregisterEvent("UNIT_LEVEL")
    events:UnregisterEvent("UNIT_IN_RANGE_UPDATE")
    events:UnregisterEvent("UNIT_SPELLCAST_START")
    events:UnregisterEvent("UNIT_SPELLCAST_STOP")
    events:UnregisterEvent("UNIT_SPELLCAST_FAILED")
    events:UnregisterEvent("UNIT_SPELLCAST_INTERRUPTED")
    events:UnregisterEvent("UNIT_SPELLCAST_DELAYED")
    events:UnregisterEvent("UNIT_SPELLCAST_CHANNEL_START")
    events:UnregisterEvent("UNIT_SPELLCAST_CHANNEL_STOP")
    events:UnregisterEvent("UNIT_SPELLCAST_CHANNEL_UPDATE")
    events:UnregisterEvent("UNIT_SPELLCAST_INTERRUPTIBLE")
    events:UnregisterEvent("UNIT_SPELLCAST_NOT_INTERRUPTIBLE")
    events:UnregisterEvent("QUEST_LOG_UPDATE")
    pcall(events.UnregisterEvent, events, "UNIT_QUEST_LOG_CHANGED")
    events:UnregisterEvent("PLAYER_FLAGS_CHANGED")
    events:UnregisterEvent("PLAYER_LEVEL_UP")
end

OnEvent = function(_, event, arg1, _, _, arg4)
    if event == "ADDON_LOADED" then
        if arg1 ~= addonName then
            return
        end
        Fn.DB()
        Fn.SanitizeDB()
        Fn.SyncRuntimeEvents()
        if ns.Options.Setup then
            ns.Options.Setup()
        end
        return
    end

    if event == "PLAYER_LOGIN" or event == "PLAYER_ENTERING_WORLD" then
        local rootDB = (ns.parentNs and ns.parentNs.State and ns.parentNs.State.db) or _G.XiusItsDeadDB
        if type(rootDB) == "table" then
            Fn.MigrateLegacyDB(rootDB)
        end
        Fn.DB()
        Fn.SanitizeDB()
        Fn.RefreshRole()
        Fn.ApplyCVars()
        Fn.SyncRuntimeEvents()
        if ns.Plates.ApplyEnabled then
            ns.Plates.ApplyEnabled()
        end
        if ns.Options.Setup then
            ns.Options.Setup()
        end
        if event == "PLAYER_LOGIN" then
            State.ready = true
            if C_AddOns and C_AddOns.IsAddOnLoaded then
                local ok, loaded = pcall(C_AddOns.IsAddOnLoaded, "Plater")
                if ok and loaded then
                    Fn.Print("Plater is also loaded. Disable Plater so the two nameplate addons do not fight.")
                end
            end
        end
        return
    end

    if event == "PLAYER_REGEN_ENABLED" then
        if State.cvarsPending then
            Fn.ApplyCVars()
        end
        if ns.Plates.FlushCombat then
            ns.Plates.FlushCombat()
        end
        return
    end

    if event == "PLAYER_REGEN_DISABLED" or event == "GROUP_ROSTER_UPDATE" or event == "UPDATE_SHAPESHIFT_FORM" or event == "PLAYER_ROLES_ASSIGNED" then
        Fn.RefreshRole()
        if ns.Plates.RefreshAll then
            ns.Plates.RefreshAll()
        end
        return
    end

    if Fn.DB().enabled == false then
        return
    end

    if event == "NAME_PLATE_UNIT_ADDED" then
        if ns.Plates.OnAdded then
            ns.Plates.OnAdded(arg1)
        end
        if ns.Plates.QueueSuppressRaidTargets then
            ns.Plates.QueueSuppressRaidTargets()
        end
        return
    end

    if event == "NAME_PLATE_UNIT_REMOVED" then
        if ns.Plates.OnRemoved then
            ns.Plates.OnRemoved(arg1)
        end
        return
    end

    if event == "PLAYER_TARGET_CHANGED" or event == "RAID_TARGET_UPDATE" or event == "PLAYER_LEVEL_UP" then
        if ns.Plates.RefreshAll then
            ns.Plates.RefreshAll()
        end
        if event == "RAID_TARGET_UPDATE" and ns.Plates.SuppressRaidTargets then
            ns.Plates.SuppressRaidTargets()
            if ns.Plates.QueueSuppressRaidTargets then
                ns.Plates.QueueSuppressRaidTargets()
            end
        end
        return
    end

    if event == "QUEST_LOG_UPDATE" or (event == "UNIT_QUEST_LOG_CHANGED" and (arg1 == nil or arg1 == "player")) then
        if not State.questRefreshQueued then
            if C_Timer and type(C_Timer.After) == "function" then
                State.questRefreshQueued = true
                C_Timer.After(0.15, function()
                    State.questRefreshQueued = nil
                    if ns.Plates and ns.Plates.RefreshAll then
                        ns.Plates.RefreshAll()
                    end
                end)
            elseif ns.Plates.RefreshAll then
                ns.Plates.RefreshAll()
            end
        end
        return
    end

    if event == "PLAYER_FLAGS_CHANGED" then
        if arg1 == "player" and ns.Plates.RefreshAll then
            ns.Plates.RefreshAll()
        end
        return
    end

    if arg1 == "target" and (event == "UNIT_HEALTH" or event == "UNIT_HEALTH_FREQUENT" or event == "UNIT_MAXHEALTH") then
        if ns.Plates.OnTargetHealthEvent then
            ns.Plates.OnTargetHealthEvent()
        end
        return
    end

    if arg1 == "target" and event == "UNIT_AURA" then
        if ns.Plates.OnTargetAuraEvent then
            ns.Plates.OnTargetAuraEvent()
        end
        return
    end

    if Fn.IsNameplateUnit(arg1) and State.active[arg1] and ns.Plates.OnUnitEvent then
        ns.Plates.OnUnitEvent(arg1, event, arg4)
    end
end

events:SetScript("OnEvent", OnEvent)
for i = 1, #unitEventFrames do
    unitEventFrames[i]:SetScript("OnEvent", OnEvent)
end

if _G.SlashCmdList then
    _G.SLASH_XIUSPLATES1 = "/xplates"
    _G.SLASH_XIUSPLATES2 = "/xiusplates"
    _G.SLASH_XIUSPLATES3 = "/plates"
    _G.SLASH_XIUSPLATES4 = "/xp"
    _G.SlashCmdList.XIUSPLATES = function(msg)
        local cmd = tostring(msg or ""):match("^%s*(%S*)") or ""
        cmd = string.lower(cmd)
        if cmd == "reset" then
            Fn.ResetDefaults()
            return
        end
        if cmd == "debugauras" or cmd == "auras" then
            if ns.Plates.DebugAuras then
                ns.Plates.DebugAuras()
            end
            return
        end
        if ns.Options.Open then
            ns.Options.Open()
        else
            Fn.Print("Type /xius and open Plates.")
        end
    end
end

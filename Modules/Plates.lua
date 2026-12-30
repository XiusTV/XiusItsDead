--[[
    Xius Plates — pooled nameplate overlays.
    Pre-creates frames, reuses them on NAME_PLATE_UNIT_ADDED / REMOVED,
    and only runs OnUpdate while a plate is casting.
]]

local _, ns = ...
ns.PlatesNs = ns.PlatesNs or {}
ns = ns.PlatesNs

local pairs = pairs
local type = type
local pcall = pcall
local floor = math.floor
local min = math.min
local max = math.max
local format = string.format
local CreateFrame = CreateFrame
local GetTime = GetTime
local UnitExists = UnitExists
local UnitHealth = UnitHealth
local UnitHealthMax = UnitHealthMax
local UnitHealthPercent = UnitHealthPercent
local UnitIsUnit = UnitIsUnit
local UnitIsPlayer = UnitIsPlayer
local UnitIsFriend = UnitIsFriend
local UnitReaction = UnitReaction
local UnitIsTapDenied = UnitIsTapDenied
local UnitThreatSituation = UnitThreatSituation
local UnitClassification = UnitClassification
local UnitLevel = UnitLevel
local UnitEffectiveLevel = UnitEffectiveLevel
local GetCreatureDifficultyColor = GetCreatureDifficultyColor
local UnitCastingInfo = UnitCastingInfo
local UnitChannelInfo = UnitChannelInfo
local UnitCastingDuration = UnitCastingDuration
local UnitChannelDuration = UnitChannelDuration
local UnitInRange = UnitInRange
local UnitIsDead = UnitIsDead
local canaccessvalue = canaccessvalue
local hooksecurefunc = hooksecurefunc
local tostring = tostring
local AbbreviateNumbers = AbbreviateNumbers
local percentCurve

local Const = ns.Const
local State = ns.State
local Fn = ns.Fn
local Plates = ns.Plates

local WHITE = "Interface\\Buttons\\WHITE8X8"
local CAST_SPARK = "Interface\\CastingBar\\UI-CastingBar-Spark"
local QUEST_ICON = "Interface\\GossipFrame\\AvailableQuestIcon"
local ELITE_ICON = "nameplates-icon-elite-gold"
local RARE_ICON = "nameplates-icon-elite-silver"
local ELITE_FALLBACK = "Interface\\GLUES\\CharacterSelect\\Glues-AddOn-Icons"
local CLASS_CIRCLES = "Interface\\TargetingFrame\\UI-Classes-Circles"
local MAX_DEBUFFS = 8

local pool = {}
local live = {}
local executeCurve
local savedAlpha = setmetatable({}, { __mode = "k" })
local suppressed = setmetatable({}, { __mode = "k" })
local suppressedPlates = setmetatable({}, { __mode = "k" })
local hooked = setmetatable({}, { __mode = "k" })
local suppressLock = false

local BLIZZARD_KEYS = {
    "healthBar",
    "HealthBar",
    "name",
    "Name",
    "LevelFrame",
    "levelFrame",
    "castBar",
    "CastBar",
    "BuffFrame",
    "BuffFrame2",
    "ClassificationFrame",
    "RaidTargetFrame",
    "selectionHighlight",
    "SelectionHighlight",
    "aggroHighlight",
    "AggroHighlight",
    "aggroHighlightBase",
    "aggroHighlightAdditive",
    "aggroFlash",
    "HealthBarsContainer",
    "CastBarsContainer",
    "AurasFrame",
    "SoftTargetFrame",
    "WidgetContainer",
    "PlayerLevelDiffFrame",
    "Border",
    "border",
    "behindCameraIcon",
}

local COLOR = {
    hostile = { 0.75, 0.00, 0.00 },
    quest = { 1.00, 0.48, 0.00 },
    neutral = { 0.82, 0.66, 0.14 },
    friendly = { 0.00, 0.72, 0.00 },
    friendlyName = { 0.251, 1.00, 0.251 },
    friendlyPlayer = { 0.24, 0.48, 0.78 },
    tapped = { 0.50, 0.50, 0.52 },
    tankAggro = { 0.20, 0.44, 0.78 },
    otherTank = { 0.10, 0.68, 0.85 },
    tankLosing = { 0.85, 0.58, 0.12 },
    tankNone = { 0.75, 0.00, 0.00 },
    dpsAggro = { 0.75, 0.00, 0.00 },
    dpsHigh = { 0.85, 0.58, 0.12 },
    dpsSafe = { 0.20, 0.44, 0.78 },
    execute = { 1.00, 0.82, 0.00 },
    cast = { 1.00, 0.70, 0.00 },
    channel = { 0.30, 0.75, 1.00 },
    uninterruptible = { 0.70, 0.70, 0.72 },
    targetBorder = { 1.00, 0.92, 0.45 },
    border = { 0.05, 0.05, 0.06 },
    background = { 0.08, 0.08, 0.10 },
}

local function CanAccess(value)
    if value == nil then
        return true
    end
    if canaccessvalue then
        local ok, can = pcall(canaccessvalue, value)
        if ok then
            return can and true or false
        end
    end
    return not Fn.IsSecret(value)
end

local function Present(value)
    if not CanAccess(value) then
        return true
    end
    return value ~= nil
end

local function HasCastName(name)
    if not CanAccess(name) then
        return true
    end
    return type(name) == "string" and name ~= ""
end

local function SafeField(frame, key)
    if type(frame) ~= "table" or type(key) ~= "string" then
        return nil
    end
    local ok, value = pcall(function()
        return frame[key]
    end)
    if not ok then
        return nil
    end
    return value
end

local function IsForbidden(frame)
    if type(frame) ~= "table" or Fn.IsSecret(frame) then
        return true
    end
    local fn = SafeField(frame, "IsForbidden")
    if type(fn) ~= "function" then
        return false
    end
    local ok, forbidden = pcall(fn, frame)
    return (not ok) or (forbidden and true or false)
end

-- Nameplate children can fail secret checks and still be safe to alpha/hide.
local function IsFrameForbidden(frame)
    if type(frame) ~= "table" then
        return true
    end
    local fn = SafeField(frame, "IsForbidden")
    if type(fn) ~= "function" then
        return false
    end
    local ok, forbidden = pcall(fn, frame)
    return (not ok) or (forbidden and true or false)
end

local function GetPlate(unit)
    if not (C_NamePlate and type(C_NamePlate.GetNamePlateForUnit) == "function") then
        return nil
    end
    local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if not ok or IsForbidden(plate) then
        return nil
    end
    return plate
end

local function IsPlayerUnit(unit)
    if unit == "player" then
        return true
    end
    if type(UnitIsUnit) ~= "function" then
        return false
    end
    local ok, same = pcall(UnitIsUnit, unit, "player")
    if not ok then
        return false
    end
    return Fn.SafeBool(same, false)
end

local function IsTargetUnit(unit)
    if type(UnitIsUnit) == "function" then
        local ok, same = pcall(UnitIsUnit, unit, "target")
        if ok and not Fn.IsSecret(same) then
            return Fn.SafeBool(same, false)
        end
    end
    local plate = GetPlate(unit)
    local uf = plate and (SafeField(plate, "UnitFrame") or SafeField(plate, "unitFrame"))
    local flag = uf and SafeField(uf, "namePlateIsTarget")
    if flag == true then
        return true
    end
    return false
end

local UnitExistsSafe

local function IsNonUnitPlate(unit)
    if not UnitExistsSafe(unit) then
        return true
    end
    if type(_G.UnitIsGameObject) == "function" then
        local ok, isObj = pcall(_G.UnitIsGameObject, unit)
        if ok and Fn.SafeBool(isObj, false) then
            return true
        end
    end
    if type(UnitGUID) == "function" then
        local ok, guid = pcall(UnitGUID, unit)
        guid = ok and Fn.SafeString(guid, nil) or nil
        if guid and guid:find("GameObject-", 1, true) == 1 then
            return true
        end
    end
    if type(UnitHealthMax) == "function" then
        local ok, maxHp = pcall(UnitHealthMax, unit)
        local plainMax = ok and Fn.SafeNumber(maxHp, nil) or nil
        if plainMax ~= nil and plainMax <= 0 then
            return true
        end
    end
    return false
end

UnitExistsSafe = function(unit)
    if type(UnitExists) ~= "function" then
        return false
    end
    local ok, exists = pcall(UnitExists, unit)
    return ok and not Fn.IsSecret(exists) and exists and true or false
end

local function Paint(tex, r, g, b, a)
    if not tex then
        return
    end
    if tex.SetColorTexture then
        tex:SetColorTexture(r, g, b, a or 1)
    else
        tex:SetTexture(WHITE)
        tex:SetVertexColor(r, g, b, a or 1)
    end
end

local function MakeBorder(parent)
    local edges = {}
    for i = 1, 4 do
        edges[i] = parent:CreateTexture(nil, "OVERLAY")
        Paint(edges[i], COLOR.border[1], COLOR.border[2], COLOR.border[3], 1)
    end
    return edges
end

local function LayoutBorder(edges, frame, thickness)
    local t = thickness or 1
    edges[1]:ClearAllPoints()
    edges[1]:SetPoint("TOPLEFT", frame, "TOPLEFT", -t, t)
    edges[1]:SetPoint("TOPRIGHT", frame, "TOPRIGHT", t, t)
    edges[1]:SetHeight(t)
    edges[2]:ClearAllPoints()
    edges[2]:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", -t, -t)
    edges[2]:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", t, -t)
    edges[2]:SetHeight(t)
    edges[3]:ClearAllPoints()
    edges[3]:SetPoint("TOPLEFT", frame, "TOPLEFT", -t, t)
    edges[3]:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", -t, -t)
    edges[3]:SetWidth(t)
    edges[4]:ClearAllPoints()
    edges[4]:SetPoint("TOPRIGHT", frame, "TOPRIGHT", t, t)
    edges[4]:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", t, -t)
    edges[4]:SetWidth(t)
end

local function SetBorderColor(edges, r, g, b, a)
    for i = 1, 4 do
        Paint(edges[i], r, g, b, a or 1)
    end
end

local function SetFont(fs, size)
    if not fs then
        return
    end
    local font = Const.FONT
    local ok = pcall(fs.SetFont, fs, font, size, "OUTLINE")
    if not ok then
        pcall(fs.SetFont, fs, Const.FONT_FALLBACK, size, "OUTLINE")
    end
    if fs.SetShadowColor then
        pcall(fs.SetShadowColor, fs, 0, 0, 0, 1)
    end
    if fs.SetShadowOffset then
        pcall(fs.SetShadowOffset, fs, 1, -1)
    end
end

local function EnsureExecuteCurve()
    if executeCurve then
        return executeCurve
    end
    if not (C_CurveUtil and type(C_CurveUtil.CreateCurve) == "function") then
        return nil
    end
    local ok, curve = pcall(C_CurveUtil.CreateCurve)
    if not ok or not curve or type(curve) == "string" then
        return nil
    end
    if Enum and Enum.LuaCurveType and Enum.LuaCurveType.Step and type(curve.SetType) == "function" then
        pcall(curve.SetType, curve, Enum.LuaCurveType.Step)
    elseif Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear and type(curve.SetType) == "function" then
        pcall(curve.SetType, curve, Enum.LuaCurveType.Linear)
    end
    executeCurve = curve
    return curve
end

function Plates.RebuildExecuteCurve()
    local curve = EnsureExecuteCurve()
    if not curve or not curve.ClearPoints or not curve.AddPoint then
        return
    end
    local threshold = (Fn.DB().executeThreshold or 20) / 100
    curve:ClearPoints()
    curve:AddPoint(0, 1)
    curve:AddPoint(threshold, 1)
    curve:AddPoint(min(1, threshold + 0.004), 0)
    curve:AddPoint(1, 0)
end

local function IsXiusFrame(frame)
    if type(frame) ~= "table" then
        return false
    end
    return SafeField(frame, "xiusPlate") ~= nil
        or SafeField(frame, "xiusOverlay") ~= nil
        or SafeField(frame, "xidStrata") ~= nil
end

local function RememberAlpha(region)
    if savedAlpha[region] ~= nil then
        return
    end
    local alpha = 1
    local getter = SafeField(region, "GetAlpha")
    if type(getter) == "function" then
        local ok, value = pcall(getter, region)
        local plain = ok and Fn.SafeNumber(value, nil) or nil
        if plain and plain > 0 then
            alpha = plain
        end
    end
    savedAlpha[region] = alpha
end

local function ForceZero(region)
    if type(region) ~= "table" or IsXiusFrame(region) then
        return
    end
    if not State.savedShown then
        State.savedShown = setmetatable({}, { __mode = "k" })
    end
    if State.savedShown[region] == nil then
        local isShownFn = SafeField(region, "IsShown")
        if type(isShownFn) == "function" then
            local okShown, shown = pcall(isShownFn, region)
            State.savedShown[region] = okShown and Fn.SafeBool(shown, false) or false
        else
            State.savedShown[region] = false
        end
    end
    local setter = SafeField(region, "SetAlpha")
    if type(setter) == "function" then
        RememberAlpha(region)
        suppressed[region] = true
        suppressLock = true
        pcall(setter, region, 0)
        suppressLock = false
    else
        suppressed[region] = true
    end
    -- Hide is deferred in combat; alpha 0 still covers ignoreParentAlpha regions.
    if Fn.InLockdown() then
        State.suppressHidePending = true
        return
    end
    local hide = SafeField(region, "Hide")
    if type(hide) == "function" then
        suppressLock = true
        pcall(hide, region)
        suppressLock = false
    end
end

local function HookRegion(region)
    if type(region) ~= "table" or hooked[region] or IsXiusFrame(region) then
        return
    end
    hooked[region] = true
    if type(hooksecurefunc) ~= "function" then
        return
    end
    if type(SafeField(region, "SetAlpha")) == "function" then
        pcall(hooksecurefunc, region, "SetAlpha", function(self, alpha)
            if suppressLock or not suppressed[self] then
                return
            end
            local plain = Fn.SafeNumber(alpha, nil)
            if plain == 0 then
                return
            end
            ForceZero(self)
        end)
    end
    if type(SafeField(region, "Show")) == "function" then
        pcall(hooksecurefunc, region, "Show", function(self)
            if suppressLock or not suppressed[self] then
                return
            end
            ForceZero(self)
        end)
    end
end

local function SuppressRegion(region)
    if type(region) ~= "table" or IsXiusFrame(region) or IsFrameForbidden(region) then
        return
    end
    HookRegion(region)
    ForceZero(region)
end

local function PackResults(ok, ...)
    if not ok then
        return nil
    end
    return { n = select("#", ...), ... }
end

local function SuppressRegionsOf(frame)
    if type(frame) ~= "table" then
        return
    end
    local getRegions = SafeField(frame, "GetRegions")
    if type(getRegions) ~= "function" then
        return
    end
    local packed = PackResults(pcall(getRegions, frame))
    if not packed then
        return
    end
    for n = 1, packed.n do
        SuppressRegion(packed[n])
    end
end

local function SuppressChildrenOf(frame, depth)
    if type(frame) ~= "table" or (depth or 0) > 2 then
        return
    end
    local getChildren = SafeField(frame, "GetChildren")
    if type(getChildren) ~= "function" then
        return
    end
    local packed = PackResults(pcall(getChildren, frame))
    if not packed then
        return
    end
    for n = 1, packed.n do
        local child = packed[n]
        if type(child) == "table" and not IsXiusFrame(child) then
            SuppressRegion(child)
            SuppressRegionsOf(child)
            SuppressChildrenOf(child, (depth or 0) + 1)
        end
    end
end

local function GetUnitFrame(plate)
    if type(plate) ~= "table" then
        return nil
    end
    local uf = SafeField(plate, "UnitFrame") or SafeField(plate, "unitFrame")
    if type(uf) == "table" and not IsFrameForbidden(uf) then
        return uf
    end
    local getChildren = SafeField(plate, "GetChildren")
    if type(getChildren) ~= "function" then
        return nil
    end
    local packed = PackResults(pcall(getChildren, plate))
    if not packed then
        return nil
    end
    for n = 1, packed.n do
        local child = packed[n]
        if type(child) == "table" and not IsFrameForbidden(child) and not IsXiusFrame(child) then
            if SafeField(child, "healthBar") or SafeField(child, "HealthBar") or SafeField(child, "HealthBarsContainer") or SafeField(child, "namePlateUnitToken") then
                return child
            end
        end
    end
    return nil
end

local EnsureBlizzardHooks

local function SuppressNamed(frame, key)
    local child = SafeField(frame, key)
    if not child then
        return nil
    end
    SuppressRegion(child)
    SuppressRegionsOf(child)
    SuppressChildrenOf(child, 0)
    return child
end

local function HideBlizzard(plate, forceFull)
    local uf = GetUnitFrame(plate)
    if not uf then
        return
    end
    -- Fast path: if this plate's UnitFrame tree was already walked and hooked on OnAdded,
    -- avoid re-walking GetChildren()/GetRegions() and allocating PackResults tables on every
    -- CompactUnitFrame_Update* / RefreshAll call in crowded towns.
    if suppressedPlates[plate] and not forceFull then
        local ufSetter = SafeField(uf, "SetAlpha")
        if type(ufSetter) == "function" then
            suppressLock = true
            pcall(ufSetter, uf, 0)
            suppressLock = false
        end
        local rf = SafeField(uf, "RaidTargetFrame")
        if rf then
            ForceZero(rf)
            local ri = SafeField(rf, "RaidTargetIcon")
            if ri then
                ForceZero(ri)
            end
        end
        return
    end
    suppressedPlates[plate] = true
    EnsureBlizzardHooks()
    -- Keep plate and UnitFrame shown so click-targeting still works.
    local ufSetter = SafeField(uf, "SetAlpha")
    if type(ufSetter) == "function" then
        RememberAlpha(uf)
        suppressed[uf] = true
        suppressLock = true
        pcall(ufSetter, uf, 0)
        suppressLock = false
        if type(hooksecurefunc) == "function" and not hooked[uf] then
            hooked[uf] = true
            pcall(hooksecurefunc, uf, "SetAlpha", function(self, alpha)
                if suppressLock or not suppressed[self] then
                    return
                end
                local plain = Fn.SafeNumber(alpha, nil)
                if plain == 0 then
                    return
                end
                suppressLock = true
                pcall(ufSetter, self, 0)
                suppressLock = false
            end)
        end
    end
    for i = 1, #BLIZZARD_KEYS do
        local child = SafeField(uf, BLIZZARD_KEYS[i])
        if child then
            SuppressRegion(child)
            SuppressRegionsOf(child)
            SuppressChildrenOf(child, 0)
            local border = SafeField(child, "border") or SafeField(child, "Border")
            if border then
                SuppressRegion(border)
            end
            local bg = SafeField(child, "background") or SafeField(child, "Background")
            if bg then
                SuppressRegion(bg)
            end
            local text = SafeField(child, "Text") or SafeField(child, "text")
            if text then
                SuppressRegion(text)
            end
            SuppressRegion(SafeField(child, "LeftText"))
            SuppressRegion(SafeField(child, "RightText"))
            SuppressRegion(SafeField(child, "selectedBorder"))
            SuppressRegion(SafeField(child, "bgTexture"))
            SuppressRegion(SafeField(child, "RaidTargetIcon"))
        end
    end
    local container = SafeField(uf, "HealthBarsContainer")
    local healthBar = SafeField(uf, "healthBar") or (container and SafeField(container, "healthBar"))
    if healthBar then
        SuppressRegion(healthBar)
        SuppressRegionsOf(healthBar)
        SuppressChildrenOf(healthBar, 0)
        SuppressRegion(SafeField(healthBar, "Text"))
        SuppressRegion(SafeField(healthBar, "LeftText"))
        SuppressRegion(SafeField(healthBar, "RightText"))
        SuppressRegion(SafeField(healthBar, "selectedBorder"))
        SuppressRegion(SafeField(healthBar, "deselectedOverlay"))
        SuppressRegion(SafeField(healthBar, "bgTexture"))
        SuppressRegion(SafeField(healthBar, "barTexture"))
        SuppressRegion(SafeField(healthBar, "border") or SafeField(healthBar, "Border"))
    end
    local raidFrame = SuppressNamed(uf, "RaidTargetFrame")
    if raidFrame then
        SuppressRegion(SafeField(raidFrame, "RaidTargetIcon"))
    end
    SuppressNamed(uf, "name")
    SuppressNamed(uf, "selectionHighlight")
    SuppressNamed(uf, "LevelFrame")
    SuppressNamed(uf, "PlayerLevelDiffFrame")
    SuppressRegionsOf(uf)
    SuppressChildrenOf(uf, 0)
    local getPlateChildren = SafeField(plate, "GetChildren")
    if type(getPlateChildren) == "function" then
        local packed = PackResults(pcall(getPlateChildren, plate))
        if packed then
            for n = 1, packed.n do
                local child = packed[n]
                if type(child) == "table" and child ~= uf and not IsXiusFrame(child) then
                    SuppressRegion(child)
                    SuppressRegionsOf(child)
                    SuppressChildrenOf(child, 0)
                end
            end
        end
    end
    local levelFrame = SafeField(uf, "LevelFrame") or SafeField(uf, "levelFrame")
    if levelFrame then
        SuppressRegion(levelFrame)
        SuppressRegionsOf(levelFrame)
        SuppressChildrenOf(levelFrame, 0)
        SuppressRegion(SafeField(levelFrame, "LevelText"))
        SuppressRegion(SafeField(levelFrame, "HighLevelTexture"))
    end
end

local function PlateFromUnitFrame(frame)
    if type(frame) ~= "table" then
        return nil
    end
    local plate = SafeField(frame, "namePlateFrame") or SafeField(frame, "nameplate")
    if type(plate) == "table" and suppressedPlates[plate] then
        return plate
    end
    local getParent = SafeField(frame, "GetParent")
    if type(getParent) == "function" then
        local ok, parent = pcall(getParent, frame)
        if ok and type(parent) == "table" and suppressedPlates[parent] then
            return parent
        end
    end
    return nil
end

local function QuickSuppressPlate(plate)
    local uf = GetUnitFrame(plate)
    if not uf then
        return
    end
    ForceZero(uf)
    local rf = SafeField(uf, "RaidTargetFrame")
    if rf then
        ForceZero(rf)
        local ri = SafeField(rf, "RaidTargetIcon")
        if ri then
            ForceZero(ri)
        end
    end
    local cf = SafeField(uf, "ClassificationFrame")
    if cf then
        ForceZero(cf)
        local ind = SafeField(cf, "classificationIndicator")
        if ind then
            ForceZero(ind)
        end
    end
    local nm = SafeField(uf, "name")
    if nm then
        ForceZero(nm)
    end
end

function Plates.IsPortalOrObject(unit)
    if type(unit) ~= "string" then
        return false
    end
    if IsNonUnitPlate(unit) then
        return true
    end
    if type(UnitName) == "function" then
        local okN, uname = pcall(UnitName, unit)
        uname = okN and Fn.SafeString(uname, nil) or nil
        if uname == "Summoning Portal"
            or uname == "Soulwell"
            or uname == "Meeting Stone"
            or uname == "Ritual of Summoning Portal" then
            return true
        end
    end
    local isPlayer = false
    if type(UnitIsPlayer) == "function" then
        local okP, pl = pcall(UnitIsPlayer, unit)
        isPlayer = okP and Fn.SafeBool(pl, false) or false
    end
    if isPlayer then
        return false
    end
    local canAttack = false
    if type(UnitCanAttack) == "function" then
        local okA, atk = pcall(UnitCanAttack, "player", unit)
        canAttack = okA and Fn.SafeBool(atk, false) or false
    end
    if canAttack then
        return false
    end
    if type(_G.UnitCreatureType) == "function" then
        local okT, ctype = pcall(_G.UnitCreatureType, unit)
        if okT and not Fn.IsSecret(ctype) then
            local ct = Fn.SafeString(ctype, nil)
            if ct == nil or ct == "" or ct == "Not specified" then
                return true
            end
        end
    end
    return false
end

function Plates.SyncPortalClassification(unit, plate)
    plate = plate or GetPlate(unit)
    local uf = GetUnitFrame(plate)
    if not uf then
        return
    end
    local cf = SafeField(uf, "ClassificationFrame")
    if type(cf) ~= "table" then
        return
    end
    local ind = SafeField(cf, "classificationIndicator")
    local map = Plates._portalClassFrames
    if not map then
        map = setmetatable({}, { __mode = "k" })
        Plates._portalClassFrames = map
    end
    if Plates.IsPortalOrObject(unit) then
        map[cf] = true
        EnsureBlizzardHooks()
        SuppressRegion(cf)
        if type(ind) == "table" then
            SuppressRegion(ind)
        end
        if not Fn.InLockdown() then
            local hideCf = SafeField(cf, "Hide")
            if type(hideCf) == "function" then
                pcall(hideCf, cf)
            end
            if type(ind) == "table" then
                local hideInd = SafeField(ind, "Hide")
                if type(hideInd) == "function" then
                    pcall(hideInd, ind)
                end
            end
        end
    elseif map[cf] then
        map[cf] = nil
        if not suppressedPlates[plate] then
            suppressed[cf] = nil
            local setterCf = SafeField(cf, "SetAlpha")
            if type(setterCf) == "function" then
                suppressLock = true
                pcall(setterCf, cf, savedAlpha[cf] or 1)
                suppressLock = false
            end
            savedAlpha[cf] = nil
            if type(ind) == "table" then
                suppressed[ind] = nil
                local setterInd = SafeField(ind, "SetAlpha")
                if type(setterInd) == "function" then
                    suppressLock = true
                    pcall(setterInd, ind, savedAlpha[ind] or 1)
                    suppressLock = false
                end
                savedAlpha[ind] = nil
            end
        end
    end
end

EnsureBlizzardHooks = function()
    if type(hooksecurefunc) ~= "function" then
        return
    end
    local function Resuppress(frame)
        local plate = PlateFromUnitFrame(frame)
        if plate then
            QuickSuppressPlate(plate)
        end
    end
    local function ResuppressClassification(frame)
        if type(frame) ~= "table" then
            return
        end
        local plate = PlateFromUnitFrame(frame)
        if plate then
            QuickSuppressPlate(plate)
            return
        end
        local cf = SafeField(frame, "ClassificationFrame")
        if type(cf) ~= "table" then
            return
        end
        local map = Plates._portalClassFrames
        local unit = Fn.SafeString(SafeField(frame, "unit") or SafeField(frame, "displayedUnit"), nil)
        if (map and map[cf]) or (unit and Plates.IsPortalOrObject(unit)) then
            ForceZero(cf)
            local ind = SafeField(cf, "classificationIndicator")
            if type(ind) == "table" then
                ForceZero(ind)
            end
            if not Fn.InLockdown() then
                local hideCf = SafeField(cf, "Hide")
                if type(hideCf) == "function" then
                    pcall(hideCf, cf)
                end
            end
        end
    end
    if not Plates._cufHooked then
        Plates._cufHooked = true
        if type(_G.CompactUnitFrame_UpdateAll) == "function" then
            pcall(hooksecurefunc, _G, "CompactUnitFrame_UpdateAll", Resuppress)
        end
        if type(_G.CompactUnitFrame_UpdateName) == "function" then
            pcall(hooksecurefunc, _G, "CompactUnitFrame_UpdateName", Resuppress)
        end
        if type(_G.CompactUnitFrame_UpdateSelectionHighlight) == "function" then
            pcall(hooksecurefunc, _G, "CompactUnitFrame_UpdateSelectionHighlight", Resuppress)
        end
        if type(_G.CompactUnitFrame_UpdateRaidTarget) == "function" then
            pcall(hooksecurefunc, _G, "CompactUnitFrame_UpdateRaidTarget", Resuppress)
        end
        if type(_G.CompactUnitFrame_UpdateClassificationIndicator) == "function" then
            pcall(hooksecurefunc, _G, "CompactUnitFrame_UpdateClassificationIndicator", ResuppressClassification)
        end
    end
    local mixin = _G.NamePlateUnitFrameMixin
    if not Plates._mixinHooked and type(mixin) == "table" then
        Plates._mixinHooked = true
        if type(mixin.UpdateRaidTarget) == "function" then
            pcall(hooksecurefunc, mixin, "UpdateRaidTarget", Resuppress)
        end
        if type(mixin.UpdateAnchors) == "function" then
            pcall(hooksecurefunc, mixin, "UpdateAnchors", Resuppress)
        end
        if type(SafeField(mixin, "UpdateClassificationIndicator")) == "function" then
            pcall(hooksecurefunc, mixin, "UpdateClassificationIndicator", ResuppressClassification)
        end
    end
    local raidMixin = _G.NamePlateRaidTargetMixin
    if not Plates._raidHooked and type(raidMixin) == "table" and type(raidMixin.UpdateShownState) == "function" then
        Plates._raidHooked = true
        pcall(hooksecurefunc, raidMixin, "UpdateShownState", function(raidFrame)
            if type(raidFrame) ~= "table" then
                return
            end
            local managed = suppressed[raidFrame] and true or false
            if not managed then
                local getParent = SafeField(raidFrame, "GetParent")
                if type(getParent) == "function" then
                    local okParent, uf = pcall(getParent, raidFrame)
                    if okParent and type(uf) == "table" then
                        local plate = SafeField(uf, "namePlateFrame") or SafeField(uf, "nameplate")
                        if type(plate) == "table" and suppressedPlates[plate] then
                            managed = true
                        else
                            local getUfParent = SafeField(uf, "GetParent")
                            if type(getUfParent) == "function" then
                                local okUfParent, ufParent = pcall(getUfParent, uf)
                                managed = okUfParent and type(ufParent) == "table" and suppressedPlates[ufParent] and true or false
                            end
                        end
                    end
                end
            end
            if not managed then
                return
            end
            ForceZero(raidFrame)
            SuppressRegion(SafeField(raidFrame, "RaidTargetIcon"))
        end)
    end
end

local function RestoreBlizzard(plate)
    if not plate then
        return
    end
    suppressedPlates[plate] = nil
    local uf = GetUnitFrame(plate)
    if not uf then
        return
    end
    suppressed[uf] = nil
    local ufAlpha = savedAlpha[uf]
    savedAlpha[uf] = nil
    local ufSetter = SafeField(uf, "SetAlpha")
    if type(ufSetter) == "function" then
        suppressLock = true
        pcall(ufSetter, uf, ufAlpha or 1)
        suppressLock = false
    end
    local raidFrame = SafeField(uf, "RaidTargetFrame")
    local raidIcon = raidFrame and SafeField(raidFrame, "RaidTargetIcon") or nil
    local function RestoreRegion(region)
        if type(region) ~= "table" then
            return
        end
        suppressed[region] = nil
        local alpha = savedAlpha[region]
        savedAlpha[region] = nil
        local wasShown = State.savedShown and State.savedShown[region] or false
        if State.savedShown then
            State.savedShown[region] = nil
        end
        -- Never force-show Blizzard's RaidTargetFrame / RaidTargetIcon on restore:
        -- when recycled onto an unmarked unit or world object (e.g. mailbox),
        -- RaidTargetIcon still has full (0,1,0,1) spritesheet texcoords.
        if region == raidFrame or region == raidIcon then
            if not Fn.InLockdown() then
                local hide = SafeField(region, "Hide")
                if type(hide) == "function" then
                    pcall(hide, region)
                end
            end
            local setter = SafeField(region, "SetAlpha")
            if type(setter) == "function" then
                suppressLock = true
                pcall(setter, region, alpha or 1)
                suppressLock = false
            end
            return
        end
        local setter = SafeField(region, "SetAlpha")
        if type(setter) == "function" then
            suppressLock = true
            pcall(setter, region, alpha or 1)
            suppressLock = false
        end
        if wasShown then
            local show = SafeField(region, "Show")
            if type(show) == "function" then
                pcall(show, region)
            end
        end
    end
    local function RestoreTree(frame, depth)
        if type(frame) ~= "table" or IsXiusFrame(frame) or (depth or 0) > 3 then
            return
        end
        RestoreRegion(frame)
        local getRegions = SafeField(frame, "GetRegions")
        if type(getRegions) == "function" then
            local packed = PackResults(pcall(getRegions, frame))
            if packed then
                for n = 1, packed.n do
                    RestoreRegion(packed[n])
                end
            end
        end
        RestoreRegion(SafeField(frame, "border") or SafeField(frame, "Border"))
        RestoreRegion(SafeField(frame, "background") or SafeField(frame, "Background"))
        RestoreRegion(SafeField(frame, "Text") or SafeField(frame, "text"))
        RestoreRegion(SafeField(frame, "LeftText"))
        RestoreRegion(SafeField(frame, "RightText"))
        RestoreRegion(SafeField(frame, "RaidTargetIcon"))
        RestoreRegion(SafeField(frame, "selectedBorder"))
        RestoreRegion(SafeField(frame, "bgTexture"))
        RestoreRegion(SafeField(frame, "barTexture"))
        RestoreRegion(SafeField(frame, "deselectedOverlay"))
        RestoreRegion(SafeField(frame, "LevelText"))
        RestoreRegion(SafeField(frame, "HighLevelTexture"))
        local getChildren = SafeField(frame, "GetChildren")
        if type(getChildren) == "function" then
            local packedKids = PackResults(pcall(getChildren, frame))
            if packedKids then
                for n = 1, packedKids.n do
                    RestoreTree(packedKids[n], (depth or 0) + 1)
                end
            end
        end
    end
    for i = 1, #BLIZZARD_KEYS do
        RestoreTree(SafeField(uf, BLIZZARD_KEYS[i]), 0)
    end
    local container = SafeField(uf, "HealthBarsContainer")
    RestoreTree(SafeField(uf, "healthBar") or (container and SafeField(container, "healthBar")), 0)
    RestoreTree(SafeField(uf, "RaidTargetFrame"), 0)
    RestoreTree(SafeField(uf, "name"), 0)
    RestoreTree(SafeField(uf, "selectionHighlight"), 0)
    local getRegions = SafeField(uf, "GetRegions")
    if type(getRegions) == "function" then
        local packed = PackResults(pcall(getRegions, uf))
        if packed then
            for n = 1, packed.n do
                RestoreRegion(packed[n])
            end
        end
    end
    local getPlateChildren = SafeField(plate, "GetChildren")
    if type(getPlateChildren) == "function" then
        local packed = PackResults(pcall(getPlateChildren, plate))
        if packed then
            for n = 1, packed.n do
                local child = packed[n]
                if type(child) == "table" and child ~= uf and not SafeField(child, "xiusPlate") then
                    RestoreRegion(child)
                end
            end
        end
    end
end

local function CreateDebuffIcon(parent, index)
    local icon = CreateFrame("Frame", nil, parent)
    icon.xiusPlate = true
    icon:SetSize(20, 20)
    icon:EnableMouse(false)
    icon.border = icon:CreateTexture(nil, "BACKGROUND")
    icon.border:SetPoint("TOPLEFT", -1, 1)
    icon.border:SetPoint("BOTTOMRIGHT", 1, -1)
    Paint(icon.border, COLOR.border[1], COLOR.border[2], COLOR.border[3], 1)
    icon.tex = icon:CreateTexture(nil, "ARTWORK")
    icon.tex:SetAllPoints()
    icon.tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    local ok, cd = pcall(CreateFrame, "Cooldown", nil, icon, "CooldownFrameTemplate")
    if ok and cd then
        cd:SetAllPoints()
        if cd.SetHideCountdownNumbers then
            cd:SetHideCountdownNumbers(true)
        end
        if cd.SetDrawSwipe then
            cd:SetDrawSwipe(true)
        end
        if cd.SetDrawEdge then
            cd:SetDrawEdge(true)
        end
        if cd.SetDrawBling then
            cd:SetDrawBling(false)
        end
        icon.cooldown = cd
    end
    icon.textLayer = CreateFrame("Frame", nil, icon)
    icon.textLayer:SetAllPoints()
    icon.textLayer:SetFrameLevel((icon:GetFrameLevel() or 1) + 4)
    icon.textLayer:EnableMouse(false)
    icon.duration = icon.textLayer:CreateFontString(nil, "OVERLAY")
    icon.duration:SetPoint("CENTER", icon.textLayer, "CENTER", 0, 0)
    icon.duration:SetJustifyH("CENTER")
    icon.duration:SetTextColor(1, 1, 1, 1)
    SetFont(icon.duration, 10)
    icon.stacks = icon.textLayer:CreateFontString(nil, "OVERLAY")
    icon.stacks:SetPoint("BOTTOMRIGHT", icon.textLayer, "BOTTOMRIGHT", 1, -1)
    icon.stacks:SetJustifyH("RIGHT")
    icon.stacks:SetTextColor(1, 1, 1, 1)
    SetFont(icon.stacks, 9)
    icon:Hide()
    icon.index = index
    return icon
end

local function BuildOverlay()
    local overlay = CreateFrame("Frame", nil, UIParent)
    overlay:SetSize(124, 56)
    overlay:Hide()
    overlay:EnableMouse(false)
    overlay.xiusPlate = true

    overlay.health = CreateFrame("StatusBar", nil, overlay)
    overlay.health:SetSize(124, 14)
    overlay.health:SetPoint("CENTER", overlay, "CENTER", 0, 0)
    overlay.health:SetStatusBarTexture(WHITE)
    if overlay.health.SetReverseFill then
        overlay.health:SetReverseFill(false)
    end
    overlay.health:SetMinMaxValues(0, 1)
    overlay.health:SetValue(1)
    overlay.health:SetStatusBarColor(COLOR.hostile[1], COLOR.hostile[2], COLOR.hostile[3], 1)
    overlay.health:EnableMouse(false)

    overlay.healthBG = overlay.health:CreateTexture(nil, "BACKGROUND")
    overlay.healthBG:SetAllPoints()
    Paint(overlay.healthBG, COLOR.background[1], COLOR.background[2], COLOR.background[3], 0.92)

    overlay.healthBorder = MakeBorder(overlay.health)
    overlay.executeGlow = CreateFrame("Frame", nil, overlay)
    overlay.executeGlow.xiusPlate = true
    overlay.executeGlow:SetAllPoints(overlay.health)
    overlay.executeGlow:SetFrameLevel((overlay.health:GetFrameLevel() or 1) + 4)
    overlay.executeGlow:EnableMouse(false)
    overlay.executeEdges = MakeBorder(overlay.executeGlow)
    SetBorderColor(overlay.executeEdges, COLOR.execute[1], COLOR.execute[2], COLOR.execute[3], 1)
    overlay.executeGlow:Hide()

    overlay.name = overlay:CreateFontString(nil, "OVERLAY")
    overlay.name:SetPoint("TOP", overlay.health, "BOTTOM", 0, -2)
    overlay.name:SetJustifyH("CENTER")
    overlay.name:SetTextColor(1, 1, 1, 1)

    overlay.level = overlay:CreateFontString(nil, "OVERLAY")
    overlay.level:SetPoint("BOTTOMRIGHT", overlay.health, "TOPRIGHT", 1, 2)
    overlay.level:SetJustifyH("RIGHT")
    overlay.level:SetTextColor(1, 1, 1, 1)

    overlay.hpLayer = CreateFrame("Frame", nil, overlay)
    overlay.hpLayer:SetAllPoints(overlay.health)
    overlay.hpLayer:SetFrameLevel((overlay.health:GetFrameLevel() or 1) + 8)
    overlay.hpLayer:EnableMouse(false)
    overlay.hpText = overlay.hpLayer:CreateFontString(nil, "OVERLAY")
    overlay.hpText:SetPoint("CENTER", overlay.hpLayer, "CENTER", 0, 0)
    overlay.hpText:SetJustifyH("CENTER")
    overlay.hpText:SetJustifyV("MIDDLE")
    overlay.hpText:SetTextColor(1, 1, 1, 1)
    overlay.hpText:SetDrawLayer("OVERLAY", 7)
    overlay.hpText:SetWidth(116)

    overlay.raidIcon = overlay:CreateTexture(nil, "OVERLAY")
    overlay.raidIcon:SetSize(14, 14)
    overlay.raidIcon:SetPoint("RIGHT", overlay.health, "LEFT", -3, 0)
    overlay.raidIcon:Hide()

    overlay.quest = overlay:CreateTexture(nil, "OVERLAY")
    overlay.quest:SetSize(14, 14)
    overlay.quest:SetPoint("RIGHT", overlay.health, "LEFT", -3, 0)
    overlay.quest:SetTexture(QUEST_ICON)
    overlay.quest:Hide()

    overlay.classIcon = overlay:CreateTexture(nil, "OVERLAY")
    overlay.classIcon:SetSize(12, 12)
    overlay.classIcon:SetPoint("LEFT", overlay.health, "RIGHT", 3, 0)
    overlay.classIcon:Hide()

    overlay.elite = overlay:CreateTexture(nil, "OVERLAY")
    overlay.elite:SetSize(16, 16)
    overlay.elite:SetPoint("RIGHT", overlay.level, "LEFT", -4, 0)
    overlay.elite:Hide()

    overlay.cast = CreateFrame("StatusBar", nil, overlay)
    overlay.cast:SetSize(124, 8)
    overlay.cast:SetPoint("TOPLEFT", overlay.health, "BOTTOMLEFT", 0, -1)
    overlay.cast:SetPoint("TOPRIGHT", overlay.health, "BOTTOMRIGHT", 0, -1)
    overlay.cast:SetStatusBarTexture(WHITE)
    overlay.cast:SetMinMaxValues(0, 1)
    overlay.cast:SetValue(0)
    overlay.cast:EnableMouse(false)
    overlay.castBG = overlay.cast:CreateTexture(nil, "BACKGROUND")
    overlay.castBG:SetAllPoints()
    Paint(overlay.castBG, 0.06, 0.06, 0.07, 0.90)
    overlay.castBorder = MakeBorder(overlay.cast)
    overlay.castIcon = overlay.cast:CreateTexture(nil, "OVERLAY")
    overlay.castIcon:SetSize(10, 10)
    overlay.castIcon:SetPoint("RIGHT", overlay.cast, "LEFT", -2, 0)
    overlay.castIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    overlay.castName = overlay.cast:CreateFontString(nil, "OVERLAY")
    overlay.castName:SetPoint("LEFT", overlay.cast, "LEFT", 6, 0)
    overlay.castName:SetPoint("RIGHT", overlay.cast, "RIGHT", -24, 0)
    overlay.castName:SetJustifyH("LEFT")
    overlay.castName:SetTextColor(1, 1, 1, 1)
    overlay.castTime = overlay.cast:CreateFontString(nil, "OVERLAY")
    overlay.castTime:SetPoint("RIGHT", overlay.cast, "RIGHT", -4, 0)
    overlay.castTime:SetJustifyH("RIGHT")
    overlay.castTime:SetTextColor(1, 1, 1, 1)
    overlay.castSpark = overlay.cast:CreateTexture(nil, "OVERLAY")
    overlay.castSpark:SetTexture(CAST_SPARK)
    overlay.castSpark:SetSize(8, 14)
    overlay.castSpark:SetBlendMode("ADD")
    overlay.cast:Hide()

    overlay.debuffs = CreateFrame("Frame", nil, overlay)
    overlay.debuffs.xiusPlate = true
    overlay.debuffs:SetSize(124, 20)
    overlay.debuffs:SetPoint("BOTTOMLEFT", overlay.health, "TOPLEFT", 0, 4)
    overlay.debuffs:SetFrameLevel((overlay.health:GetFrameLevel() or 1) + 10)
    overlay.debuffs:EnableMouse(false)
    overlay.debuffIcons = {}
    for i = 1, MAX_DEBUFFS do
        overlay.debuffIcons[i] = CreateDebuffIcon(overlay.debuffs, i)
    end

    overlay.cast.owner = overlay
    overlay.cast:SetScript("OnUpdate", nil)
    return overlay
end

local function Acquire()
    local overlay = pool[#pool]
    if overlay then
        pool[#pool] = nil
        return overlay
    end
    return BuildOverlay()
end

local function IsFriendlyUnit(unit)
    if type(UnitIsFriend) == "function" then
        local ok, friend = pcall(UnitIsFriend, "player", unit)
        if ok and not Fn.IsSecret(friend) and friend then
            return true
        end
    end
    if type(UnitReaction) == "function" then
        local ok, reaction = pcall(UnitReaction, unit, "player")
        reaction = ok and Fn.SafeNumber(reaction, nil) or nil
        if reaction and reaction >= 5 then
            return true
        end
    end
    return false
end

local function IsNameOnly(unit)
    local db = Fn.DB()
    if db.friendlyNameOnly == false then
        return false
    end
    return IsFriendlyUnit(unit)
end

local function AnchorName(overlay)
    overlay.name:ClearAllPoints()
    if overlay.nameOnly then
        overlay.name:SetPoint("CENTER", overlay, "CENTER", 0, -8)
        overlay.name:SetJustifyH("CENTER")
        return
    end
    if overlay.casting or (overlay.cast and overlay.cast:IsShown()) then
        overlay.name:SetPoint("TOP", overlay.cast, "BOTTOM", 0, -2)
    else
        overlay.name:SetPoint("TOP", overlay.health, "BOTTOM", 0, -2)
    end
end

local function ApplyNameOnlyVisuals(overlay)
    overlay.nameOnly = true
    overlay.health:Hide()
    if overlay.hpLayer then
        overlay.hpLayer:Hide()
    end
    if overlay.hpText then
        overlay.hpText:SetText("")
        overlay.hpText:Hide()
    end
    overlay.level:Hide()
    overlay.level:SetText("")
    overlay.cast:Hide()
    if overlay.castSpark then
        overlay.castSpark:Hide()
    end
    overlay.casting = nil
    overlay.cast:SetScript("OnUpdate", nil)
    overlay.debuffs:Hide()
    if overlay.executeGlow then
        overlay.executeGlow:Hide()
    end
    overlay.quest:Hide()
    overlay.elite:Hide()
    overlay.classIcon:Hide()
    overlay.name:Show()
    AnchorName(overlay)
    if overlay.unit and Plates.UpdateRaidIcon then
        Plates.UpdateRaidIcon(overlay, overlay.unit)
    elseif overlay.raidIcon then
        overlay.raidIcon:Hide()
    end
end

local function RestorePlateVisuals(overlay)
    overlay.nameOnly = nil
    overlay.health:Show()
    overlay.level:Show()
    if overlay.hpLayer then
        overlay.hpLayer:Show()
    end
    if overlay.hpText then
        overlay.hpText:Show()
    end
end

local function Release(overlay)
    if not overlay then
        return
    end
    overlay.unit = nil
    overlay.plate = nil
    overlay.nameOnly = nil
    overlay.casting = nil
    overlay.channeling = nil
    overlay.castStart = nil
    overlay.castEnd = nil
    overlay.plainPct = nil
    overlay.cast:SetScript("OnUpdate", nil)
    overlay.cast:Hide()
    overlay.castSpark:Hide()
    overlay.castIcon:Hide()
    overlay.castName:SetText("")
    overlay.castTime:SetText("")
    overlay.executeGlow:Hide()
    overlay.hpLayer:Hide()
    overlay.hpText:SetText("")
    overlay.name:SetText("")
    overlay.level:SetText("")
    overlay.quest:Hide()
    overlay.elite:Hide()
    overlay.classIcon:Hide()
    if overlay.raidIcon then
        overlay.raidIcon:Hide()
    end
    overlay.debuffs:Hide()
    overlay._debuffShown = 0
    if overlay.debuffIcons then
        for i = 1, MAX_DEBUFFS do
            local icon = overlay.debuffIcons[i]
            if icon then
                icon.expires = nil
                icon:Hide()
            end
        end
    end
    overlay.health:Hide()
    AnchorName(overlay)
    overlay:Hide()
    overlay:SetParent(UIParent)
    overlay:ClearAllPoints()
    pool[#pool + 1] = overlay
end

local function LayoutOverlay(overlay)
    local db = Fn.DB()
    local width = db.width or 124
    local height = db.height or 14
    local border = db.borderThickness or 1
    local castH = db.castBarHeight or 8
    local fontSize = db.fontSize or 10
    local scale = db.scale or 1
    local texKey = db.barTexture or "flat"
    local nameOnly = overlay.nameOnly and true or false
    local questShown = (overlay.quest and overlay.quest:IsShown()) and true or false
    if overlay._lw == width
        and overlay._lh == height
        and overlay._lb == border
        and overlay._lch == castH
        and overlay._fontSize == fontSize
        and overlay._lscale == scale
        and overlay._ltex == texKey
        and overlay._lnameOnly == nameOnly
        and overlay._lquestShown == questShown then
        return
    end
    overlay._lw = width
    overlay._lh = height
    overlay._lb = border
    overlay._lch = castH
    overlay._lscale = scale
    overlay._ltex = texKey
    overlay._lnameOnly = nameOnly
    overlay._lquestShown = questShown
    overlay:SetScale(scale)
    overlay.health:SetSize(width, height)
    overlay.cast:ClearAllPoints()
    overlay.cast:SetPoint("TOPLEFT", overlay.health, "BOTTOMLEFT", 0, -1)
    overlay.cast:SetPoint("TOPRIGHT", overlay.health, "BOTTOMRIGHT", 0, -1)
    overlay.cast:SetHeight(castH)
    AnchorName(overlay)
    overlay.level:ClearAllPoints()
    overlay.level:SetPoint("BOTTOMRIGHT", overlay.health, "TOPRIGHT", 1, 2)
    overlay.elite:SetSize(16, 16)
    overlay.elite:ClearAllPoints()
    overlay.elite:SetPoint("RIGHT", overlay.level, "LEFT", -4, 0)
    overlay.debuffs:SetSize(width, 20)
    if overlay._debuffAnchorW ~= width then
        overlay._debuffAnchorW = width
        overlay.debuffs:ClearAllPoints()
        overlay.debuffs:SetPoint("BOTTOMLEFT", overlay.health, "TOPLEFT", 0, 4)
    end
    overlay.debuffs:SetFrameLevel((overlay.health:GetFrameLevel() or 1) + 10)
    overlay.hpLayer:ClearAllPoints()
    overlay.hpLayer:SetAllPoints(overlay.health)
    overlay.hpLayer:SetFrameLevel((overlay.health:GetFrameLevel() or 1) + 8)
    overlay.hpText:ClearAllPoints()
    overlay.hpText:SetPoint("CENTER", overlay.hpLayer, "CENTER", 0, 0)
    overlay.hpText:SetWidth(max(40, width - 8))
    if overlay.raidIcon then
        overlay.raidIcon:SetSize(max(12, height), max(12, height))
        overlay.raidIcon:ClearAllPoints()
        if overlay.nameOnly then
            overlay.raidIcon:SetPoint("RIGHT", overlay.name, "LEFT", -4, 0)
        elseif overlay.quest and overlay.quest:IsShown() then
            overlay.raidIcon:SetPoint("RIGHT", overlay.quest, "LEFT", -2, 0)
        else
            overlay.raidIcon:SetPoint("RIGHT", overlay.health, "LEFT", -3, 0)
        end
    end
    LayoutBorder(overlay.healthBorder, overlay.health, 1)
    if overlay.executeGlow and overlay.executeEdges then
        overlay.executeGlow:SetAllPoints(overlay.health)
        overlay.executeGlow:SetFrameLevel((overlay.health:GetFrameLevel() or 1) + 4)
        LayoutBorder(overlay.executeEdges, overlay.health, 2)
    end
    LayoutBorder(overlay.castBorder, overlay.cast, border)
    overlay.castIcon:SetSize(castH + 2, castH + 2)
    if overlay._fontSize ~= fontSize then
        overlay._fontSize = fontSize
        SetFont(overlay.name, fontSize)
        SetFont(overlay.level, max(11, fontSize + 2))
        SetFont(overlay.hpText, fontSize)
        SetFont(overlay.castName, max(7, fontSize - 1))
        SetFont(overlay.castTime, max(7, fontSize - 1))
        for i = 1, MAX_DEBUFFS do
            local icon = overlay.debuffIcons and overlay.debuffIcons[i]
            if icon then
                if icon.duration then
                    SetFont(icon.duration, max(10, fontSize + 1))
                end
                if icon.stacks then
                    SetFont(icon.stacks, max(8, fontSize - 1))
                end
            end
        end
    end
    local tex = Fn.TexturePath()
    if (Fn.DB().barTexture or "flat") == "flat" then
        tex = WHITE
    end
    overlay.health:SetStatusBarTexture(tex)
    overlay.cast:SetStatusBarTexture(tex)
    local fill = overlay.health.GetStatusBarTexture and overlay.health:GetStatusBarTexture()
    if fill and (Fn.DB().barTexture or "flat") == "flat" then
        pcall(fill.SetTexture, fill, WHITE)
        if fill.SetHorizTile then
            pcall(fill.SetHorizTile, fill, false)
        end
        if fill.SetVertTile then
            pcall(fill.SetVertTile, fill, false)
        end
    end
end

local function ReactionColor(unit)
    local tapped = false
    if type(UnitIsTapDenied) == "function" then
        local ok, value = pcall(UnitIsTapDenied, unit)
        tapped = ok and Fn.SafeBool(value, false) or false
    end
    if tapped then
        return COLOR.tapped[1], COLOR.tapped[2], COLOR.tapped[3]
    end
    local reaction
    if type(UnitReaction) == "function" then
        local ok, value = pcall(UnitReaction, unit, "player")
        reaction = ok and Fn.SafeNumber(value, nil) or nil
    end
    if reaction and reaction >= 5 then
        return COLOR.friendly[1], COLOR.friendly[2], COLOR.friendly[3]
    end
    if reaction and reaction == 4 then
        return COLOR.neutral[1], COLOR.neutral[2], COLOR.neutral[3]
    end
    return COLOR.hostile[1], COLOR.hostile[2], COLOR.hostile[3]
end

local function UnitInCombatWithPlayer(unit)
    if type(UnitThreatSituation) == "function" then
        local ok, status = pcall(UnitThreatSituation, "player", unit)
        if ok and Fn.SafeNumber(status, nil) ~= nil then
            return true
        end
    end
    if type(UnitAffectingCombat) ~= "function" then
        return false
    end
    local okP, playerCombat = pcall(UnitAffectingCombat, "player")
    local okU, unitCombat = pcall(UnitAffectingCombat, unit)
    return okP and okU and Fn.SafeBool(playerCombat, false) and Fn.SafeBool(unitCombat, false)
end

function Plates.IsGroupTank(token)
    if type(token) ~= "string" or not UnitExistsSafe(token) or IsPlayerUnit(token) then
        return false
    end
    local inGroup = false
    if type(_G.UnitInRaid) == "function" then
        local okR, r = pcall(_G.UnitInRaid, token)
        if okR and not Fn.IsSecret(r) and r then
            inGroup = true
        end
    end
    if not inGroup and type(_G.UnitInParty) == "function" then
        local okP, p = pcall(_G.UnitInParty, token)
        if okP and Fn.SafeBool(p, false) then
            inGroup = true
        end
    end
    if not inGroup then
        return false
    end
    if type(_G.UnitGroupRolesAssigned) == "function" then
        local okRole, role = pcall(_G.UnitGroupRolesAssigned, token)
        if okRole and Fn.SafeString(role, nil) == "TANK" then
            return true
        end
    end
    if type(_G.GetPartyAssignment) == "function" then
        local okMT, mt = pcall(_G.GetPartyAssignment, "MAINTANK", token)
        if okMT and Fn.SafeBool(mt, false) then
            return true
        end
    end
    if type(_G.IsInRaid) == "function" and type(_G.GetRaidRosterInfo) == "function" and type(_G.GetNumGroupMembers) == "function" then
        local okInRaid, inRaid = pcall(_G.IsInRaid)
        if okInRaid and Fn.SafeBool(inRaid, false) then
            local okN, n = pcall(_G.GetNumGroupMembers)
            n = okN and Fn.SafeNumber(n, 0) or 0
            for i = 1, n do
                local okInfo, _, _, _, _, _, _, _, _, _, raidRole = pcall(_G.GetRaidRosterInfo, i)
                if okInfo and Fn.SafeString(raidRole, nil) == "MAINTANK" then
                    local okSame, same = pcall(UnitIsUnit, token, "raid" .. i)
                    if okSame and Fn.SafeBool(same, false) then
                        return true
                    end
                end
            end
        end
    end
    return false
end

function Plates.OtherTankHasThreat(unit)
    if type(unit) ~= "string" or (Fn.IsSolo and Fn.IsSolo()) then
        return false
    end
    local targetToken = unit .. "target"
    if Plates.IsGroupTank(targetToken) then
        return true
    end
    if type(UnitThreatSituation) ~= "function" then
        return false
    end
    local inRaid = false
    if type(_G.IsInRaid) == "function" then
        local okR, r = pcall(_G.IsInRaid)
        inRaid = okR and Fn.SafeBool(r, false) or false
    end
    if inRaid and type(_G.GetNumGroupMembers) == "function" then
        local okN, n = pcall(_G.GetNumGroupMembers)
        n = okN and Fn.SafeNumber(n, 0) or 0
        for i = 1, n do
            local u = "raid" .. i
            if not IsPlayerUnit(u) then
                local isTank = false
                if type(_G.GetRaidRosterInfo) == "function" then
                    local okInfo, _, _, _, _, _, _, _, _, _, raidRole = pcall(_G.GetRaidRosterInfo, i)
                    if okInfo and Fn.SafeString(raidRole, nil) == "MAINTANK" then
                        isTank = true
                    end
                end
                if not isTank and type(_G.UnitGroupRolesAssigned) == "function" then
                    local okRole, role = pcall(_G.UnitGroupRolesAssigned, u)
                    if okRole and Fn.SafeString(role, nil) == "TANK" then
                        isTank = true
                    end
                end
                if not isTank and type(_G.GetPartyAssignment) == "function" then
                    local okMT, mt = pcall(_G.GetPartyAssignment, "MAINTANK", u)
                    if okMT and Fn.SafeBool(mt, false) then
                        isTank = true
                    end
                end
                if isTank then
                    local okT, st = pcall(UnitThreatSituation, u, unit)
                    if okT and Fn.SafeNumber(st, nil) == 3 then
                        return true
                    end
                end
            end
        end
        return false
    end
    for i = 1, 4 do
        local u = "party" .. i
        if Plates.IsGroupTank(u) then
            local okT, st = pcall(UnitThreatSituation, u, unit)
            if okT and Fn.SafeNumber(st, nil) == 3 then
                return true
            end
        end
    end
    return false
end

local function ThreatColor(unit, fallbackR, fallbackG, fallbackB)
    local mode = Fn.ThreatMode and Fn.ThreatMode() or "off"
    if mode == "off" then
        return fallbackR, fallbackG, fallbackB
    end
    if not UnitInCombatWithPlayer(unit) then
        return fallbackR, fallbackG, fallbackB
    end
    if type(UnitThreatSituation) ~= "function" then
        return fallbackR, fallbackG, fallbackB
    end
    local ok, status = pcall(UnitThreatSituation, "player", unit)
    status = ok and Fn.SafeNumber(status, nil) or nil
    if status == nil then
        return fallbackR, fallbackG, fallbackB
    end
    if mode == "tank" then
        if status == 3 then
            return COLOR.tankAggro[1], COLOR.tankAggro[2], COLOR.tankAggro[3]
        end
        if Plates.OtherTankHasThreat(unit) then
            return COLOR.otherTank[1], COLOR.otherTank[2], COLOR.otherTank[3]
        end
        if status == 2 or status == 1 then
            return COLOR.tankLosing[1], COLOR.tankLosing[2], COLOR.tankLosing[3]
        end
        return COLOR.tankNone[1], COLOR.tankNone[2], COLOR.tankNone[3]
    end
    if status == 3 then
        return COLOR.dpsAggro[1], COLOR.dpsAggro[2], COLOR.dpsAggro[3]
    end
    if status == 2 or status == 1 then
        return COLOR.dpsHigh[1], COLOR.dpsHigh[2], COLOR.dpsHigh[3]
    end
    return COLOR.dpsSafe[1], COLOR.dpsSafe[2], COLOR.dpsSafe[3]
end

local function FormatHealthText(hp, maxHp)
    local pct = max(0, min(100, (hp / maxHp) * 100))
    local compact
    if hp >= 1000000 then
        compact = format("%.1fM", hp / 1000000)
    elseif hp >= 1000 then
        compact = format("%.1fK", hp / 1000)
    else
        compact = tostring(floor(hp + 0.5))
    end
    return format("%s (%.1f%%)", compact, pct)
end

local function EnsurePercentCurve()
    if percentCurve ~= nil then
        return percentCurve
    end
    if C_CurveUtil and type(C_CurveUtil.CreateCurve) == "function" then
        local ok, curve = pcall(C_CurveUtil.CreateCurve)
        if ok and curve and type(curve) ~= "string" and curve.AddPoint then
            if Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear and type(curve.SetType) == "function" then
                pcall(curve.SetType, curve, Enum.LuaCurveType.Linear)
            end
            if curve.ClearPoints then
                pcall(curve.ClearPoints, curve)
            end
            pcall(curve.AddPoint, curve, 0, 0)
            pcall(curve.AddPoint, curve, 1, 100)
            percentCurve = curve
            return percentCurve
        end
    end
    if CurveConstants and CurveConstants.ScaleTo100 ~= nil then
        percentCurve = CurveConstants.ScaleTo100
        return percentCurve
    end
    return nil
end

local function ReadHealthPercent(unit)
    if type(UnitHealthPercent) ~= "function" then
        return nil
    end
    local curve = EnsurePercentCurve()
    if curve ~= nil then
        local ok, pc = pcall(UnitHealthPercent, unit, true, curve)
        if ok and Present(pc) then
            return pc
        end
    end
    local ok, pc = pcall(UnitHealthPercent, unit)
    if not ok or not Present(pc) then
        return nil
    end
    local plain = Fn.SafeNumber(pc, nil)
    if plain then
        if plain <= 1 then
            return plain * 100
        end
        return plain
    end
    return pc
end

local function CompactHealth(rawHP, hp)
    if hp then
        if hp >= 1000000 then
            return format("%.1fM", hp / 1000000)
        end
        if hp >= 1000 then
            return format("%.1fK", hp / 1000)
        end
        return tostring(floor(hp + 0.5))
    end
    if type(AbbreviateNumbers) == "function" and Present(rawHP) then
        local ok, text = pcall(AbbreviateNumbers, rawHP)
        if ok and Present(text) then
            return text
        end
    end
    return rawHP
end

local function SetHealthText(overlay, text)
    overlay.hpLayer:Show()
    overlay.hpLayer:SetFrameLevel((overlay.health:GetFrameLevel() or 1) + 8)
    overlay.hpText:Show()
    overlay.hpText:SetAlpha(1)
    overlay.hpText:ClearAllPoints()
    overlay.hpText:SetPoint("CENTER", overlay.hpLayer, "CENTER", 0, 0)
    overlay.hpText:SetWidth(max(40, (overlay.health:GetWidth() or 124) - 8))
    if Present(text) then
        local ok = pcall(overlay.hpText.SetText, overlay.hpText, text)
        if not ok and overlay.hpText.SetFormattedText then
            pcall(overlay.hpText.SetFormattedText, overlay.hpText, "%s", text)
        end
    else
        overlay.hpText:SetText("")
    end
end

local function UpdateHealth(overlay, unit)
    local rawHP, rawMax
    if type(UnitHealth) == "function" then
        local ok, value = pcall(UnitHealth, unit)
        if ok then
            rawHP = value
        end
    end
    if type(UnitHealthMax) == "function" then
        local ok, value = pcall(UnitHealthMax, unit)
        if ok then
            rawMax = value
        end
    end
    local hp = Fn.SafeNumber(rawHP, nil)
    local maxHp = Fn.SafeNumber(rawMax, nil)
    if Present(rawHP) and Present(rawMax) then
        pcall(overlay.health.SetMinMaxValues, overlay.health, 0, rawMax)
        pcall(overlay.health.SetValue, overlay.health, rawHP)
    else
        overlay.health:SetMinMaxValues(0, 1)
        overlay.health:SetValue(1)
    end
    if hp and maxHp and maxHp > 0 then
        local pct = max(0, min(1, hp / maxHp))
        SetHealthText(overlay, FormatHealthText(hp, maxHp))
        overlay.plainPct = pct
        return
    end
    local pct = ReadHealthPercent(unit)
    local compact = CompactHealth(rawHP, hp)
    local text
    if Present(compact) and Present(pct) then
        local ok, formatted = pcall(format, "%s (%.1f%%)", compact, pct)
        if ok then
            text = formatted
        end
    elseif Present(pct) then
        local ok, formatted = pcall(format, "%.1f%%", pct)
        if ok then
            text = formatted
        end
    elseif Present(compact) then
        text = compact
    end
    SetHealthText(overlay, text)
    local plainPct = Fn.SafeNumber(pct, nil)
    if plainPct then
        overlay.plainPct = plainPct / 100
    else
        overlay.plainPct = nil
    end
end

local function UpdateExecute(overlay, unit)
    local db = Fn.DB()
    overlay.executeGlow:Hide()
    overlay.executeGlow:SetAlpha(1)
    if not db.executeRange then
        return false
    end
    if type(UnitCanAttack) == "function" then
        local okAtk, canAtk = pcall(UnitCanAttack, "player", unit)
        if okAtk and not Fn.SafeBool(canAtk, true) then
            return false
        end
    end
    local threshold = (db.executeThreshold or 20) / 100
    if overlay.plainPct then
        if overlay.plainPct <= threshold then
            overlay.executeGlow:Show()
            return true
        end
        return false
    end
    local curve = EnsureExecuteCurve()
    if curve ~= nil and type(UnitHealthPercent) == "function" then
        local ok, alpha = pcall(UnitHealthPercent, unit, true, curve)
        if ok and ((not CanAccess(alpha)) or type(alpha) == "number") then
            overlay.executeGlow:Show()
            pcall(overlay.executeGlow.SetAlpha, overlay.executeGlow, alpha)
            return true
        end
    end
    return false
end

local function ReadColorTable(color)
    if type(color) ~= "table" or Fn.IsSecret(color) then
        return nil
    end
    local r = Fn.SafeNumber(color.r, nil)
    local g = Fn.SafeNumber(color.g, nil)
    local b = Fn.SafeNumber(color.b, nil)
    if r and g and b then
        return r, g, b
    end
    return nil
end

local function ColorFromLevelGetter(getter, level)
    if type(getter) ~= "function" then
        return nil
    end
    local ok, color = pcall(getter, level)
    if ok then
        return ReadColorTable(color)
    end
    return nil
end

local function ReadUnitLevel(unit)
    if type(UnitEffectiveLevel) == "function" then
        local ok, value = pcall(UnitEffectiveLevel, unit)
        local level = ok and Fn.SafeNumber(value, nil) or nil
        if level then
            return level
        end
    end
    if type(UnitLevel) == "function" then
        local ok, value = pcall(UnitLevel, unit)
        return ok and Fn.SafeNumber(value, nil) or nil
    end
    return nil
end

local function LevelDifficultyColor(level, unit)
    if not level then
        return 1, 1, 1
    end
    if level <= 0 then
        return 1, 0.1, 0.1
    end
    -- Forever TargetFrame:CheckLevel colors attackable units with this pair.
    if unit and C_PlayerInfo and type(C_PlayerInfo.GetContentDifficultyCreatureForPlayer) == "function" then
        local okDiff, difficulty = pcall(C_PlayerInfo.GetContentDifficultyCreatureForPlayer, unit)
        difficulty = okDiff and Fn.SafeNumber(difficulty, nil) or nil
        local colorFn = _G.GetDifficultyColor
        if difficulty and type(colorFn) == "function" then
            local okColor, color = pcall(colorFn, difficulty)
            if okColor then
                local r, g, b = ReadColorTable(color)
                if r then
                    return r, g, b
                end
            end
        end
    end
    local creatureFn = GetCreatureDifficultyColor
    if type(creatureFn) ~= "function" then
        creatureFn = _G.GetCreatureDifficultyColor
    end
    local r, g, b = ColorFromLevelGetter(creatureFn, level)
    if r then
        return r, g, b
    end
    r, g, b = ColorFromLevelGetter(_G.GetQuestDifficultyColor, level)
    if r then
        return r, g, b
    end
    return 1, 1, 1
end

local function UpdateName(overlay, unit)
    local db = Fn.DB()
    local display = Fn.FormatUnitName(unit)
    if display ~= nil then
        pcall(overlay.name.SetText, overlay.name, display)
    else
        overlay.name:SetText("")
    end
    local nameOnly = IsNameOnly(unit)
    overlay.nameOnly = nameOnly and true or nil
    local r, g, b = 1, 1, 1
    if nameOnly then
        local cr, cg, cb = Fn.ClassColor(unit)
        if cr then
            r, g, b = cr, cg, cb
        else
            r, g, b = COLOR.friendlyName[1], COLOR.friendlyName[2], COLOR.friendlyName[3]
        end
    elseif db.classColorNames then
        local cr, cg, cb = Fn.ClassColor(unit)
        if cr then
            r, g, b = cr, cg, cb
        end
    end
    overlay.name:SetTextColor(r, g, b, 1)

    if nameOnly then
        overlay.level:SetText("")
        overlay.level:Hide()
        AnchorName(overlay)
        return
    end
    overlay.level:Show()

    local levelText = ""
    local level = ReadUnitLevel(unit)
    if level then
        if level <= 0 then
            levelText = "??"
        else
            levelText = tostring(level)
        end
    end
    overlay.level:SetText(levelText)
    local lr, lg, lb = LevelDifficultyColor(level, unit)
    overlay.level:SetTextColor(lr, lg, lb, 1)
    AnchorName(overlay)
end

local function IsQuestUnit(unit, plate)
    local uf = plate and (SafeField(plate, "UnitFrame") or SafeField(plate, "unitFrame"))
    local flag = uf and SafeField(uf, "namePlateIsQuestObjective")
    if flag == true then
        return true
    end
    if C_QuestLog and type(C_QuestLog.UnitIsRelatedToActiveQuest) == "function" then
        local ok, related = pcall(C_QuestLog.UnitIsRelatedToActiveQuest, unit)
        if ok and not Fn.IsSecret(related) and related then
            return true
        end
    end
    if type(UnitIsQuestBoss) == "function" then
        local ok, boss = pcall(UnitIsQuestBoss, unit)
        if ok and Fn.SafeBool(boss, false) then
            return true
        end
    end
    return false
end

function Plates.UpdateRaidIcon(overlay, unit)
    if not overlay or not overlay.raidIcon then
        return
    end
    overlay.raidIcon:Hide()
    local getMark = _G.GetRaidTargetIndex
    if type(getMark) ~= "function" then
        return
    end
    local okMark, mark = pcall(getMark, unit)
    mark = okMark and Fn.SafeNumber(mark, nil) or nil
    if not mark or mark < 1 or mark > 8 then
        return
    end
    local setIcon = _G.SetRaidTargetIconTexture
    if type(setIcon) == "function" then
        pcall(setIcon, overlay.raidIcon, mark)
    else
        overlay.raidIcon:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcons")
        local col = (mark - 1) % 4
        local row = floor((mark - 1) / 4)
        overlay.raidIcon:SetTexCoord(col * 0.25, col * 0.25 + 0.25, row * 0.25, row * 0.25 + 0.25)
    end
    overlay.raidIcon:ClearAllPoints()
    if overlay.nameOnly then
        overlay.raidIcon:SetSize(14, 14)
        overlay.raidIcon:SetPoint("RIGHT", overlay.name, "LEFT", -4, 0)
    elseif overlay.quest and overlay.quest:IsShown() then
        overlay.raidIcon:SetPoint("RIGHT", overlay.quest, "LEFT", -2, 0)
    else
        overlay.raidIcon:SetPoint("RIGHT", overlay.health, "LEFT", -3, 0)
    end
    overlay.raidIcon:Show()
end

local function UpdateIndicators(overlay, unit, plate)
    local db = Fn.DB()
    local isQuest = IsQuestUnit(unit, plate)
    overlay.isQuest = isQuest and true or nil
    if db.showQuest and isQuest then
        overlay.quest:Show()
    else
        overlay.quest:Hide()
    end

    overlay.elite:Hide()
    if db.showElite and type(UnitClassification) == "function" then
        local ok, classification = pcall(UnitClassification, unit)
        classification = ok and Fn.SafeString(classification, nil) or nil
        local atlas
        if classification == "worldboss" or classification == "elite" then
            atlas = ELITE_ICON
        elseif classification == "rare" or classification == "rareelite" then
            atlas = RARE_ICON
        end
        if atlas then
            local applied = false
            overlay.elite:SetTexCoord(0, 1, 0, 1)
            if overlay.elite.SetAtlas then
                local atlasOK = true
                if C_Texture and type(C_Texture.GetAtlasInfo) == "function" then
                    local okAtlas, info = pcall(C_Texture.GetAtlasInfo, atlas)
                    atlasOK = okAtlas and info ~= nil
                end
                if atlasOK then
                    local okSet, setOK = pcall(overlay.elite.SetAtlas, overlay.elite, atlas, false, nil, true)
                    applied = okSet and setOK ~= false
                end
            end
            if applied then
                overlay.elite:SetTexCoord(0, 1, 0, 1)
                overlay.elite:SetVertexColor(1, 1, 1, 1)
                if overlay.elite.SetDesaturated then
                    overlay.elite:SetDesaturated(false)
                end
            else
                overlay.elite:SetTexture(ELITE_FALLBACK)
                overlay.elite:SetTexCoord(0.75, 1, 0, 1)
                if classification == "rare" or classification == "rareelite" then
                    overlay.elite:SetVertexColor(1, 1, 1, 1)
                    if overlay.elite.SetDesaturated then
                        overlay.elite:SetDesaturated(true)
                    end
                else
                    overlay.elite:SetVertexColor(1, 0.82, 0, 1)
                    if overlay.elite.SetDesaturated then
                        overlay.elite:SetDesaturated(false)
                    end
                end
            end
            overlay.elite:SetSize(16, 16)
            overlay.elite:Show()
        end
    end

    if Plates.UpdateRaidIcon then
        Plates.UpdateRaidIcon(overlay, unit)
    end

    overlay.classIcon:Hide()
    if db.showClassIcon and type(UnitIsPlayer) == "function" then
        local ok, isPlayer = pcall(UnitIsPlayer, unit)
        if ok and Fn.SafeBool(isPlayer, false) then
            local _, _, _, classFile = Fn.ClassColor(unit)
            local coords = classFile and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[classFile]
            if coords then
                overlay.classIcon:SetTexture(CLASS_CIRCLES)
                overlay.classIcon:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
                overlay.classIcon:Show()
            end
        end
    end
end

local function AcceptAuraData(ok, data)
    if not ok or not Present(data) then
        return nil
    end
    if type(data) == "table" or not CanAccess(data) then
        return data
    end
    return nil
end

local function ReadAuraAt(unit, index, filter, preferDebuffFn)
    if C_UnitAuras then
        if preferDebuffFn and type(C_UnitAuras.GetDebuffDataByIndex) == "function" then
            local data = AcceptAuraData(pcall(C_UnitAuras.GetDebuffDataByIndex, unit, index, filter))
            if data then
                return data, true
            end
        end
        if type(C_UnitAuras.GetAuraDataByIndex) == "function" then
            local data = AcceptAuraData(pcall(C_UnitAuras.GetAuraDataByIndex, unit, index, filter))
            if data then
                return data, true
            end
        end
    end
    return nil, false
end

local function SafeAuraField(data, key)
    if type(data) ~= "table" then
        return nil
    end
    local ok, val = pcall(function()
        return data[key]
    end)
    if not ok then
        return nil
    end
    return val
end

local function AuraKeptAsPlayerHarmful(unit, data, queriedPlayerFilter)
    if type(data) ~= "table" and CanAccess(data) then
        return false
    end
    if queriedPlayerFilter then
        return true
    end
    local fromPlayer = SafeAuraField(data, "isFromPlayerOrPlayerPet")
    if Fn.SafeBool(fromPlayer, false) then
        return true
    end
    local rawSrc = SafeAuraField(data, "sourceUnit")
    local src = Fn.SafeString(rawSrc, nil)
    if src == "player" or src == "pet" or src == "vehicle" then
        return true
    end
    local auraID = SafeAuraField(data, "auraInstanceID")
    local plainAuraID = Fn.SafeNumber(auraID, nil)
    if (plainAuraID or Fn.IsSecret(auraID)) and C_UnitAuras and type(C_UnitAuras.IsAuraFilteredOutByInstanceID) == "function" then
        local ok, filtered = pcall(C_UnitAuras.IsAuraFilteredOutByInstanceID, unit, plainAuraID or auraID, "HARMFUL|PLAYER")
        if ok and not Fn.IsSecret(filtered) then
            return not filtered
        end
    end
    if (Fn.IsSecret(fromPlayer) or Fn.IsSecret(rawSrc)) and Fn.IsSolo and Fn.IsSolo() then
        return true
    end
    return false
end

local function SetDurationLabel(fs, remain)
    if remain < 5 then
        fs:SetTextColor(1.0, 0.85, 0.15, 1)
    else
        fs:SetTextColor(1, 1, 1, 1)
    end
    fs:SetText(tostring(floor(remain + 0.5)))
end

local ticker = CreateFrame("Frame")
local tickerOn = false
local tickerAccum = 0
local UpdateDebuffs

local function InCombatNow()
    if not _G.InCombatLockdown then
        return false
    end
    local ok, locked = pcall(_G.InCombatLockdown)
    return ok and locked and true or false
end

local function TickDebuffDurations(_, elapsed)
    tickerAccum = tickerAccum + (elapsed or 0)
    if tickerAccum < 0.10 then
        return
    end
    tickerAccum = 0
    if ticker._auraDirty then
        ticker._auraDirty = nil
        for unit, overlay in pairs(live) do
            if overlay._auraDirty then
                overlay._auraDirty = nil
                UpdateDebuffs(overlay, unit)
            end
        end
    end
    local now = GetTime()
    local any = ticker._auraDirty and true or false
    for _, overlay in pairs(live) do
        for i = 1, MAX_DEBUFFS do
            local icon = overlay.debuffIcons and overlay.debuffIcons[i]
            if icon and icon:IsShown() and icon.expires then
                local remain = icon.expires - now
                if remain > 0 then
                    SetDurationLabel(icon.duration, remain)
                    any = true
                else
                    icon.duration:SetText("")
                    icon.expires = nil
                    icon:Hide()
                    if overlay.unit then
                        UpdateDebuffs(overlay, overlay.unit)
                    end
                end
            end
        end
    end
    if not any then
        ticker:SetScript("OnUpdate", nil)
        tickerOn = false
        tickerAccum = 0
    end
end

local function EnsureDebuffTicker()
    if tickerOn then
        return
    end
    tickerOn = true
    tickerAccum = 0
    ticker:SetScript("OnUpdate", TickDebuffDurations)
end

local auraScratch = {}

local function CollectPlayerDebuffs(unit, out)
    local count = 0
    local function push(data, queriedPlayerFilter)
        if not data or not AuraKeptAsPlayerHarmful(unit, data, queriedPlayerFilter) then
            return false
        end
        count = count + 1
        out[count] = data
        return count >= MAX_DEBUFFS
    end

    if C_UnitAuras and type(C_UnitAuras.GetUnitAuras) == "function" then
        local ok, auras = pcall(C_UnitAuras.GetUnitAuras, unit, "HARMFUL|PLAYER", MAX_DEBUFFS)
        if ok and type(auras) == "table" and not Fn.IsSecret(auras) then
            local okLen, n = pcall(function()
                return #auras
            end)
            if okLen and type(n) == "number" and not Fn.IsSecret(n) then
                for i = 1, n do
                    local okItem, data = pcall(function()
                        return auras[i]
                    end)
                    if okItem and data and push(data, true) then
                        return count
                    end
                end
                if count > 0 then
                    return count
                end
            end
        end
    end

    if C_UnitAuras and type(C_UnitAuras.GetUnitAuraInstanceIDs) == "function" and type(C_UnitAuras.GetAuraDataByAuraInstanceID) == "function" then
        local ok, ids = pcall(C_UnitAuras.GetUnitAuraInstanceIDs, unit, "HARMFUL|PLAYER", MAX_DEBUFFS)
        if ok and type(ids) == "table" and not Fn.IsSecret(ids) then
            local okLen, n = pcall(function()
                return #ids
            end)
            if okLen and type(n) == "number" and not Fn.IsSecret(n) then
                for i = 1, n do
                    local okID, auraID = pcall(function()
                        return ids[i]
                    end)
                    local plainID = Fn.SafeNumber(auraID, nil)
                    if okID and (plainID or Fn.IsSecret(auraID)) then
                        local data = AcceptAuraData(pcall(C_UnitAuras.GetAuraDataByAuraInstanceID, unit, plainID or auraID))
                        if data and push(data, true) then
                            return count
                        end
                    end
                end
                if count > 0 then
                    return count
                end
            end
        end
    end

    if C_UnitAuras and type(C_UnitAuras.GetAuraSlots) == "function" and type(C_UnitAuras.GetAuraDataBySlot) == "function" then
        local token
        local guard = 0
        repeat
            guard = guard + 1
            local packed = PackResults(pcall(C_UnitAuras.GetAuraSlots, unit, "HARMFUL|PLAYER", 40, token))
            if not packed then
                break
            end
            token = packed[1]
            for i = 2, packed.n do
                local slot = packed[i]
                if slot ~= nil then
                    local data = AcceptAuraData(pcall(C_UnitAuras.GetAuraDataBySlot, unit, slot))
                    if data and push(data, true) then
                        return count
                    end
                end
            end
        until token == nil or guard > 8
        if count > 0 then
            return count
        end
    end

    for index = 1, 40 do
        local data = ReadAuraAt(unit, index, "HARMFUL|PLAYER", true)
        if not data then
            break
        end
        if push(data, true) then
            return count
        end
    end
    if count > 0 then
        return count
    end

    for index = 1, 40 do
        local data = ReadAuraAt(unit, index, "HARMFUL", false)
        if not data then
            break
        end
        if push(data, false) then
            return count
        end
    end
    if count == 0 and type(UnitDebuff) == "function" then
        for index = 1, 40 do
            local ok, name, icon, apps, _, dur, exp, src, _, _, spellId = pcall(UnitDebuff, unit, index, "PLAYER")
            if not ok or not Present(name) then
                break
            end
            if push({
                name = name,
                icon = icon,
                applications = apps,
                duration = dur,
                expirationTime = exp,
                sourceUnit = src,
                spellId = spellId,
                isFromPlayerOrPlayerPet = true,
            }, true) then
                return count
            end
        end
    end
    return count
end

UpdateDebuffs = function(overlay, unit)
    local db = Fn.DB()
    local shown = 0
    local needTicker = false
    local function hideAll()
        for i = 1, MAX_DEBUFFS do
            local icon = overlay.debuffIcons[i]
            if icon then
                icon.expires = nil
                icon:Hide()
            end
        end
        overlay._debuffShown = 0
        overlay.debuffs:Hide()
    end
    if db.showDebuffs == false or IsNameOnly(unit) then
        hideAll()
        return
    end
    if type(UnitIsDead) == "function" then
        local okDead, dead = pcall(UnitIsDead, unit)
        if okDead and Fn.SafeBool(dead, false) then
            hideAll()
            return
        end
    end
    if type(UnitCanAttack) == "function" then
        local okAtk, canAtk = pcall(UnitCanAttack, "player", unit)
        if okAtk and not Fn.SafeBool(canAtk, true) then
            hideAll()
            return
        end
    end
    local totalFound = CollectPlayerDebuffs(unit, auraScratch)
    local now = GetTime()
    for idx = 1, totalFound do
        local data = auraScratch[idx]
        auraScratch[idx] = nil
        if data then
            shown = shown + 1
            local icon = overlay.debuffIcons[shown]
            if not icon then
                break
            end
            local texture = SafeAuraField(data, "icon")
            if Present(texture) then
                if Fn.IsSecret(texture) then
                    icon._tex = nil
                    pcall(icon.tex.SetTexture, icon.tex, texture)
                elseif icon._tex ~= texture then
                    icon._tex = texture
                    pcall(icon.tex.SetTexture, icon.tex, texture)
                end
                icon.tex:Show()
            else
                if icon._tex ~= "Interface\\Icons\\Ability_Gouge" then
                    icon._tex = "Interface\\Icons\\Ability_Gouge"
                    icon.tex:SetTexture("Interface\\Icons\\Ability_Gouge")
                end
                icon.tex:Show()
            end

            local rawDur = SafeAuraField(data, "duration")
            local rawExp = SafeAuraField(data, "expirationTime")
            local auraID = SafeAuraField(data, "auraInstanceID")
            local plainAuraID = Fn.SafeNumber(auraID, nil)
            local callAuraID = plainAuraID or (Fn.IsSecret(auraID) and auraID or nil)
            local duration = Fn.SafeNumber(rawDur, nil)
            local expires = Fn.SafeNumber(rawExp, nil)
            local usedDurationObj = false
            if icon.cooldown and callAuraID ~= nil and C_UnitAuras and type(C_UnitAuras.GetAuraDuration) == "function" then
                local okD, durObj = pcall(C_UnitAuras.GetAuraDuration, unit, callAuraID)
                if okD and durObj and icon.cooldown.SetCooldownFromDurationObject then
                    if icon.cooldown.SetDrawSwipe then
                        icon.cooldown:SetDrawSwipe(true)
                    end
                    if icon.cooldown.SetDrawEdge then
                        icon.cooldown:SetDrawEdge(true)
                    end
                    local okSet = pcall(icon.cooldown.SetCooldownFromDurationObject, icon.cooldown, durObj)
                    usedDurationObj = okSet and true or false
                end
            end
            if duration and expires and duration > 0 and expires > 0 then
                if icon.cooldown and not usedDurationObj then
                    if type(_G.CooldownFrame_Set) == "function" then
                        pcall(_G.CooldownFrame_Set, icon.cooldown, expires - duration, duration, true, true)
                    else
                        pcall(icon.cooldown.SetCooldown, icon.cooldown, expires - duration, duration)
                    end
                end
                if icon.cooldown and icon.cooldown.SetHideCountdownNumbers then
                    icon.cooldown:SetHideCountdownNumbers(true)
                end
                local remain = expires - now
                if remain > 0 then
                    icon.expires = expires
                    SetDurationLabel(icon.duration, remain)
                    needTicker = true
                else
                    icon.expires = nil
                    icon.duration:SetText("")
                end
            elseif usedDurationObj then
                icon.expires = nil
                icon.duration:SetText("")
                if icon.cooldown and icon.cooldown.SetHideCountdownNumbers then
                    icon.cooldown:SetHideCountdownNumbers(false)
                end
            else
                icon.expires = nil
                icon.duration:SetText("")
                if icon.cooldown then
                    if icon.cooldown.SetHideCountdownNumbers then
                        icon.cooldown:SetHideCountdownNumbers(true)
                    end
                    pcall(icon.cooldown.Clear, icon.cooldown)
                end
            end

            if icon.stacks then
                local rawApps = SafeAuraField(data, "applications")
                local apps = Fn.SafeNumber(rawApps, nil)
                if apps ~= nil then
                    if apps > 1 then
                        icon.stacks:SetText(tostring(apps))
                    else
                        icon.stacks:SetText("")
                    end
                elseif callAuraID ~= nil and C_UnitAuras and type(C_UnitAuras.GetAuraApplicationDisplayCount) == "function" then
                    local okC, countStr = pcall(C_UnitAuras.GetAuraApplicationDisplayCount, unit, callAuraID, 2, 99)
                    if okC and Present(countStr) then
                        pcall(icon.stacks.SetText, icon.stacks, countStr)
                    else
                        icon.stacks:SetText("")
                    end
                else
                    icon.stacks:SetText("")
                end
            end

            icon:SetAlpha(1)
            icon:Show()
            if shown >= MAX_DEBUFFS then
                break
            end
        end
    end
    for i = shown + 1, MAX_DEBUFFS do
        local icon = overlay.debuffIcons[i]
        if icon then
            icon.expires = nil
            icon:Hide()
        end
    end
    if shown > 0 then
        local size = 20
        local gap = 2
        if overlay._debuffShown ~= shown then
            overlay._debuffShown = shown
            for i = 1, shown do
                local icon = overlay.debuffIcons[i]
                icon:ClearAllPoints()
                icon:SetPoint("BOTTOMLEFT", overlay.debuffs, "BOTTOMLEFT", (i - 1) * (size + gap), 0)
            end
        end
        overlay.debuffs:SetAlpha(1)
        overlay.debuffs:SetFrameLevel((overlay.health:GetFrameLevel() or 1) + 10)
        overlay.debuffs:Show()
        if needTicker then
            EnsureDebuffTicker()
        end
    else
        overlay._debuffShown = 0
        overlay.debuffs:Hide()
    end
end

local function CastOnUpdate(bar, elapsed)
    local overlay = bar.owner
    if not overlay or not overlay.casting then
        bar:SetScript("OnUpdate", nil)
        return
    end
    bar._castAcc = (bar._castAcc or 0) + (elapsed or 0)
    if bar._castAcc < 0.08 then
        return
    end
    bar._castAcc = 0
    local startMS = overlay.castStart
    local endMS = overlay.castEnd
    if not startMS or not endMS then
        return
    end
    local now = GetTime() * 1000
    local remaining
    if overlay.channeling then
        remaining = (endMS - now) / 1000
        local value = max(0, endMS - now)
        bar:SetValue(value)
    else
        remaining = (endMS - now) / 1000
        local value = max(0, now - startMS)
        bar:SetValue(value)
    end
    if remaining < 0 then
        remaining = 0
    end
    overlay.castTime:SetText(format("%.1f", remaining))
    local minV, maxV = bar:GetMinMaxValues()
    local width = bar:GetWidth() or 112
    if maxV and maxV > minV then
        local pct = (bar:GetValue() - minV) / (maxV - minV)
        overlay.castSpark:ClearAllPoints()
        overlay.castSpark:SetPoint("CENTER", bar, "LEFT", width * pct, 0)
        overlay.castSpark:Show()
    end
end

local function StopCast(overlay)
    overlay.casting = nil
    overlay.channeling = nil
    overlay.castStart = nil
    overlay.castEnd = nil
    overlay.cast:SetScript("OnUpdate", nil)
    overlay.cast:Hide()
    overlay.castSpark:Hide()
    AnchorName(overlay)
end

    -- Single-tracker player interrupt readiness observer (zero per-plate polling, zero CLEU)
    local INTERRUPTS_BY_CLASS = {
        WARRIOR = { 6552, 72 },
        PALADIN = { 96231, 31935 },
        HUNTER  = { 34490, 147362 },
        ROGUE   = { 1766 },
        PRIEST  = { 15487 },
        SHAMAN  = { 57994, 8042 },
        MAGE    = { 2139 },
        WARLOCK = { 19647, 19244 },
        DRUID   = { 106839, 78675, 16979 },
    }
    local interruptState = {
        spellID = nil,
        ready = false,
        tracker = nil,
        evtFrame = nil,
    }

    local function ResolvePlayerInterruptSpell()
        local _, cls = UnitClass("player")
        local list = (not Fn.IsSecret(cls) and cls) and INTERRUPTS_BY_CLASS[cls] or nil
        if not list then
            interruptState.spellID = nil
            interruptState.ready = false
            return
        end
        for i = 1, #list do
            local sid = list[i]
            local known = false
            if C_SpellBook and C_SpellBook.IsSpellKnown then
                local okP, kP = pcall(C_SpellBook.IsSpellKnown, sid, Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or 0)
                local okPet, kPet = pcall(C_SpellBook.IsSpellKnown, sid, Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Pet or 1)
                if (okP and kP and not Fn.IsSecret(kP)) or (okPet and kPet and not Fn.IsSecret(kPet)) then
                    known = true
                end
            elseif type(_G.IsSpellKnown) == "function" then
                local ok, k = pcall(_G.IsSpellKnown, sid)
                if ok and k and not Fn.IsSecret(k) then
                    known = true
                end
            end
            if known then
                interruptState.spellID = sid
                return
            end
        end
        interruptState.spellID = nil
        interruptState.ready = false
    end

    local function RefreshLiveCastColors()
        for _, ov in pairs(live) do
            if ov and ov.casting and not ov.castBlocked and ov.cast and ov.cast:IsShown() then
                if interruptState.spellID and interruptState.ready then
                    ov.cast:SetStatusBarColor(0.22, 0.82, 0.52, 1)
                elseif ov.channeling then
                    ov.cast:SetStatusBarColor(COLOR.channel[1], COLOR.channel[2], COLOR.channel[3], 1)
                else
                    ov.cast:SetStatusBarColor(COLOR.cast[1], COLOR.cast[2], COLOR.cast[3], 1)
                end
            end
        end
    end

    local function UpdateInterruptCooldown()
        local sid = interruptState.spellID
        if not sid then
            interruptState.ready = false
            return
        end
        if not interruptState.tracker then
            local cd = CreateFrame("Cooldown", "XiusItsDeadInterruptTracker", UIParent, "CooldownFrameTemplate")
            cd:ClearAllPoints()
            cd:SetSize(1, 1)
            cd:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
            cd:SetAlpha(0)
            if cd.SetDrawEdge then cd:SetDrawEdge(false) end
            if cd.SetDrawBling then cd:SetDrawBling(false) end
            cd:Show()
            cd:SetScript("OnCooldownDone", function()
                interruptState.ready = true
                RefreshLiveCastColors()
            end)
            interruptState.tracker = cd
        end
        local prevReady = interruptState.ready
        if C_Spell and C_Spell.GetSpellCooldown then
            local ok, info = pcall(C_Spell.GetSpellCooldown, sid)
            if ok and type(info) == "table" and not Fn.IsSecret(info) then
                local onGCD = not Fn.IsSecret(info.isOnGCD) and info.isOnGCD == true
                local active = not Fn.IsSecret(info.isActive) and info.isActive == false
                if onGCD or active then
                    interruptState.ready = true
                    interruptState.tracker:Clear()
                elseif C_Spell.GetSpellCooldownDuration and interruptState.tracker.SetCooldownFromDurationObject then
                    local okD, durObj = pcall(C_Spell.GetSpellCooldownDuration, sid)
                    if okD and durObj and type(durObj) ~= "string" then
                        pcall(interruptState.tracker.SetCooldownFromDurationObject, interruptState.tracker, durObj)
                        interruptState.ready = false
                    end
                elseif not Fn.IsSecret(info.startTime) and not Fn.IsSecret(info.duration) then
                    local st = Fn.SafeNumber(info.startTime, 0) or 0
                    local dur = Fn.SafeNumber(info.duration, 0) or 0
                    if st == 0 or dur <= 1.5 then
                        interruptState.ready = true
                        interruptState.tracker:Clear()
                    else
                        interruptState.tracker:SetCooldown(st, dur)
                        interruptState.ready = false
                    end
                end
            end
        end
        if interruptState.ready ~= prevReady then
            RefreshLiveCastColors()
        end
    end

    local function EnsureInterruptObserver()
        if interruptState.evtFrame then
            return
        end
        ResolvePlayerInterruptSpell()
        UpdateInterruptCooldown()
        local f = CreateFrame("Frame")
        pcall(f.RegisterEvent, f, "SPELL_UPDATE_COOLDOWN")
        pcall(f.RegisterEvent, f, "SPELLS_CHANGED")
        pcall(f.RegisterEvent, f, "PLAYER_ENTERING_WORLD")
        pcall(f.RegisterEvent, f, "UNIT_PET")
        f:SetScript("OnEvent", function(_, ev, arg1)
            if ev == "UNIT_PET" and arg1 ~= "player" then
                return
            end
            if ev == "SPELLS_CHANGED" or ev == "PLAYER_ENTERING_WORLD" or ev == "UNIT_PET" then
                ResolvePlayerInterruptSpell()
            end
            UpdateInterruptCooldown()
        end)
        interruptState.evtFrame = f
    end

    local function ResolveCastTargetName(unit)
        local tName = nil
        if type(_G.UnitSpellTargetName) == "function" then
            local ok, n = pcall(_G.UnitSpellTargetName, unit)
            if ok and canaccessvalue(n) and type(n) == "string" and n ~= "" then
                tName = n
            end
        end
        if not tName and type(UnitName) == "function" then
            local ok, n = pcall(UnitName, unit .. "target")
            if ok and canaccessvalue(n) and type(n) == "string" and n ~= "" then
                tName = n
            end
        end
        return tName
    end

    local function ResolveInterrupterName(guid)
        if not guid or not canaccessvalue(guid) or type(guid) ~= "string" then
            return nil
        end
        if type(_G.UnitNameFromGUID) == "function" then
            local ok, n = pcall(_G.UnitNameFromGUID, guid)
            if ok and canaccessvalue(n) and type(n) == "string" and n ~= "" then
                return n
            end
        end
        if type(_G.GetPlayerInfoByGUID) == "function" then
            local ok, _, _, _, _, _, n = pcall(_G.GetPlayerInfoByGUID, guid)
            if ok and canaccessvalue(n) and type(n) == "string" and n ~= "" then
                return n
            end
        end
        return nil
    end

    local function ShowInterruptedCast(overlay, interruptedBy)
        if not overlay or not overlay.cast or not overlay.cast:IsShown() then
            return
        end
        overlay.casting = false
        overlay.castToken = (overlay.castToken or 0) + 1
        local token = overlay.castToken
        overlay.cast:SetScript("OnUpdate", nil)
        overlay.cast:SetMinMaxValues(0, 1)
        overlay.cast:SetValue(1)
        overlay.cast:SetStatusBarColor(0.85, 0.22, 0.22, 1)
        overlay.castTime:SetText("")
        local kicker = ResolveInterrupterName(interruptedBy)
        if kicker then
            overlay.castName:SetText("INTERRUPTED [" .. kicker .. "]")
        else
            overlay.castName:SetText("INTERRUPTED")
        end
        if C_Timer and C_Timer.After then
            C_Timer.After(0.8, function()
                if overlay.castToken == token then
                    StopCast(overlay)
                end
            end)
        else
            StopCast(overlay)
        end
    end

local function StartCast(overlay, unit, channeling)
    EnsureInterruptObserver()
    local db = Fn.DB()
    if not db.showCastBar or IsNameOnly(unit) then
        StopCast(overlay)
        return
    end
    local name, texture, startMS, endMS, notInterruptible
    if channeling then
        if type(UnitChannelInfo) ~= "function" then
            StopCast(overlay)
            return
        end
        local ok, spellName, _, icon, startTime, endTime, _, notInt = pcall(UnitChannelInfo, unit)
        if not ok or not HasCastName(spellName) then
            StopCast(overlay)
            return
        end
        name, texture, startMS, endMS, notInterruptible = spellName, icon, startTime, endTime, notInt
    else
        if type(UnitCastingInfo) ~= "function" then
            StopCast(overlay)
            return
        end
        local ok, spellName, _, icon, startTime, endTime, _, _, notInt = pcall(UnitCastingInfo, unit)
        if not ok or not HasCastName(spellName) then
            StopCast(overlay)
            return
        end
        name, texture, startMS, endMS, notInterruptible = spellName, icon, startTime, endTime, notInt
    end

    overlay.casting = true
    overlay.castToken = (overlay.castToken or 0) + 1
    overlay.channeling = channeling and true or false
    overlay.castStart = Fn.SafeNumber(startMS, nil)
    overlay.castEnd = Fn.SafeNumber(endMS, nil)
    local targetName = ResolveCastTargetName(unit)
    if targetName and not Fn.IsSecret(name) and type(name) == "string" then
        pcall(overlay.castName.SetText, overlay.castName, name .. " -> " .. targetName)
    else
        pcall(overlay.castName.SetText, overlay.castName, name)
    end
    if Present(texture) then
        local okTex = pcall(overlay.castIcon.SetTexture, overlay.castIcon, texture)
        if okTex then
            overlay.castIcon:Show()
        else
            overlay.castIcon:Hide()
        end
    else
        overlay.castIcon:Hide()
    end

    local blocked = Fn.SafeBool(notInterruptible, false)
    if Fn.IsSecret(notInterruptible) then
        blocked = false
    end
    overlay.castBlocked = blocked
    if blocked then
        overlay.cast:SetStatusBarColor(COLOR.uninterruptible[1], COLOR.uninterruptible[2], COLOR.uninterruptible[3], 1)
    elseif interruptState.spellID and interruptState.ready then
        overlay.cast:SetStatusBarColor(0.22, 0.82, 0.52, 1)
    elseif channeling then
        overlay.cast:SetStatusBarColor(COLOR.channel[1], COLOR.channel[2], COLOR.channel[3], 1)
    else
        overlay.cast:SetStatusBarColor(COLOR.cast[1], COLOR.cast[2], COLOR.cast[3], 1)
    end

    local usedDuration = false
    local durationObj
    if channeling and type(UnitChannelDuration) == "function" then
        local ok, obj = pcall(UnitChannelDuration, unit)
        if ok then
            durationObj = obj
        end
    elseif (not channeling) and type(UnitCastingDuration) == "function" then
        local ok, obj = pcall(UnitCastingDuration, unit)
        if ok then
            durationObj = obj
        end
    end
    if durationObj and overlay.cast.SetTimerDuration then
        local interp = Enum and Enum.StatusBarInterpolation and Enum.StatusBarInterpolation.Immediate
        local direction
        if Enum and Enum.StatusBarTimerDirection then
            direction = channeling and Enum.StatusBarTimerDirection.RemainingTime or Enum.StatusBarTimerDirection.ElapsedTime
        end
        local ok = pcall(overlay.cast.SetTimerDuration, overlay.cast, durationObj, interp, direction)
        usedDuration = ok and true or false
    end

    if overlay.castStart and overlay.castEnd then
        overlay.cast:SetMinMaxValues(0, overlay.castEnd - overlay.castStart)
        overlay.cast:SetScript("OnUpdate", CastOnUpdate)
        CastOnUpdate(overlay.cast)
    elseif usedDuration then
        overlay.castTime:SetText("")
        overlay.cast:SetScript("OnUpdate", nil)
    else
        overlay.cast:SetMinMaxValues(0, 1)
        overlay.cast:SetValue(channeling and 1 or 0)
        overlay.castTime:SetText("")
        overlay.cast:SetScript("OnUpdate", nil)
    end
    overlay.cast:Show()
    AnchorName(overlay)
end

local function UpdateCast(overlay, unit)
    if type(UnitChannelInfo) == "function" then
        local ok, name = pcall(UnitChannelInfo, unit)
        if ok and HasCastName(name) then
            StartCast(overlay, unit, true)
            return
        end
    end
    if type(UnitCastingInfo) == "function" then
        local ok, name = pcall(UnitCastingInfo, unit)
        if ok and HasCastName(name) then
            StartCast(overlay, unit, false)
            return
        end
    end
    StopCast(overlay)
end

local function InRange(unit)
    if type(UnitInRange) == "function" then
        local ok, inRange, checked = pcall(UnitInRange, unit)
        if ok and Fn.SafeBool(checked, false) then
            if Fn.IsSecret(inRange) then
                return true
            end
            return Fn.SafeBool(inRange, true)
        end
        if ok and not Fn.IsSecret(inRange) and inRange ~= nil then
            return Fn.SafeBool(inRange, true)
        end
    end
    return true
end

local function UpdateAlphaScale(overlay, unit)
    local db = Fn.DB()
    local isTarget = IsTargetUnit(unit)
    local alpha = 1
    if not isTarget then
        alpha = db.nonTargetAlpha or 0.85
    end
    if not InRange(unit) then
        alpha = min(alpha, db.outOfRangeAlpha or 0.45)
    end
    if overlay._appliedAlpha ~= alpha then
        overlay._appliedAlpha = alpha
        overlay:SetAlpha(alpha)
    end
    local scale = db.scale or 1
    if isTarget then
        scale = scale * (db.targetScale or 1.12)
    end
    if overlay._appliedTargetBorder ~= isTarget then
        overlay._appliedTargetBorder = isTarget
        if isTarget then
            SetBorderColor(overlay.healthBorder, COLOR.targetBorder[1], COLOR.targetBorder[2], COLOR.targetBorder[3], 1)
        else
            SetBorderColor(overlay.healthBorder, COLOR.border[1], COLOR.border[2], COLOR.border[3], 1)
        end
    end
    if overlay._appliedScale ~= scale then
        overlay._appliedScale = scale
        overlay:SetScale(scale)
    end
end

function Plates.Update(unit)
    local overlay = live[unit]
    if not overlay then
        return
    end
    if IsNonUnitPlate(unit) then
        Plates.OnRemoved(unit)
        return
    end
    local nameOnly = IsNameOnly(unit)
    overlay.nameOnly = nameOnly and true or nil
    if nameOnly then
        if type(UnitIsDead) == "function" then
            local ok, dead = pcall(UnitIsDead, unit)
            if ok and Fn.SafeBool(dead, false) then
                overlay:SetAlpha(0.35)
            end
        end
        LayoutOverlay(overlay)
        UpdateName(overlay, unit)
        ApplyNameOnlyVisuals(overlay)
        if not suppressedPlates[overlay.plate] then
            HideBlizzard(overlay.plate)
        end
        UpdateAlphaScale(overlay, unit)
        return
    end
    RestorePlateVisuals(overlay)
    if type(UnitIsDead) == "function" then
        local ok, dead = pcall(UnitIsDead, unit)
        if ok and Fn.SafeBool(dead, false) then
            overlay:SetAlpha(0.35)
        end
    end
    LayoutOverlay(overlay)
    UpdateHealth(overlay, unit)
    UpdateName(overlay, unit)
    UpdateIndicators(overlay, unit, overlay.plate)
    UpdateDebuffs(overlay, unit)
    UpdateCast(overlay, unit)

    local r, g, b = ReactionColor(unit)
    local isPlayer = false
    if type(UnitIsPlayer) == "function" then
        local ok, value = pcall(UnitIsPlayer, unit)
        isPlayer = ok and Fn.SafeBool(value, false) or false
    end
    if isPlayer then
        local cr, cg, cb = Fn.ClassColor(unit)
        if cr then
            r, g, b = cr, cg, cb
        end
    else
        local db = Fn.DB()
        local isTapped = false
        if type(UnitIsTapDenied) == "function" then
            local okTap, tapped = pcall(UnitIsTapDenied, unit)
            isTapped = okTap and Fn.SafeBool(tapped, false) or false
        end
        local questColored = false
        if (not isTapped) and db.colorQuestMobs ~= false and overlay.isQuest then
            local canAtk = true
            if type(UnitCanAttack) == "function" then
                local okAtk, atk = pcall(UnitCanAttack, "player", unit)
                if okAtk then
                    canAtk = Fn.SafeBool(atk, false)
                end
            end
            if canAtk then
                r, g, b = COLOR.quest[1], COLOR.quest[2], COLOR.quest[3]
                questColored = true
            end
        end
        if not isTapped then
            local threatMode = Fn.ThreatMode and Fn.ThreatMode() or "off"
            if (not questColored) or threatMode == "tank" or (Fn.IsSolo and not Fn.IsSolo()) then
                r, g, b = ThreatColor(unit, r, g, b)
            end
        end
    end
    UpdateExecute(overlay, unit)
    local texKey = Fn.DB().barTexture or "flat"
    if overlay._barR ~= r or overlay._barG ~= g or overlay._barB ~= b or overlay._barTex ~= texKey then
        overlay._barR = r
        overlay._barG = g
        overlay._barB = b
        overlay._barTex = texKey
        overlay.health:SetStatusBarColor(r, g, b, 1)
        overlay.health:SetAlpha(1)
        local fill = overlay.health.GetStatusBarTexture and overlay.health:GetStatusBarTexture()
        if texKey == "flat" then
            overlay.health:SetStatusBarTexture(WHITE)
            fill = overlay.health.GetStatusBarTexture and overlay.health:GetStatusBarTexture()
            if fill then
                pcall(fill.SetTexture, fill, WHITE)
            end
        end
        if fill and fill.SetVertexColor then
            pcall(fill.SetVertexColor, fill, r, g, b, 1)
        end
        if fill and fill.SetAlpha then
            pcall(fill.SetAlpha, fill, 1)
        end
    end
    if not suppressedPlates[overlay.plate] then
        HideBlizzard(overlay.plate)
    end
    UpdateAlphaScale(overlay, unit)
end

function Plates.SuppressRaidTargets()
    State.raidSuppressQueued = nil
    for _, overlay in pairs(live) do
        local plate = overlay.plate
        if plate then
            local uf = GetUnitFrame(plate)
            if uf then
                local rf = SafeField(uf, "RaidTargetFrame")
                if rf then
                    ForceZero(rf)
                    local ri = SafeField(rf, "RaidTargetIcon")
                    if ri then
                        ForceZero(ri)
                    end
                end
            end
        end
    end
end

function Plates.QueueSuppressRaidTargets()
    if State.raidSuppressQueued then
        return
    end
    if C_Timer and type(C_Timer.After) == "function" then
        State.raidSuppressQueued = true
        C_Timer.After(0, Plates.SuppressRaidTargets)
    else
        Plates.SuppressRaidTargets()
    end
end

function Plates.RefreshAll()
    for unit, overlay in pairs(live) do
        if IsNonUnitPlate(unit) then
            Plates.OnRemoved(unit)
        else
            Plates.Update(unit)
        end
    end
end

function Plates.OnUnitEvent(unit, event, interruptedBy)
    local overlay = live[unit]
    if not overlay then
        return
    end
    if IsNameOnly(unit) then
        if event == "UNIT_AURA" or event == "UNIT_HEALTH" or event == "UNIT_HEALTH_FREQUENT" or event == "UNIT_MAXHEALTH" then
            return
        end
        if event == "UNIT_NAME_UPDATE" then
            UpdateName(overlay, unit)
        end
        if not overlay.nameOnly or event == "UNIT_NAME_UPDATE" then
            ApplyNameOnlyVisuals(overlay)
            UpdateAlphaScale(overlay, unit)
        elseif Plates.UpdateRaidIcon then
            Plates.UpdateRaidIcon(overlay, unit)
        end
        return
    end
    if event == "UNIT_HEALTH" or event == "UNIT_HEALTH_FREQUENT" or event == "UNIT_MAXHEALTH" then
        UpdateHealth(overlay, unit)
        UpdateExecute(overlay, unit)
        UpdateAlphaScale(overlay, unit)
        if type(UnitIsDead) == "function" then
            local okDead, dead = pcall(UnitIsDead, unit)
            if okDead and Fn.SafeBool(dead, false) then
                UpdateDebuffs(overlay, unit)
            end
        end
        return
    end
    if event == "UNIT_NAME_UPDATE" then
        UpdateName(overlay, unit)
        return
    end
    if event == "UNIT_AURA" then
        if InCombatNow() then
            overlay._auraDirty = true
            ticker._auraDirty = true
            EnsureDebuffTicker()
        else
            UpdateDebuffs(overlay, unit)
        end
        return
    end
    if event == "UNIT_THREAT_SITUATION_UPDATE" or event == "UNIT_THREAT_LIST_UPDATE" or event == "UNIT_FACTION" then
        Plates.Update(unit)
        return
    end
    if event == "UNIT_CLASSIFICATION_CHANGED" or event == "UNIT_IN_RANGE_UPDATE" or event == "UNIT_LEVEL" then
        Plates.Update(unit)
        return
    end
    if event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_DELAYED" or event == "UNIT_SPELLCAST_INTERRUPTIBLE" or event == "UNIT_SPELLCAST_NOT_INTERRUPTIBLE" then
        StartCast(overlay, unit, false)
        return
    end
    if event == "UNIT_SPELLCAST_CHANNEL_START" or event == "UNIT_SPELLCAST_CHANNEL_UPDATE" then
        StartCast(overlay, unit, true)
        return
    end
    if event == "UNIT_SPELLCAST_INTERRUPTED" then
        ShowInterruptedCast(overlay, interruptedBy)
        return
    end
    if event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_FAILED" or event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        UpdateCast(overlay, unit)
        return
    end
    Plates.Update(unit)
end

function Plates.OnAdded(unit)
    if Fn.DB().enabled == false then
        return
    end
    if type(unit) ~= "string" or not Fn.IsNameplateUnit(unit) then
        return
    end
    if IsPlayerUnit(unit) or IsNonUnitPlate(unit) then
        if live[unit] then
            Plates.OnRemoved(unit)
        end
        if IsNonUnitPlate(unit) then
            local nonPlate = GetPlate(unit)
            Plates.SyncPortalClassification(unit, nonPlate)
            local nonUf = GetUnitFrame(nonPlate)
            if nonUf then
                local getMark = _G.GetRaidTargetIndex
                local okMark, mark = false, nil
                if type(getMark) == "function" then
                    okMark, mark = pcall(getMark, unit)
                end
                mark = okMark and Fn.SafeNumber(mark, nil) or nil
                if not mark or mark < 1 or mark > 8 then
                    local rf = SafeField(nonUf, "RaidTargetFrame")
                    if rf then
                        SuppressRegion(rf)
                        SuppressRegion(SafeField(rf, "RaidTargetIcon"))
                    end
                end
            end
        end
        return
    end
    local plate = GetPlate(unit)
    if not plate then
        return
    end
    Plates.SyncPortalClassification(unit, plate)
    if live[unit] then
        Plates.OnRemoved(unit)
    end
    HideBlizzard(plate, true)
    local overlay = Acquire()
    overlay.unit = unit
    overlay.plate = plate
    overlay.health:Show()
    overlay:SetParent(plate)
    overlay:ClearAllPoints()
    overlay:SetPoint("CENTER", plate, "CENTER", 0, 0)
    local uf = GetUnitFrame(plate)
    overlay:SetFrameStrata("HIGH")
    local level = 20
    if uf and uf.GetFrameLevel then
        local ok, value = pcall(uf.GetFrameLevel, uf)
        if ok and type(value) == "number" and CanAccess(value) then
            level = max(20, value + 10)
        end
    elseif plate.GetFrameLevel then
        local ok, value = pcall(plate.GetFrameLevel, plate)
        if ok and type(value) == "number" and CanAccess(value) then
            level = max(20, value + 10)
        end
    end
    overlay:SetFrameLevel(level)
    overlay:Show()
    live[unit] = overlay
    State.active[unit] = true
    Plates.RebuildExecuteCurve()
    Plates.Update(unit)
end

function Plates.OnRemoved(unit)
    local overlay = live[unit]
    if overlay then
        RestoreBlizzard(overlay.plate)
        live[unit] = nil
        Release(overlay)
    else
        local plate = GetPlate(unit)
        RestoreBlizzard(plate)
    end
    State.active[unit] = nil
end

function Plates.HideAll()
    for unit in pairs(live) do
        Plates.OnRemoved(unit)
    end
end

function Plates.ShowExisting()
    if not (C_NamePlate and type(C_NamePlate.GetNamePlates) == "function") then
        return
    end
    local ok, plates = pcall(C_NamePlate.GetNamePlates)
    if not ok or type(plates) ~= "table" or Fn.IsSecret(plates) then
        return
    end
    for i = 1, #plates do
        local plate = plates[i]
        if not IsForbidden(plate) then
            local uf = SafeField(plate, "UnitFrame") or SafeField(plate, "unitFrame")
            local unit = uf and (SafeField(uf, "unit") or SafeField(uf, "namePlateUnitToken"))
            unit = Fn.SafeString(unit, nil)
            if unit then
                Plates.OnAdded(unit)
            end
        end
    end
end

function Plates.ApplyEnabled()
    if Fn.DB().enabled == false then
        Plates.HideAll()
        return
    end
    Plates.ShowExisting()
    Plates.RefreshAll()
end

function Plates.OnTargetHealthEvent()
    local matched = false
    for unit, overlay in pairs(live) do
        if IsTargetUnit(unit) then
            UpdateHealth(overlay, unit)
            UpdateExecute(overlay, unit)
            matched = true
            break
        end
    end
    if not matched then
        for unit, overlay in pairs(live) do
            UpdateHealth(overlay, unit)
            UpdateExecute(overlay, unit)
        end
    end
end

function Plates.OnTargetAuraEvent()
    local matched = false
    for unit, overlay in pairs(live) do
        if IsTargetUnit(unit) then
            if InCombatNow() then
                overlay._auraDirty = true
                ticker._auraDirty = true
                EnsureDebuffTicker()
            else
                UpdateDebuffs(overlay, unit)
            end
            matched = true
            break
        end
    end
    if not matched then
        for unit, overlay in pairs(live) do
            if InCombatNow() then
                overlay._auraDirty = true
                ticker._auraDirty = true
                EnsureDebuffTicker()
            else
                UpdateDebuffs(overlay, unit)
            end
        end
    end
end

local function DescribeField(val)
    if val == nil then
        return "nil"
    end
    if Fn.IsSecret(val) then
        return "secret"
    end
    return tostring(val)
end

local function CountFilter(unit, filter, useDebuff)
    local n = 0
    local first
    for i = 1, 40 do
        local d = ReadAuraAt(unit, i, filter, useDebuff)
        if not d then
            break
        end
        n = n + 1
        if not first then
            first = d
        end
    end
    return n, first
end

function Plates.DebugAuras()
    local db = Fn.DB()
    Fn.Print("showDebuffs=" .. tostring(db.showDebuffs))
    local targetPlate, targetOverlay
    for unit, overlay in pairs(live) do
        if IsTargetUnit(unit) then
            targetPlate = unit
            targetOverlay = overlay
            break
        end
    end
    local units = { "target" }
    if targetPlate then
        units[2] = targetPlate
    end
    for _, u in ipairs(units) do
        local nHP = CountFilter(u, "HARMFUL|PLAYER", false)
        local nH = CountFilter(u, "HARMFUL", false)
        local nUnitDeb = 0
        if type(UnitDebuff) == "function" then
            for i = 1, 40 do
                local ok, name = pcall(UnitDebuff, u, i, "PLAYER")
                if not ok or not Present(name) then
                    break
                end
                nUnitDeb = nUnitDeb + 1
            end
        end
        local nGetUnit = -1
        if C_UnitAuras and type(C_UnitAuras.GetUnitAuras) == "function" then
            local ok, list = pcall(C_UnitAuras.GetUnitAuras, u, "HARMFUL|PLAYER", MAX_DEBUFFS)
            if ok and type(list) == "table" and not Fn.IsSecret(list) then
                nGetUnit = #list
            end
        end
        Fn.Print(format("[%s] GetUnitAuras(H|P)=%d ByIndex(H|P)=%d ByIndex(H)=%d UnitDebuff(P)=%d",
            u, nGetUnit, nHP, nH, nUnitDeb))
        local maxPrint = nH > 0 and min(nH, 6) or min(nHP, 6)
        local listFilter = nH > 0 and "HARMFUL" or "HARMFUL|PLAYER"
        for i = 1, maxPrint do
            local d = ReadAuraAt(u, i, listFilter, false)
            if d then
                Fn.Print(format("  #%d spell=%s icon=%s src=%s mine=%s dur=%s exp=%s apps=%s",
                    i,
                    DescribeField(SafeAuraField(d, "spellId")),
                    DescribeField(SafeAuraField(d, "icon")),
                    DescribeField(SafeAuraField(d, "sourceUnit")),
                    DescribeField(SafeAuraField(d, "isFromPlayerOrPlayerPet")),
                    DescribeField(SafeAuraField(d, "duration")),
                    DescribeField(SafeAuraField(d, "expirationTime")),
                    DescribeField(SafeAuraField(d, "applications"))
                ))
            end
        end
    end
    if targetOverlay then
        local vis = 0
        for i = 1, MAX_DEBUFFS do
            if targetOverlay.debuffIcons[i]:IsShown() then
                vis = vis + 1
            end
        end
        local deb = targetOverlay.debuffs
        local par = deb:GetParent()
        local parInfo = par == targetOverlay and "overlay" or tostring(par and par.GetName and par:GetName() or par)
        Fn.Print(format("[%s] container shown=%s alpha=%.2f size=%.0fx%.0f parent=%s strata=%s level=%s visibleIcons=%d",
            targetPlate,
            tostring(deb:IsShown()),
            Fn.SafeNumber(deb:GetAlpha(), -1) or -1,
            Fn.SafeNumber(deb:GetWidth(), 0) or 0,
            Fn.SafeNumber(deb:GetHeight(), 0) or 0,
            parInfo,
            tostring(deb:GetFrameStrata()),
            tostring(deb:GetFrameLevel()),
            vis))
    else
        Fn.Print("No active nameplate matched current target.")
    end
end

function Plates.FlushCombat()
    State.suppressHidePending = nil
    Plates.RefreshAll()
end

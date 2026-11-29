--[[
    Xius It's Dead — Engine
    DoT kill prediction via legal Retail 16001 aura APIs (no CLEU).
    Tracks target, focus, targettarget, and nameplates when enabled.
]]

local addonName, ns = ...

local pairs = pairs
local type = type
local tostring = tostring
local tonumber = tonumber
local pcall = pcall
local next = next
local select = select
local floor = math.floor
local max = math.max
local min = math.min
local huge = math.huge
local find = string.find
local gmatch = string.gmatch
local match = string.match
local gsub = string.gsub
local wipe = wipe or table.wipe
local GetTime = GetTime
local UnitExists = UnitExists
local UnitGUID = UnitGUID
local UnitHealth = UnitHealth
local UnitHealthMax = UnitHealthMax
local UnitCanAttack = UnitCanAttack
local UnitIsDeadOrGhost = UnitIsDeadOrGhost

local State = ns.State
local Const = ns.Const
local Fn = ns.Fn

ns.Engine = ns.Engine or {}
local Engine = ns.Engine

---------------------------------------------------------------------------
-- Scratch / pools
---------------------------------------------------------------------------

local dotsByUnit = {}
local unitScratch = {}
local breakdownScratch = {}
local trackedUnits = {}
local plateTokens = {}
local castDots = {}
local spellCache = {}
local spellIdCount = {} -- unit -> number of active DoT spellIDs (for new-DoT pulse)
local activeCount = 0
local ticking = false
local lastUpdate = 0
local previewOverride = nil
local newDotFlags = {} -- unit -> true when a new DoT appeared this refresh

local WATCH = { "target", "focus", "targettarget" }

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function isSecret(v)
    return Fn.IsSecret(v)
end

local function readable(kind, fn, ...)
    return Fn.Readable(kind, fn, ...)
end

local function plainNumber(fn, ...)
    local v = readable("number", fn, ...)
    if v and v == v and v > -huge and v < huge then
        return v
    end
    return nil
end

local function plainNumbers(desc)
    for _ = 1, 2 do
        desc = gsub(desc, "(%d),(%d%d%d)%f[^%d]", "%1%2")
        desc = gsub(desc, "(%d)%.(%d%d%d)%f[^%d]", "%1%2")
        desc = gsub(desc, "(%d) (%d%d%d)%f[^%d]", "%1%2")
    end
    return desc
end

local function schoolFromWords(words)
    local school = Const.SCHOOL_MASKS.Physical
    for word in gmatch(words or "", "%a+") do
        if Const.SCHOOL_MASKS[word] then
            school = Const.SCHOOL_MASKS[word]
        end
    end
    return school
end

local function parseFinisher(desc, comboPoints)
    local byPoints, highest = {}, 0
    for pointsText, amount, secs in gmatch(desc, "(%d+) points?%s*:%s*(%d+) damage over (%d+%.?%d*) sec") do
        local points = tonumber(pointsText)
        byPoints[points] = { total = tonumber(amount), duration = tonumber(secs) }
        highest = max(highest, points)
    end
    if highest == 0 then
        return nil
    end
    local entry = byPoints[max(1, min(comboPoints or 1, highest))] or byPoints[highest]
    return entry.total, Const.SCHOOL_MASKS.Physical, entry.duration
end

local function parseDot(desc, comboPoints)
    if type(desc) ~= "string" or isSecret(desc) then
        return nil
    end
    desc = plainNumbers(desc)
    if find(desc, "Finishing move") then
        return parseFinisher(desc, comboPoints or 5)
    end
    if find(desc, "[Cc]oats a weapon") or find(desc, "^Heals") then
        return nil
    end
    local total, school, duration
    for amount, words, secs in gmatch(desc, "(%d+)%s*([%a ]-)%s*damage over (%d+%.?%d*) sec") do
        total, school, duration = tonumber(amount), schoolFromWords(words), tonumber(secs)
    end
    if total and duration and duration > 0 then
        return total, school, duration
    end
    local amount, words, every = match(desc, "(%d+)%s*([%a ]-)%s*damage every (%d+%.?%d*) sec")
    if not amount then
        amount, every = match(desc, "(%d+) health.-every (%d+%.?%d*) sec")
        words = ""
    end
    local lasts = match(desc, "[Ll]asts (%d+%.?%d*) sec")
    if amount and every and lasts then
        every, lasts = tonumber(every), tonumber(lasts)
        if every > 0 and lasts > 0 then
            return tonumber(amount) * floor(lasts / every + 0.5), schoolFromWords(words), lasts, every
        end
    end
    return nil
end

local function spellNameAndDesc(spellID)
    local name, desc
    if C_Spell and C_Spell.GetSpellName then
        name = readable("string", C_Spell.GetSpellName, spellID)
    end
    if C_Spell and C_Spell.GetSpellDescription then
        desc = readable("string", C_Spell.GetSpellDescription, spellID)
    end
    return name, desc
end

local function comboPoints()
    local COMBO = (Enum and Enum.PowerType and Enum.PowerType.ComboPoints) or 4
    local pts = plainNumber(UnitPower, "player", COMBO)
    if pts then
        return pts
    end
    if GetComboPoints then
        pts = plainNumber(GetComboPoints, "player", "target")
        if pts then
            return pts
        end
    end
    return 1
end

local function cacheSpell(spellID, points)
    local key = points and (spellID .. "x" .. points) or spellID
    local cached = spellCache[key]
    if cached and (GetTime() - (cached.at or 0)) < 30 then
        return cached
    end
    local name, desc = spellNameAndDesc(spellID)
    if not name or Const.IGNORED[name] then
        return nil
    end
    local total, school, duration, stated = parseDot(desc, points)
    if not total or not duration or duration <= 0 then
        return nil
    end
    local interval = stated or Const.KNOWN_TICKS[name] or Const.DEFAULT_TICK
    local ticks = max(1, floor(duration / interval + 0.5))
    cached = {
        spellID = spellID,
        name = name,
        total = total,
        school = school or Const.SCHOOL_MASKS.Physical,
        duration = duration,
        interval = interval,
        ticks = ticks,
        perTick = total / ticks,
        at = GetTime(),
    }
    spellCache[key] = cached
    return cached
end

---------------------------------------------------------------------------
-- Unit keys / health
---------------------------------------------------------------------------

local function plateTokenFor(unit)
    if type(unit) == "string" and match(unit, "^nameplate%d+$") then
        return unit
    end
    if not (C_NamePlate and C_NamePlate.GetNamePlateForUnit) then
        return nil
    end
    local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if not ok or type(plate) ~= "table" or isSecret(plate) then
        return nil
    end
    local token = plate.namePlateUnitToken
    if type(token) ~= "string" or isSecret(token) or not match(token, "^nameplate%d+$") then
        return nil
    end
    return token
end

local function unitKey(unit)
    if not unit or not UnitExists(unit) then
        return nil
    end
    local ok, guid = pcall(UnitGUID, unit)
    if ok and type(guid) == "string" and not isSecret(guid) then
        return guid
    end
    local token = plateTokenFor(unit)
    if token then
        return "plate:" .. token
    end
    if unit == "target" or unit == "focus" or unit == "targettarget" then
        return unit
    end
    if type(unit) == "string" and match(unit, "^nameplate%d+$") then
        return "plate:" .. unit
    end
    return nil
end

local function unitHealth(unit)
    return plainNumber(UnitHealth, unit), plainNumber(UnitHealthMax, unit)
end

---------------------------------------------------------------------------
-- Aura scanning
---------------------------------------------------------------------------

local function auraIsPlayer(aura)
    if not aura then
        return false
    end
    if aura.isFromPlayerOrPlayerPet then
        return true
    end
    local src = aura.sourceUnit
    if type(src) == "string" and not isSecret(src) then
        if src == "player" or src == "pet" then
            return true
        end
        local ok, guid = pcall(UnitGUID, src)
        local pOk, pGuid = pcall(UnitGUID, "player")
        if ok and pOk and guid and pGuid and not isSecret(guid) and not isSecret(pGuid) and guid == pGuid then
            return true
        end
    end
    return false
end

local function remainingFromAura(aura, info)
    local now = GetTime()
    local expires = aura.expirationTime
    local stacks = max(1, aura.applications or 1)
    local learned = State.db and State.db.ticks and State.db.ticks[info.spellID]
    local perTick = learned or info.perTick
    if type(expires) ~= "number" or isSecret(expires) or expires <= 0 then
        return info.total * stacks
    end
    local left = max(0, expires - now)
    local ticksLeft = max(0, floor(left / info.interval + 0.5))
    if ticksLeft <= 0 and left > 0.05 then
        ticksLeft = 1
    end
    return ticksLeft * perTick * stacks
end

local function scanUnitAuras(unit, out)
    wipe(out)
    if not UnitExists(unit) then
        return out
    end

    local function consider(aura)
        if type(aura) ~= "table" or isSecret(aura) then
            return
        end
        if not auraIsPlayer(aura) then
            return
        end
        local spellID = aura.spellId or aura.spellID
        if type(spellID) ~= "number" or isSecret(spellID) then
            return
        end
        local info = cacheSpell(spellID)
        if not info then
            return
        end
        local damage = remainingFromAura(aura, info)
        if not damage or damage <= 0 then
            return
        end
        out[#out + 1] = {
            spellID = spellID,
            name = info.name,
            school = info.school,
            damage = damage,
            expiresAt = (type(aura.expirationTime) == "number" and not isSecret(aura.expirationTime))
                and aura.expirationTime or (GetTime() + info.duration),
            duration = info.duration,
            interval = info.interval,
            stacks = max(1, aura.applications or 1),
            appliedAt = GetTime(),
        }
    end

    if AuraUtil and AuraUtil.ForEachAura then
        local ok = pcall(AuraUtil.ForEachAura, unit, "HARMFUL", nil, function(aura)
            consider(aura)
        end, true)
        if ok then
            return out
        end
    end

    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        for i = 1, 40 do
            local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, "HARMFUL")
            if not ok or not aura then
                break
            end
            consider(aura)
        end
        return out
    end

    if UnitDebuff then
        for i = 1, 40 do
            local name, icon, count, _, duration, expirationTime, source, _, _, spellID = UnitDebuff(unit, i)
            if not name then
                break
            end
            consider({
                name = name,
                icon = icon,
                applications = count,
                duration = duration,
                expirationTime = expirationTime,
                sourceUnit = source,
                spellId = spellID,
            })
        end
    end
    return out
end

---------------------------------------------------------------------------
-- Store
---------------------------------------------------------------------------

local function setUnitDots(unit, list)
    local store = dotsByUnit[unit]
    if not store then
        store = {}
        dotsByUnit[unit] = store
    else
        wipe(store)
    end
    local total = 0
    local count = 0
    for i = 1, #list do
        local e = list[i]
        store[e.spellID] = e
        total = total + e.damage
        count = count + 1
    end
    local prev = spellIdCount[unit] or 0
    if count > prev then
        newDotFlags[unit] = true
    end
    spellIdCount[unit] = count

    if total > 0 then
        if not trackedUnits[unit] then
            trackedUnits[unit] = true
            activeCount = activeCount + 1
        end
    elseif trackedUnits[unit] then
        trackedUnits[unit] = nil
        activeCount = max(0, activeCount - 1)
        dotsByUnit[unit] = nil
        spellIdCount[unit] = nil
    end
    return total
end

local function clearUnit(unit)
    if trackedUnits[unit] then
        trackedUnits[unit] = nil
        activeCount = max(0, activeCount - 1)
    end
    dotsByUnit[unit] = nil
    castDots[unit] = nil
    spellIdCount[unit] = nil
    newDotFlags[unit] = nil
end

local function mergeCastProvisional(unit, list)
    local provisional = castDots[unit]
    if not provisional then
        return
    end
    local now = GetTime()
    for spellID, dot in pairs(provisional) do
        if now > (dot.expiresAt or 0) then
            provisional[spellID] = nil
        else
            local found = false
            for i = 1, #list do
                if list[i].spellID == spellID then
                    found = true
                    break
                end
            end
            if not found then
                list[#list + 1] = {
                    spellID = spellID,
                    name = dot.name,
                    school = dot.school,
                    damage = dot.damage,
                    expiresAt = dot.expiresAt,
                    duration = dot.duration,
                    interval = dot.interval,
                    stacks = 1,
                    appliedAt = dot.appliedAt,
                    provisional = true,
                }
            end
        end
    end
    if not next(provisional) then
        castDots[unit] = nil
    end
end

local function refreshUnit(unit)
    if not Fn.UnitEnabled(unit) then
        clearUnit(unit)
        return 0, nil
    end
    if not UnitExists(unit) then
        clearUnit(unit)
        return 0, nil
    end
    local okAttack, attackable = pcall(UnitCanAttack, "player", unit)
    if okAttack and not isSecret(attackable) and attackable == false then
        clearUnit(unit)
        return 0, nil
    end
    local okDead, dead = pcall(UnitIsDeadOrGhost, unit)
    if okDead and not isSecret(dead) and dead == true then
        clearUnit(unit)
        return 0, nil
    end

    local list = scanUnitAuras(unit, unitScratch)
    mergeCastProvisional(unit, list)
    local total = setUnitDots(unit, list)
    return total, list
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

function Engine.ConsumeNewDot(unit)
    if newDotFlags[unit] then
        newDotFlags[unit] = nil
        return true
    end
    return false
end

function Engine.GetBreakdown(unit)
    if previewOverride and (unit == "previewPlate" or unit == "previewFocus") then
        return previewOverride.dots, previewOverride.total, previewOverride.health, previewOverride.maxHealth
    end
    if not unit then
        return nil, 0
    end
    local store = dotsByUnit[unit]
    local list = breakdownScratch
    wipe(list)
    local total = 0
    if store then
        for _, e in pairs(store) do
            list[#list + 1] = e
            total = total + (e.damage or 0)
        end
        table.sort(list, function(a, b)
            return (a.appliedAt or 0) < (b.appliedAt or 0)
        end)
    end
    local cur, maxH = unitHealth(unit)
    return list, total, cur, maxH
end

function Engine.IsLethal(unit)
    local _, total, cur = Engine.GetBreakdown(unit)
    if type(cur) == "number" and type(total) == "number" and total > 0 then
        return total >= cur, total, cur
    end
    return nil, total, cur
end

function Engine.SetPreview(state)
    previewOverride = state
end

function Engine.ActiveCount()
    return activeCount
end

---------------------------------------------------------------------------
-- Cast tracking (no CLEU)
---------------------------------------------------------------------------

local function onSpellCastSucceeded(unitTarget, _, spellID)
    if unitTarget ~= "player" then
        return
    end
    if type(spellID) ~= "number" or isSecret(spellID) then
        return
    end
    local info = cacheSpell(spellID, comboPoints())
    if not info then
        return
    end
    local dest = "target"
    if UnitExists("mouseover") then
        local okA, atk = pcall(UnitCanAttack, "player", "mouseover")
        if okA and atk then
            dest = "mouseover"
        end
    end
    if not UnitExists(dest) then
        if UnitExists("focus") then
            dest = "focus"
        elseif UnitExists("target") then
            dest = "target"
        else
            return
        end
    end
    -- Prefer hard target when it exists and is attackable.
    if UnitExists("target") then
        local okA, atk = pcall(UnitCanAttack, "player", "target")
        if not okA or atk then
            dest = "target"
        end
    end
    local bag = castDots[dest]
    if not bag then
        bag = {}
        castDots[dest] = bag
    end
    local had = bag[spellID] ~= nil or (dotsByUnit[dest] and dotsByUnit[dest][spellID])
    bag[spellID] = {
        spellID = spellID,
        name = info.name,
        school = info.school,
        damage = info.total,
        duration = info.duration,
        interval = info.interval,
        expiresAt = GetTime() + info.duration,
        appliedAt = GetTime(),
    }
    if not had then
        newDotFlags[dest] = true
    end
    refreshUnit(dest)
    if ns.UI and ns.UI.OnDotsChanged then
        ns.UI.OnDotsChanged(dest)
    end
end

---------------------------------------------------------------------------
-- Update loop
---------------------------------------------------------------------------

local driver = CreateFrame("Frame")
driver:Hide()

local function refreshAllTracked()
    for i = 1, #WATCH do
        refreshUnit(WATCH[i])
    end
    local db = State.db
    if db and db.trackNameplates ~= false then
        for i = 1, Const.MAX_PLATES do
            local unit = "nameplate" .. i
            if plateTokens[unit] or UnitExists(unit) then
                refreshUnit(unit)
            end
        end
    end
end

local function stopTicker()
    if ticking then
        driver:SetScript("OnUpdate", nil)
        driver:Hide()
        ticking = false
    end
end

local function onUpdate(_, elapsed)
    lastUpdate = lastUpdate + elapsed
    if lastUpdate < Const.UPDATE_INTERVAL then
        return
    end
    lastUpdate = 0
    if activeCount <= 0 and not next(castDots) then
        if ns.UI and ns.UI.Paint then
            ns.UI.Paint(elapsed)
        end
        stopTicker()
        return
    end
    refreshAllTracked()
    if ns.UI and ns.UI.Paint then
        ns.UI.Paint(elapsed)
    end
end

local function ensureTicker()
    if ticking then
        return
    end
    if activeCount <= 0 and not next(castDots) then
        return
    end
    ticking = true
    lastUpdate = Const.UPDATE_INTERVAL
    driver:Show()
    driver:SetScript("OnUpdate", onUpdate)
end

function Engine.Kick()
    refreshAllTracked()
    ensureTicker()
    if ns.UI and ns.UI.Paint then
        ns.UI.Paint(0)
    end
end

-- Same-frame unit switch sync: clear stale store, rescan auras now, start
-- the ticker immediately if DoTs exist, then tell overlays to snap-paint.
function Engine.SyncUnit(unit)
    if type(unit) ~= "string" then
        return 0
    end
    if not UnitExists(unit) or not Fn.UnitEnabled(unit) then
        clearUnit(unit)
        if ns.UI and ns.UI.HideOverlay then
            ns.UI.HideOverlay(unit)
        end
        return 0
    end
    clearUnit(unit)
    local total = refreshUnit(unit)
    ensureTicker()
    if ns.UI and ns.UI.UpdateUnitOverlay then
        ns.UI.UpdateUnitOverlay(unit, true)
    end
    return total or 0
end

local function deferResync(unit)
    -- Forever can lag aura readability one frame after a unit switch.
    if C_Timer and C_Timer.After then
        C_Timer.After(0, function()
            if UnitExists(unit) and Fn.UnitEnabled(unit) then
                refreshUnit(unit)
                ensureTicker()
                if ns.UI and ns.UI.UpdateUnitOverlay then
                    ns.UI.UpdateUnitOverlay(unit, true)
                end
            end
        end)
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local events = CreateFrame("Frame")

local function onEvent(_, event, arg1, arg2, arg3)
    if event == "UNIT_AURA" then
        if arg1 == "target" or arg1 == "focus" or arg1 == "targettarget"
            or (type(arg1) == "string" and match(arg1, "^nameplate%d+$")) then
            refreshUnit(arg1)
            ensureTicker()
            if ns.UI and ns.UI.UpdateUnitOverlay then
                ns.UI.UpdateUnitOverlay(arg1, false)
            elseif ns.UI and ns.UI.OnDotsChanged then
                ns.UI.OnDotsChanged(arg1)
            end
        end
    elseif event == "UNIT_HEALTH" or event == "UNIT_MAXHEALTH" then
        if arg1 == "target" or arg1 == "focus" or arg1 == "targettarget" then
            ensureTicker()
            if ns.UI and ns.UI.UpdateUnitOverlay then
                ns.UI.UpdateUnitOverlay(arg1, false)
            elseif ns.UI and ns.UI.Paint then
                ns.UI.Paint(0)
            end
        end
    elseif event == "PLAYER_TARGET_CHANGED" then
        Engine.SyncUnit("target")
        Engine.SyncUnit("targettarget")
        if ns.UI and ns.UI.OnTargetChanged then
            ns.UI.OnTargetChanged()
        end
        deferResync("target")
        deferResync("targettarget")
    elseif event == "PLAYER_FOCUS_CHANGED" then
        Engine.SyncUnit("focus")
        if ns.UI and ns.UI.OnFocusChanged then
            ns.UI.OnFocusChanged()
        end
        deferResync("focus")
    elseif event == "UNIT_TARGET" then
        if arg1 == "target" then
            Engine.SyncUnit("targettarget")
            if ns.UI and ns.UI.OnToTChanged then
                ns.UI.OnToTChanged()
            end
            deferResync("targettarget")
        end
    elseif event == "NAME_PLATE_UNIT_ADDED" then
        if type(arg1) == "string" then
            plateTokens[arg1] = true
            refreshUnit(arg1)
            ensureTicker()
            if ns.UI and ns.UI.OnPlateAdded then
                ns.UI.OnPlateAdded(arg1)
            end
        end
    elseif event == "NAME_PLATE_UNIT_REMOVED" then
        if type(arg1) == "string" then
            plateTokens[arg1] = nil
            clearUnit(arg1)
            if ns.UI and ns.UI.OnPlateRemoved then
                ns.UI.OnPlateRemoved(arg1)
            end
        end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        onSpellCastSucceeded(arg1, arg2, arg3)
        ensureTicker()
    elseif event == "PLAYER_ENTERING_WORLD" or event == "SPELLS_CHANGED" or event == "PLAYER_REGEN_ENABLED" then
        wipe(spellCache)
        Engine.Kick()
    end
end

function Engine.OnLoaded()
end

function Engine.OnLogin()
    events:SetScript("OnEvent", onEvent)
    if events.RegisterUnitEvent then
        pcall(events.RegisterUnitEvent, events, "UNIT_AURA", "target", "focus")
        -- targettarget shares a second registration frame so it is not overwritten.
        local totAura = CreateFrame("Frame")
        totAura:SetScript("OnEvent", function(_, _, unit)
            if unit == "targettarget" then
                refreshUnit("targettarget")
                ensureTicker()
                if ns.UI and ns.UI.OnDotsChanged then
                    ns.UI.OnDotsChanged("targettarget")
                end
            end
        end)
        pcall(totAura.RegisterUnitEvent, totAura, "UNIT_AURA", "targettarget")
        pcall(events.RegisterUnitEvent, events, "UNIT_HEALTH", "target", "focus")
        local totHealth = CreateFrame("Frame")
        totHealth:SetScript("OnEvent", function(_, _, unit)
            if unit == "targettarget" then
                ensureTicker()
                if ns.UI and ns.UI.Paint then
                    ns.UI.Paint(0)
                end
            end
        end)
        pcall(totHealth.RegisterUnitEvent, totHealth, "UNIT_HEALTH", "targettarget")
        pcall(totHealth.RegisterUnitEvent, totHealth, "UNIT_MAXHEALTH", "targettarget")
        pcall(events.RegisterUnitEvent, events, "UNIT_MAXHEALTH", "target", "focus")
        pcall(events.RegisterUnitEvent, events, "UNIT_SPELLCAST_SUCCEEDED", "player")
        pcall(events.RegisterUnitEvent, events, "UNIT_TARGET", "target")
    else
        events:RegisterEvent("UNIT_AURA")
        events:RegisterEvent("UNIT_HEALTH")
        events:RegisterEvent("UNIT_MAXHEALTH")
        events:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
        events:RegisterEvent("UNIT_TARGET")
    end
    events:RegisterEvent("PLAYER_TARGET_CHANGED")
    events:RegisterEvent("PLAYER_FOCUS_CHANGED")
    events:RegisterEvent("NAME_PLATE_UNIT_ADDED")
    events:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
    events:RegisterEvent("PLAYER_ENTERING_WORLD")
    events:RegisterEvent("SPELLS_CHANGED")
    events:RegisterEvent("PLAYER_REGEN_ENABLED")
    Engine.Kick()
end

Engine.unitKey = unitKey
Engine.unitHealth = unitHealth
Engine.refreshUnit = refreshUnit
Engine.ensureTicker = ensureTicker
Engine.clearUnit = clearUnit
Engine.parseDot = parseDot
Engine.cacheSpell = cacheSpell

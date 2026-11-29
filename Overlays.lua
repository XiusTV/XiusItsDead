--[[
    Xius It's Dead — Overlays
    DoesItDie-style per-DoT diagonal-striped segments + black lethal line.
    Classic/Ultimate: Red X centered on portraits. Ultimate: Auto-Skull.
]]

local addonName, ns = ...

local pairs = pairs
local type = type
local tostring = tostring
local tonumber = tonumber
local pcall = pcall
local next = next
local floor = math.floor
local max = math.max
local min = math.min
local abs = math.abs
local match = string.match
local wipe = wipe or table.wipe
local CreateFrame = CreateFrame
local UIParent = UIParent
local UnitExists = UnitExists
local UnitHealth = UnitHealth
local UnitHealthMax = UnitHealthMax

local State = ns.State
local Const = ns.Const
local Fn = ns.Fn
local Engine = ns.Engine

ns.UI = ns.UI or {}
local UI = ns.UI

local WHITE = Const.WHITE
local STRIPES = Const.STRIPES or (Const.TEXTURE_DIR .. "Stripes")
local MAX_SEGMENTS = Const.MAX_SEGMENTS or 8
local X_BAR_LENGTH = 10000

local db
local previewHosts = {}
local previewState
local markedUnits = {}
local lastLethal = {}
local paletteIndexByName, nextPaletteIndex = {}, 1

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function isSecret(v)
    return Fn.IsSecret(v)
end

local function blizzardBar(unit)
    if unit == "focus" then
        local ff = FocusFrame
        local main = ff and ff.TargetFrameContent and ff.TargetFrameContent.TargetFrameContentMain
        return (main and main.HealthBarsContainer and main.HealthBarsContainer.HealthBar)
            or (main and main.HealthBar)
            or FocusFrameHealthBar
            or (ff and ff.healthbar)
    end
    if unit == "targettarget" then
        local tf = TargetFrameToT
        return (tf and tf.HealthBar) or TargetFrameToTHealthBar or (tf and tf.healthbar)
    end
    local tf = TargetFrame
    local main = tf and tf.TargetFrameContent and tf.TargetFrameContent.TargetFrameContentMain
    return (main and main.HealthBarsContainer and main.HealthBarsContainer.HealthBar)
        or (main and main.HealthBar)
        or TargetFrameHealthBar
        or (tf and tf.healthbar)
end

local function framePortrait(frame)
    if type(frame) ~= "table" then
        return nil
    end
    return frame.portrait
        or frame.Portrait
        or (frame.TargetFrameContainer and frame.TargetFrameContainer.Portrait)
        or (frame.TargetFrameContent and frame.TargetFrameContent.TargetFrameContentMain
            and frame.TargetFrameContent.TargetFrameContentMain.Portrait)
end

local function blizzardPortrait(unit)
    if unit == "focus" then
        return FocusFramePortrait
            or framePortrait(FocusFrame)
            or (FocusFrame and FocusFrame.portrait)
    end
    if unit == "targettarget" then
        return TargetFrameToTPortrait
            or framePortrait(TargetFrameToT)
            or (TargetFrameToT and TargetFrameToT.portrait)
    end
    return TargetFramePortrait
        or framePortrait(TargetFrame)
        or (TargetFrame and TargetFrame.portrait)
end

local function segmentColor(entry)
    local school = entry and entry.school
    local rgb = school and Const.SCHOOL_COLORS and Const.SCHOOL_COLORS[school]
    if rgb then
        return rgb[1], rgb[2], rgb[3]
    end
    local name = (entry and (entry.name or tostring(entry.spellID))) or "?"
    local index = paletteIndexByName[name]
    if not index then
        local palette = Const.DOT_PALETTE
        index = (nextPaletteIndex - 1) % #palette + 1
        paletteIndexByName[name] = index
        nextPaletteIndex = nextPaletteIndex + 1
    end
    local p = Const.DOT_PALETTE[index]
    return p[1], p[2], p[3]
end

---------------------------------------------------------------------------
-- Marker: stacked striped segments + black lethal line
---------------------------------------------------------------------------

local function makeMarker()
    local bar = CreateFrame("StatusBar", nil, UIParent)
    bar:SetStatusBarTexture(WHITE)
    bar:SetStatusBarColor(0, 0, 0, 0)
    bar:Hide()
    local span = bar:GetStatusBarTexture()

    local fillLayer = CreateFrame("Frame", nil, bar)
    fillLayer:SetAllPoints()

    local segments = {}
    for i = 1, MAX_SEGMENTS do
        local segBar = CreateFrame("StatusBar", nil, bar)
        segBar:SetAllPoints(bar)
        segBar:SetStatusBarTexture(WHITE)
        segBar:SetStatusBarColor(0, 0, 0, 0)
        local fillEnd = segBar:GetStatusBarTexture()

        local texture = fillLayer:CreateTexture(nil, "ARTWORK", nil, 1)
        texture:SetTexture(STRIPES, "REPEAT", "REPEAT")
        texture:SetHorizTile(true)
        texture:SetVertTile(true)
        if i == 1 then
            texture:SetPoint("TOPLEFT", bar, "TOPLEFT")
        else
            texture:SetPoint("TOPLEFT", segments[i - 1].fillEnd, "TOPRIGHT")
        end
        texture:SetPoint("BOTTOMRIGHT", fillEnd, "BOTTOMRIGHT")
        texture:Hide()

        local divider = fillLayer:CreateTexture(nil, "OVERLAY", nil, 1)
        divider:SetColorTexture(0, 0, 0, 0.9)
        divider:SetWidth(1)
        divider:SetPoint("TOP", fillEnd, "TOPRIGHT")
        divider:SetPoint("BOTTOM", fillEnd, "BOTTOMRIGHT")
        divider:Hide()

        segments[i] = {
            bar = segBar,
            fillEnd = fillEnd,
            texture = texture,
            divider = divider,
            shown = 0,
            target = 0,
        }
    end

    local line = bar:CreateTexture(nil, "OVERLAY", nil, 7)
    line:SetColorTexture(0, 0, 0, 1)
    line:SetWidth(2)
    line:Hide()

    local pulse = fillLayer:CreateAnimationGroup()
    do
        local a1 = pulse:CreateAnimation("Alpha")
        a1:SetFromAlpha(1)
        a1:SetToAlpha(0.55)
        a1:SetDuration(0.12)
        a1:SetOrder(1)
        local a2 = pulse:CreateAnimation("Alpha")
        a2:SetFromAlpha(0.55)
        a2:SetToAlpha(1)
        a2:SetDuration(0.28)
        a2:SetSmoothing("OUT")
        a2:SetOrder(2)
        local s1 = pulse:CreateAnimation("Scale")
        if s1.SetScaleFrom then
            s1:SetScaleFrom(1, 1)
            s1:SetScaleTo(1.03, 1.12)
        else
            s1:SetScale(1.03, 1.12)
        end
        s1:SetDuration(0.12)
        s1:SetOrder(1)
        local s2 = pulse:CreateAnimation("Scale")
        if s2.SetScaleFrom then
            s2:SetScaleFrom(1.03, 1.12)
            s2:SetScaleTo(1, 1)
        else
            s2:SetScale(1 / 1.03, 1 / 1.12)
        end
        s2:SetDuration(0.28)
        s2:SetSmoothing("OUT")
        s2:SetOrder(2)
    end

    return {
        bar = bar,
        span = span,
        fillLayer = fillLayer,
        segments = segments,
        line = line,
        pulse = pulse,
        shown = 0,
        target = 0,
        hostBar = nil,
        unit = nil,
    }
end

local function attachMarker(m, hostBar)
    if not hostBar then
        m.bar:Hide()
        m.hostBar = nil
        return
    end
    m.hostBar = hostBar
    m.bar:SetParent(hostBar)
    m.bar:ClearAllPoints()
    m.bar:SetAllPoints(hostBar)
    local ok, strata = pcall(hostBar.GetFrameStrata, hostBar)
    if ok and type(strata) == "string" and not isSecret(strata) then
        m.bar:SetFrameStrata(strata)
    end
    local okL, level = pcall(hostBar.GetFrameLevel, hostBar)
    if okL and type(level) == "number" and not isSecret(level) then
        m.bar:SetFrameLevel(level + 6)
    end
end

local function hideMarker(m)
    m.bar:Hide()
    m.line:Hide()
    for i = 1, MAX_SEGMENTS do
        local seg = m.segments[i]
        seg.texture:Hide()
        seg.divider:Hide()
        seg.shown = 0
        seg.target = 0
    end
    m.target = 0
    m.shown = 0
end

local function drawLethalLine(m, curHealth, maxHealth)
    if type(curHealth) == "number" and type(maxHealth) == "number" and maxHealth > 0 then
        local width = m.bar:GetWidth()
        if type(width) == "number" and not isSecret(width) and width > 0 then
            local x = (curHealth / maxHealth) * width
            m.line:ClearAllPoints()
            m.line:SetPoint("TOPLEFT", m.bar, "TOPLEFT", x - 1, 1)
            m.line:SetPoint("BOTTOMLEFT", m.bar, "BOTTOMLEFT", x - 1, -1)
            m.line:Show()
            return
        end
    end
    -- Secret / unknown width: pin to the total-fill edge (StatusBar compare).
    m.line:ClearAllPoints()
    m.line:SetPoint("TOPRIGHT", m.span, "TOPRIGHT", 0, 1)
    m.line:SetPoint("BOTTOMRIGHT", m.span, "BOTTOMRIGHT", 0, -1)
    m.line:Show()
end

local function drawMarker(m, entries, total, maxHealth, curHealth, dt, snap)
    if not m.hostBar or (total or 0) <= 0 then
        hideMarker(m)
        return
    end

    m.target = total
    if snap or m.shown <= 0 then
        m.shown = total
    else
        local speed = Const.LERP_SPEED
        local step = min(1, max(dt or Const.UPDATE_INTERVAL, 0.001) * speed)
        m.shown = m.shown + (total - m.shown) * step
        if abs(m.shown - total) < 0.5 then
            m.shown = total
        end
    end

    local maxH = maxHealth
    if type(maxH) ~= "number" or maxH <= 0 then
        if m.unit and UnitExists(m.unit) then
            maxH = UnitHealthMax(m.unit)
        else
            maxH = 100
        end
    end

    -- Invisible total span drives the lethal-line StatusBar compare.
    m.bar:SetMinMaxValues(0, maxH)
    m.bar:SetValue(m.shown)
    m.bar:Show()

    local scale = (total > 0) and (m.shown / total) or 1
    local running = 0
    local count = entries and #entries or 0
    for i = 1, MAX_SEGMENTS do
        local seg = m.segments[i]
        local entry = entries and entries[i]
        if entry and (entry.damage or 0) > 0 then
            local dmg = (entry.damage or 0) * scale
            running = running + dmg
            seg.bar:SetMinMaxValues(0, maxH)
            seg.bar:SetValue(running)
            local r, g, b = segmentColor(entry)
            seg.texture:SetVertexColor(r, g, b, 0.92)
            seg.texture:Show()
            seg.divider:SetShown(i < count)
        else
            seg.texture:Hide()
            seg.divider:Hide()
        end
    end

    drawLethalLine(m, curHealth, maxHealth)
end

local function pulseMarker(m)
    if m and m.pulse then
        m.pulse:Stop()
        m.pulse:Play()
    end
end

---------------------------------------------------------------------------
-- Portrait Red X (centered on circular portrait)
---------------------------------------------------------------------------

local function makePortraitX(name)
    local window = CreateFrame("Frame", name, UIParent)
    window:SetClipsChildren(true)
    window:SetFrameStrata("HIGH")
    window:Hide()
    local bar = CreateFrame("StatusBar", nil, window)
    bar:SetPoint("RIGHT", window, "RIGHT")
    bar:SetStatusBarTexture(WHITE)
    bar:SetStatusBarColor(0, 0, 0, 0)
    local tex = bar:CreateTexture(nil, "OVERLAY")
    tex:SetPoint("RIGHT", bar:GetStatusBarTexture(), "RIGHT")
    tex:SetTexture(Const.RED_X)
    tex:SetVertexColor(1, 0.15, 0.15, 1)
    return { window = window, bar = bar, tex = tex }
end

local portraitX = {
    target = makePortraitX("XiusItsDeadX_Target"),
    focus = makePortraitX("XiusItsDeadX_Focus"),
    targettarget = makePortraitX("XiusItsDeadX_ToT"),
    previewFocus = makePortraitX("XiusItsDeadX_PreviewFocus"),
}

local function hidePortraitX(unit)
    local px = portraitX[unit]
    if px then
        px.window:Hide()
    end
end

local function raisePortraitX(px, anchor)
    local size = 28
    local okW, w = pcall(anchor.GetWidth, anchor)
    if okW and type(w) == "number" and not isSecret(w) and w > 0 then
        size = max(14, floor(w * 0.62))
    end
    px.window:SetSize(size, size)
    px.bar:SetSize(X_BAR_LENGTH, size)
    px.tex:SetSize(size, size)
    px.tex:SetAlpha(1)
    px.window:SetAlpha(1)
    px.window:ClearAllPoints()
    px.window:SetPoint("CENTER", anchor, "CENTER", 0, 0)

    local parent = anchor
    if type(anchor.GetParent) == "function" then
        parent = anchor:GetParent() or anchor
    end
    -- Prefer the unit-frame root so we draw above portrait artwork.
    if parent and type(parent.GetParent) == "function" then
        local root = parent:GetParent()
        if root and root ~= UIParent then
            parent = root
        end
    end
    px.window:SetParent(parent or UIParent)
    px.window:SetFrameStrata("HIGH")
    local okL, level = pcall((parent or UIParent).GetFrameLevel, parent or UIParent)
    if okL and type(level) == "number" and not isSecret(level) then
        px.window:SetFrameLevel(level + 50)
    else
        px.window:SetFrameLevel(100)
    end
end

local function updatePortraitX(unit, total, cur)
    local px = portraitX[unit]
    if not px then
        return
    end
    if not db or not db.showPortraitX then
        px.window:Hide()
        return
    end

    local anchor
    if previewHosts[unit] and previewHosts[unit].portrait then
        anchor = previewHosts[unit].portrait
    else
        anchor = blizzardPortrait(unit)
    end
    if not anchor then
        px.window:Hide()
        return
    end

    raisePortraitX(px, anchor)

    if (total or 0) <= 0 then
        px.window:Hide()
        return
    end

    local function showLethal(maxV, value)
        px.bar:SetMinMaxValues(0, max(maxV, 0.01))
        px.bar:SetValue(value)
        px.window:Show()
        px.window:SetAlpha(1)
        px.tex:SetAlpha(1)
        if px.window.Raise then
            px.window:Raise()
        end
    end

    if previewState and unit == "previewFocus" then
        showLethal(previewState.health or 1, previewState.total or 0)
        return
    end

    if type(cur) == "number" then
        if total >= cur then
            showLethal(cur, total)
        else
            px.window:Hide()
        end
        return
    end

    -- Secret health: StatusBar compares UnitHealth vs DoT total.
    if UnitExists(unit) then
        showLethal(UnitHealth(unit), total)
    else
        px.window:Hide()
    end
end

---------------------------------------------------------------------------
-- Auto-Skull
---------------------------------------------------------------------------

local function canMark()
    if type(IsInGroup) == "function" then
        local ok, inGroup = pcall(IsInGroup)
        if ok and not isSecret(inGroup) and not inGroup then
            return true
        end
    elseif (not IsInRaid or not IsInRaid()) and (not IsInGroup or not IsInGroup()) then
        return true
    end
    if UnitIsGroupLeader and UnitIsGroupLeader("player") then
        return true
    end
    if UnitIsGroupAssistant and UnitIsGroupAssistant("player") then
        return true
    end
    return false
end

local function applyAutoSkull(unit, lethal)
    if not db or not db.autoSkull then
        return
    end
    if unit ~= "target" and unit ~= "focus" and unit ~= "targettarget" then
        return
    end
    if not UnitExists(unit) or lethal ~= true or not canMark() or not SetRaidTarget then
        return
    end
    local idx
    if GetRaidTargetIndex then
        local ok, v = pcall(GetRaidTargetIndex, unit)
        if ok and type(v) == "number" and not isSecret(v) then
            idx = v
        end
    end
    if idx == Const.SKULL_MARK then
        return
    end
    pcall(SetRaidTarget, unit, Const.SKULL_MARK)
    local key = Engine.unitKey and Engine.unitKey(unit) or unit
    if key then
        markedUnits[key] = true
    end
end

---------------------------------------------------------------------------
-- Pools
---------------------------------------------------------------------------

local markers = {
    target = makeMarker(),
    focus = makeMarker(),
    targettarget = makeMarker(),
    previewPlate = makeMarker(),
    previewFocus = makeMarker(),
}

local platePool = {}
local plateSpare = {}

local function acquirePlate()
    local m = plateSpare[#plateSpare]
    if m then
        plateSpare[#plateSpare] = nil
        return m
    end
    return makeMarker()
end

local function releasePlate(unit)
    local m = platePool[unit]
    if not m then
        return
    end
    hideMarker(m)
    platePool[unit] = nil
    plateSpare[#plateSpare + 1] = m
end

local function findPlateBar(unit)
    if not (C_NamePlate and C_NamePlate.GetNamePlateForUnit) then
        return nil
    end
    local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if not ok or type(plate) ~= "table" then
        return nil
    end
    local uf = plate.UnitFrame
    return uf and (uf.healthBar or uf.HealthBar or (uf.HealthBarsContainer and uf.HealthBarsContainer.healthBar))
end

---------------------------------------------------------------------------
-- Paint
---------------------------------------------------------------------------

local function paintUnit(unit, dt, snap)
    local m = markers[unit]
    if not m then
        return
    end

    if not Fn.UnitEnabled(unit) and unit ~= "previewPlate" and unit ~= "previewFocus" then
        hideMarker(m)
        hidePortraitX(unit)
        lastLethal[unit] = false
        return
    end

    local entries, total, cur, maxH
    if previewState and (unit == "previewPlate" or unit == "previewFocus") then
        total = previewState.total or 0
        cur = previewState.health
        maxH = 100
        entries = previewState.dots
    else
        if not UnitExists(unit) then
            hideMarker(m)
            hidePortraitX(unit)
            lastLethal[unit] = false
            return
        end
        entries, total, cur, maxH = Engine.GetBreakdown(unit)
    end

    local host = previewHosts[unit] and previewHosts[unit].healthBar or blizzardBar(unit)

    if (total or 0) > 0 and host then
        attachMarker(m, host)
        m.unit = unit
        if snap then
            m.shown = 0 -- force snap path inside drawMarker
        end
        drawMarker(m, entries, total, maxH, cur, dt, snap)
        if not snap and Engine.ConsumeNewDot and Engine.ConsumeNewDot(unit) then
            pulseMarker(m)
        end
    else
        hideMarker(m)
    end

    local lethal = false
    if type(cur) == "number" and type(total) == "number" then
        lethal = total >= cur and total > 0
    elseif type(total) == "number" and total > 0 and unit ~= "previewPlate" then
        lethal = nil
    end

    if unit == "previewFocus" then
        updatePortraitX("previewFocus", total, cur)
    elseif unit == "target" or unit == "focus" or unit == "targettarget" then
        updatePortraitX(unit, total, cur)
        applyAutoSkull(unit, lethal == true)
    end

    lastLethal[unit] = lethal
end

local function paintPlate(unit, dt)
    if not Fn.UnitEnabled(unit) then
        releasePlate(unit)
        return
    end
    local entries, total, cur, maxH = Engine.GetBreakdown(unit)
    if (total or 0) <= 0 then
        releasePlate(unit)
        return
    end
    local bar = findPlateBar(unit)
    if not bar then
        return
    end
    local m = platePool[unit]
    if not m then
        m = acquirePlate()
        platePool[unit] = m
    end
    attachMarker(m, bar)
    m.unit = unit
    drawMarker(m, entries, total, maxH, cur, dt)
    if Engine.ConsumeNewDot and Engine.ConsumeNewDot(unit) then
        pulseMarker(m)
    end
end

function UI.Paint(dt)
    if not db then
        return
    end
    if not db.enabled then
        for _, m in pairs(markers) do
            hideMarker(m)
        end
        for unit in pairs(platePool) do
            releasePlate(unit)
        end
        hidePortraitX("target")
        hidePortraitX("focus")
        hidePortraitX("targettarget")
        hidePortraitX("previewFocus")
        return
    end

    paintUnit("target", dt, false)
    paintUnit("focus", dt, false)
    paintUnit("targettarget", dt, false)

    if previewState then
        paintUnit("previewPlate", dt, false)
        paintUnit("previewFocus", dt, false)
    end

    if db.trackNameplates ~= false then
        for unit in pairs(platePool) do
            if not UnitExists(unit) then
                releasePlate(unit)
            end
        end
        for i = 1, Const.MAX_PLATES do
            local unit = "nameplate" .. i
            if UnitExists(unit) then
                paintPlate(unit, dt)
            end
        end
    else
        for unit in pairs(platePool) do
            releasePlate(unit)
        end
    end
end

function UI.HideOverlay(unit)
    if markers[unit] then
        hideMarker(markers[unit])
    end
    hidePortraitX(unit)
    lastLethal[unit] = false
end

-- Immediate overlay refresh for one unit. snap=true resets lerp so lethal
-- Red X / marker appear the same frame as a target switch.
function UI.UpdateUnitOverlay(unit, snap)
    if not db then
        db = State.db
    end
    if not db or not db.enabled then
        UI.HideOverlay(unit)
        return
    end
    if unit == "target" or unit == "focus" or unit == "targettarget"
        or unit == "previewPlate" or unit == "previewFocus" then
        paintUnit(unit, snap and 0.05 or 0, snap and true or false)
        return
    end
    if type(unit) == "string" and match(unit, "^nameplate%d+$") then
        paintPlate(unit, snap and 0.05 or 0)
    end
end

function UI.RefreshAll()
    UI.Paint(0.05)
end

function UI.OnDotsChanged(unit)
    if type(unit) == "string" then
        UI.UpdateUnitOverlay(unit, false)
        return
    end
    UI.Paint(0.05)
end

function UI.OnTargetChanged()
    -- Engine.SyncUnit already snap-painted target/ToT; keep lethal flags honest
    -- if the target was cleared.
    if not UnitExists("target") then
        UI.HideOverlay("target")
    end
    if not UnitExists("targettarget") then
        UI.HideOverlay("targettarget")
    end
end

function UI.OnFocusChanged()
    if not UnitExists("focus") then
        UI.HideOverlay("focus")
    end
end

function UI.OnToTChanged()
    if not UnitExists("targettarget") then
        UI.HideOverlay("targettarget")
    end
end

function UI.OnPlateAdded(unit)
    paintPlate(unit, 0)
end

function UI.OnPlateRemoved(unit)
    releasePlate(unit)
end

function UI.SetPreview(hosts, state)
    wipe(previewHosts)
    if hosts then
        if hosts.previewPlate then
            previewHosts.previewPlate = hosts.previewPlate
        end
        if hosts.previewFocus then
            previewHosts.previewFocus = hosts.previewFocus
        end
    end
    previewState = state
    if state then
        local total = 0
        for i = 1, #(state.dots or {}) do
            total = total + (state.dots[i].damage or 0)
        end
        state.total = total
        Engine.SetPreview({
            dots = state.dots,
            total = total,
            health = state.health,
            maxHealth = 100,
        })
    else
        Engine.SetPreview(nil)
        hideMarker(markers.previewPlate)
        hideMarker(markers.previewFocus)
        hidePortraitX("previewFocus")
    end
    UI.Paint(0)
end

function UI.PulsePreview()
    pulseMarker(markers.previewPlate)
    pulseMarker(markers.previewFocus)
end

function UI.OnLoaded()
    db = State.db
end

function UI.OnLogin()
    db = State.db
    UI.Paint(0)
end

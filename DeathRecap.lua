--[[
    Xius It's Dead — compact Death Recap.
    Scans class defensives and emergency items after combat ends and cooldown
    secrets clear, excluding any defensives cast during the fight.
]]

local _, ns = ...

local type = type
local pairs = pairs
local pcall = pcall
local floor = math.floor
local format = string.format
local CreateFrame = CreateFrame
local GetTime = GetTime
local UnitClass = UnitClass
local UnitIsDeadOrGhost = UnitIsDeadOrGhost
local InCombatLockdown = InCombatLockdown
local C_Timer = C_Timer
local C_Spell = C_Spell
local C_SpellBook = C_SpellBook
local C_Item = C_Item
local C_Container = C_Container

local State = ns.State
local Fn = ns.Fn

ns.DeathRecap = ns.DeathRecap or {}
local Recap = ns.DeathRecap

-- Class survival cooldowns. Unknown or untalented spells are skipped at snapshot time.
local CLASS_DEFENSIVES = {
    WARRIOR = {
        { id = 871, name = "Shield Wall" },
        { id = 12975, name = "Last Stand" },
        { id = 2565, name = "Shield Block" },
        { id = 20230, name = "Retaliation" },
        { id = 5246, name = "Intimidating Shout" },
        { id = 23920, name = "Spell Reflection" },
    },
    PALADIN = {
        { id = 642, name = "Divine Shield" },
        { id = 498, name = "Divine Protection" },
        { id = 1022, name = "Blessing of Protection" },
        { id = 633, name = "Lay on Hands" },
    },
    HUNTER = {
        { id = 5384, name = "Feign Death" },
        { id = 19263, name = "Deterrence" },
    },
    ROGUE = {
        { id = 1856, name = "Vanish" },
        { id = 5277, name = "Evasion" },
        { id = 31224, name = "Cloak of Shadows" },
        { id = 2094, name = "Blind" },
        { id = 2983, name = "Sprint" },
    },
    PRIEST = {
        { id = 17, name = "Power Word: Shield" },
        { id = 19236, name = "Desperate Prayer" },
        { id = 586, name = "Fade" },
        { id = 8122, name = "Psychic Scream" },
        { id = 33206, name = "Pain Suppression" },
    },
    SHAMAN = {
        { id = 16188, name = "Nature's Swiftness" },
        { id = 30823, name = "Shamanistic Rage" },
    },
    MAGE = {
        { id = 45438, name = "Ice Block" },
        { id = 11958, name = "Ice Block" },
        { id = 11426, name = "Ice Barrier" },
        { id = 12472, name = "Cold Snap" },
        { id = 1463, name = "Mana Shield" },
    },
    WARLOCK = {
        { id = 6789, name = "Death Coil" },
        { id = 7812, name = "Sacrifice" },
    },
    DRUID = {
        { id = 22812, name = "Barkskin" },
        { id = 61336, name = "Survival Instincts" },
        { id = 22842, name = "Frenzied Regeneration" },
        { id = 17116, name = "Nature's Swiftness" },
    },
}

local EMERGENCY_ITEMS = {
    { id = 13446, name = "Major Healing Potion" },
    { id = 22829, name = "Super Healing Potion" },
    { id = 3928, name = "Superior Healing Potion" },
    { id = 1710, name = "Greater Healing Potion" },
    { id = 929, name = "Healing Potion" },
    { id = 19013, name = "Major Healthstone" },
    { id = 22105, name = "Master Healthstone" },
    { id = 9421, name = "Major Healthstone" },
    { id = 5510, name = "Greater Healthstone" },
    { id = 5509, name = "Healthstone" },
    { id = 5511, name = "Lesser Healthstone" },
    { id = 5512, name = "Minor Healthstone" },
    { id = 11951, name = "Whipper Root Tuber" },
}

local MAX_ICONS = 12
local MAX_LETHAL_HITS = 5
local RETRY_DELAY = 0.30
local RETRY_MAX_ATTEMPTS = 12

local TRACKED_SPELL_IDS = {}
for _, list in pairs(CLASS_DEFENSIVES) do
    for i = 1, #list do
        TRACKED_SPELL_IDS[list[i].id] = list[i].name
    end
end

local deathSnap
local panel
local eventFrame
local pendingDeathScan = false
local retryToken = 0
local combatUsedSpells = {}
local combatUsedNames = {}

local function IsInCombat()
    if not InCombatLockdown then
        return false
    end
    local ok, locked = pcall(InCombatLockdown)
    if not ok or Fn.IsSecret(locked) then
        return true
    end
    return locked and true or false
end

local function CancelRetry()
    retryToken = retryToken + 1
    pendingDeathScan = false
end

local function ClearCombatUsed()
    combatUsedSpells = {}
    combatUsedNames = {}
end

local function DB()
    return State.db or ns.db
end

local function Enabled()
    local db = DB()
    return db and db.enabled ~= false and db.showDeathRecap ~= false
end

local function SafeNumber(value)
    if Fn.IsSafeNumber and Fn.IsSafeNumber(value) then
        return value
    end
    if Fn.IsSecret(value) or type(value) ~= "number" then
        return nil
    end
    return value
end

local function SpellKnown(spellID)
    if C_SpellBook and C_SpellBook.IsSpellKnown then
        local ok, known = pcall(C_SpellBook.IsSpellKnown, spellID)
        if ok and not Fn.IsSecret(known) then
            return known and true or false
        end
    end
    return false
end

local function SpellIcon(spellID)
    if C_Spell and C_Spell.GetSpellTexture then
        local ok, icon = pcall(C_Spell.GetSpellTexture, spellID)
        if ok and not Fn.IsSecret(icon) and icon then
            return icon
        end
    end
    return "Interface\\Icons\\INV_Misc_QuestionMark"
end

-- Recursive secret-value detector for nested Blizzard tables (C_DeathRecap, etc.)
local function FindSecrets(val, depth)
    if val == nil then
        return false
    end
    if Fn.IsSecret(val) then
        return true
    end
    if type(val) ~= "table" or (depth or 0) > 6 then
        return false
    end
    for k, v in pairs(val) do
        if Fn.IsSecret(k) or FindSecrets(v, (depth or 0) + 1) then
            return true
        end
    end
    return false
end

local function CombatRestrictionActive()
    local ra = _G.C_RestrictedActions
    local E = _G.Enum and _G.Enum.AddOnRestrictionType
    if ra and ra.GetAddOnRestrictionState and E and E.Combat ~= nil then
        local ok, state = pcall(ra.GetAddOnRestrictionState, E.Combat)
        if ok and not Fn.IsSecret(state) and type(state) == "number" and state ~= 0 then
            return true
        end
    end
    return false
end

local function ReadLethalRecap()
    local dr = _G.C_DeathRecap
    if not (dr and dr.GetRecapEvents) then
        return nil, false
    end
    if CombatRestrictionActive() then
        return nil, true
    end
    local okE, events = pcall(dr.GetRecapEvents)
    if not okE then
        return nil, false
    end
    if FindSecrets(events) then
        return nil, true
    end
    if type(events) ~= "table" or #events == 0 then
        return nil, false
    end
    local maxHP = 0
    if dr.GetRecapMaxHealth then
        local okM, m = pcall(dr.GetRecapMaxHealth)
        if okM then
            if Fn.IsSecret(m) then
                return nil, true
            end
            maxHP = SafeNumber(m) or 0
        end
    end
    local hits = {}
    local startIdx = (#events > MAX_LETHAL_HITS) and (#events - MAX_LETHAL_HITS + 1) or 1
    for i = #events, startIdx, -1 do
        ---@type any
        local ev = events[i]
        if type(ev) == "table" then
            local amt = SafeNumber(ev.amount) or 0
            local curHP = SafeNumber(ev.currentHP) or 0
            local overkill = SafeNumber(ev.overkill) or 0
            local sid = SafeNumber(ev.spellId)
            local sName = (type(ev.spellName) == "string" and ev.spellName ~= "" and ev.spellName)
                or (sid and C_Spell and C_Spell.GetSpellName and select(2, pcall(C_Spell.GetSpellName, sid)))
                or (type(ev.event) == "string" and ev.event or "Hit")
            if Fn.IsSecret(sName) or type(sName) ~= "string" then
                sName = "Hit"
            end
            local src = (type(ev.sourceName) == "string" and ev.sourceName ~= "") and ev.sourceName or nil
            local hpPct = (maxHP > 0) and (curHP / maxHP) or 0
            if hpPct < 0 then hpPct = 0 elseif hpPct > 1 then hpPct = 1 end
            hits[#hits + 1] = {
                spell = sName,
                source = src,
                amount = amt,
                overkill = overkill,
                crit = ev.critical and true or false,
                hpPct = hpPct,
                icon = sid and SpellIcon(sid) or "Interface\\Icons\\Ability_MeleeDamage",
            }
        end
    end
    return hits, false
end

local function SpellReady(spellID)
    if not (C_Spell and C_Spell.GetSpellCooldown) then
        return nil, true
    end
    local ok, info = pcall(C_Spell.GetSpellCooldown, spellID)
    if not ok or info == nil then
        return nil, false
    end
    if Fn.IsSecret(info) or type(info) ~= "table" then
        return nil, true
    end
    local startTime = info.startTime
    local duration = info.duration
    local active = info.isActive
    local onGCD = info.isOnGCD
    if not Fn.IsSecret(onGCD) and onGCD == true then
        return true, false
    end
    if not Fn.IsSecret(active) and active == false then
        return true, false
    end
    if Fn.IsSecret(startTime) or Fn.IsSecret(duration) then
        return nil, true
    end
    startTime = SafeNumber(startTime)
    duration = SafeNumber(duration)
    if not startTime or not duration then
        return nil, true
    end
    if startTime == 0 or duration <= 1.5 then
        return true, false
    end
    local remain = startTime + duration - GetTime()
    return remain <= 0.15, false
end

local function ItemCount(itemID)
    if C_Item and C_Item.GetItemCount then
        local ok, count = pcall(C_Item.GetItemCount, itemID)
        if ok then
            return SafeNumber(count) or 0
        end
    end
    return 0
end

local function ItemReady(itemID)
    local startTime, duration
    if C_Item and C_Item.GetItemCooldown then
        local ok, start, dur = pcall(C_Item.GetItemCooldown, itemID)
        if ok then
            startTime, duration = start, dur
        end
    elseif C_Container and C_Container.GetItemCooldown then
        local ok, start, dur = pcall(C_Container.GetItemCooldown, itemID)
        if ok then
            startTime, duration = start, dur
        end
    end
    if Fn.IsSecret(startTime) or Fn.IsSecret(duration) then
        return nil, true
    end
    startTime = SafeNumber(startTime) or 0
    duration = SafeNumber(duration) or 0
    if startTime == 0 or duration <= 1.5 then
        return true, false
    end
    return (startTime + duration - GetTime()) <= 0.15, false
end

local function ItemName(itemID, fallback)
    if C_Item and C_Item.GetItemNameByID then
        local ok, name = pcall(C_Item.GetItemNameByID, itemID)
        if ok and type(name) == "string" and not Fn.IsSecret(name) and name ~= "" then
            return name
        end
    end
    return fallback
end

local function ItemIcon(itemID)
    if C_Item and C_Item.GetItemIconByID then
        local ok, icon = pcall(C_Item.GetItemIconByID, itemID)
        if ok and icon and not Fn.IsSecret(icon) then
            return icon
        end
    end
    return "Interface\\Icons\\INV_Potion_54"
end

function Recap.Snapshot(excludeCombatUsed)
    local ready = {}
    local hidden = false
    local seenName = {}
    local _, classFile = UnitClass("player")
    if Fn.IsSecret(classFile) then
        classFile = nil
    end
    local list = classFile and CLASS_DEFENSIVES[classFile]
    if list then
        for i = 1, #list do
            local spell = list[i]
            if SpellKnown(spell.id) and not seenName[spell.name] then
                if excludeCombatUsed and (combatUsedSpells[spell.id] or combatUsedNames[spell.name]) then
                    seenName[spell.name] = true
                else
                    local isReady, secret = SpellReady(spell.id)
                    if secret then
                        hidden = true
                    elseif isReady then
                        seenName[spell.name] = true
                        ready[#ready + 1] = {
                            name = spell.name,
                            icon = SpellIcon(spell.id),
                            kind = "spell",
                        }
                    else
                        seenName[spell.name] = true
                    end
                end
            end
        end
    end
    for i = 1, #EMERGENCY_ITEMS do
        local item = EMERGENCY_ITEMS[i]
        if ItemCount(item.id) > 0 and not seenName[item.name] then
            local isReady, secret = ItemReady(item.id)
            if secret then
                hidden = true
            elseif isReady then
                seenName[item.name] = true
                ready[#ready + 1] = {
                    name = ItemName(item.id, item.name),
                    icon = ItemIcon(item.id),
                    kind = "item",
                }
            else
                seenName[item.name] = true
            end
        end
    end
    return {
        when = GetTime(),
        hidden = hidden,
        ready = ready,
    }
end

local function PaintBorder(frame)
    local function Edge()
        local tex = frame:CreateTexture(nil, "BORDER")
        tex:SetColorTexture(0.45, 0.36, 0.18, 0.95)
        return tex
    end
    local top, bottom, left, right = Edge(), Edge(), Edge(), Edge()
    top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    top:SetHeight(1)
    bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    bottom:SetHeight(1)
    left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    left:SetWidth(1)
    right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    right:SetWidth(1)
end

local function SavePos()
    local db = DB()
    if not (db and panel) then
        return
    end
    local point, _, _, x, y = panel:GetPoint(1)
    if point and type(x) == "number" and type(y) == "number" then
        db.deathRecapPos = { point = point, x = floor(x + 0.5), y = floor(y + 0.5) }
    end
end

local function EnsurePanel()
    if panel then
        return panel
    end
    panel = CreateFrame("Frame", "XiusItsDeadDeathRecap", _G.UIParent)
    panel:SetSize(320, 118)
    panel:SetFrameStrata("DIALOG")
    panel:SetClampedToScreen(true)
    panel:SetMovable(true)
    panel:EnableMouse(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", function(self)
        if not (InCombatLockdown and InCombatLockdown()) then
            self:StartMoving()
        end
    end)
    panel:SetScript("OnDragStop", function(self)
        if not (InCombatLockdown and InCombatLockdown()) then
            self:StopMovingOrSizing()
            SavePos()
        end
    end)

    local bg = panel:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(panel)
    bg:SetColorTexture(0.06, 0.06, 0.08, 0.94)
    PaintBorder(panel)

    local accent = panel:CreateTexture(nil, "ARTWORK")
    accent:SetPoint("TOPLEFT", panel, "TOPLEFT", 1, -1)
    accent:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -1, -1)
    accent:SetHeight(2)
    accent:SetColorTexture(0.45, 0.36, 0.18, 1)

    local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -10)
    title:SetText("Death Recap")
    title:SetTextColor(1, 0.82, 0, 1)
    panel.title = title

    local close = CreateFrame("Button", nil, panel)
    close:SetSize(18, 18)
    close:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -8, -8)
    local closeText = close:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    closeText:SetPoint("CENTER")
    closeText:SetText("x")
    close:SetScript("OnClick", function()
        panel:Hide()
    end)

    local hitsHeader = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    hitsHeader:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -32)
    hitsHeader:SetText("Lethal Hits")
    hitsHeader:SetTextColor(0.95, 0.42, 0.38, 1)
    hitsHeader:Hide()
    panel.hitsHeader = hitsHeader

    panel.hitRows = {}
    for i = 1, MAX_LETHAL_HITS do
        local row = CreateFrame("Frame", nil, panel)
        row:SetHeight(16)
        local bar = CreateFrame("StatusBar", nil, row)
        bar:SetAllPoints(row)
        bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
        bar:SetMinMaxValues(0, 1)
        bar:SetStatusBarColor(0.20, 0.52, 0.26, 0.45)
        local barBg = bar:CreateTexture(nil, "BACKGROUND")
        barBg:SetAllPoints(bar)
        barBg:SetColorTexture(0.12, 0.08, 0.08, 0.72)
        row.bar = bar

        local ico = row:CreateTexture(nil, "ARTWORK")
        ico:SetSize(14, 14)
        ico:SetPoint("LEFT", row, "LEFT", 2, 0)
        ico:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        row.ico = ico

        local amtFS = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        amtFS:SetPoint("RIGHT", row, "RIGHT", -4, 0)
        amtFS:SetJustifyH("RIGHT")
        amtFS:SetTextColor(1, 0.42, 0.38, 1)
        row.amtFS = amtFS

        local nameFS = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        nameFS:SetPoint("LEFT", ico, "RIGHT", 4, 0)
        nameFS:SetPoint("RIGHT", amtFS, "LEFT", -4, 0)
        nameFS:SetJustifyH("LEFT")
        if nameFS.SetWordWrap then
            nameFS:SetWordWrap(false)
        end
        row.nameFS = nameFS

        row:Hide()
        panel.hitRows[i] = row
    end

    local label = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -32)
    label:SetText("Defensives Ready")
    label:SetTextColor(1, 0.82, 0, 1)
    panel.label = label

    local note = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    note:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -4)
    note:SetPoint("RIGHT", panel, "RIGHT", -12, 0)
    note:SetJustifyH("LEFT")
    panel.note = note

    panel.icons = {}
    for i = 1, MAX_ICONS do
        local btn = CreateFrame("Button", nil, panel)
        btn:SetSize(22, 22)
        local tex = btn:CreateTexture(nil, "ARTWORK")
        tex:SetAllPoints(btn)
        tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        btn.tex = tex
        btn:SetScript("OnEnter", function(self)
            if self.spellName and _G.GameTooltip then
                _G.GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                _G.GameTooltip:SetText(self.spellName, 1, 1, 1)
                _G.GameTooltip:AddLine("Ready when you died", 0.7, 0.7, 0.7)
                _G.GameTooltip:Show()
            end
        end)
        btn:SetScript("OnLeave", function()
            if _G.GameTooltip then
                _G.GameTooltip:Hide()
            end
        end)
        btn:Hide()
        panel.icons[i] = btn
    end
    panel:Hide()
    return panel
end

local function PlacePanel()
    local db = DB()
    local pos = db and db.deathRecapPos
    panel:ClearAllPoints()
    if pos and pos.point then
        panel:SetPoint(pos.point, _G.UIParent, pos.point, pos.x or 0, pos.y or 0)
    else
        panel:SetPoint("CENTER", _G.UIParent, "CENTER", 0, 160)
    end
end

function Recap.Show(snap)
    if not Enabled() then
        return
    end
    snap = snap or deathSnap or Recap.Snapshot(false)
    EnsurePanel()
    PlacePanel()
    local ready = snap.pending and {} or (snap.ready or {})
    local hits = snap.pending and {} or (snap.hits or {})

    local y = -32
    if #hits > 0 then
        panel.hitsHeader:ClearAllPoints()
        panel.hitsHeader:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, y)
        panel.hitsHeader:Show()
        y = y - 16
        for i = 1, MAX_LETHAL_HITS do
            local row = panel.hitRows[i]
            local h = hits[i]
            if h then
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, y)
                row:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -12, y)
                row.bar:SetValue(h.hpPct or 0)
                row.ico:SetTexture(h.icon)
                local labelTxt = h.source and (h.spell .. " (" .. h.source .. ")") or h.spell
                row.nameFS:SetText(labelTxt)
                local amtTxt = format("-%d%s", floor((h.amount or 0) + 0.5), h.crit and "*" or "")
                row.amtFS:SetText(amtTxt)
                row:Show()
                y = y - 18
            else
                row:Hide()
            end
        end
        y = y - 6
    else
        panel.hitsHeader:Hide()
        for i = 1, MAX_LETHAL_HITS do
            panel.hitRows[i]:Hide()
        end
    end

    panel.label:ClearAllPoints()
    panel.label:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, y)

    local note
    if snap.pending then
        note = "Waiting for post-combat recap data..."
    elseif snap.hidden and #ready == 0 then
        note = "Cooldown data remained hidden after death."
    elseif snap.hidden then
        note = format("%d confirmed ready (some cooldowns remained hidden).", #ready)
    elseif #ready == 0 then
        note = "No unused defensives."
    else
        note = format("%d ready when you died. Hover an icon for the name.", #ready)
    end
    panel.note:SetText(note)
    local iconTop = y - 34
    for i = 1, MAX_ICONS do
        local btn = panel.icons[i]
        local entry = ready[i]
        if entry then
            btn.spellName = entry.name
            btn.tex:SetTexture(entry.icon)
            btn:ClearAllPoints()
            btn:SetPoint("TOPLEFT", panel, "TOPLEFT", 12 + ((i - 1) % 10) * 28, iconTop - floor((i - 1) / 10) * 28)
            btn:Show()
        else
            btn.spellName = nil
            btn:Hide()
        end
    end
    local totalH = (-y) + 44
    if #ready > 0 then
        local rows = (#ready > 10) and 2 or 1
        totalH = (-iconTop) + rows * 28 + 12
    end
    panel:SetHeight(totalH)
    panel:Show()
end

local function RunDeathScan(attempt)
    if not Enabled() or not pendingDeathScan then
        CancelRetry()
        return
    end
    if IsInCombat() then
        if attempt == 0 then
            Recap.Show({ when = GetTime(), pending = true, hidden = true, ready = {}, hits = {} })
        end
        return
    end

    local snap = Recap.Snapshot(true)
    local hits, hitsSecret = ReadLethalRecap()
    snap.hits = hits or {}
    if not snap.hidden and not hitsSecret then
        CancelRetry()
        deathSnap = snap
        Recap.Show(snap)
        return
    end

    if attempt < RETRY_MAX_ATTEMPTS and C_Timer and C_Timer.After then
        if attempt == 0 then
            Recap.Show({ when = GetTime(), pending = true, hidden = true, ready = {}, hits = {} })
        end
        local token = retryToken
        C_Timer.After(RETRY_DELAY, function()
            if token ~= retryToken or not pendingDeathScan then
                return
            end
            RunDeathScan(attempt + 1)
        end)
        return
    end

    CancelRetry()
    deathSnap = snap
    Recap.Show(snap)
end

function Recap.OnDeath()
    if not Enabled() then
        return
    end
    CancelRetry()
    pendingDeathScan = true
    if IsInCombat() then
        Recap.Show({ when = GetTime(), pending = true, hidden = true, ready = {} })
        return
    end
    RunDeathScan(0)
end

function Recap.Hide()
    CancelRetry()
    if panel then
        panel:Hide()
    end
end

function Recap.Init()
    if Recap.ready then
        return
    end
    Recap.ready = true
    eventFrame = CreateFrame("Frame")
    pcall(eventFrame.RegisterEvent, eventFrame, "PLAYER_DEAD")
    pcall(eventFrame.RegisterEvent, eventFrame, "PLAYER_ALIVE")
    pcall(eventFrame.RegisterEvent, eventFrame, "PLAYER_UNGHOST")
    pcall(eventFrame.RegisterEvent, eventFrame, "PLAYER_REGEN_DISABLED")
    pcall(eventFrame.RegisterEvent, eventFrame, "PLAYER_REGEN_ENABLED")
    if eventFrame.RegisterUnitEvent then
        pcall(eventFrame.RegisterUnitEvent, eventFrame, "UNIT_SPELLCAST_SUCCEEDED", "player")
    else
        pcall(eventFrame.RegisterEvent, eventFrame, "UNIT_SPELLCAST_SUCCEEDED")
    end
    eventFrame:SetScript("OnEvent", function(_, event, unit, _, spellID)
        if event == "PLAYER_DEAD" then
            Recap.OnDeath()
        elseif event == "PLAYER_REGEN_ENABLED" then
            if pendingDeathScan then
                retryToken = retryToken + 1
                RunDeathScan(0)
            end
        elseif event == "PLAYER_REGEN_DISABLED" then
            CancelRetry()
            ClearCombatUsed()
        elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
            if not Fn.IsSecret(unit) and unit == "player" and not Fn.IsSecret(spellID) then
                local trackedName = spellID and TRACKED_SPELL_IDS[spellID]
                if trackedName then
                    combatUsedSpells[spellID] = true
                    combatUsedNames[trackedName] = true
                end
            end
        elseif event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then
            local dead = false
            if UnitIsDeadOrGhost then
                local ok, value = pcall(UnitIsDeadOrGhost, "player")
                dead = ok and value and not Fn.IsSecret(value)
            end
            if not dead then
                Recap.Hide()
            end
        end
    end)
end

Recap.CLASS_DEFENSIVES = CLASS_DEFENSIVES
Recap.EMERGENCY_ITEMS = EMERGENCY_ITEMS

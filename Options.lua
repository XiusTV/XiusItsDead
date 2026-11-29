--[[
    Xius It's Dead — Options
    Tight XiusCore rows + sub-tabs (General | Preview & Presets).
    Compact Nameplate + Focus preview (portrait on the right, Red X centered).
]]

local addonName, ns = ...

local pairs = pairs
local type = type
local tostring = tostring
local tonumber = tonumber
local pcall = pcall
local floor = math.floor
local max = math.max
local min = math.min
local CreateFrame = CreateFrame
local UIParent = UIParent

local State = ns.State
local Const = ns.Const
local Fn = ns.Fn

ns.Options = ns.Options or {}
local Options = ns.Options

local SUB_TABS = {
    { id = "general", text = "General", width = 90 },
    { id = "preview", text = "Preview & Presets", width = 140 },
}

local preview = {
    health = 55,
    dots = {
        { name = "Corruption", school = 32, damage = 22, spellID = 172 },
        { name = "Immolate", school = 4, damage = 18, spellID = 348 },
    },
}

local previewWidgets = {}
local simulation
local fallbackFrame

local function DB()
    return State.db or ns.db
end

local function SettingsLib()
    return _G.XiusCoreSettingsLib or _G.XiusUISettingsLib
end

local function CoreLoaded()
    if _G.XiusCore and _G.XiusCore.isCore then
        return true
    end
    if SettingsLib() then
        return true
    end
    if C_AddOns and C_AddOns.IsAddOnLoaded then
        local ok, loaded = pcall(C_AddOns.IsAddOnLoaded, "XiusCore")
        if ok and loaded then
            return true
        end
    end
    return false
end

local function Apply()
    if ns.UI and ns.UI.RefreshAll then
        ns.UI.RefreshAll()
    end
    Options.RefreshPreview()
end

local function RefreshPage()
    local Lib = SettingsLib()
    local function Go()
        if Lib and Lib.ShowPage and Lib.page == "ItsDead" and Lib.frame and Lib.frame:IsShown() then
            Lib:ShowPage("ItsDead", true)
        elseif Lib and Lib.RefreshPage then
            Lib:RefreshPage()
        end
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0, Go)
    else
        Go()
    end
end

---------------------------------------------------------------------------
-- Preview
---------------------------------------------------------------------------

local function previewTotal()
    local total = 0
    for i = 1, #preview.dots do
        total = total + (preview.dots[i].damage or 0)
    end
    return total
end

local function syncPreview()
    if not ns.UI or not ns.UI.SetPreview or not previewWidgets.ready then
        return
    end
    ns.UI.SetPreview({
        previewPlate = { healthBar = previewWidgets.plateBar },
        previewFocus = {
            healthBar = previewWidgets.focusBar,
            portrait = previewWidgets.focusPortrait,
        },
    }, {
        health = preview.health,
        dots = preview.dots,
    })
end

function Options.RefreshPreview()
    syncPreview()
    if previewWidgets.status then
        local total = previewTotal()
        if total >= preview.health and total > 0 then
            previewWidgets.status:SetText("|cff66ff66It's Dead|r")
        else
            previewWidgets.status:SetText("|cff888888Survives|r")
        end
    end
    if previewWidgets.plateBar then
        previewWidgets.plateBar:SetMinMaxValues(0, 100)
        previewWidgets.plateBar:SetValue(preview.health)
    end
    if previewWidgets.focusBar then
        previewWidgets.focusBar:SetMinMaxValues(0, 100)
        previewWidgets.focusBar:SetValue(preview.health)
    end
end

local function stopSimulation()
    if simulation then
        simulation:Cancel()
        simulation = nil
    end
end

local function startSimulation()
    stopSimulation()
    preview.health = 90
    preview.dots = {
        { name = "Corruption", school = 32, damage = 28, spellID = 172 },
        { name = "Immolate", school = 4, damage = 20, spellID = 348 },
    }
    Options.RefreshPreview()
    if ns.UI and ns.UI.PulsePreview then
        ns.UI.PulsePreview()
    end
    if not C_Timer or not C_Timer.NewTicker then
        return
    end
    simulation = C_Timer.NewTicker(0.4, function()
        preview.health = max(0, preview.health - 4)
        for i = 1, #preview.dots do
            preview.dots[i].damage = max(0, (preview.dots[i].damage or 0) - 1.2)
        end
        if preview.health < 68 and preview.health > 63 and #preview.dots < 3 then
            preview.dots[3] = { name = "Curse of Agony", school = 32, damage = 24, spellID = 980 }
            if ns.UI and ns.UI.PulsePreview then
                ns.UI.PulsePreview()
            end
        end
        Options.RefreshPreview()
        if preview.health <= 0 or previewTotal() <= 0 then
            stopSimulation()
        end
    end)
end

local function BuildPreviewBlock(parent)
    if previewWidgets.frame and previewWidgets.frame:GetParent() == parent then
        Options.RefreshPreview()
        return previewWidgets.frame
    end

    local frame = CreateFrame("Frame", nil, parent)
    frame:SetHeight(118)

    local status = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    status:SetPoint("TOPRIGHT", -8, -2)
    status:SetTextColor(0.82, 0.82, 0.85)

    -- Nameplate (red enemy bar)
    local plateLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    plateLabel:SetPoint("TOPLEFT", 8, -4)
    plateLabel:SetTextColor(0.7, 0.7, 0.74)
    plateLabel:SetText("Nameplate")

    local plateBar = CreateFrame("StatusBar", nil, frame)
    plateBar:SetSize(280, 12)
    plateBar:SetPoint("TOPLEFT", 78, -6)
    plateBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    plateBar:SetStatusBarColor(0.78, 0.12, 0.12)
    plateBar:SetMinMaxValues(0, 100)
    plateBar:SetValue(preview.health)
    local plateBG = plateBar:CreateTexture(nil, "BACKGROUND")
    plateBG:SetAllPoints()
    plateBG:SetColorTexture(0.08, 0.08, 0.08, 0.95)

    -- Focus: bar left, circular portrait RIGHT (DoesItDie layout)
    local focusLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    focusLabel:SetPoint("TOPLEFT", 8, -34)
    focusLabel:SetTextColor(0.7, 0.7, 0.74)
    focusLabel:SetText("Focus")

    local mockFocus = CreateFrame("Frame", nil, frame)
    mockFocus:SetSize(280, 36)
    mockFocus:SetPoint("TOPLEFT", 78, -28)

    local focusPortrait = mockFocus:CreateTexture(nil, "ARTWORK")
    focusPortrait:SetSize(32, 32)
    focusPortrait:SetPoint("RIGHT", mockFocus, "RIGHT", 0, 0)
    focusPortrait:SetTexture("Interface\\Icons\\Ability_Hunter_Pet_Boar")
    if focusPortrait.AddMaskTexture then
        local mask = mockFocus:CreateMaskTexture()
        mask:SetAllPoints(focusPortrait)
        mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        focusPortrait:AddMaskTexture(mask)
    end

    local focusBar = CreateFrame("StatusBar", nil, mockFocus)
    focusBar:SetSize(236, 12)
    focusBar:SetPoint("RIGHT", focusPortrait, "LEFT", -6, -4)
    focusBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    focusBar:SetStatusBarColor(0.12, 0.82, 0.12)
    focusBar:SetMinMaxValues(0, 100)
    focusBar:SetValue(preview.health)
    local focusBG = focusBar:CreateTexture(nil, "BACKGROUND")
    focusBG:SetAllPoints()
    focusBG:SetColorTexture(0.08, 0.08, 0.08, 0.95)

    local focusName = mockFocus:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    focusName:SetPoint("BOTTOMLEFT", focusBar, "TOPLEFT", 0, 2)
    focusName:SetTextColor(1, 0.82, 0)
    focusName:SetText("Mottled Boar")

    local simBtn = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    simBtn:SetSize(120, 20)
    simBtn:SetPoint("BOTTOMLEFT", 8, 4)
    simBtn:SetText("Simulate Fight")
    simBtn:SetScript("OnClick", startSimulation)

    local testBtn = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    testBtn:SetSize(90, 20)
    testBtn:SetPoint("LEFT", simBtn, "RIGHT", 6, 0)
    testBtn:SetText("Test DoT")
    testBtn:SetScript("OnClick", function()
        local schools = { 32, 4, 16, 8, 2 }
        local names = { "Corruption", "Immolate", "Frostbolt", "Serpent Sting", "Holy Fire" }
        local n = #preview.dots + 1
        if n > 5 then
            preview.dots[1].damage = min(80, (preview.dots[1].damage or 0) + 15)
        else
            local idx = ((n - 1) % #schools) + 1
            preview.dots[n] = {
                name = names[idx],
                school = schools[idx],
                damage = 16 + n * 2,
                spellID = n,
            }
        end
        Options.RefreshPreview()
        if ns.UI and ns.UI.PulsePreview then
            ns.UI.PulsePreview()
        end
    end)

    previewWidgets.frame = frame
    previewWidgets.plateBar = plateBar
    previewWidgets.focusBar = focusBar
    previewWidgets.focusPortrait = focusPortrait
    previewWidgets.status = status
    previewWidgets.ready = true
    Options.RefreshPreview()
    return frame
end

local function AddPreviewRow(api, host)
    local holder = CreateFrame("Frame", nil, host)
    holder:SetHeight(122)
    local block = BuildPreviewBlock(holder)
    block:SetParent(holder)
    block:ClearAllPoints()
    block:SetAllPoints(holder)
    if api.rows then
        holder.rowHeight = 122
        holder.subTab = api.currentSubTab
        holder.subTabTitle = api.currentSubTabTitle
        holder.searchText = "live preview nameplate focus"
        holder:SetPoint("TOPLEFT", host, "TOPLEFT", 0, api.y or 0)
        holder:SetPoint("RIGHT", host, "RIGHT", 0, 0)
        api.rows[#api.rows + 1] = holder
        api.y = (api.y or 0) - 122
    end
end

---------------------------------------------------------------------------
-- Tabs
---------------------------------------------------------------------------

local function BuildGeneral(api, db)
    api:AddSection("Enable")
    api:AddCheckbox("Enable Xius It's Dead", function()
        return db.enabled ~= false
    end, function(value)
        db.enabled = value and true or false
        Apply()
    end, "Master switch for all overlays.")

    api:AddSection("Tracked Units")
    api:AddCheckbox("Target", function()
        return db.trackTarget ~= false
    end, function(value)
        db.trackTarget = value and true or false
        Apply()
    end, "DoT segments and lethal line on your current target.")
    api:AddCheckbox("Focus", function()
        return db.trackFocus ~= false
    end, function(value)
        db.trackFocus = value and true or false
        Apply()
    end, "Track the focus frame (e.g. a tank's target).")
    api:AddCheckbox("Target of Target", function()
        return db.trackToT ~= false
    end, function(value)
        db.trackToT = value and true or false
        Apply()
    end, "Track targettarget (ToT).")
    api:AddCheckbox("Nameplates", function()
        return db.trackNameplates ~= false
    end, function(value)
        db.trackNameplates = value and true or false
        Apply()
    end, "Striped DoT segments on enemy nameplates.")

    api:AddSection("Reset")
    api:AddButtonRow("Restore defaults", "Reset All", function()
        Fn.ResetAll()
        RefreshPage()
        Apply()
    end, "Restores Classic preset and enables all unit toggles.")
end

local function BuildPreviewTab(api, db, host)
    api:AddSection("Presets")
    api:AddButtonGroup({
        {
            text = "Minimal",
            width = 100,
            onClick = function()
                Fn.ApplyPreset("minimal")
                RefreshPage()
            end,
        },
        {
            text = "Classic",
            width = 100,
            onClick = function()
                Fn.ApplyPreset("classic")
                RefreshPage()
            end,
        },
        {
            text = "Ultimate",
            width = 100,
            onClick = function()
                Fn.ApplyPreset("ultimate")
                RefreshPage()
            end,
        },
    })
    api:AddNote(function()
        local preset = Fn.FindById(Const.PRESETS, db.preset or "classic")
        return "Active: |cffffd100" .. (preset and preset.label or "Classic") .. "|r — " .. (preset and preset.tip or "")
    end)

    api:AddSection("Live Preview")
    AddPreviewRow(api, host)
end

---------------------------------------------------------------------------
-- Registration
---------------------------------------------------------------------------

function Options.Setup()
    if Options.ready then
        return
    end
    local Lib = SettingsLib()
    if not Lib or not Lib.RegisterModule then
        return
    end
    Lib:RegisterModule({
        id = "ItsDead",
        title = "Xius It's Dead",
        menuTitle = "It's Dead",
        group = "HUD & Combat",
        order = 35,
        hidePageTitle = true,
        activeSubTab = "general",
        subTabs = SUB_TABS,
        defaults = Const.DEFAULTS,
        getDB = function()
            return DB()
        end,
        onResetDefaults = function()
            Fn.ResetAll()
            Apply()
        end,
        buildContent = function(host, api, spec, subTab)
            local db = DB()
            if not db then
                api:AddNote("Xius It's Dead is still loading.")
                return
            end
            local tab = subTab or (spec and spec.activeSubTab) or "general"
            if tab == "preview" then
                BuildPreviewTab(api, db, host)
            else
                BuildGeneral(api, db)
            end
        end,
    })
    Options.ready = true
end

local function EnsureFallback()
    if fallbackFrame then
        return fallbackFrame
    end
    local f = CreateFrame("Frame", "XiusItsDeadFallbackOptions", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetSize(380, 220)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:Hide()
    if f.SetBackdrop then
        f:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 14,
            insets = { left = 4, right = 4, top = 4, bottom = 4 },
        })
        f:SetBackdropColor(0.07, 0.06, 0.06, 0.92)
        f:SetBackdropBorderColor(1, 209 / 255, 0, 1)
    end
    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -14)
    title:SetTextColor(1, 209 / 255, 0)
    title:SetText("Xius It's Dead")
    local note = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    note:SetPoint("TOP", 0, -44)
    note:SetText("Enable XiusCore for full settings.")
    local y = -90
    local function presetBtn(label, id, x)
        local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        b:SetSize(100, 22)
        b:SetPoint("TOPLEFT", x, y)
        b:SetText(label)
        b:SetScript("OnClick", function()
            Fn.ApplyPreset(id)
        end)
    end
    presetBtn("Minimal", "minimal", 30)
    presetBtn("Classic", "classic", 140)
    presetBtn("Ultimate", "ultimate", 250)
    local close = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    close:SetSize(80, 22)
    close:SetPoint("BOTTOM", 0, 16)
    close:SetText("Close")
    close:SetScript("OnClick", function()
        f:Hide()
    end)
    if UISpecialFrames then
        UISpecialFrames[#UISpecialFrames + 1] = "XiusItsDeadFallbackOptions"
    end
    fallbackFrame = f
    return f
end

function Options.Open(subTab)
    if CoreLoaded() then
        if not Options.ready then
            Options.Setup()
        end
        local Lib = SettingsLib()
        if Lib and Lib.OpenModule then
            Lib:OpenModule("ItsDead", subTab)
            return
        end
    end
    EnsureFallback():Show()
end

function Options.OnLoaded()
    if CoreLoaded() then
        Options.Setup()
    end
end

local waiter = CreateFrame("Frame")
waiter:RegisterEvent("ADDON_LOADED")
waiter:SetScript("OnEvent", function(_, _, name)
    if name == "XiusCore" or name == addonName then
        if CoreLoaded() then
            Options.Setup()
        end
    end
end)

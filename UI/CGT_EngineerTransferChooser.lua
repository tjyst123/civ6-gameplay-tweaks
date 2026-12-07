-- ===========================================================================
-- CGT_EngineerTransferChooser.lua
-- UI Context Script:
--   Slide-out panel mirroring TradeOriginChooser that relocates a Military
--   Engineer standing in an owned City Center to another owned City Center.
-- ===========================================================================
include("InstanceManager")
include("SupportFunctions")

local RELOAD_CACHE_ID = "CGT_EngineerTransferChooser"
local ENGINEER_TYPE = "UNIT_MILITARY_ENGINEER"

local m_CityIM = InstanceManager:new("CityInstance", "Root", Controls.CityStack)

local m_OriginCity = nil
local m_DestCity = nil
local m_RenderedCities = {}

local function IsMilitaryEngineer(pUnit)
    if pUnit == nil then
        return false
    end
    local unitInfo = GameInfo.Units[pUnit:GetType()]
    return unitInfo ~= nil and unitInfo.UnitType == ENGINEER_TYPE
end

local function GetUnitsAtPlot(pPlot)
    if pPlot == nil then
        return {}
    end
    if Units ~= nil and Units.GetUnitsInPlot ~= nil then
        return Units.GetUnitsInPlot(pPlot) or {}
    end
    if Map.GetUnitsAt ~= nil then
        return Map.GetUnitsAt(pPlot:GetX(), pPlot:GetY()) or {}
    end
    return {}
end

local function HasBlockingSupportUnit(pPlot, playerID, excludeUnitID)
    for _, otherUnit in ipairs(GetUnitsAtPlot(pPlot)) do
        if otherUnit ~= nil and not (otherUnit:GetOwner() == playerID and otherUnit:GetID() == excludeUnitID) then
            local uInfo = GameInfo.Units[otherUnit:GetType()]
            if uInfo ~= nil and uInfo.FormationClass == "FORMATION_CLASS_SUPPORT" then
                return true
            end
        end
    end
    return false
end

local function RefreshHeader()
    if m_DestCity ~= nil then
        Controls.BannerBase:SetHide(false)
        Controls.ConfirmTransferButton:SetHide(false)
        Controls.StatusMessage:SetHide(true)
        Controls.CityName:SetText(Locale.ToUpper(m_DestCity:GetName()))

        local backColor, frontColor = UI.GetPlayerColors(m_DestCity:GetOwner())
        Controls.BannerBase:SetColor(backColor)
        Controls.BannerDarker:SetColor(UI.DarkenLightenColor(backColor, -85, 238))
        Controls.BannerLighter:SetColor(UI.DarkenLightenColor(backColor, 90, 255))
        Controls.CityName:SetColor(frontColor)

        local playerConfig = PlayerConfigurations[m_DestCity:GetOwner()]
        if playerConfig ~= nil then
            local iconString = "ICON_" .. playerConfig:GetCivilizationTypeName()
            local texX, texY, texSheet = IconManager:FindIconAtlas(iconString, 22)
            if texSheet ~= nil then
                Controls.OriginCivIcon:SetTexture(texX, texY, texSheet)
            end
            Controls.OriginCivIcon:LocalizeAndSetToolTip(playerConfig:GetCivilizationDescription())
            Controls.OriginCivIcon:SetColor(frontColor)
        end
    else
        Controls.BannerBase:SetHide(true)
        Controls.ConfirmTransferButton:SetHide(true)
        Controls.StatusMessage:SetHide(false)
        Controls.StatusMessage:SetText(Locale.Lookup("LOC_CGT_TRANSFER_SELECT_PROMPT"))
    end
end

function Close()
    if not ContextPtr:IsHidden() then
        ContextPtr:SetHide(true)
    end
    m_OriginCity = nil
    m_DestCity = nil
    m_RenderedCities = {}
    m_CityIM:ResetInstances()
end

local function UpdateCitySelectionVisuals()
    for _, row in ipairs(m_RenderedCities) do
        local isSelected = (m_DestCity ~= nil and m_DestCity:GetID() == row.city:GetID())
        row.inst.CityButton:SetSelected(isSelected)
        row.inst.SelectorBrace:SetHide(not isSelected)
    end
end

local function Refresh()
    local localPlayerID = Game.GetLocalPlayer()
    local selectedUnit = UI.GetHeadSelectedUnit()
    if localPlayerID == nil or localPlayerID < 0 or selectedUnit == nil or selectedUnit:GetOwner() ~= localPlayerID or not IsMilitaryEngineer(selectedUnit) then
        Close()
        return
    end

    m_OriginCity = Cities.GetCityInPlot(selectedUnit:GetX(), selectedUnit:GetY())
    if m_OriginCity == nil or m_OriginCity:GetOwner() ~= localPlayerID then
        Close()
        return
    end

    RefreshHeader()
    m_RenderedCities = {}
    m_CityIM:ResetInstances()

    local localPlayer = Players[localPlayerID]
    local playerCities = localPlayer and localPlayer:GetCities() or nil
    if playerCities == nil then
        Close()
        return
    end

    local cityList = {}
    for _, city in playerCities:Members() do
        if city ~= nil and city:GetID() ~= m_OriginCity:GetID() then
            table.insert(cityList, city)
        end
    end

    table.sort(cityList, function(a, b)
        return Locale.Lookup(a:GetName()):upper() < Locale.Lookup(b:GetName()):upper()
    end)

    for _, city in ipairs(cityList) do
        local cityPlot = Map.GetPlot(city:GetX(), city:GetY())
        local isOccupied = HasBlockingSupportUnit(cityPlot, localPlayerID, selectedUnit:GetID())
        local inst = m_CityIM:GetInstance()
        local isSelected = (m_DestCity ~= nil and m_DestCity:GetID() == city:GetID())

        inst.CityButton:SetHide(false)
        inst.CityButton:SetText(Locale.ToUpper(city:GetName()))
        inst.CityButton:SetDisabled(isOccupied)
        inst.CityButton:SetAlpha(isOccupied and 0.4 or 1.0)
        inst.CityButton:SetSelected(isSelected)
        inst.SelectorBrace:SetHide(not isSelected)

        if isOccupied then
            inst.CityButton:SetToolTipString(Locale.Lookup("LOC_CGT_TRANSFER_CITY_OCCUPIED"))
        else
            inst.CityButton:SetToolTipString("")
        end

        table.insert(m_RenderedCities, { city = city, inst = inst })

        inst.CityButton:RegisterCallback(Mouse.eLClick, function()
            if isOccupied then
                return
            end
            m_DestCity = city
            UpdateCitySelectionVisuals()
            RefreshHeader()
            UI.LookAtPlot(city:GetX(), city:GetY())
        end)
    end

    Controls.CityStack:CalculateSize()
    Controls.CityStack:ReprocessAnchoring()
    Controls.CityScrollPanel:CalculateInternalSize()
end

function Open()
    m_DestCity = nil
    ContextPtr:SetHide(false)
    Controls.SlideAnim:SetToBeginning()
    Controls.SlideAnim:Play()
    Refresh()
end

local function OnConfirmTransferClicked()
    if m_DestCity == nil or m_OriginCity == nil or m_DestCity:GetID() == m_OriginCity:GetID() then
        return
    end
    local localPlayerID = Game.GetLocalPlayer()
    local selectedUnit = UI.GetHeadSelectedUnit()
    if localPlayerID == nil or localPlayerID < 0 or selectedUnit == nil or selectedUnit:GetOwner() ~= localPlayerID then
        Close()
        return
    end

    local kParameters = {}
    kParameters.OnStart = "CGT_TransferEngineerToCity"
    kParameters.UnitID = selectedUnit:GetID()
    kParameters.DestCityID = m_DestCity:GetID()

    UI.RequestPlayerOperation(localPlayerID, PlayerOperations.EXECUTE_SCRIPT, kParameters)
    UI.PlaySound("Unit_Relocate")
    Close()
    LuaEvents.CGT_RefreshEngineerPanel()
end

local function OnUnitSelectionChanged(playerID, unitID, hexI, hexJ, hexK, bSelected, bEditable)
    if not ContextPtr:IsHidden() then
        Close()
    end
end

local function OnCitySelectionChanged(owner, ID, i, j, k, bSelected, bEditable)
    if not ContextPtr:IsHidden() then
        Close()
    end
end

local function OnInterfaceModeChanged(oldMode, newMode)
    if not ContextPtr:IsHidden() then
        Close()
    end
end

local function OnLocalPlayerTurnEnd()
    if not ContextPtr:IsHidden() then
        Close()
    end
end

local function KeyUpHandler(key)
    if key == Keys.VK_RETURN and m_DestCity ~= nil then
        OnConfirmTransferClicked()
        return true
    end
    if key == Keys.VK_ESCAPE then
        Close()
        return true
    end
    return false
end

local function OnInputHandler(pInputStruct)
    if ContextPtr:IsHidden() then
        return false
    end
    local uiMsg = pInputStruct:GetMessageType()
    if uiMsg == KeyEvents.KeyUp then
        if KeyUpHandler(pInputStruct:GetKey()) then
            return true
        end
    end
    return false
end

local function OnInit(isReload)
    if isReload then
        LuaEvents.GameDebug_GetValues(RELOAD_CACHE_ID)
    end
end

local function OnShutdown()
    LuaEvents.GameDebug_AddValue(RELOAD_CACHE_ID, "isVisible", not ContextPtr:IsHidden())
end

local function OnGameDebugReturn(context, contextTable)
    if context == RELOAD_CACHE_ID and contextTable ~= nil and contextTable["isVisible"] then
        Open()
    end
end

local function Initialize()
    ContextPtr:SetHide(true)
    ContextPtr:SetInputHandler(OnInputHandler, true)

    ContextPtr:SetInitHandler(OnInit)
    ContextPtr:SetShutdown(OnShutdown)
    LuaEvents.GameDebug_Return.Add(OnGameDebugReturn)

    Controls.CloseButton:RegisterCallback(Mouse.eLClick, Close)
    Controls.CloseButton:RegisterCallback(Mouse.eMouseEnter, function() UI.PlaySound("Main_Menu_Mouse_Over") end)

    Controls.ConfirmTransferButton:RegisterCallback(Mouse.eLClick, OnConfirmTransferClicked)
    Controls.ConfirmTransferButton:RegisterCallback(Mouse.eMouseEnter, function() UI.PlaySound("Main_Menu_Mouse_Over") end)

    LuaEvents.CGT_OpenTransferChooser.Add(Open)
    LuaEvents.CGT_CloseTransferChooser.Add(Close)

    Events.UnitSelectionChanged.Add(OnUnitSelectionChanged)
    Events.CitySelectionChanged.Add(OnCitySelectionChanged)
    Events.InterfaceModeChanged.Add(OnInterfaceModeChanged)
    Events.LocalPlayerTurnEnd.Add(OnLocalPlayerTurnEnd)
end

Initialize()

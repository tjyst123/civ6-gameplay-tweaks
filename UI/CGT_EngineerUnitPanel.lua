-- ===========================================================================
-- CGT_EngineerUnitPanel.lua
-- UI Context Script:
--   Injects two native-styled action buttons into /InGame/UnitPanel/StandardActionsStack
--   for Military Engineers without replacing UnitPanel.lua / UnitPanel.xml (BBG-safe):
--     1. Auto-Build Railroad (reuses ICON_UNITOPERATION_MAKE_TRADE_ROUTE)
--     2. Transfer to Another City (reuses ICON_UNITOPERATION_TELEPORT_TO_CITY)
-- ===========================================================================

local ENGINEER_TYPE = "UNIT_MILITARY_ENGINEER"
local MIN_UNIT_PANEL_WIDTH = 340
local RESIZE_UNIT_PANEL_PADDING = 18

local RAILROAD_XP2_INFO = GameInfo.Routes_XP2 and GameInfo.Routes_XP2["ROUTE_RAILROAD"] or nil
local RAILROAD_PREREQ_TECH_TYPE = RAILROAD_XP2_INFO and RAILROAD_XP2_INFO.PrereqTech or "TECH_STEAM_POWER"
local RAILROAD_PREREQ_TECH_INFO = RAILROAD_PREREQ_TECH_TYPE and GameInfo.Technologies[RAILROAD_PREREQ_TECH_TYPE] or nil
local RAILROAD_PREREQ_TECH_INDEX = RAILROAD_PREREQ_TECH_INFO and RAILROAD_PREREQ_TECH_INFO.Index or nil

local CARTOGRAPHY_INFO = GameInfo.Technologies["TECH_CARTOGRAPHY"]
local TECH_CARTOGRAPHY_INDEX = CARTOGRAPHY_INFO and CARTOGRAPHY_INFO.Index or nil
local SHIPBUILDING_INFO = GameInfo.Technologies["TECH_SHIPBUILDING"]
local TECH_SHIPBUILDING_INDEX = SHIPBUILDING_INFO and SHIPBUILDING_INFO.Index or nil

local m_AttachedToUnitPanel = false
local m_AutoMode = "NONE" -- "OPEN_CHOOSER" | "CANCEL" | "NONE"
local m_PendingRefreshPulses = 0

local function IsMilitaryEngineer(pUnit)
    if pUnit == nil then
        return false
    end
    local unitInfo = GameInfo.Units[pUnit:GetType()]
    return unitInfo ~= nil and unitInfo.UnitType == ENGINEER_TYPE
end

local function PlayerHasRailroadTech(pPlayer)
    if pPlayer == nil then
        return false
    end
    if RAILROAD_PREREQ_TECH_INDEX == nil then
        return true
    end
    local pTechs = pPlayer:GetTechs()
    return pTechs ~= nil and pTechs:HasTech(RAILROAD_PREREQ_TECH_INDEX)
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

local function CanEnterWaterPlot(pPlayer, pPlot)
    if pPlot == nil or not pPlot:IsWater() then
        return true
    end
    local pTechs = pPlayer and pPlayer:GetTechs() or nil
    if pTechs == nil then
        return false
    end

    local terrainInfo = GameInfo.Terrains[pPlot:GetTerrainType()]
    if terrainInfo ~= nil and terrainInfo.TerrainType == "TERRAIN_OCEAN" then
        if TECH_CARTOGRAPHY_INDEX ~= nil then
            return pTechs:HasTech(TECH_CARTOGRAPHY_INDEX)
        end
        return true
    end

    if TECH_SHIPBUILDING_INDEX ~= nil then
        return pTechs:HasTech(TECH_SHIPBUILDING_INDEX)
    end
    return true
end

local function IsPathTraversableByEngineer(localPlayer, pathPlots)
    if localPlayer == nil or pathPlots == nil or #pathPlots < 2 then
        return false
    end
    local localPlayerID = localPlayer:GetID()
    local count = #pathPlots
    for i = 2, count do
        local pPlot = Map.GetPlotByIndex(pathPlots[i])
        if pPlot == nil then
            return false
        end
        if i < count and pPlot:IsCity() and pPlot:GetOwner() ~= localPlayerID then
            return false
        end
        if pPlot:IsWater() and not CanEnterWaterPlot(localPlayer, pPlot) then
            return false
        end
    end
    return true
end

local function CanReachAnyCityViaTradePath(localPlayer, originCity)
    local tradeManager = Game.GetTradeManager()
    if tradeManager == nil or localPlayer == nil or originCity == nil then
        return false
    end

    local localPlayerID = localPlayer:GetID()
    local originOwner = originCity:GetOwner()
    local originCityID = originCity:GetID()
    local pDiplomacy = localPlayer:GetDiplomacy()
    local pVis = PlayersVisibility[localPlayerID]

    -- Check owned cities first (common case)
    local ownCities = localPlayer:GetCities()
    if ownCities ~= nil then
        for _, city in ownCities:Members() do
            if city ~= nil and city:GetID() ~= originCityID then
                local pathPlots = tradeManager:GetTradeRoutePath(originOwner, originCityID, originOwner, city:GetID())
                if IsPathTraversableByEngineer(localPlayer, pathPlots) then
                    return true
                end
            end
        end
    end

    -- Check friendly/open-border foreign & city-state cities
    for _, player in ipairs(Game.GetPlayers()) do
        local otherID = player:GetID()
        if otherID ~= originOwner and player:IsAlive() and not player:IsBarbarian() then
            local canEnter = false
            if pDiplomacy == nil or not pDiplomacy:IsAtWarWith(otherID) then
                if player:IsMajor() then
                    canEnter = pDiplomacy ~= nil and pDiplomacy:HasOpenBordersFrom(otherID)
                else
                    local pInfluence = player:GetInfluence()
                    canEnter = (pInfluence ~= nil and pInfluence:GetSuzerain() == originOwner)
                        or (pDiplomacy ~= nil and pDiplomacy:HasOpenBordersFrom(otherID))
                end
            end
            if canEnter then
                local cities = player:GetCities()
                if cities ~= nil then
                    for _, city in cities:Members() do
                        if city ~= nil and (pVis == nil or pVis:IsRevealed(city:GetX(), city:GetY())) then
                            local pathPlots = tradeManager:GetTradeRoutePath(originOwner, originCityID, otherID, city:GetID())
                            if IsPathTraversableByEngineer(localPlayer, pathPlots) then
                                return true
                            end
                        end
                    end
                end
            end
        end
    end

    return false
end

local function HasAvailableTransferCity(localPlayer, originCity, excludeUnitID)
    if localPlayer == nil or originCity == nil then
        return false
    end
    local ownCities = localPlayer:GetCities()
    if ownCities == nil then
        return false
    end
    local originID = originCity:GetID()
    local playerID = localPlayer:GetID()
    for _, city in ownCities:Members() do
        if city ~= nil and city:GetID() ~= originID then
            local pPlot = Map.GetPlot(city:GetX(), city:GetY())
            if pPlot ~= nil and not HasBlockingSupportUnit(pPlot, playerID, excludeUnitID) then
                return true
            end
        end
    end
    return false
end

local function ParseRemainingPathCount(pUnit)
    local csv = pUnit:GetProperty("CGT_RR_PathCSV")
    if type(csv) ~= "string" or csv == "" then
        return 0
    end
    local total = 0
    for _ in string.gmatch(csv, "([^,]+)") do
        total = total + 1
    end
    local curIdx = tonumber(pUnit:GetProperty("CGT_RR_Index")) or 1
    return math.max(0, total - curIdx)
end

local function ResizeUnitPanel()
    local stdStack = ContextPtr:LookUpControl("/InGame/UnitPanel/StandardActionsStack")
    if stdStack ~= nil then
        stdStack:CalculateSize()
        stdStack:ReprocessAnchoring()
    end

    local actionsStack = ContextPtr:LookUpControl("/InGame/UnitPanel/ActionsStack")
    local baseContainer = ContextPtr:LookUpControl("/InGame/UnitPanel/UnitPanelBaseContainer")
    if actionsStack ~= nil and baseContainer ~= nil then
        actionsStack:CalculateSize()
        if actionsStack:GetSizeX() > MIN_UNIT_PANEL_WIDTH then
            baseContainer:SetSizeX(actionsStack:GetSizeX() + RESIZE_UNIT_PANEL_PADDING)
        else
            baseContainer:SetSizeX(MIN_UNIT_PANEL_WIDTH)
        end
    end

    local statStack = ContextPtr:LookUpControl("/InGame/UnitPanel/SubjectStatStack")
    local statContainer = ContextPtr:LookUpControl("/InGame/UnitPanel/SubjectStatContainer")
    if statStack ~= nil then
        statStack:CalculateSize()
        statStack:ReprocessAnchoring()
    end
    if statContainer ~= nil then
        statContainer:ReprocessAnchoring()
    end
end

local function EnsureAttachedToUnitPanel()
    if m_AttachedToUnitPanel then
        return true
    end

    local stdStack = ContextPtr:LookUpControl("/InGame/UnitPanel/StandardActionsStack")
    if stdStack == nil then
        return false
    end

    Controls.AutoRailroadButton:ChangeParent(stdStack)
    Controls.TransferCityButton:ChangeParent(stdStack)

    Controls.AutoRailroadIcon:SetIcon("ICON_UNITOPERATION_MAKE_TRADE_ROUTE")
    Controls.TransferCityIcon:SetIcon("ICON_UNITOPERATION_TELEPORT_TO_CITY")

    m_AttachedToUnitPanel = true
    return true
end

local function HideEngineerButtons()
    if not m_AttachedToUnitPanel then
        return
    end
    local changed = (not Controls.AutoRailroadButton:IsHidden()) or (not Controls.TransferCityButton:IsHidden())
    Controls.AutoRailroadButton:SetHide(true)
    Controls.TransferCityButton:SetHide(true)
    m_AutoMode = "NONE"
    if changed then
        ResizeUnitPanel()
    end
end

local function RefreshButtons()
    if not EnsureAttachedToUnitPanel() then
        return
    end

    local localPlayerID = Game.GetLocalPlayer()
    local selectedUnit = UI.GetHeadSelectedUnit()
    if localPlayerID == nil or localPlayerID < 0 or selectedUnit == nil or selectedUnit:GetOwner() ~= localPlayerID then
        HideEngineerButtons()
        return
    end

    if not IsMilitaryEngineer(selectedUnit) then
        HideEngineerButtons()
        return
    end

    local localPlayer = Players[localPlayerID]
    if localPlayer == nil then
        HideEngineerButtons()
        return
    end

    local originCity = Cities.GetCityInPlot(selectedUnit:GetX(), selectedUnit:GetY())
    local inOwnedCity = (originCity ~= nil and originCity:GetOwner() == localPlayerID)
    local hasMoves = (selectedUnit:GetMovesRemaining() > 0)
    local isAutoActive = (selectedUnit:GetProperty("CGT_RR_Active") == 1)

    -- 1. Auto-Build Railroad Button
    Controls.AutoRailroadButton:SetHide(false)
    if isAutoActive then
        m_AutoMode = "CANCEL"
        local destName = selectedUnit:GetProperty("CGT_RR_DestName") or ""
        local remTiles = ParseRemainingPathCount(selectedUnit)
        Controls.AutoRailroadButton:SetDisabled(false)
        Controls.AutoRailroadButton:SetAlpha(1.0)
        Controls.AutoRailroadButton:SetToolTipString(
            Locale.Lookup("LOC_CGT_ACTION_AUTO_RAILROAD_NAME") .. "[NEWLINE][NEWLINE]" ..
            Locale.Lookup("LOC_CGT_ACTION_AUTO_RAILROAD_ACTIVE_DESC", destName, remTiles)
        )
    else
        local hasTech = PlayerHasRailroadTech(localPlayer)
        local hasReachable = inOwnedCity and hasTech and CanReachAnyCityViaTradePath(localPlayer, originCity)
        local canEnable = hasTech and inOwnedCity and hasMoves and hasReachable

        m_AutoMode = canEnable and "OPEN_CHOOSER" or "NONE"
        Controls.AutoRailroadButton:SetDisabled(not canEnable)
        Controls.AutoRailroadButton:SetAlpha(canEnable and 1.0 or 0.4)

        local tooltip = Locale.Lookup("LOC_CGT_ACTION_AUTO_RAILROAD_NAME") .. "[NEWLINE][NEWLINE]" ..
                        Locale.Lookup("LOC_CGT_ACTION_AUTO_RAILROAD_DESC")
        if not canEnable then
            local reasons = {}
            if not hasTech then
                local techName = RAILROAD_PREREQ_TECH_INFO and Locale.Lookup(RAILROAD_PREREQ_TECH_INFO.Name) or RAILROAD_PREREQ_TECH_TYPE
                table.insert(reasons, "[COLOR_RED]" .. Locale.Lookup("LOC_CGT_ACTION_AUTO_RAILROAD_NEED_TECH", techName) .. "[ENDCOLOR]")
            end
            if not inOwnedCity then
                table.insert(reasons, "[COLOR_RED]" .. Locale.Lookup("LOC_CGT_ACTION_NEED_CITY") .. "[ENDCOLOR]")
            end
            if not hasMoves then
                table.insert(reasons, "[COLOR_RED]" .. Locale.Lookup("LOC_CGT_ACTION_NEED_MOVES") .. "[ENDCOLOR]")
            end
            if inOwnedCity and hasTech and not hasReachable then
                table.insert(reasons, "[COLOR_RED]" .. Locale.Lookup("LOC_CGT_ACTION_NO_RAILROAD_DEST") .. "[ENDCOLOR]")
            end
            tooltip = tooltip .. "[NEWLINE][NEWLINE]" .. table.concat(reasons, "[NEWLINE]")
        end
        Controls.AutoRailroadButton:SetToolTipString(tooltip)
    end

    -- 2. Transfer to Another City Button
    Controls.TransferCityButton:SetHide(false)
    local hasDestCity = inOwnedCity and HasAvailableTransferCity(localPlayer, originCity, selectedUnit:GetID())
    local canTransfer = inOwnedCity and hasMoves and hasDestCity
    Controls.TransferCityButton:SetDisabled(not canTransfer)
    Controls.TransferCityButton:SetAlpha(canTransfer and 1.0 or 0.4)

    local transferTooltip = Locale.Lookup("LOC_CGT_ACTION_TRANSFER_CITY_NAME") .. "[NEWLINE][NEWLINE]" ..
                            Locale.Lookup("LOC_CGT_ACTION_TRANSFER_CITY_DESC")
    if not canTransfer then
        local reasons = {}
        if not inOwnedCity then
            table.insert(reasons, "[COLOR_RED]" .. Locale.Lookup("LOC_CGT_ACTION_NEED_CITY") .. "[ENDCOLOR]")
        end
        if not hasMoves then
            table.insert(reasons, "[COLOR_RED]" .. Locale.Lookup("LOC_CGT_ACTION_NEED_MOVES") .. "[ENDCOLOR]")
        end
        if inOwnedCity and not hasDestCity then
            table.insert(reasons, "[COLOR_RED]" .. Locale.Lookup("LOC_CGT_ACTION_NO_OTHER_CITY") .. "[ENDCOLOR]")
        end
        transferTooltip = transferTooltip .. "[NEWLINE][NEWLINE]" .. table.concat(reasons, "[NEWLINE]")
    end
    Controls.TransferCityButton:SetToolTipString(transferTooltip)

    ResizeUnitPanel()
end

-- ---------------------------------------------------------------------------
-- Button Callbacks
-- ---------------------------------------------------------------------------
local function OnAutoRailroadClicked()
    local localPlayerID = Game.GetLocalPlayer()
    local selectedUnit = UI.GetHeadSelectedUnit()
    if localPlayerID == nil or localPlayerID < 0 or selectedUnit == nil then
        return
    end

    if m_AutoMode == "CANCEL" then
        local kParameters = {}
        kParameters.OnStart = "CGT_CancelAutoRailroad"
        kParameters.UnitID = selectedUnit:GetID()
        UI.RequestPlayerOperation(localPlayerID, PlayerOperations.EXECUTE_SCRIPT, kParameters)
        UI.PlaySound("Confirm_Bed_Negative")
        m_PendingRefreshPulses = 3
        RefreshButtons()
    elseif m_AutoMode == "OPEN_CHOOSER" then
        UI.PlaySound("UI_Click")
        LuaEvents.CGT_CloseTransferChooser()
        LuaEvents.CGT_OpenRailroadChooser()
    end
end

local function OnTransferCityClicked()
    local selectedUnit = UI.GetHeadSelectedUnit()
    if selectedUnit == nil or Controls.TransferCityButton:IsDisabled() then
        return
    end
    UI.PlaySound("UI_Click")
    LuaEvents.CGT_CloseRailroadChooser()
    LuaEvents.CGT_OpenTransferChooser()
end

-- ---------------------------------------------------------------------------
-- Event Hooks
-- ---------------------------------------------------------------------------
local function OnUnitSelectionChanged(playerID, unitID, hexI, hexJ, hexK, bSelected, bEditable)
    RefreshButtons()
end

local function OnRequestDelayedRefresh()
    m_PendingRefreshPulses = 3
    RefreshButtons()
end

local function OnGameCoreEventPublishComplete()
    if m_PendingRefreshPulses <= 0 then
        return
    end
    m_PendingRefreshPulses = m_PendingRefreshPulses - 1
    RefreshButtons()
end

local function Initialize()
    Controls.AutoRailroadButton:RegisterCallback(Mouse.eLClick, OnAutoRailroadClicked)
    Controls.AutoRailroadButton:RegisterCallback(Mouse.eMouseEnter, function() UI.PlaySound("Main_Menu_Mouse_Over") end)

    Controls.TransferCityButton:RegisterCallback(Mouse.eLClick, OnTransferCityClicked)
    Controls.TransferCityButton:RegisterCallback(Mouse.eMouseEnter, function() UI.PlaySound("Main_Menu_Mouse_Over") end)

    Events.LoadGameViewStateDone.Add(RefreshButtons)
    Events.UnitSelectionChanged.Add(OnUnitSelectionChanged)
    Events.UnitMoveComplete.Add(RefreshButtons)
    Events.UnitMovementPointsChanged.Add(RefreshButtons)
    Events.UnitMovementPointsCleared.Add(RefreshButtons)
    Events.UnitMovementPointsRestored.Add(RefreshButtons)
    Events.UnitOperationsCleared.Add(RefreshButtons)
    Events.UnitActivityChanged.Add(RefreshButtons)
    Events.UnitCommandStarted.Add(RefreshButtons)
    Events.UnitOperationDeactivated.Add(RefreshButtons)
    Events.LocalPlayerTurnBegin.Add(RefreshButtons)
    Events.ResearchCompleted.Add(RefreshButtons)
    Events.GameCoreEventPublishComplete.Add(OnGameCoreEventPublishComplete)

    LuaEvents.CGT_RefreshEngineerPanel.Add(OnRequestDelayedRefresh)

    RefreshButtons()
end

Initialize()

-- ===========================================================================
-- CGT_RailroadChooser.lua
-- UI Context Script:
--   Slide-out destination chooser for Military Engineer Auto-Build Railroad.
--   Reuses TradeManager:GetTradeRoutePath(...) and TradeRoutes UILens preview
--   to mirror Trader route selection, but supports one-way railroad building.
-- ===========================================================================
include("InstanceManager")
include("SupportFunctions")

local RELOAD_CACHE_ID = "CGT_RailroadChooser"
local ENGINEER_TYPE = "UNIT_MILITARY_ENGINEER"
local RAILROAD_INFO = GameInfo.Routes["ROUTE_RAILROAD"]
local RAILROAD_INDEX = RAILROAD_INFO and RAILROAD_INFO.Index or -1

local CARTOGRAPHY_INFO = GameInfo.Technologies["TECH_CARTOGRAPHY"]
local TECH_CARTOGRAPHY_INDEX = CARTOGRAPHY_INFO and CARTOGRAPHY_INFO.Index or nil
local SHIPBUILDING_INFO = GameInfo.Technologies["TECH_SHIPBUILDING"]
local TECH_SHIPBUILDING_INDEX = SHIPBUILDING_INFO and SHIPBUILDING_INFO.Index or nil

local m_TradeRouteLens = UILens.CreateLensLayerHash("TradeRoutes")
local m_RouteIM = InstanceManager:new("RouteEntryInstance", "Root", Controls.RouteStack)

local m_FilterMode = "ALL" -- "ALL" | "OWN" | "FOREIGN"
local m_OriginCity = nil
local m_SelectedEntry = nil
local m_AllEntries = {}
local m_RenderedRows = {}

-- Dynamic per-tile resource cost table read from active DB (adapts to GS & BBG)
local RAILROAD_RESOURCE_COSTS = {}
if GameInfo.Route_ResourceCosts ~= nil then
    for row in GameInfo.Route_ResourceCosts() do
        if row.RouteType == "ROUTE_RAILROAD" and (row.BuildWithUnitCost or 0) > 0 then
            local resInfo = GameInfo.Resources[row.ResourceType]
            if resInfo ~= nil then
                table.insert(RAILROAD_RESOURCE_COSTS, {
                    ResourceType = row.ResourceType,
                    ResourceIndex = resInfo.Index,
                    Name = resInfo.Name,
                    Cost = row.BuildWithUnitCost
                })
            end
        end
    end
end

local function IsMilitaryEngineer(pUnit)
    if pUnit == nil then
        return false
    end
    local unitInfo = GameInfo.Units[pUnit:GetType()]
    return unitInfo ~= nil and unitInfo.UnitType == ENGINEER_TYPE
end

local function PlotNeedsRailroad(pPlot)
    if pPlot == nil or RAILROAD_INDEX < 0 then
        return false
    end
    if pPlot:IsWater() or pPlot:IsImpassable() or pPlot:IsMountain() then
        return false
    end
    return pPlot:GetRouteType() ~= RAILROAD_INDEX or pPlot:IsRoutePillaged()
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

local function CountRailroadsNeeded(pathPlots, destOwner, localPlayerID)
    if pathPlots == nil then
        return 0
    end
    local needCount = 0
    for _, plotIdx in ipairs(pathPlots) do
        local pPlot = Map.GetPlotByIndex(plotIdx)
        if pPlot ~= nil then
            -- Military Engineers cannot step onto a foreign City Center tile;
            -- foreign city centers are excluded from build cost.
            local isForeignCity = (pPlot:IsCity() and pPlot:GetOwner() ~= localPlayerID)
            if not isForeignCity and pPlot:GetRouteType() ~= RAILROAD_INDEX and PlotNeedsRailroad(pPlot) then
                needCount = needCount + 1
            end
        end
    end
    return needCount
end

local function FormatTotalCostText(railTilesNeeded, localPlayer)
    if railTilesNeeded <= 0 or #RAILROAD_RESOURCE_COSTS == 0 then
        return Locale.Lookup("LOC_CGT_RR_CHOOSER_RESOURCE_NONE"), false
    end

    local parts = {}
    local hasShortfall = false
    local pResources = localPlayer and localPlayer:GetResources() or nil

    for _, req in ipairs(RAILROAD_RESOURCE_COSTS) do
        local totalNeeded = railTilesNeeded * req.Cost
        local iconStr = "[ICON_" .. req.ResourceType .. "]"
        table.insert(parts, tostring(totalNeeded) .. iconStr .. " " .. Locale.Lookup(req.Name))
        if pResources ~= nil and (pResources:GetResourceAmount(req.ResourceIndex) or 0) < totalNeeded then
            hasShortfall = true
        end
    end

    return table.concat(parts, "  "), hasShortfall
end

local function AddTradeRoutePath(entry, color)
    if entry == nil or entry.pathPlots == nil or #entry.pathPlots == 0 then
        return
    end
    local lastElement = #entry.pathPlots
    local kVariations = { { "TradeRoute_Destination", entry.pathPlots[lastElement] } }
    local eLocalPlayer = Game.GetLocalPlayer()
    local pPathSegment = {}

    for i, plotIdx in ipairs(entry.pathPlots) do
        local pExit = entry.portalExits and entry.portalExits[i] or nil
        if pExit and pExit >= 0 then
            table.insert(pPathSegment, pExit)
        end

        table.insert(pPathSegment, plotIdx)

        local pEntrance = entry.portalEntrances and entry.portalEntrances[i] or nil
        if pEntrance and pEntrance >= 0 then
            table.insert(pPathSegment, pEntrance)
            UILens.SetLayerHexesPath(m_TradeRouteLens, eLocalPlayer, pPathSegment, {}, color)
            pPathSegment = {}
        end
    end

    UILens.SetLayerHexesPath(m_TradeRouteLens, eLocalPlayer, pPathSegment, kVariations, color)
end

local function RefreshFilterButtons()
    local isAll = (m_FilterMode == "ALL")
    local isOwn = (m_FilterMode == "OWN")
    local isForeign = (m_FilterMode == "FOREIGN")

    Controls.FilterAllSelected:SetHide(not isAll)
    Controls.FilterAllLabel:SetHide(isAll)
    Controls.FilterAllSelectedLabel:SetHide(not isAll)

    Controls.FilterOwnSelected:SetHide(not isOwn)
    Controls.FilterOwnLabel:SetHide(isOwn)
    Controls.FilterOwnSelectedLabel:SetHide(not isOwn)

    Controls.FilterForeignSelected:SetHide(not isForeign)
    Controls.FilterForeignLabel:SetHide(isForeign)
    Controls.FilterForeignSelectedLabel:SetHide(not isForeign)
end

local function RefreshHeader()
    local localPlayerID = Game.GetLocalPlayer()
    local localPlayer = localPlayerID ~= nil and Players[localPlayerID] or nil

    if m_SelectedEntry ~= nil then
        Controls.BannerBase:SetHide(false)
        Controls.SelectedInfoStack:SetHide(false)
        Controls.ConfirmButton:SetHide(false)
        Controls.StatusMessage:SetHide(true)

        Controls.DestCityName:SetText(Locale.ToUpper(m_SelectedEntry.cityName))

        local backColor, frontColor = UI.GetPlayerColors(m_SelectedEntry.owner)
        Controls.BannerBase:SetColor(backColor)
        Controls.BannerDarker:SetColor(UI.DarkenLightenColor(backColor, -85, 238))
        Controls.BannerLighter:SetColor(UI.DarkenLightenColor(backColor, 90, 255))
        Controls.DestCityName:SetColor(frontColor)

        local playerConfig = PlayerConfigurations[m_SelectedEntry.owner]
        if playerConfig ~= nil then
            local iconString = "ICON_" .. playerConfig:GetCivilizationTypeName()
            local texX, texY, texSheet = IconManager:FindIconAtlas(iconString, 22)
            if texSheet ~= nil then
                Controls.DestCivIcon:SetTexture(texX, texY, texSheet)
            end
            Controls.DestCivIcon:LocalizeAndSetToolTip(playerConfig:GetCivilizationDescription())
            Controls.DestCivIcon:SetColor(frontColor)
        end

        Controls.RouteStatsLabel:SetText(
            Locale.Lookup("LOC_CGT_RR_CHOOSER_ROUTE_STATS", m_SelectedEntry.totalTiles, m_SelectedEntry.railTilesNeeded)
        )

        local costText, hasShortfall = FormatTotalCostText(m_SelectedEntry.railTilesNeeded, localPlayer)
        Controls.ResourceCostLabel:SetText(Locale.Lookup("LOC_CGT_RR_CHOOSER_RESOURCE_SUMMARY", costText))

        if m_SelectedEntry.railTilesNeeded == 0 then
            Controls.ResourceWarningLabel:SetHide(false)
            Controls.ResourceWarningLabel:SetText(Locale.Lookup("LOC_CGT_RR_CHOOSER_ALREADY_COMPLETE"))
        elseif hasShortfall then
            Controls.ResourceWarningLabel:SetHide(false)
            Controls.ResourceWarningLabel:SetText(Locale.Lookup("LOC_CGT_RR_CHOOSER_LOW_RESOURCE_WARN"))
        else
            Controls.ResourceWarningLabel:SetHide(true)
        end
    else
        Controls.BannerBase:SetHide(true)
        Controls.SelectedInfoStack:SetHide(true)
        Controls.ConfirmButton:SetHide(true)
        Controls.ResourceWarningLabel:SetHide(true)
        Controls.StatusMessage:SetHide(false)
        Controls.StatusMessage:SetText(Locale.Lookup("LOC_CGT_RR_CHOOSER_SELECT_PROMPT"))
    end
end

local function GetFilteredEntries()
    local localPlayerID = Game.GetLocalPlayer()
    local filtered = {}
    for _, entry in ipairs(m_AllEntries) do
        if m_FilterMode == "ALL" then
            table.insert(filtered, entry)
        elseif m_FilterMode == "OWN" and entry.owner == localPlayerID then
            table.insert(filtered, entry)
        elseif m_FilterMode == "FOREIGN" and entry.owner ~= localPlayerID then
            table.insert(filtered, entry)
        end
    end
    return filtered
end

local function RenderLensPaths(filteredEntries)
    if not UILens.IsLensActive(m_TradeRouteLens) then
        UILens.SetActive(m_TradeRouteLens)
    end
    UILens.ClearLayerHexes(m_TradeRouteLens)

    local DEFAULT_TINT = UI.GetColorValue(1, 1, 1, 1)
    local FADED_TINT = UI.GetColorValue(0.3, 0.3, 0.3, 1)
    local unselectedTint = (m_SelectedEntry ~= nil) and FADED_TINT or DEFAULT_TINT

    for _, entry in ipairs(filteredEntries) do
        if m_SelectedEntry == nil or entry.owner ~= m_SelectedEntry.owner or entry.id ~= m_SelectedEntry.id then
            AddTradeRoutePath(entry, unselectedTint)
        end
    end

    if m_SelectedEntry ~= nil then
        AddTradeRoutePath(m_SelectedEntry, DEFAULT_TINT)
    end
end

local function UpdateRowSelectionVisuals()
    for _, row in ipairs(m_RenderedRows) do
        local isSelected = (m_SelectedEntry ~= nil and m_SelectedEntry.owner == row.entry.owner and m_SelectedEntry.id == row.entry.id)
        row.inst.SelectorBrace:SetHide(not isSelected)
    end
end

local function RenderDestinationList()
    local filteredEntries = GetFilteredEntries()
    m_RenderedRows = {}
    m_RouteIM:ResetInstances()

    for _, entry in ipairs(filteredEntries) do
        local inst = m_RouteIM:GetInstance()
        local isSelected = (m_SelectedEntry ~= nil and m_SelectedEntry.owner == entry.owner and m_SelectedEntry.id == entry.id)

        inst.SelectorBrace:SetHide(not isSelected)
        inst.CityName:SetText(Locale.ToUpper(entry.cityName))

        local backColor, frontColor = UI.GetPlayerColors(entry.owner)
        inst.BannerBase:SetColor(backColor)
        inst.BannerDarker:SetColor(UI.DarkenLightenColor(backColor, -85, 238))
        inst.BannerLighter:SetColor(UI.DarkenLightenColor(backColor, 90, 255))
        inst.CityName:SetColor(frontColor)

        local playerConfig = PlayerConfigurations[entry.owner]
        if playerConfig ~= nil then
            local iconString = "ICON_" .. playerConfig:GetCivilizationTypeName()
            local texX, texY, texSheet = IconManager:FindIconAtlas(iconString, 20)
            if texSheet ~= nil then
                inst.CivIcon:SetTexture(texX, texY, texSheet)
            end
            inst.CivIcon:SetColor(frontColor)
        end

        inst.RouteTileInfo:SetText(Locale.Lookup("LOC_CGT_RR_ROW_TILES", entry.railTilesNeeded, entry.totalTiles))
        local shortCost = ""
        if entry.railTilesNeeded > 0 and #RAILROAD_RESOURCE_COSTS > 0 then
            local costParts = {}
            for _, req in ipairs(RAILROAD_RESOURCE_COSTS) do
                table.insert(costParts, tostring(entry.railTilesNeeded * req.Cost) .. "[ICON_" .. req.ResourceType .. "]")
            end
            shortCost = table.concat(costParts, " ")
        end
        inst.RouteResourceInfo:SetText(shortCost)

        table.insert(m_RenderedRows, { entry = entry, inst = inst })

        inst.Button:RegisterCallback(Mouse.eLClick, function()
            m_SelectedEntry = entry
            UpdateRowSelectionVisuals()
            RefreshHeader()
            RenderLensPaths(filteredEntries)
            UI.LookAtPlot(entry.x, entry.y)
        end)
    end

    Controls.RouteStack:CalculateSize()
    Controls.RouteStack:ReprocessAnchoring()
    Controls.RouteScrollPanel:CalculateInternalSize()

    RefreshFilterButtons()
    RefreshHeader()
    RenderLensPaths(filteredEntries)
end

local function GatherReachableRoutes()
    m_AllEntries = {}

    local localPlayerID = Game.GetLocalPlayer()
    local localPlayer = localPlayerID ~= nil and Players[localPlayerID] or nil
    local selectedUnit = UI.GetHeadSelectedUnit()
    if localPlayer == nil or selectedUnit == nil or selectedUnit:GetOwner() ~= localPlayerID or not IsMilitaryEngineer(selectedUnit) then
        return false
    end

    m_OriginCity = Cities.GetCityInPlot(selectedUnit:GetX(), selectedUnit:GetY())
    if m_OriginCity == nil or m_OriginCity:GetOwner() ~= localPlayerID then
        return false
    end

    local tradeManager = Game.GetTradeManager()
    if tradeManager == nil then
        return false
    end

    local originOwner = m_OriginCity:GetOwner()
    local originCityID = m_OriginCity:GetID()
    local pDiplomacy = localPlayer:GetDiplomacy()
    local pVis = PlayersVisibility[localPlayerID]

    local orderedPlayers = { localPlayer }
    for _, player in ipairs(Game.GetPlayers()) do
        local pid = player:GetID()
        if pid ~= localPlayerID and player:IsAlive() and not player:IsBarbarian() then
            table.insert(orderedPlayers, player)
        end
    end

    for _, player in ipairs(orderedPlayers) do
        local destOwner = player:GetID()
        local canEnter = (destOwner == localPlayerID)
        if not canEnter and (pDiplomacy == nil or not pDiplomacy:IsAtWarWith(destOwner)) then
            if player:IsMajor() then
                canEnter = (pDiplomacy ~= nil and pDiplomacy:HasOpenBordersFrom(destOwner))
            else
                local pInfluence = player:GetInfluence()
                canEnter = (pInfluence ~= nil and pInfluence:GetSuzerain() == localPlayerID)
                    or (pDiplomacy ~= nil and pDiplomacy:HasOpenBordersFrom(destOwner))
            end
        end

        if canEnter then
            local cities = player:GetCities()
            if cities ~= nil then
                for _, city in cities:Members() do
                    if city ~= nil and (destOwner ~= originOwner or city:GetID() ~= originCityID) then
                        local cx, cy = city:GetX(), city:GetY()
                        local isRevealed = (destOwner == localPlayerID) or (pVis == nil) or pVis:IsRevealed(cx, cy)
                        if isRevealed then
                            local pathPlots, portalEntrances, portalExits =
                                tradeManager:GetTradeRoutePath(originOwner, originCityID, destOwner, city:GetID())
                            if IsPathTraversableByEngineer(localPlayer, pathPlots) then
                                local needTiles = CountRailroadsNeeded(pathPlots, destOwner, localPlayerID)
                                table.insert(m_AllEntries, {
                                    owner = destOwner,
                                    id = city:GetID(),
                                    x = cx,
                                    y = cy,
                                    cityName = Locale.Lookup(city:GetName()),
                                    pathPlots = pathPlots,
                                    portalEntrances = portalEntrances or {},
                                    portalExits = portalExits or {},
                                    totalTiles = #pathPlots,
                                    railTilesNeeded = needTiles
                                })
                            end
                        end
                    end
                end
            end
        end
    end

    table.sort(m_AllEntries, function(a, b)
        local aOwn = (a.owner == localPlayerID) and 0 or 1
        local bOwn = (b.owner == localPlayerID) and 0 or 1
        if aOwn ~= bOwn then
            return aOwn < bOwn
        end
        if a.totalTiles ~= b.totalTiles then
            return a.totalTiles < b.totalTiles
        end
        return a.cityName:upper() < b.cityName:upper()
    end)

    return true
end

function Close()
    if not ContextPtr:IsHidden() then
        ContextPtr:SetHide(true)
    end
    m_SelectedEntry = nil
    m_OriginCity = nil
    m_AllEntries = {}
    m_RenderedRows = {}
    m_RouteIM:ResetInstances()
    if UILens.IsLensActive(m_TradeRouteLens) then
        UILens.ClearLayerHexes(m_TradeRouteLens)
        UILens.SetActive("Default")
    end
end

local function Refresh()
    if not GatherReachableRoutes() then
        Close()
        return
    end

    if m_SelectedEntry ~= nil then
        local preserved = nil
        local filteredEntries = GetFilteredEntries()
        for _, entry in ipairs(filteredEntries) do
            if entry.owner == m_SelectedEntry.owner and entry.id == m_SelectedEntry.id then
                preserved = entry
                break
            end
        end
        m_SelectedEntry = preserved
    end

    RenderDestinationList()
end

function Open()
    m_SelectedEntry = nil
    if not GatherReachableRoutes() then
        return
    end
    ContextPtr:SetHide(false)
    Controls.SlideAnim:SetToBeginning()
    Controls.SlideAnim:Play()
    RenderDestinationList()
end

local function OnConfirmClicked()
    if m_SelectedEntry == nil then
        return
    end
    local localPlayerID = Game.GetLocalPlayer()
    local selectedUnit = UI.GetHeadSelectedUnit()
    if localPlayerID == nil or localPlayerID < 0 or selectedUnit == nil or selectedUnit:GetOwner() ~= localPlayerID then
        Close()
        return
    end

    local kParameters = {}
    kParameters.OnStart = "CGT_StartAutoRailroad"
    kParameters.UnitID = selectedUnit:GetID()
    kParameters.DestOwner = m_SelectedEntry.owner
    kParameters.DestCityID = m_SelectedEntry.id
    kParameters.DestName = m_SelectedEntry.cityName
    kParameters.PathCSV = table.concat(m_SelectedEntry.pathPlots, ",")

    UI.RequestPlayerOperation(localPlayerID, PlayerOperations.EXECUTE_SCRIPT, kParameters)
    UI.PlaySound("Confirm_Bed_Positive")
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
    if key == Keys.VK_RETURN and m_SelectedEntry ~= nil then
        OnConfirmClicked()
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

    Controls.ConfirmButton:RegisterCallback(Mouse.eLClick, OnConfirmClicked)
    Controls.ConfirmButton:RegisterCallback(Mouse.eMouseEnter, function() UI.PlaySound("Main_Menu_Mouse_Over") end)

    Controls.FilterAllButton:RegisterCallback(Mouse.eLClick, function()
        m_FilterMode = "ALL"
        Refresh()
    end)
    Controls.FilterOwnButton:RegisterCallback(Mouse.eLClick, function()
        m_FilterMode = "OWN"
        Refresh()
    end)
    Controls.FilterForeignButton:RegisterCallback(Mouse.eLClick, function()
        m_FilterMode = "FOREIGN"
        Refresh()
    end)

    LuaEvents.CGT_OpenRailroadChooser.Add(Open)
    LuaEvents.CGT_CloseRailroadChooser.Add(Close)

    Events.UnitSelectionChanged.Add(OnUnitSelectionChanged)
    Events.CitySelectionChanged.Add(OnCitySelectionChanged)
    Events.InterfaceModeChanged.Add(OnInterfaceModeChanged)
    Events.LocalPlayerTurnEnd.Add(OnLocalPlayerTurnEnd)
end

Initialize()

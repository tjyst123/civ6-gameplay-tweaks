-- ===========================================================================
-- CGT_MilitaryEngineer.lua
-- Gameplay Script:
--   1. One-way Auto-Build Railroad along a TradeManager route path sent from UI.
--   2. City-to-City Transfer for Military Engineers (mirroring Trader behavior).
--   3. Dynamically reads ROUTE_RAILROAD prereq tech and resource costs from DB
--      to remain compatible with both vanilla Gathering Storm and BBG.
-- ===========================================================================

local ENGINEER_TYPE = "UNIT_MILITARY_ENGINEER"
local RAILROAD_INFO = GameInfo.Routes["ROUTE_RAILROAD"]
local RAILROAD_INDEX = RAILROAD_INFO and RAILROAD_INFO.Index or -1

local RAILROAD_XP2_INFO = GameInfo.Routes_XP2 and GameInfo.Routes_XP2["ROUTE_RAILROAD"] or nil
local RAILROAD_PREREQ_TECH_TYPE = RAILROAD_XP2_INFO and RAILROAD_XP2_INFO.PrereqTech or "TECH_STEAM_POWER"
local RAILROAD_PREREQ_TECH_INFO = RAILROAD_PREREQ_TECH_TYPE and GameInfo.Technologies[RAILROAD_PREREQ_TECH_TYPE] or nil
local RAILROAD_PREREQ_TECH_INDEX = RAILROAD_PREREQ_TECH_INFO and RAILROAD_PREREQ_TECH_INFO.Index or nil

local CARTOGRAPHY_INFO = GameInfo.Technologies["TECH_CARTOGRAPHY"]
local TECH_CARTOGRAPHY_INDEX = CARTOGRAPHY_INFO and CARTOGRAPHY_INFO.Index or nil
local SHIPBUILDING_INFO = GameInfo.Technologies["TECH_SHIPBUILDING"]
local TECH_SHIPBUILDING_INDEX = SHIPBUILDING_INFO and SHIPBUILDING_INFO.Index or nil

local RAILROAD_RESOURCE_COSTS = {}
if GameInfo.Route_ResourceCosts ~= nil then
    for row in GameInfo.Route_ResourceCosts() do
        if row.RouteType == "ROUTE_RAILROAD" and (row.BuildWithUnitCost or 0) > 0 then
            local resInfo = GameInfo.Resources[row.ResourceType]
            if resInfo ~= nil then
                table.insert(RAILROAD_RESOURCE_COSTS, {
                    ResourceIndex = resInfo.Index,
                    Cost = row.BuildWithUnitCost
                })
            end
        end
    end
end

-- ===========================================================================
-- Helper Functions
-- ===========================================================================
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

local function HasRailroadResources(pPlayer)
    if pPlayer == nil then
        return false
    end
    if #RAILROAD_RESOURCE_COSTS == 0 then
        return true
    end
    local pResources = pPlayer:GetResources()
    if pResources == nil then
        return false
    end
    for _, req in ipairs(RAILROAD_RESOURCE_COSTS) do
        if (pResources:GetResourceAmount(req.ResourceIndex) or 0) < req.Cost then
            return false
        end
    end
    return true
end

local function ConsumeRailroadResources(pPlayer)
    if pPlayer == nil or #RAILROAD_RESOURCE_COSTS == 0 then
        return
    end
    local pResources = pPlayer:GetResources()
    if pResources == nil then
        return
    end
    for _, req in ipairs(RAILROAD_RESOURCE_COSTS) do
        pResources:ChangeResourceAmount(req.ResourceIndex, -req.Cost)
    end
end

local function ShowWorldTextForHuman(playerID, pUnit, locKey, arg1)
    local pPlayer = Players[playerID]
    if pPlayer == nil or not pPlayer:IsHuman() or pUnit == nil then
        return
    end
    local msg = (arg1 ~= nil) and Locale.Lookup(locKey, arg1) or Locale.Lookup(locKey)
    Game.AddWorldViewText(0, msg, pUnit:GetX(), pUnit:GetY(), 0)
end

local function ShowPausedTextOncePerTurn(playerID, pUnit, locKey)
    local currentTurn = Game.GetCurrentGameTurn()
    if pUnit:GetProperty("CGT_RR_PausedTurn") == currentTurn then
        return
    end
    pUnit:SetProperty("CGT_RR_PausedTurn", currentTurn)
    ShowWorldTextForHuman(playerID, pUnit, locKey)
end

local function ClearRailroadJob(pUnit)
    if pUnit == nil then
        return
    end
    pUnit:SetProperty("CGT_RR_Active", nil)
    pUnit:SetProperty("CGT_RR_PathCSV", nil)
    pUnit:SetProperty("CGT_RR_Index", nil)
    pUnit:SetProperty("CGT_RR_DestOwner", nil)
    pUnit:SetProperty("CGT_RR_DestCityID", nil)
    pUnit:SetProperty("CGT_RR_DestName", nil)
    pUnit:SetProperty("CGT_RR_PausedTurn", nil)
end

local function ParsePathCSV(csv)
    local plots = {}
    if type(csv) ~= "string" or csv == "" then
        return plots
    end
    for token in string.gmatch(csv, "([^,]+)") do
        local idx = tonumber(token)
        if idx ~= nil then
            table.insert(plots, idx)
        end
    end
    return plots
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

local function HasHostileUnit(pPlot, pPlayer)
    if pPlot == nil or pPlayer == nil then
        return false
    end
    local pDiplomacy = pPlayer:GetDiplomacy()
    local playerID = pPlayer:GetID()
    for _, otherUnit in ipairs(GetUnitsAtPlot(pPlot)) do
        if otherUnit ~= nil then
            local otherOwner = otherUnit:GetOwner()
            if otherOwner ~= playerID then
                local pOther = Players[otherOwner]
                if pOther ~= nil and pOther:IsBarbarian() then
                    return true
                end
                if pDiplomacy ~= nil and pDiplomacy:IsAtWarWith(otherOwner) then
                    return true
                end
            end
        end
    end
    return false
end

local function CanEnterPlotTerritory(pPlayer, pPlot)
    if pPlayer == nil or pPlot == nil then
        return false
    end
    local owner = pPlot:GetOwner()
    local playerID = pPlayer:GetID()
    if owner == -1 or owner == playerID then
        return true
    end

    local pDiplomacy = pPlayer:GetDiplomacy()
    if pDiplomacy ~= nil and pDiplomacy:IsAtWarWith(owner) then
        return false
    end

    local pOwner = Players[owner]
    if pOwner == nil then
        return false
    end

    if pOwner:IsMajor() then
        return pDiplomacy ~= nil and pDiplomacy:HasOpenBordersFrom(owner)
    end

    if not pOwner:IsBarbarian() then
        local pInfluence = pOwner:GetInfluence()
        if pInfluence ~= nil and pInfluence:GetSuzerain() == playerID then
            return true
        end
        return pDiplomacy ~= nil and pDiplomacy:HasOpenBordersFrom(owner)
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

local function PlotHasFreeEmbarkOrDisembark(pPlot)
    if pPlot == nil then
        return false
    end
    if pPlot:IsCity() then
        return true
    end
    local districtIdx = pPlot:GetDistrictType()
    if districtIdx ~= nil and districtIdx >= 0 then
        local dInfo = GameInfo.Districts[districtIdx]
        if dInfo ~= nil and (dInfo.DistrictType == "DISTRICT_HARBOR" or dInfo.DistrictType == "DISTRICT_ROYAL_NAVY_DOCKYARD" or dInfo.DistrictType == "DISTRICT_COTHON") then
            return true
        end
    end
    return false
end

local function EstimateStepMovementCost(fromPlot, toPlot, remainingMoves)
    local dist = Map.GetPlotDistance(fromPlot:GetX(), fromPlot:GetY(), toPlot:GetX(), toPlot:GetY())
    if dist > 1 then
        -- Mountain tunnel / portal traversal
        return 2
    end

    local fromWater = fromPlot:IsWater()
    local toWater = toPlot:IsWater()
    if fromWater ~= toWater then
        if PlotHasFreeEmbarkOrDisembark(fromPlot) or PlotHasFreeEmbarkOrDisembark(toPlot) then
            return 1
        end
        return math.max(1, remainingMoves)
    end

    if toWater then
        return 1
    end

    local fromRoute = fromPlot:GetRouteType()
    local toRoute = toPlot:GetRouteType()
    local fromRouteIntact = (fromRoute ~= nil and fromRoute >= 0 and not fromPlot:IsRoutePillaged())
    local toRouteIntact = (toRoute ~= nil and toRoute >= 0 and not toPlot:IsRoutePillaged())

    if fromRouteIntact and toRouteIntact then
        local rInfo = GameInfo.Routes[toRoute]
        if rInfo ~= nil and rInfo.MovementCost ~= nil and rInfo.MovementCost > 0 then
            return rInfo.MovementCost
        end
        return 1
    end

    local terrainInfo = GameInfo.Terrains[toPlot:GetTerrainType()]
    local cost = (terrainInfo and terrainInfo.MovementCost) or 1
    local featureIdx = toPlot:GetFeatureType()
    if featureIdx ~= nil and featureIdx >= 0 then
        local featureInfo = GameInfo.Features[featureIdx]
        if featureInfo ~= nil and featureInfo.MovementCost ~= nil then
            cost = cost + featureInfo.MovementCost
        end
    end

    if fromPlot.IsRiverCrossingToPlot ~= nil and fromPlot:IsRiverCrossingToPlot(toPlot) then
        local hasBridge = false
        if toRouteIntact then
            local rInfo = GameInfo.Routes[toRoute]
            if rInfo ~= nil and (rInfo.SupportsBridges == true or rInfo.SupportsBridges == 1) then
                hasBridge = true
            end
        end
        if not hasBridge then
            return math.max(cost, remainingMoves)
        end
    end

    return math.max(0.25, cost)
end

-- ---------------------------------------------------------------------------
-- Core Auto-Railroad Execution Step
-- ---------------------------------------------------------------------------
local function StepAutoRailroadUnit(pUnit)
    if pUnit == nil or pUnit:GetProperty("CGT_RR_Active") ~= 1 then
        return
    end

    local playerID = pUnit:GetOwner()
    local pPlayer = Players[playerID]
    if pPlayer == nil or not pPlayer:IsAlive() then
        ClearRailroadJob(pUnit)
        return
    end

    if not IsMilitaryEngineer(pUnit) or not PlayerHasRailroadTech(pPlayer) then
        ClearRailroadJob(pUnit)
        return
    end

    local pathPlots = ParsePathCSV(pUnit:GetProperty("CGT_RR_PathCSV"))
    if #pathPlots == 0 then
        ClearRailroadJob(pUnit)
        return
    end

    local curPlot = Map.GetPlot(pUnit:GetX(), pUnit:GetY())
    if curPlot == nil then
        ClearRailroadJob(pUnit)
        return
    end

    local curPlotIdx = curPlot:GetIndex()
    local curIdx = tonumber(pUnit:GetProperty("CGT_RR_Index")) or 1
    if pathPlots[curIdx] ~= curPlotIdx then
        local matchedIdx = nil
        for i, pIdx in ipairs(pathPlots) do
            if pIdx == curPlotIdx then
                matchedIdx = i
                break
            end
        end
        if matchedIdx == nil then
            ClearRailroadJob(pUnit)
            return
        end
        curIdx = matchedIdx
        pUnit:SetProperty("CGT_RR_Index", curIdx)
    end

    local destName = pUnit:GetProperty("CGT_RR_DestName") or ""
    local maxIterations = 64

    for _ = 1, maxIterations do
        curPlot = Map.GetPlot(pUnit:GetX(), pUnit:GetY())
        if curPlot == nil then
            ClearRailroadJob(pUnit)
            return
        end

        if PlotNeedsRailroad(curPlot) then
            local needsNewBuild = (curPlot:GetRouteType() ~= RAILROAD_INDEX)
            if needsNewBuild and not HasRailroadResources(pPlayer) then
                ShowPausedTextOncePerTurn(playerID, pUnit, "LOC_CGT_WORLDTEXT_RR_NO_RESOURCES")
                return
            end

            local moves = pUnit:GetMovesRemaining()
            if moves < 1 then
                if moves > 0 then
                    UnitManager.ChangeMovesRemaining(pUnit, -moves)
                end
                UnitManager.FinishMoves(pUnit)
                return
            end

            if needsNewBuild then
                ConsumeRailroadResources(pPlayer)
                RouteBuilder.SetRouteType(curPlot, RAILROAD_INDEX)
            end
            RouteBuilder.SetRoutePillaged(curPlot, false)

            -- 手动铺铁路会清空全部剩余移动力；铺完当前格后结束本回合，
            -- 避免用剩余移动力去走下一格时被误判为“道路受阻”。
            local movesAfterBuild = pUnit:GetMovesRemaining()
            if movesAfterBuild > 0 then
                UnitManager.ChangeMovesRemaining(pUnit, -movesAfterBuild)
            end
            UnitManager.FinishMoves(pUnit)
            if curIdx >= #pathPlots then
                ClearRailroadJob(pUnit)
                ShowWorldTextForHuman(playerID, pUnit, "LOC_CGT_WORLDTEXT_RR_COMPLETE", destName)
            end
            return
        end

        if curIdx >= #pathPlots then
            ClearRailroadJob(pUnit)
            ShowWorldTextForHuman(playerID, pUnit, "LOC_CGT_WORLDTEXT_RR_COMPLETE", destName)
            return
        end

        local movesLeft = pUnit:GetMovesRemaining()
        if movesLeft <= 0.01 then
            if movesLeft > 0 then
                UnitManager.ChangeMovesRemaining(pUnit, -movesLeft)
            end
            UnitManager.FinishMoves(pUnit)
            return
        end

        local nextIdx = curIdx + 1
        local nextPlot = Map.GetPlotByIndex(pathPlots[nextIdx])
        if nextPlot == nil then
            ClearRailroadJob(pUnit)
            return
        end

        -- Support units cannot enter a foreign City Center tile; completing on the adjacent
        -- tile outside a foreign destination city counts as one-way completion, while
        -- any intermediate foreign City Center blocks traversal.
        if nextPlot:IsCity() and nextPlot:GetOwner() ~= playerID then
            if nextIdx == #pathPlots then
                ClearRailroadJob(pUnit)
                ShowWorldTextForHuman(playerID, pUnit, "LOC_CGT_WORLDTEXT_RR_COMPLETE", destName)
            else
                ClearRailroadJob(pUnit)
                ShowWorldTextForHuman(playerID, pUnit, "LOC_CGT_WORLDTEXT_RR_BLOCKED")
            end
            return
        end

        if HasHostileUnit(nextPlot, pPlayer)
            or not CanEnterPlotTerritory(pPlayer, nextPlot)
            or not CanEnterWaterPlot(pPlayer, nextPlot)
            or (nextPlot:IsImpassable() and not nextPlot:IsMountain()) then
            ClearRailroadJob(pUnit)
            ShowWorldTextForHuman(playerID, pUnit, "LOC_CGT_WORLDTEXT_RR_BLOCKED")
            return
        end

        if HasBlockingSupportUnit(nextPlot, playerID, pUnit:GetID()) then
            ShowPausedTextOncePerTurn(playerID, pUnit, "LOC_CGT_WORLDTEXT_RR_TRAFFIC")
            return
        end

        local moveCost = EstimateStepMovementCost(curPlot, nextPlot, movesLeft)
        local dist = Map.GetPlotDistance(curPlot:GetX(), curPlot:GetY(), nextPlot:GetX(), nextPlot:GetY())
        local movesBefore = pUnit:GetMovesRemaining()
        if movesBefore + 0.001 < moveCost then
            -- 移动力不足时暂停，不要把它误判成道路阻断。
            if movesBefore > 0 then
                UnitManager.ChangeMovesRemaining(pUnit, -movesBefore)
            end
            UnitManager.FinishMoves(pUnit)
            ShowPausedTextOncePerTurn(playerID, pUnit, "LOC_CGT_ACTION_NEED_MOVES")
            return
        end

        -- Advance persisted step index before moving so synchronous or deferred
        -- UnitMoved/UnitTeleported handlers recognize the unit at its expected step.
        pUnit:SetProperty("CGT_RR_Index", nextIdx)
        if dist > 1 then
            UnitManager.PlaceUnit(pUnit, nextPlot:GetX(), nextPlot:GetY())
        else
            UnitManager.MoveUnit(pUnit, nextPlot:GetX(), nextPlot:GetY())
        end

        if pUnit:GetX() ~= nextPlot:GetX() or pUnit:GetY() ~= nextPlot:GetY() then
            -- 移动失败可能是移动力不足、临时占位等原因；暂停等待，不要直接取消任务。
            UnitManager.FinishMoves(pUnit)
            ShowPausedTextOncePerTurn(playerID, pUnit, "LOC_CGT_ACTION_NEED_MOVES")
            return
        end

        local remAfter = pUnit:GetMovesRemaining()
        -- MoveUnit 可能一次扣掉全部移动力；这里统一校正为“只扣 moveCost”，
        -- 多扣的退回、少扣的补上，保证移动后还能在同一回合铺当前格。
        local targetMoves = math.max(0, movesBefore - moveCost)
        local movesDelta = targetMoves - remAfter
        if math.abs(movesDelta) > 0.001 then
            UnitManager.ChangeMovesRemaining(pUnit, movesDelta)
        end
        if pUnit:GetMovesRemaining() <= 0.01 then
            local tiny = pUnit:GetMovesRemaining()
            if tiny > 0 then
                UnitManager.ChangeMovesRemaining(pUnit, -tiny)
            end
            UnitManager.FinishMoves(pUnit)
        end

        curIdx = nextIdx
    end
end

-- ---------------------------------------------------------------------------
-- UI -> Gameplay Script Handlers (PlayerOperations.EXECUTE_SCRIPT)
-- ---------------------------------------------------------------------------
function OnStartAutoRailroad(playerID, kParameters)
    if kParameters == nil then
        return
    end
    local pPlayer = Players[playerID]
    if pPlayer == nil or not pPlayer:IsAlive() then
        return
    end

    local unitID = tonumber(kParameters.UnitID)
    if unitID == nil then
        return
    end

    local pUnit = UnitManager.GetUnit(playerID, unitID)
    if pUnit == nil then
        pUnit = pPlayer:GetUnits():FindID(unitID)
    end
    if not IsMilitaryEngineer(pUnit) or not PlayerHasRailroadTech(pPlayer) then
        return
    end

    if pUnit:GetMovesRemaining() <= 0 then
        return
    end

    local originCity = Cities.GetCityInPlot(pUnit:GetX(), pUnit:GetY())
    if originCity == nil or originCity:GetOwner() ~= playerID then
        return
    end

    local pathCSV = kParameters.PathCSV
    local pathPlots = ParsePathCSV(pathCSV)
    if #pathPlots < 2 then
        return
    end

    local curPlot = Map.GetPlot(pUnit:GetX(), pUnit:GetY())
    if curPlot == nil or pathPlots[1] ~= curPlot:GetIndex() then
        return
    end

    pUnit:SetProperty("CGT_RR_Active", 1)
    pUnit:SetProperty("CGT_RR_PathCSV", pathCSV)
    pUnit:SetProperty("CGT_RR_Index", 1)
    pUnit:SetProperty("CGT_RR_DestOwner", tonumber(kParameters.DestOwner) or -1)
    pUnit:SetProperty("CGT_RR_DestCityID", tonumber(kParameters.DestCityID) or -1)
    pUnit:SetProperty("CGT_RR_DestName", tostring(kParameters.DestName or ""))
    pUnit:SetProperty("CGT_RR_PausedTurn", nil)

    StepAutoRailroadUnit(pUnit)
end

function OnCancelAutoRailroad(playerID, kParameters)
    if kParameters == nil then
        return
    end
    local pPlayer = Players[playerID]
    if pPlayer == nil then
        return
    end

    local unitID = tonumber(kParameters.UnitID)
    if unitID == nil then
        return
    end

    local pUnit = UnitManager.GetUnit(playerID, unitID)
    if pUnit == nil then
        pUnit = pPlayer:GetUnits():FindID(unitID)
    end
    if not IsMilitaryEngineer(pUnit) then
        return
    end

    ClearRailroadJob(pUnit)
    ShowWorldTextForHuman(playerID, pUnit, "LOC_CGT_WORLDTEXT_RR_CANCELLED")
end

function OnTransferEngineerToCity(playerID, kParameters)
    if kParameters == nil then
        return
    end
    local pPlayer = Players[playerID]
    if pPlayer == nil or not pPlayer:IsAlive() then
        return
    end

    local unitID = tonumber(kParameters.UnitID)
    local destCityID = tonumber(kParameters.DestCityID)
    if unitID == nil or destCityID == nil then
        return
    end

    local pUnit = UnitManager.GetUnit(playerID, unitID)
    if pUnit == nil then
        pUnit = pPlayer:GetUnits():FindID(unitID)
    end
    if not IsMilitaryEngineer(pUnit) or pUnit:GetMovesRemaining() <= 0 then
        return
    end

    local originCity = Cities.GetCityInPlot(pUnit:GetX(), pUnit:GetY())
    if originCity == nil or originCity:GetOwner() ~= playerID then
        return
    end

    local pCities = pPlayer:GetCities()
    local destCity = pCities and pCities:FindID(destCityID) or nil
    if destCity == nil or destCity:GetID() == originCity:GetID() then
        return
    end

    local destPlot = Map.GetPlot(destCity:GetX(), destCity:GetY())
    if destPlot == nil or HasBlockingSupportUnit(destPlot, playerID, pUnit:GetID()) then
        return
    end

    ClearRailroadJob(pUnit)
    UnitManager.PlaceUnit(pUnit, destCity:GetX(), destCity:GetY())

    local moves = pUnit:GetMovesRemaining()
    if moves > 0 then
        UnitManager.ChangeMovesRemaining(pUnit, -moves)
    end
    UnitManager.FinishMoves(pUnit)
end

-- ---------------------------------------------------------------------------
-- Turn & Movement Event Hooks
-- ---------------------------------------------------------------------------
function OnPlayerTurnStartComplete(playerID)
    local pPlayer = Players[playerID]
    if pPlayer == nil or not pPlayer:IsAlive() then
        return
    end

    local pUnits = pPlayer:GetUnits()
    if pUnits == nil then
        return
    end

    local activeEngineers = {}
    for _, pUnit in pUnits:Members() do
        if pUnit ~= nil and IsMilitaryEngineer(pUnit) and pUnit:GetProperty("CGT_RR_Active") == 1 then
            table.insert(activeEngineers, pUnit)
        end
    end

    for _, pUnit in ipairs(activeEngineers) do
        StepAutoRailroadUnit(pUnit)
    end
end

local function HandleUnitRelocation(playerID, unitID, x, y)
    local pPlayer = Players[playerID]
    if pPlayer == nil then
        return
    end
    local pUnit = UnitManager.GetUnit(playerID, unitID)
    if pUnit == nil then
        pUnit = pPlayer:GetUnits():FindID(unitID)
    end
    if pUnit == nil or not IsMilitaryEngineer(pUnit) or pUnit:GetProperty("CGT_RR_Active") ~= 1 then
        return
    end

    local pathPlots = ParsePathCSV(pUnit:GetProperty("CGT_RR_PathCSV"))
    local curIdx = tonumber(pUnit:GetProperty("CGT_RR_Index"))
    local actualPlot = Map.GetPlot(pUnit:GetX(), pUnit:GetY())
    if actualPlot ~= nil and curIdx ~= nil and pathPlots[curIdx] == actualPlot:GetIndex() then
        return
    end

    ClearRailroadJob(pUnit)
end

function OnUnitMoved(playerID, unitID, x, y, locallyVisible, stateChange)
    HandleUnitRelocation(playerID, unitID, x, y)
end

function OnUnitTeleported(playerID, unitID, x, y)
    HandleUnitRelocation(playerID, unitID, x, y)
end

-- ---------------------------------------------------------------------------
-- Initialization
-- ---------------------------------------------------------------------------
local function Initialize()
    GameEvents.CGT_StartAutoRailroad.Add(OnStartAutoRailroad)
    GameEvents.CGT_CancelAutoRailroad.Add(OnCancelAutoRailroad)
    GameEvents.CGT_TransferEngineerToCity.Add(OnTransferEngineerToCity)

    GameEvents.PlayerTurnStartComplete.Add(OnPlayerTurnStartComplete)
    Events.UnitMoved.Add(OnUnitMoved)
    if Events.UnitTeleported ~= nil then
        Events.UnitTeleported.Add(OnUnitTeleported)
    end
end

Initialize()

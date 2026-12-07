-- ===========================================================================
-- CGT_Barbarians.lua
-- Gameplay Script:
--   1. Cap each Barbarian camp to a lifetime maximum of 5 spawned units.
--   2. Synchronize Barbarian technologies to the alive major civ average.
--   3. Prevent any new Barbarian camps from spawning in Renaissance or later.
-- ===========================================================================

local MAX_UNITS_PER_CAMP = 5
local CAMP_SEARCH_RADIUS = 3
local BLOCK_SWEEP_RADIUS = 3

local BARB_CAMP_INFO = GameInfo.Improvements["IMPROVEMENT_BARBARIAN_CAMP"]
local BARB_CAMP_INDEX = BARB_CAMP_INFO and BARB_CAMP_INFO.Index or -1

local RENAISSANCE_INFO = GameInfo.Eras["ERA_RENAISSANCE"]
local ERA_RENAISSANCE_ORDER = RENAISSANCE_INFO and (RENAISSANCE_INFO.ChronologyIndex or RENAISSANCE_INFO.Index) or 3

local BRONZE_WORKING_INFO = GameInfo.Technologies["TECH_BRONZE_WORKING"]
local TECH_BRONZE_WORKING_INDEX = BRONZE_WORKING_INFO and BRONZE_WORKING_INFO.Index or -1

-- Ephemeral per-turn guard for camps blocked during Renaissance+ so units
-- spawned in the same turn around a blocked camp are also removed cleanly.
local m_BlockedCampPlots = {}

-- Deferred destruction queue: avoid calling Destroy(pUnit) synchronously inside
-- Events.UnitAddedToMap / Events.ImprovementAddedToMap (prevents ghost unit flags
-- or engine listener crashes).
local m_PendingDestroyQueue = {}

-- Cached static list of all technologies in the active database.
local ALL_TECHS = {}
for row in GameInfo.Technologies() do
    local eraRow = row.EraType and GameInfo.Eras[row.EraType] or nil
    table.insert(ALL_TECHS, {
        Index = row.Index,
        EraIndex = eraRow and eraRow.Index or 0,
        Cost = row.Cost or 0,
        Repeatable = (row.Repeatable == true or row.Repeatable == 1)
    })
end
table.sort(ALL_TECHS, function(a, b)
    if a.EraIndex ~= b.EraIndex then
        return a.EraIndex < b.EraIndex
    end
    if a.Cost ~= b.Cost then
        return a.Cost < b.Cost
    end
    return a.Index < b.Index
end)

-- ---------------------------------------------------------------------------
-- Helper Functions
-- ---------------------------------------------------------------------------
local function GetBarbarianPlayer()
    for _, playerID in ipairs(PlayerManager.GetWasEverAliveIDs()) do
        local pPlayer = Players[playerID]
        if pPlayer ~= nil and pPlayer:IsBarbarian() then
            return pPlayer, playerID
        end
    end
    return nil, -1
end

local function IsEligibleMajorPlayer(playerID)
    local pPlayer = Players[playerID]
    if pPlayer == nil or not pPlayer:IsMajor() or not pPlayer:IsAlive() then
        return false
    end
    local pConfig = PlayerConfigurations[playerID]
    if pConfig ~= nil and pConfig:GetLeaderTypeName() == "LEADER_SPECTATOR" then
        return false
    end
    return true
end

local function GetAliveMajorPlayers()
    local result = {}
    for _, playerID in ipairs(PlayerManager.GetAliveMajorIDs()) do
        if IsEligibleMajorPlayer(playerID) then
            table.insert(result, Players[playerID])
        end
    end
    return result
end

local function IsRenaissanceOrLater()
    local pEras = Game.GetEras()
    if pEras == nil then
        return false
    end
    local currentEra = pEras:GetCurrentEra()
    if currentEra == nil then
        return false
    end
    local eraInfo = GameInfo.Eras[currentEra]
    local currentOrder = eraInfo and (eraInfo.ChronologyIndex or eraInfo.Index) or currentEra
    return currentOrder >= ERA_RENAISSANCE_ORDER
end

local function IsCivilianUnit(pUnit)
    if pUnit == nil then
        return false
    end
    local unitInfo = GameInfo.Units[pUnit:GetType()]
    return unitInfo ~= nil and unitInfo.FormationClass == "FORMATION_CLASS_CIVILIAN"
end

-- Breadth-first traversal using Map.GetAdjacentPlot handles hex parity and
-- cylindrical map X-wrapping accurately.
local function GetPlotsWithinRadius(startX, startY, maxRadius)
    local originPlot = Map.GetPlot(startX, startY)
    if originPlot == nil then
        return {}
    end

    local results = {}
    local visited = {}
    local queue = { { plot = originPlot, dist = 0 } }
    visited[originPlot:GetIndex()] = true

    local head = 1
    while head <= #queue do
        local item = queue[head]
        head = head + 1
        table.insert(results, item)

        if item.dist < maxRadius then
            local px = item.plot:GetX()
            local py = item.plot:GetY()
            for dir = 0, 5 do
                local adjPlot = Map.GetAdjacentPlot(px, py, dir)
                if adjPlot ~= nil then
                    local adjIdx = adjPlot:GetIndex()
                    if not visited[adjIdx] then
                        visited[adjIdx] = true
                        table.insert(queue, { plot = adjPlot, dist = item.dist + 1 })
                    end
                end
            end
        end
    end

    return results
end

local function FindNearestBarbarianCamp(x, y, maxRadius)
    if BARB_CAMP_INDEX < 0 then
        return nil
    end

    local candidates = GetPlotsWithinRadius(x, y, maxRadius)
    local bestPlot = nil
    local bestDist = maxRadius + 1
    local bestIndex = -1

    for _, entry in ipairs(candidates) do
        local plot = entry.plot
        if plot:GetImprovementType() == BARB_CAMP_INDEX then
            local pIdx = plot:GetIndex()
            if entry.dist < bestDist or (entry.dist == bestDist and (bestIndex < 0 or pIdx < bestIndex)) then
                bestPlot = plot
                bestDist = entry.dist
                bestIndex = pIdx
            end
        end
    end

    return bestPlot
end

local function QueueDestroyBarbarianUnit(pUnit)
    if pUnit == nil then
        return
    end
    pUnit:SetProperty("CGT_BarbTracked", 1)
    if pUnit:GetProperty("CGT_PendingDestroy") == 1 then
        return
    end
    pUnit:SetProperty("CGT_PendingDestroy", 1)
    table.insert(m_PendingDestroyQueue, {
        playerID = pUnit:GetOwner(),
        unitID = pUnit:GetID()
    })
end

local function DrainPendingDestroyQueue()
    if #m_PendingDestroyQueue == 0 then
        return
    end
    local queue = m_PendingDestroyQueue
    m_PendingDestroyQueue = {}
    for _, entry in ipairs(queue) do
        local pPlayer = Players[entry.playerID]
        if pPlayer ~= nil then
            local pUnits = pPlayer:GetUnits()
            local pUnit = UnitManager.GetUnit(entry.playerID, entry.unitID)
            if pUnit == nil and pUnits ~= nil then
                pUnit = pUnits:FindID(entry.unitID)
            end
            if pUnit ~= nil and pUnits ~= nil then
                pUnits:Destroy(pUnit)
            end
        end
    end
end

local function DestroyUnitsNearBlockedCamp(centerX, centerY, currentTurn)
    local pBarbPlayer = GetBarbarianPlayer()
    if pBarbPlayer == nil then
        return
    end

    local pBarbUnits = pBarbPlayer:GetUnits()
    if pBarbUnits == nil then
        return
    end

    for _, pUnit in pBarbUnits:Members() do
        if pUnit ~= nil and not IsCivilianUnit(pUnit) then
            local spawnTurn = pUnit:GetProperty("CGT_BarbSpawnTurn")
            local unmatchedTurn = pUnit:GetProperty("CGT_BarbUnmatchedTurn")
            if spawnTurn == currentTurn or unmatchedTurn == currentTurn then
                local dist = Map.GetPlotDistance(centerX, centerY, pUnit:GetX(), pUnit:GetY())
                if dist <= BLOCK_SWEEP_RADIUS then
                    QueueDestroyBarbarianUnit(pUnit)
                end
            end
        end
    end
end

local function SweepUnmatchedUnitsIntoNewCamp(campPlot, currentTurn)
    local pBarbPlayer = GetBarbarianPlayer()
    if pBarbPlayer == nil then
        return
    end

    local pBarbUnits = pBarbPlayer:GetUnits()
    if pBarbUnits == nil then
        return
    end

    local cx = campPlot:GetX()
    local cy = campPlot:GetY()
    local count = campPlot:GetProperty("CGT_CampSpawnCount") or 0

    for _, pUnit in pBarbUnits:Members() do
        if pUnit ~= nil and not IsCivilianUnit(pUnit) then
            if pUnit:GetProperty("CGT_BarbUnmatchedTurn") == currentTurn then
                local dist = Map.GetPlotDistance(cx, cy, pUnit:GetX(), pUnit:GetY())
                if dist <= BLOCK_SWEEP_RADIUS then
                    pUnit:SetProperty("CGT_BarbUnmatchedTurn", nil)
                    if count >= MAX_UNITS_PER_CAMP then
                        QueueDestroyBarbarianUnit(pUnit)
                    else
                        count = count + 1
                        pUnit:SetProperty("CGT_BarbSpawnTurn", currentTurn)
                    end
                end
            end
        end
    end

    campPlot:SetProperty("CGT_CampSpawnCount", count)
end

local function IsNearBlockedCamp(x, y, currentTurn)
    for plotIdx, blockedTurn in pairs(m_BlockedCampPlots) do
        if blockedTurn == currentTurn then
            local blockedPlot = Map.GetPlotByIndex(plotIdx)
            if blockedPlot ~= nil and Map.GetPlotDistance(x, y, blockedPlot:GetX(), blockedPlot:GetY()) <= BLOCK_SWEEP_RADIUS then
                return true
            end
        end
    end
    return false
end

local function EnsureInitialCampMarkers()
    if Game:GetProperty("CGT_BarbInitDone") == 1 then
        return
    end

    if BARB_CAMP_INDEX >= 0 then
        local plotCount = Map.GetPlotCount()
        for idx = 0, plotCount - 1 do
            local pPlot = Map.GetPlotByIndex(idx)
            if pPlot ~= nil and pPlot:GetImprovementType() == BARB_CAMP_INDEX then
                pPlot:SetProperty("CGT_CampActive", 1)
                if pPlot:GetProperty("CGT_CampSpawnCount") == nil then
                    pPlot:SetProperty("CGT_CampSpawnCount", 0)
                end
            end
        end

        -- Reconcile any pre-existing barbarian units already present when Initialize() runs
        -- (e.g., Turn 1 map-gen camps or mid-save mod adoption).
        local pBarbPlayer = GetBarbarianPlayer()
        local pBarbUnits = pBarbPlayer and pBarbPlayer:GetUnits() or nil
        if pBarbUnits ~= nil then
            for _, pUnit in pBarbUnits:Members() do
                if pUnit ~= nil and pUnit:GetProperty("CGT_BarbTracked") ~= 1 then
                    pUnit:SetProperty("CGT_BarbTracked", 1)
                    if not IsCivilianUnit(pUnit) then
                        local campPlot = FindNearestBarbarianCamp(pUnit:GetX(), pUnit:GetY(), CAMP_SEARCH_RADIUS)
                        if campPlot ~= nil then
                            local cnt = campPlot:GetProperty("CGT_CampSpawnCount") or 0
                            if cnt < MAX_UNITS_PER_CAMP then
                                campPlot:SetProperty("CGT_CampSpawnCount", cnt + 1)
                            end
                        end
                    end
                end
            end
        end
    end

    Game:SetProperty("CGT_BarbInitDone", 1)
end

-- ---------------------------------------------------------------------------
-- Barbarian Technology Sync (Alive Major Civ Average)
-- ---------------------------------------------------------------------------
function SyncBarbarianTechs()
    local pBarbPlayer = GetBarbarianPlayer()
    if pBarbPlayer == nil then
        return
    end

    local pBarbTechs = pBarbPlayer:GetTechs()
    if pBarbTechs == nil then
        return
    end

    local aliveMajors = GetAliveMajorPlayers()
    local numMajors = #aliveMajors
    if numMajors == 0 then
        return
    end

    local techOwners = {}
    local totalTechCount = 0
    local totalMaxEra = 0

    for _, pMajor in ipairs(aliveMajors) do
        local pTechs = pMajor:GetTechs()
        if pTechs ~= nil then
            local ownedCount = 0
            local maxEra = 0
            for _, tech in ipairs(ALL_TECHS) do
                if not tech.Repeatable and pTechs:HasTech(tech.Index) then
                    ownedCount = ownedCount + 1
                    techOwners[tech.Index] = (techOwners[tech.Index] or 0) + 1
                    if tech.EraIndex > maxEra then
                        maxEra = tech.EraIndex
                    end
                end
            end
            totalTechCount = totalTechCount + ownedCount
            totalMaxEra = totalMaxEra + maxEra
        end
    end

    local avgTechCount = math.floor((totalTechCount / numMajors) + 0.5)
    local avgMaxEra = math.floor((totalMaxEra / numMajors) + 0.5)

    local candidates = {}
    for _, tech in ipairs(ALL_TECHS) do
        local owners = techOwners[tech.Index] or 0
        if not tech.Repeatable and owners >= 1 and tech.EraIndex <= avgMaxEra then
            table.insert(candidates, {
                Index = tech.Index,
                Owners = owners,
                EraIndex = tech.EraIndex,
                Cost = tech.Cost
            })
        end
    end

    table.sort(candidates, function(a, b)
        if a.Owners ~= b.Owners then
            return a.Owners > b.Owners
        end
        if a.EraIndex ~= b.EraIndex then
            return a.EraIndex < b.EraIndex
        end
        if a.Cost ~= b.Cost then
            return a.Cost < b.Cost
        end
        return a.Index < b.Index
    end)

    local desired = {}
    local targetCount = math.min(avgTechCount, #candidates)
    for i = 1, targetCount do
        desired[candidates[i].Index] = true
    end

    -- Preserve Bronze Working only before any major civ finishes a tech so Turn 1
    -- camp DefenderTag="CLASS_ANTI_CAVALRY" Spearman defenders remain valid without
    -- giving Barbarians +1 extra tech once civilizations begin researching.
    if TECH_BRONZE_WORKING_INDEX >= 0 and avgTechCount == 0 then
        desired[TECH_BRONZE_WORKING_INDEX] = true
    end

    for _, tech in ipairs(ALL_TECHS) do
        local want = (desired[tech.Index] == true)
        if pBarbTechs:HasTech(tech.Index) ~= want then
            pBarbTechs:SetTech(tech.Index, want)
        end
    end
end

-- ---------------------------------------------------------------------------
-- Event Handlers
-- ---------------------------------------------------------------------------
function OnImprovementAddedToMap(iX, iY, eImprovement, playerID)
    if eImprovement ~= BARB_CAMP_INDEX or BARB_CAMP_INDEX < 0 then
        return
    end

    local pPlot = Map.GetPlot(iX, iY)
    if pPlot == nil then
        return
    end

    -- Save/load fires ImprovementAddedToMap for existing camps; skip already tagged ones.
    if pPlot:GetProperty("CGT_CampActive") == 1 then
        return
    end

    local currentTurn = Game.GetCurrentGameTurn()
    if IsRenaissanceOrLater() then
        m_BlockedCampPlots[pPlot:GetIndex()] = currentTurn
        ImprovementBuilder.SetImprovementType(pPlot, -1, -1)
        DestroyUnitsNearBlockedCamp(iX, iY, currentTurn)
        return
    end

    pPlot:SetProperty("CGT_CampActive", 1)
    pPlot:SetProperty("CGT_CampSpawnCount", 0)
    SweepUnmatchedUnitsIntoNewCamp(pPlot, currentTurn)
end

function OnImprovementRemovedFromMap(iX, iY, eOwner)
    local pPlot = Map.GetPlot(iX, iY)
    if pPlot ~= nil and pPlot:GetProperty("CGT_CampActive") == 1 then
        pPlot:SetProperty("CGT_CampActive", nil)
        pPlot:SetProperty("CGT_CampSpawnCount", nil)
    end
end

function OnUnitAddedToMap(playerID, unitID, iX, iY)
    local pPlayer = Players[playerID]
    if pPlayer == nil or not pPlayer:IsBarbarian() then
        return
    end

    local pUnit = UnitManager.GetUnit(playerID, unitID)
    if pUnit == nil then
        local pUnits = pPlayer:GetUnits()
        if pUnits ~= nil then
            pUnit = pUnits:FindID(unitID)
        end
    end
    if pUnit == nil then
        return
    end

    -- Do not re-evaluate existing units when reloading a save.
    if pUnit:GetProperty("CGT_BarbTracked") == 1 then
        return
    end

    -- Never destroy captured civilian units (Builders / Settlers).
    if IsCivilianUnit(pUnit) then
        pUnit:SetProperty("CGT_BarbTracked", 1)
        return
    end

    local currentTurn = Game.GetCurrentGameTurn()
    local ux = iX ~= nil and iX or pUnit:GetX()
    local uy = iY ~= nil and iY or pUnit:GetY()

    if IsNearBlockedCamp(ux, uy, currentTurn) then
        QueueDestroyBarbarianUnit(pUnit)
        return
    end

    local campPlot = FindNearestBarbarianCamp(ux, uy, CAMP_SEARCH_RADIUS)
    if campPlot == nil then
        -- Either an initial camp defender whose ImprovementAddedToMap has not fired yet,
        -- or a non-camp spawn (e.g., Spy Recruit Partisans / city revolt rebels).
        pUnit:SetProperty("CGT_BarbTracked", 1)
        pUnit:SetProperty("CGT_BarbUnmatchedTurn", currentTurn)
        return
    end

    campPlot:SetProperty("CGT_CampActive", 1)
    local count = campPlot:GetProperty("CGT_CampSpawnCount") or 0
    if count >= MAX_UNITS_PER_CAMP then
        QueueDestroyBarbarianUnit(pUnit)
        return
    end

    campPlot:SetProperty("CGT_CampSpawnCount", count + 1)
    pUnit:SetProperty("CGT_BarbTracked", 1)
    pUnit:SetProperty("CGT_BarbSpawnTurn", currentTurn)
end

function OnGameTurnStarted()
    DrainPendingDestroyQueue()

    local currentTurn = Game.GetCurrentGameTurn()
    for plotIdx, blockedTurn in pairs(m_BlockedCampPlots) do
        if blockedTurn < currentTurn then
            m_BlockedCampPlots[plotIdx] = nil
        end
    end

    EnsureInitialCampMarkers()
    SyncBarbarianTechs()
end

function OnResearchCompleted(playerID, techIndex, bCancelled)
    if bCancelled then
        return
    end
    if IsEligibleMajorPlayer(playerID) then
        SyncBarbarianTechs()
    end
end

function OnPlayerDefeat(playerID)
    SyncBarbarianTechs()
end

function OnGameCoreEventPublishComplete()
    DrainPendingDestroyQueue()
end

-- ---------------------------------------------------------------------------
-- Initialization
-- ---------------------------------------------------------------------------
local function Initialize()
    EnsureInitialCampMarkers()
    SyncBarbarianTechs()

    Events.ImprovementAddedToMap.Add(OnImprovementAddedToMap)
    Events.ImprovementRemovedFromMap.Add(OnImprovementRemovedFromMap)
    Events.UnitAddedToMap.Add(OnUnitAddedToMap)
    Events.ResearchCompleted.Add(OnResearchCompleted)
    GameEvents.OnGameTurnStarted.Add(OnGameTurnStarted)

    if Events.GameCoreEventPublishComplete ~= nil then
        Events.GameCoreEventPublishComplete.Add(OnGameCoreEventPublishComplete)
    end
    if Events.PlayerDefeat ~= nil then
        Events.PlayerDefeat.Add(OnPlayerDefeat)
    end
end

Initialize()

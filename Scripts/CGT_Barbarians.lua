-- ===========================================================================
-- CGT_Barbarians.lua
-- Gameplay Script:
--   1. Cap each Barbarian camp to a lifetime maximum of 5 spawned units.
--   2. Synchronize Barbarian technologies to the alive major civ average.
--   3. Prevent any new Barbarian camps from spawning in Renaissance or later.
--
-- Multiplayer safety:
--   Uses only deterministic synchronous GameEvents and synced Plot/Unit/Game
--   properties (no Events.* callbacks, no ephemeral Lua queues, and no
--   top-level state mutations at script load time).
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

local function GetSortedBarbarianUnits(pBarbPlayer)
    local result = {}
    if pBarbPlayer == nil then
        return result
    end
    local pBarbUnits = pBarbPlayer:GetUnits()
    if pBarbUnits == nil then
        return result
    end
    for _, pUnit in pBarbUnits:Members() do
        if pUnit ~= nil then
            table.insert(result, pUnit)
        end
    end
    table.sort(result, function(a, b)
        return a:GetID() < b:GetID()
    end)
    return result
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

-- Never destroy units synchronously inside UnitCreated/UnitInitialized;
-- mark them immobilized + pending destroy and clean up at deterministic turn boundaries.
local function MarkUnitPendingDestroy(pUnit)
    if pUnit == nil then
        return
    end
    pUnit:SetProperty("CGT_BarbTracked", 1)
    pUnit:SetProperty("CGT_PendingDestroy", 1)
    local moves = pUnit:GetMovesRemaining()
    if moves ~= nil and moves > 0 then
        UnitManager.ChangeMovesRemaining(pUnit, -moves)
    end
    UnitManager.FinishMoves(pUnit)
end

local function DestroyPendingBarbarianUnits()
    local pBarbPlayer = GetBarbarianPlayer()
    if pBarbPlayer == nil then
        return
    end
    local pBarbUnits = pBarbPlayer:GetUnits()
    if pBarbUnits == nil then
        return
    end

    for _, pUnit in ipairs(GetSortedBarbarianUnits(pBarbPlayer)) do
        if pUnit:GetProperty("CGT_PendingDestroy") == 1 then
            pBarbUnits:Destroy(pUnit)
        end
    end
end

local function IsNearBlockedCamp(x, y, currentTurn)
    local nearby = GetPlotsWithinRadius(x, y, BLOCK_SWEEP_RADIUS)
    for _, entry in ipairs(nearby) do
        if entry.plot:GetProperty("CGT_BlockedCampTurn") == currentTurn then
            return true
        end
    end
    return false
end

local function MarkSameTurnUnitsNearBlockedCamp(centerX, centerY, currentTurn)
    local pBarbPlayer = GetBarbarianPlayer()
    if pBarbPlayer == nil then
        return
    end

    for _, pUnit in ipairs(GetSortedBarbarianUnits(pBarbPlayer)) do
        if not IsCivilianUnit(pUnit) then
            local spawnTurn = pUnit:GetProperty("CGT_BarbSpawnTurn")
            local unmatchedTurn = pUnit:GetProperty("CGT_BarbUnmatchedTurn")
            local tracked = pUnit:GetProperty("CGT_BarbTracked")
            if spawnTurn == currentTurn or unmatchedTurn == currentTurn or tracked ~= 1 then
                local dist = Map.GetPlotDistance(centerX, centerY, pUnit:GetX(), pUnit:GetY())
                if dist <= BLOCK_SWEEP_RADIUS then
                    MarkUnitPendingDestroy(pUnit)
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

    local cx = campPlot:GetX()
    local cy = campPlot:GetY()
    local count = campPlot:GetProperty("CGT_CampSpawnCount") or 0

    for _, pUnit in ipairs(GetSortedBarbarianUnits(pBarbPlayer)) do
        if not IsCivilianUnit(pUnit) and pUnit:GetProperty("CGT_PendingDestroy") ~= 1 then
            if pUnit:GetProperty("CGT_BarbUnmatchedTurn") == currentTurn then
                local dist = Map.GetPlotDistance(cx, cy, pUnit:GetX(), pUnit:GetY())
                if dist <= BLOCK_SWEEP_RADIUS then
                    pUnit:SetProperty("CGT_BarbUnmatchedTurn", nil)
                    if count >= MAX_UNITS_PER_CAMP then
                        MarkUnitPendingDestroy(pUnit)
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

local function HandleNewCampPlot(pPlot, currentTurn)
    if pPlot == nil or pPlot:GetProperty("CGT_CampActive") == 1 then
        return false
    end

    if IsRenaissanceOrLater() then
        pPlot:SetProperty("CGT_BlockedCampTurn", currentTurn)
        pPlot:SetProperty("CGT_CampActive", nil)
        pPlot:SetProperty("CGT_CampSpawnCount", nil)
        ImprovementBuilder.SetImprovementType(pPlot, -1, -1)
        MarkSameTurnUnitsNearBlockedCamp(pPlot:GetX(), pPlot:GetY(), currentTurn)
        return true
    end

    pPlot:SetProperty("CGT_CampActive", 1)
    pPlot:SetProperty("CGT_CampSpawnCount", 0)
    SweepUnmatchedUnitsIntoNewCamp(pPlot, currentTurn)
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

        -- Reconcile any pre-existing barbarian units already present on first
        -- synchronous event (e.g., Turn 1 map-gen camps or mid-save mod adoption).
        local pBarbPlayer = GetBarbarianPlayer()
        for _, pUnit in ipairs(GetSortedBarbarianUnits(pBarbPlayer)) do
            if pUnit:GetProperty("CGT_BarbTracked") ~= 1 then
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

    Game:SetProperty("CGT_BarbInitDone", 1)
end

local function ReconcileBarbarianCamps(currentTurn)
    EnsureInitialCampMarkers()

    local plotCount = Map.GetPlotCount()
    for idx = 0, plotCount - 1 do
        local pPlot = Map.GetPlotByIndex(idx)
        if pPlot ~= nil then
            local blockedTurn = pPlot:GetProperty("CGT_BlockedCampTurn")
            if blockedTurn ~= nil and blockedTurn < currentTurn then
                pPlot:SetProperty("CGT_BlockedCampTurn", nil)
            end

            local wasActive = (pPlot:GetProperty("CGT_CampActive") == 1)
            local hasCamp = (BARB_CAMP_INDEX >= 0 and pPlot:GetImprovementType() == BARB_CAMP_INDEX)

            if wasActive and not hasCamp then
                pPlot:SetProperty("CGT_CampActive", nil)
                pPlot:SetProperty("CGT_CampSpawnCount", nil)
            elseif hasCamp and not wasActive then
                HandleNewCampPlot(pPlot, currentTurn)
            end
        end
    end
end

local function EvaluateNewBarbarianUnit(pUnit, currentTurn)
    if pUnit == nil or pUnit:GetProperty("CGT_BarbTracked") == 1 then
        return
    end

    if IsCivilianUnit(pUnit) then
        pUnit:SetProperty("CGT_BarbTracked", 1)
        return
    end

    local ux = pUnit:GetX()
    local uy = pUnit:GetY()
    if ux == nil or uy == nil or ux < 0 or uy < 0 then
        return
    end

    -- Reconcile nearby camp plots deterministically before matching the new unit,
    -- because a camp may be created in the same turn just prior to UnitCreated.
    local nearbyEntries = GetPlotsWithinRadius(ux, uy, CAMP_SEARCH_RADIUS)
    table.sort(nearbyEntries, function(a, b)
        return a.plot:GetIndex() < b.plot:GetIndex()
    end)
    for _, entry in ipairs(nearbyEntries) do
        local p = entry.plot
        local wasActive = (p:GetProperty("CGT_CampActive") == 1)
        local hasCamp = (BARB_CAMP_INDEX >= 0 and p:GetImprovementType() == BARB_CAMP_INDEX)
        if wasActive and not hasCamp then
            p:SetProperty("CGT_CampActive", nil)
            p:SetProperty("CGT_CampSpawnCount", nil)
        elseif hasCamp and not wasActive then
            HandleNewCampPlot(p, currentTurn)
        end
    end

    if pUnit:GetProperty("CGT_BarbTracked") == 1 then
        return
    end

    if IsNearBlockedCamp(ux, uy, currentTurn) then
        MarkUnitPendingDestroy(pUnit)
        return
    end

    local campPlot = FindNearestBarbarianCamp(ux, uy, CAMP_SEARCH_RADIUS)
    if campPlot == nil then
        -- Either an initial camp defender whose camp spawns later this turn,
        -- or a non-camp spawn (e.g., Spy Recruit Partisans / city revolt rebels).
        pUnit:SetProperty("CGT_BarbTracked", 1)
        pUnit:SetProperty("CGT_BarbUnmatchedTurn", currentTurn)
        return
    end

    campPlot:SetProperty("CGT_CampActive", 1)
    local count = campPlot:GetProperty("CGT_CampSpawnCount") or 0
    if count >= MAX_UNITS_PER_CAMP then
        MarkUnitPendingDestroy(pUnit)
        return
    end

    campPlot:SetProperty("CGT_CampSpawnCount", count + 1)
    pUnit:SetProperty("CGT_BarbTracked", 1)
    pUnit:SetProperty("CGT_BarbSpawnTurn", currentTurn)
end

local function ReconcileBarbarianUnits(currentTurn)
    local pBarbPlayer = GetBarbarianPlayer()
    if pBarbPlayer == nil then
        return
    end

    for _, pUnit in ipairs(GetSortedBarbarianUnits(pBarbPlayer)) do
        if pUnit:GetProperty("CGT_BarbTracked") ~= 1 then
            EvaluateNewBarbarianUnit(pUnit, currentTurn)
        end
    end

    DestroyPendingBarbarianUnits()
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
-- Synchronous GameEvents Handlers
-- ---------------------------------------------------------------------------
function OnGameTurnStarted(turn)
    local currentTurn = turn or Game.GetCurrentGameTurn()
    ReconcileBarbarianCamps(currentTurn)
    ReconcileBarbarianUnits(currentTurn)
    SyncBarbarianTechs()
end

function OnGameTurnEnded(turn)
    local currentTurn = turn or Game.GetCurrentGameTurn()
    ReconcileBarbarianCamps(currentTurn)
    ReconcileBarbarianUnits(currentTurn)
    SyncBarbarianTechs()
end

function OnPlayerTurnStarted(playerID)
    EnsureInitialCampMarkers()
    local pPlayer = Players[playerID]
    if pPlayer ~= nil and pPlayer:IsBarbarian() then
        local currentTurn = Game.GetCurrentGameTurn()
        SyncBarbarianTechs()
        ReconcileBarbarianCamps(currentTurn)
        ReconcileBarbarianUnits(currentTurn)
    end
end

function OnPlayerTurnStartComplete(playerID)
    local pPlayer = Players[playerID]
    if pPlayer ~= nil and pPlayer:IsBarbarian() then
        local currentTurn = Game.GetCurrentGameTurn()
        ReconcileBarbarianCamps(currentTurn)
        ReconcileBarbarianUnits(currentTurn)
    end
end

function OnPlayerTurnEnded(playerID)
    local pPlayer = Players[playerID]
    if pPlayer ~= nil and pPlayer:IsBarbarian() then
        local currentTurn = Game.GetCurrentGameTurn()
        ReconcileBarbarianCamps(currentTurn)
        ReconcileBarbarianUnits(currentTurn)
    end
end

local function HandleBarbarianUnitSpawn(playerID, unitID)
    local pPlayer = Players[playerID]
    if pPlayer == nil or not pPlayer:IsBarbarian() then
        return
    end

    EnsureInitialCampMarkers()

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

    EvaluateNewBarbarianUnit(pUnit, Game.GetCurrentGameTurn())
end

function OnUnitCreated(playerID, unitID)
    HandleBarbarianUnitSpawn(playerID, unitID)
end

function OnUnitInitialized(playerID, unitID)
    HandleBarbarianUnitSpawn(playerID, unitID)
end

function OnUnitMoved(playerID, unitID)
    local pPlayer = Players[playerID]
    if pPlayer == nil then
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

    -- Clear camp quota properties as soon as any unit steps onto a dispersed camp plot.
    local pPlot = Map.GetPlot(pUnit:GetX(), pUnit:GetY())
    if pPlot ~= nil and pPlot:GetProperty("CGT_CampActive") == 1 then
        if BARB_CAMP_INDEX < 0 or pPlot:GetImprovementType() ~= BARB_CAMP_INDEX then
            pPlot:SetProperty("CGT_CampActive", nil)
            pPlot:SetProperty("CGT_CampSpawnCount", nil)
        end
    end
end

function OnTechnologyResearched(playerID, techIndex)
    if IsEligibleMajorPlayer(playerID) then
        SyncBarbarianTechs()
    end
end

-- ---------------------------------------------------------------------------
-- Initialization
-- ---------------------------------------------------------------------------
local function Initialize()
    GameEvents.OnGameTurnStarted.Add(OnGameTurnStarted)
    GameEvents.OnGameTurnEnded.Add(OnGameTurnEnded)
    GameEvents.PlayerTurnStarted.Add(OnPlayerTurnStarted)
    GameEvents.PlayerTurnStartComplete.Add(OnPlayerTurnStartComplete)
    GameEvents.OnPlayerTurnEnded.Add(OnPlayerTurnEnded)
    GameEvents.UnitCreated.Add(OnUnitCreated)
    GameEvents.UnitInitialized.Add(OnUnitInitialized)
    GameEvents.OnUnitMoved.Add(OnUnitMoved)
    GameEvents.OnTechnologyResearched.Add(OnTechnologyResearched)
end

Initialize()

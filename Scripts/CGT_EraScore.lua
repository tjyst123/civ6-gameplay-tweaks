-- ===========================================================================
-- CGT_EraScore.lua
-- Gameplay Script:
--   1. Grant +1 Era Score whenever a major civ completes a Technology or Civic
--      from an Era ahead of the current World Era.
--   2. Every 10 turns, grant +1 Era Score to the alive major civ(s) with the
--      highest per-turn net Gold income and highest per-turn Faith income.
--
-- Multiplayer safety:
--   Uses only deterministic synchronous GameEvents (no Events.* callbacks).
-- ===========================================================================

local CHECK_INTERVAL_TURNS = 10
local YIELD_TIE_EPSILON = 0.001

local NON_REPEATABLE_TECHS = {}
for row in GameInfo.Technologies() do
    if row.Repeatable ~= true and row.Repeatable ~= 1 then
        table.insert(NON_REPEATABLE_TECHS, row.Index)
    end
end
table.sort(NON_REPEATABLE_TECHS)

local NON_REPEATABLE_CIVICS = {}
for row in GameInfo.Civics() do
    if row.Repeatable ~= true and row.Repeatable ~= 1 then
        table.insert(NON_REPEATABLE_CIVICS, row.Index)
    end
end
table.sort(NON_REPEATABLE_CIVICS)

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

local function GetPlayerCapitalXY(pPlayer)
    if pPlayer == nil then
        return nil, nil
    end
    local pCities = pPlayer:GetCities()
    if pCities == nil then
        return nil, nil
    end
    local pCapital = pCities:GetCapitalCity()
    if pCapital ~= nil then
        return pCapital:GetX(), pCapital:GetY()
    end
    for _, pCity in pCities:Members() do
        if pCity ~= nil then
            return pCity:GetX(), pCity:GetY()
        end
    end
    return nil, nil
end

local function AwardEraScore(playerID, amount, locKey, arg1)
    local pGameEras = Game.GetEras()
    if pGameEras == nil then
        return
    end

    pGameEras:ChangePlayerEraScore(playerID, amount)

    local pPlayer = Players[playerID]
    if pPlayer ~= nil and pPlayer:IsHuman() then
        local capX, capY = GetPlayerCapitalXY(pPlayer)
        if capX ~= nil and capY ~= nil then
            local msg = Locale.Lookup(locKey, arg1)
            Game.AddWorldViewText(0, msg, capX, capY, 0)
        end
    end
end

-- ---------------------------------------------------------------------------
-- 1. Ahead-of-Era Tech / Civic Completion (+1 Era Score)
-- ---------------------------------------------------------------------------
local function EvaluateAheadOfEraCompletion(playerID, itemIndex, itemTable, propPrefix, locKey)
    if itemIndex == nil or not IsEligibleMajorPlayer(playerID) then
        return
    end

    local itemInfo = itemTable[itemIndex]
    if itemInfo == nil or itemInfo.EraType == nil then
        return
    end

    local itemEraInfo = GameInfo.Eras[itemInfo.EraType]
    local pGameEras = Game.GetEras()
    if itemEraInfo == nil or pGameEras == nil then
        return
    end

    local currentWorldEra = pGameEras:GetCurrentEra()
    if currentWorldEra == nil then
        return
    end
    local curEraInfo = GameInfo.Eras[currentWorldEra]
    local curOrder = curEraInfo and (curEraInfo.ChronologyIndex or curEraInfo.Index) or currentWorldEra
    local itemOrder = itemEraInfo.ChronologyIndex or itemEraInfo.Index
    if itemOrder <= curOrder then
        return
    end

    local pPlayer = Players[playerID]
    local isRepeatable = (itemInfo.Repeatable == true or itemInfo.Repeatable == 1)
    if not isRepeatable then
        local propKey = propPrefix .. tostring(itemIndex)
        if pPlayer:GetProperty(propKey) == 1 then
            return
        end
        pPlayer:SetProperty(propKey, 1)
    end

    AwardEraScore(playerID, 1, locKey, Locale.Lookup(itemInfo.Name))
end

function EvaluateTechEraScore(playerID, techIndex)
    EvaluateAheadOfEraCompletion(
        playerID,
        techIndex,
        GameInfo.Technologies,
        "CGT_EraTech_",
        "LOC_CGT_WORLDTEXT_ERA_AHEAD_TECH"
    )
end

function EvaluateCivicEraScore(playerID, civicIndex)
    EvaluateAheadOfEraCompletion(
        playerID,
        civicIndex,
        GameInfo.Civics,
        "CGT_EraCivic_",
        "LOC_CGT_WORLDTEXT_ERA_AHEAD_CIVIC"
    )
end

-- Catch-all scan for techs/civics granted outside normal completion
-- (e.g., Goody Huts, Great Scientists, Spies, Babylon Eurekas).
function CheckPlayerAheadOfEraProgress(playerID)
    if not IsEligibleMajorPlayer(playerID) then
        return
    end

    local pPlayer = Players[playerID]
    local pTechs = pPlayer:GetTechs()
    if pTechs ~= nil then
        for _, techIndex in ipairs(NON_REPEATABLE_TECHS) do
            if pTechs:HasTech(techIndex) then
                EvaluateTechEraScore(playerID, techIndex)
            end
        end
    end

    local pCulture = pPlayer:GetCulture()
    if pCulture ~= nil then
        for _, civicIndex in ipairs(NON_REPEATABLE_CIVICS) do
            if pCulture:HasCivic(civicIndex) then
                EvaluateCivicEraScore(playerID, civicIndex)
            end
        end
    end
end

function OnGameTurnEnded()
    for _, playerID in ipairs(PlayerManager.GetAliveMajorIDs()) do
        CheckPlayerAheadOfEraProgress(playerID)
    end
end

-- ---------------------------------------------------------------------------
-- 2. Every 10 Turns: Top Net Gold/Turn & Top Faith/Turn (+1 Era Score each)
-- ---------------------------------------------------------------------------
function OnGameTurnStarted()
    local currentTurn = Game.GetCurrentGameTurn()
    local startTurn = GameConfiguration.GetStartTurn()
    if currentTurn <= startTurn or (currentTurn % CHECK_INTERVAL_TURNS) ~= 0 then
        return
    end

    -- Save/load deduplication guard for the exact turn.
    if Game:GetProperty("CGT_LastYieldEraCheckTurn") == currentTurn then
        return
    end
    Game:SetProperty("CGT_LastYieldEraCheckTurn", currentTurn)

    local entries = {}
    local maxGold = -math.huge
    local maxFaith = -math.huge

    for _, playerID in ipairs(PlayerManager.GetAliveMajorIDs()) do
        if IsEligibleMajorPlayer(playerID) then
            local pPlayer = Players[playerID]
            local pTreasury = pPlayer:GetTreasury()
            local pReligion = pPlayer:GetReligion()

            local netGold = 0
            if pTreasury ~= nil then
                netGold = (pTreasury:GetGoldYield() or 0) - (pTreasury:GetTotalMaintenance() or 0)
            end

            local faithYield = 0
            if pReligion ~= nil then
                faithYield = pReligion:GetFaithYield() or 0
            end

            if netGold > maxGold then
                maxGold = netGold
            end
            if faithYield > maxFaith then
                maxFaith = faithYield
            end

            table.insert(entries, {
                playerID = playerID,
                netGold = netGold,
                faithYield = faithYield
            })
        end
    end

    if #entries == 0 then
        return
    end

    if maxGold > YIELD_TIE_EPSILON then
        for _, entry in ipairs(entries) do
            if math.abs(entry.netGold - maxGold) <= YIELD_TIE_EPSILON then
                AwardEraScore(entry.playerID, 1, "LOC_CGT_WORLDTEXT_ERA_GOLD_LEADER", math.floor(entry.netGold + 0.5))
            end
        end
    end

    if maxFaith > YIELD_TIE_EPSILON then
        for _, entry in ipairs(entries) do
            if math.abs(entry.faithYield - maxFaith) <= YIELD_TIE_EPSILON then
                AwardEraScore(entry.playerID, 1, "LOC_CGT_WORLDTEXT_ERA_FAITH_LEADER", math.floor(entry.faithYield + 0.5))
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Initialization
-- ---------------------------------------------------------------------------
local function Initialize()
    GameEvents.OnTechnologyResearched.Add(EvaluateTechEraScore)
    GameEvents.OnCivicCulturevated.Add(EvaluateCivicEraScore)
    GameEvents.PlayerTurnStartComplete.Add(CheckPlayerAheadOfEraProgress)
    GameEvents.OnPlayerTurnEnded.Add(CheckPlayerAheadOfEraProgress)
    GameEvents.OnGameTurnEnded.Add(OnGameTurnEnded)
    GameEvents.OnGameTurnStarted.Add(OnGameTurnStarted)
end

Initialize()

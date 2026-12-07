-- ===========================================================================
-- CGT_EraScore.lua
-- Gameplay Script:
--   1. Grant +1 Era Score whenever a major civ completes a Technology or Civic
--      from an Era ahead of the current World Era.
--   2. Every 10 turns, grant +1 Era Score to the alive major civ(s) with the
--      highest per-turn net Gold income and highest per-turn Faith income.
-- ===========================================================================

local CHECK_INTERVAL_TURNS = 10
local YIELD_TIE_EPSILON = 0.001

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
function OnResearchCompleted(playerID, techIndex, bCancelled)
    if bCancelled or not IsEligibleMajorPlayer(playerID) then
        return
    end

    local techInfo = GameInfo.Technologies[techIndex]
    if techInfo == nil or techInfo.EraType == nil then
        return
    end

    local techEraInfo = GameInfo.Eras[techInfo.EraType]
    local pGameEras = Game.GetEras()
    if techEraInfo == nil or pGameEras == nil then
        return
    end

    local currentWorldEra = pGameEras:GetCurrentEra()
    if currentWorldEra == nil then
        return
    end
    local curEraInfo = GameInfo.Eras[currentWorldEra]
    local curOrder = curEraInfo and (curEraInfo.ChronologyIndex or curEraInfo.Index) or currentWorldEra
    local techOrder = techEraInfo.ChronologyIndex or techEraInfo.Index
    if techOrder <= curOrder then
        return
    end

    local pPlayer = Players[playerID]
    local isRepeatable = (techInfo.Repeatable == true or techInfo.Repeatable == 1)
    if not isRepeatable then
        local propKey = "CGT_EraTech_" .. tostring(techIndex)
        if pPlayer:GetProperty(propKey) == 1 then
            return
        end
        pPlayer:SetProperty(propKey, 1)
    end

    AwardEraScore(playerID, 1, "LOC_CGT_WORLDTEXT_ERA_AHEAD_TECH", Locale.Lookup(techInfo.Name))
end

function OnCivicCompleted(playerID, civicIndex, bCancelled)
    if bCancelled or not IsEligibleMajorPlayer(playerID) then
        return
    end

    local civicInfo = GameInfo.Civics[civicIndex]
    if civicInfo == nil or civicInfo.EraType == nil then
        return
    end

    local civicEraInfo = GameInfo.Eras[civicInfo.EraType]
    local pGameEras = Game.GetEras()
    if civicEraInfo == nil or pGameEras == nil then
        return
    end

    local currentWorldEra = pGameEras:GetCurrentEra()
    if currentWorldEra == nil then
        return
    end
    local curEraInfo = GameInfo.Eras[currentWorldEra]
    local curOrder = curEraInfo and (curEraInfo.ChronologyIndex or curEraInfo.Index) or currentWorldEra
    local civicOrder = civicEraInfo.ChronologyIndex or civicEraInfo.Index
    if civicOrder <= curOrder then
        return
    end

    local pPlayer = Players[playerID]
    local isRepeatable = (civicInfo.Repeatable == true or civicInfo.Repeatable == 1)
    if not isRepeatable then
        local propKey = "CGT_EraCivic_" .. tostring(civicIndex)
        if pPlayer:GetProperty(propKey) == 1 then
            return
        end
        pPlayer:SetProperty(propKey, 1)
    end

    AwardEraScore(playerID, 1, "LOC_CGT_WORLDTEXT_ERA_AHEAD_CIVIC", Locale.Lookup(civicInfo.Name))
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
    Events.ResearchCompleted.Add(OnResearchCompleted)
    Events.CivicCompleted.Add(OnCivicCompleted)
    GameEvents.OnGameTurnStarted.Add(OnGameTurnStarted)
end

Initialize()

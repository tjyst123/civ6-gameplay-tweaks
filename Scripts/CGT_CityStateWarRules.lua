-- ===========================================================================
-- CGT_CityStateWarRules.lua
-- Gameplay Script:
--   Keep war declarations on a city-state aligned with whether the attacker
--   can currently declare war on that city-state's suzerain.
--
--   War on the city-state remains independent: this script only blocks or
--   permits the city-state declaration and never declares war on its suzerain.
--
-- Multiplayer safety:
--   All shared capital plot property writes execute strictly inside synchronous
--   GameEvents handlers (including GameEvents.CGT_RefreshCityStateWarLocks
--   triggered via replicated PlayerOperations.EXECUTE_SCRIPT from
--   UI/CGT_CityStateWarSync.lua). Never subscribes to Events.* or mutates
--   state at script load time.
-- ===========================================================================

local CAPITAL_LOCK_PREFIX = "CGT_CS_WAR_BLOCK_"

local MINOR_CIV_TYPES = {}
for row in GameInfo.Civilizations() do
    if row.StartingCivilizationLevelType == "CIVILIZATION_LEVEL_CITY_STATE" then
        table.insert(MINOR_CIV_TYPES, row.CivilizationType)
    end
end
table.sort(MINOR_CIV_TYPES)

local function IsEligibleMajor(playerID)
    local pPlayer = Players[playerID]
    if pPlayer == nil or not pPlayer:IsAlive() or not pPlayer:IsMajor() then
        return false
    end

    local pConfig = PlayerConfigurations[playerID]
    if pConfig ~= nil and pConfig:GetLeaderTypeName() == "LEADER_SPECTATOR" then
        return false
    end
    return true
end

local function CanDeclareOnSuzerain(attackerID, suzerainID)
    if suzerainID == nil or suzerainID == -1 or suzerainID == attackerID then
        return true
    end
    if not IsEligibleMajor(suzerainID) then
        return true
    end

    local pAttacker = Players[attackerID]
    local pDiplomacy = pAttacker and pAttacker:GetDiplomacy() or nil
    if pDiplomacy == nil then
        return true
    end

    -- Being at war with the suzerain also permits war on its city-states.
    -- CanDeclareWarOn returns false in that state because war already exists.
    if pDiplomacy:IsAtWarWith(suzerainID) then
        return true
    end
    return pDiplomacy:CanDeclareWarOn(suzerainID)
end

local function GetCapitalPlot(playerID)
    local pPlayer = Players[playerID]
    local pCities = pPlayer and pPlayer:GetCities() or nil
    local pCapital = pCities and pCities:GetCapitalCity() or nil
    if pCapital == nil then
        return nil
    end
    return Map.GetPlot(pCapital:GetX(), pCapital:GetY())
end

local function RefreshCityStateWarLocksForPlayer(playerID)
    if not IsEligibleMajor(playerID) then
        return
    end

    local pCapitalPlot = GetCapitalPlot(playerID)
    if pCapitalPlot == nil then
        return
    end

    local blockedMinorTypes = {}
    for _, pMinor in ipairs(PlayerManager.GetAliveMinors()) do
        local pInfluence = pMinor:GetInfluence()
        if pInfluence ~= nil and pInfluence:CanReceiveInfluence() then
            local suzerainID = pInfluence:GetSuzerain()
            if suzerainID ~= -1 and not CanDeclareOnSuzerain(playerID, suzerainID) then
                local minorID = pMinor:GetID()
                local pMinorConfig = PlayerConfigurations[minorID]
                if pMinorConfig ~= nil then
                    blockedMinorTypes[pMinorConfig:GetCivilizationTypeName()] = true
                end
            end
        end
    end

    for _, civilizationType in ipairs(MINOR_CIV_TYPES) do
        local propertyName = CAPITAL_LOCK_PREFIX .. civilizationType
        local value = blockedMinorTypes[civilizationType] and 1 or 0
        if pCapitalPlot:GetProperty(propertyName) ~= value then
            pCapitalPlot:SetProperty(propertyName, value)
        end
    end
end

function RefreshCityStateWarLocks()
    for _, playerID in ipairs(PlayerManager.GetAliveMajorIDs()) do
        RefreshCityStateWarLocksForPlayer(playerID)
    end
end

function OnRequestRefreshCityStateWarLocks(playerID, kParameters)
    RefreshCityStateWarLocks()
end

local function RegisterHandlers()
    GameEvents.CGT_RefreshCityStateWarLocks.Add(OnRequestRefreshCityStateWarLocks)
    GameEvents.OnGameTurnStarted.Add(RefreshCityStateWarLocks)
    GameEvents.OnGameTurnEnded.Add(RefreshCityStateWarLocks)
    GameEvents.PlayerTurnStarted.Add(RefreshCityStateWarLocks)
    GameEvents.PlayerTurnStartComplete.Add(RefreshCityStateWarLocks)
    GameEvents.OnPlayerTurnEnded.Add(RefreshCityStateWarLocks)
    GameEvents.CityBuilt.Add(RefreshCityStateWarLocks)
    GameEvents.CityConquered.Add(RefreshCityStateWarLocks)
    GameEvents.OnPlayerGaveInfluenceToken.Add(RefreshCityStateWarLocks)
end

RegisterHandlers()

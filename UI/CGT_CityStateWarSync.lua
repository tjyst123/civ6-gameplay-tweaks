-- ===========================================================================
-- CGT_CityStateWarSync.lua
-- UI Context Script:
--   Replicates mid-turn diplomacy, alliance, influence, liberation, and capital
--   changes to Gameplay via PlayerOperations.EXECUTE_SCRIPT so City-State war
--   locks stay synchronized in both single-player and multiplayer matches.
--   Never mutates gameplay state directly from Events.* callbacks.
-- ===========================================================================

local m_NeedsSync = false
local m_MarkedTurn = -1

local function IsHumanPlayer(playerID)
    if playerID == nil or playerID < 0 then
        return false
    end
    local pPlayer = Players[playerID]
    return pPlayer ~= nil and pPlayer:IsHuman()
end

local function IsLocalHumanActive(localPlayerID)
    if localPlayerID == nil or localPlayerID < 0 then
        return false
    end
    local pPlayer = Players[localPlayerID]
    if pPlayer == nil or not pPlayer:IsAlive() or not pPlayer:IsHuman() then
        return false
    end
    local pConfig = PlayerConfigurations[localPlayerID]
    if pConfig ~= nil and pConfig:GetLeaderTypeName() == "LEADER_SPECTATOR" then
        return false
    end
    return pPlayer:IsTurnActive() == true
end

local function ShouldTriggerForPlayers(p1, p2)
    local localPlayerID = Game.GetLocalPlayer()
    if localPlayerID == nil or localPlayerID < 0 then
        return false
    end

    local pLocalConfig = PlayerConfigurations[localPlayerID]
    if pLocalConfig ~= nil and pLocalConfig:GetLeaderTypeName() == "LEADER_SPECTATOR" then
        return false
    end

    if not GameConfiguration.IsAnyMultiplayer() then
        return true
    end

    if p1 == localPlayerID or p2 == localPlayerID then
        return true
    end

    if p1 == nil and p2 == nil then
        return IsLocalHumanActive(localPlayerID)
    end

    if not IsHumanPlayer(p1) and not IsHumanPlayer(p2) then
        local hostID = (Network ~= nil and Network.GetGameHostPlayerID ~= nil) and Network.GetGameHostPlayerID() or 0
        return hostID == localPlayerID
    end

    return false
end

local function MarkNeedsSync(p1, p2)
    if not ShouldTriggerForPlayers(p1, p2) then
        return
    end
    m_NeedsSync = true
    m_MarkedTurn = Game.GetCurrentGameTurn()
end

local function FlushSyncRequest()
    if not m_NeedsSync then
        return
    end

    local localPlayerID = Game.GetLocalPlayer()
    if not IsLocalHumanActive(localPlayerID) then
        return
    end

    m_NeedsSync = false
    m_MarkedTurn = -1

    local kParameters = {}
    kParameters.OnStart = "CGT_RefreshCityStateWarLocks"
    UI.RequestPlayerOperation(localPlayerID, PlayerOperations.EXECUTE_SCRIPT, kParameters)
end

local function OnLocalPlayerTurnBegin()
    if not m_NeedsSync then
        return
    end
    if Game.GetCurrentGameTurn() == m_MarkedTurn then
        FlushSyncRequest()
    else
        m_NeedsSync = false
        m_MarkedTurn = -1
    end
end

local function OnTwoPlayerEvent(p1, p2)
    MarkNeedsSync(p1, p2)
end

local function OnSinglePlayerEvent(playerID)
    MarkNeedsSync(playerID, nil)
end

local function Initialize()
    Events.AllianceAvailable.Add(OnTwoPlayerEvent)
    Events.AllianceEnded.Add(OnTwoPlayerEvent)
    Events.DiplomacyDeclareWar.Add(OnTwoPlayerEvent)
    Events.DiplomacyMakePeace.Add(OnTwoPlayerEvent)
    Events.DiplomacyRelationshipChanged.Add(OnTwoPlayerEvent)
    Events.InfluenceGiven.Add(OnTwoPlayerEvent)

    Events.InfluenceChanged.Add(OnSinglePlayerEvent)
    Events.CapitalCityChanged.Add(OnSinglePlayerEvent)
    Events.CityLiberated.Add(OnSinglePlayerEvent)
    Events.PlayerDefeat.Add(OnSinglePlayerEvent)

    Events.LocalPlayerTurnBegin.Add(OnLocalPlayerTurnBegin)
    Events.GameCoreEventPublishComplete.Add(FlushSyncRequest)
end

Initialize()

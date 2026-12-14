-- Civ6 Gameplay Tweaks - Gathering Storm Database Adjustments
-- Raise native threshold to 100% so the C++ engine does not grant Barbarians technologies
-- ahead of the alive-major-civ average enforced by Scripts/CGT_Barbarians.lua.
UPDATE GlobalParameters SET Value = 100 WHERE Name = 'BARBARIAN_TECH_PERCENT';

-- Reduce the AI's baseline valuation of every Great Person class to half of
-- the game's current value. Leader agendas and victory strategies remain
-- relative modifiers on top of this lower baseline.
UPDATE PseudoYields
SET DefaultValue = DefaultValue * 0.5
WHERE PseudoYieldType LIKE 'PSEUDOYIELD_GPP_%';

-- ===========================================================================
-- City-State War Rules (Single-Player & Multiplayer)
-- ===========================================================================
-- A major civilization may declare war on another civilization's city-state
-- only when it can declare war on that city-state's suzerain (or is already at
-- war with the suzerain). Scripts/CGT_CityStateWarRules.lua writes this result
-- to a property on each attacker's capital plot; these dynamic modifiers attach
-- via BUILDING_PALACE (only capitals, minimizing DynamicModifier AutoArchives)
-- and turn that property into an engine-level ban for the matching city-state.

-- Ban the normal city-state declaration action.
INSERT INTO Modifiers (ModifierId, ModifierType)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_BAN_MINOR',
    'MODIFIER_PLAYER_ADJUST_BANNED_DIPLOMATIC_ACTION_SPECIFIC_CIVILIZATION'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO ModifierArguments (ModifierId, Name, Value)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_BAN_MINOR',
    'CivilizationType',
    CivilizationType
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO ModifierArguments (ModifierId, Name, Value)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_BAN_MINOR',
    'DiplomaticActionType',
    'DIPLOACTION_DECLARE_WAR_MINOR_CIV'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

-- Also block the surprise-war action used by unit attacks and AI war logic.
INSERT INTO Modifiers (ModifierId, ModifierType)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_BAN_SURPRISE',
    'MODIFIER_PLAYER_ADJUST_BANNED_DIPLOMATIC_ACTION_SPECIFIC_CIVILIZATION'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO ModifierArguments (ModifierId, Name, Value)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_BAN_SURPRISE',
    'CivilizationType',
    CivilizationType
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO ModifierArguments (ModifierId, Name, Value)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_BAN_SURPRISE',
    'DiplomaticActionType',
    'DIPLOACTION_DECLARE_SURPRISE_WAR'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

-- Attach the two bans only to the attacker's team while the matching capital
-- plot property is set. The dynamic requirement is removed when the property is
-- reset to zero after the suzerain becomes attackable again.
INSERT INTO RequirementSets (RequirementSetId, RequirementSetType)
VALUES ('CGT_PLAYER_IS_TEAM_MEMBER', 'REQUIREMENTSET_TEST_ALL');

INSERT INTO RequirementSetRequirements (RequirementSetId, RequirementId)
VALUES ('CGT_PLAYER_IS_TEAM_MEMBER', 'REQUIRES_IS_TEAM_MEMBER');

INSERT INTO RequirementSets (RequirementSetId, RequirementSetType)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_OWNER_REQUIREMENTS',
    'REQUIREMENTSET_TEST_ALL'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO RequirementSetRequirements (RequirementSetId, RequirementId)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_OWNER_REQUIREMENTS',
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_PROPERTY'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO Requirements (RequirementId, RequirementType)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_PROPERTY',
    'REQUIREMENT_PLOT_PROPERTY_MATCHES'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO RequirementArguments (RequirementId, Name, Value)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_PROPERTY',
    'PropertyName',
    'CGT_CS_WAR_BLOCK_' || CivilizationType
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO RequirementArguments (RequirementId, Name, Value)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_PROPERTY',
    'PropertyMinimum',
    1
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO Modifiers (ModifierId, ModifierType, OwnerRequirementSetId, SubjectRequirementSetId)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_ATTACH_MINOR',
    'MODIFIER_ALL_PLAYERS_ATTACH_MODIFIER',
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_OWNER_REQUIREMENTS',
    'CGT_PLAYER_IS_TEAM_MEMBER'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO ModifierArguments (ModifierId, Name, Value)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_ATTACH_MINOR',
    'ModifierId',
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_BAN_MINOR'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO Modifiers (ModifierId, ModifierType, OwnerRequirementSetId, SubjectRequirementSetId)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_ATTACH_SURPRISE',
    'MODIFIER_ALL_PLAYERS_ATTACH_MODIFIER',
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_OWNER_REQUIREMENTS',
    'CGT_PLAYER_IS_TEAM_MEMBER'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO ModifierArguments (ModifierId, Name, Value)
SELECT
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_ATTACH_SURPRISE',
    'ModifierId',
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_BAN_SURPRISE'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

-- Attach only to BUILDING_PALACE (major civ capitals) instead of DISTRICT_CITY_CENTER
-- so non-capital cities do not instantiate 96 unnecessary DynamicModifiers.
INSERT INTO BuildingModifiers (BuildingType, ModifierId)
SELECT
    'BUILDING_PALACE',
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_ATTACH_MINOR'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

INSERT INTO BuildingModifiers (BuildingType, ModifierId)
SELECT
    'BUILDING_PALACE',
    'CGT_CS_WAR_BLOCK_' || CivilizationType || '_ATTACH_SURPRISE'
FROM Civilizations
WHERE StartingCivilizationLevelType = 'CIVILIZATION_LEVEL_CITY_STATE';

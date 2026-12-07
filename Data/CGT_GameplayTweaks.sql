-- Civ6 Gameplay Tweaks - Gathering Storm Database Adjustments
-- Raise native threshold to 100% so the C++ engine does not grant Barbarians technologies
-- ahead of the alive-major-civ average enforced by Scripts/CGT_Barbarians.lua.
UPDATE GlobalParameters SET Value = 100 WHERE Name = 'BARBARIAN_TECH_PERCENT';

-- ============================================================================
-- Reforge Master NPC (docs/REFORGE_PLAN.md, Stage 3)
-- Appearance cloned from an existing enchanting trainer (entry 19252) --
-- "use any NPC for now" per design notes; not a final visual choice.
-- No spawn rows on purpose: each server places the NPC where it wants with
-- `.npc add 601107`. Re-applied by scripts/update (safe: spawns placed with
-- .npc add live in the `creature` table, which this file never touches).
--
-- Translations: the core sends the *_locale rows matching each player's
-- client language (deDE, zhCN, zhTW here; machine drafts, corrections
-- welcome). The two gossip options come from gossip_menu_option so they can
-- be translated; ReforgeMasterNPC.cpp adds them by MenuID/OptionID.
-- ============================================================================

SET NAMES utf8mb4;

DELETE FROM `creature_template`         WHERE `entry`      = 601107;
DELETE FROM `creature_template_locale`  WHERE `entry`      = 601107;
DELETE FROM `creature_template_model`   WHERE `CreatureID` = 601107;
DELETE FROM `npc_text`                  WHERE `ID`         = 601107;
DELETE FROM `npc_text_locale`           WHERE `ID`         = 601107;
DELETE FROM `gossip_menu`               WHERE `MenuID`     = 601107;
DELETE FROM `gossip_menu_option`        WHERE `MenuID`     = 601107;
DELETE FROM `gossip_menu_option_locale` WHERE `MenuID`     = 601107;

INSERT INTO `creature_template`
    (`entry`, `name`, `subname`, `gossip_menu_id`, `minlevel`, `maxlevel`, `exp`,
     `faction`, `npcflag`, `speed_walk`, `speed_run`, `speed_swim`, `speed_flight`,
     `detection_range`, `unit_class`, `unit_flags`, `unit_flags2`, `type`,
     `HealthModifier`, `ManaModifier`, `ArmorModifier`, `ExperienceModifier`,
     `RegenHealth`, `flags_extra`, `ScriptName`)
VALUES
    (601107, 'Reforge Master', 'Affix Reforging', 601107, 80, 80, 0,
     35, 1, 1, 1.14286, 1, 1,
     20, 8, 33024, 2048, 7,
     1, 1, 1, 1,
     1, 2, 'npc_reforge_master');

INSERT INTO `creature_template_model`
    (`CreatureID`, `Idx`, `CreatureDisplayID`, `DisplayScale`, `Probability`)
VALUES
    (601107, 0, 18773, 1, 1);

INSERT INTO `npc_text` (`ID`, `text0_0`, `text0_1`, `Probability0`)
VALUES
    (601107,
     'Ah, another adventurer seeking to bend fate to their will. Bring me an item bearing affixes you would like reshaped, and for a fee I will let you see new possibilities within it. Or, if it is your own potential you wish to examine, I keep careful record of your growth as well -- ask, and I will show you what you have become.',
     'Ah, another adventurer seeking to bend fate to their will. Bring me an item bearing affixes you would like reshaped, and for a fee I will let you see new possibilities within it. Or, if it is your own potential you wish to examine, I keep careful record of your growth as well -- ask, and I will show you what you have become.',
     1);

INSERT INTO `gossip_menu` (`MenuID`, `TextID`)
VALUES
    (601107, 601107);

-- OptionID 0 = Reforge, 1 = Progression (must match ReforgeMasterNPC.cpp).
INSERT INTO `gossip_menu_option`
    (`MenuID`, `OptionID`, `OptionIcon`, `OptionText`, `OptionType`, `OptionNpcFlag`)
VALUES
    (601107, 0, 0, 'Reforge',     1, 1),
    (601107, 1, 0, 'Progression', 1, 1);

INSERT INTO `creature_template_locale` (`entry`, `locale`, `Name`, `Title`)
VALUES
    (601107, 'deDE', 'Umschmiedemeister', 'Affix-Umschmiedung'),
    (601107, 'zhCN', '重铸大师',          '词缀重铸'),
    (601107, 'zhTW', '重鑄大師',          '詞綴重鑄');

INSERT INTO `npc_text_locale` (`ID`, `Locale`, `Text0_0`, `Text0_1`)
VALUES
    (601107, 'deDE',
     'Ah, noch ein Abenteurer, der das Schicksal seinem Willen beugen will. Bringt mir einen Gegenstand mit Affixen, die Ihr neu geformt sehen wollt, und gegen eine Gebühr lasse ich Euch neue Möglichkeiten darin erkennen. Oder wollt Ihr Euer eigenes Potenzial ergründen? Auch über Euer Wachstum führe ich sorgfältig Buch -- fragt, und ich zeige Euch, was aus Euch geworden ist.',
     'Ah, noch ein Abenteurer, der das Schicksal seinem Willen beugen will. Bringt mir einen Gegenstand mit Affixen, die Ihr neu geformt sehen wollt, und gegen eine Gebühr lasse ich Euch neue Möglichkeiten darin erkennen. Oder wollt Ihr Euer eigenes Potenzial ergründen? Auch über Euer Wachstum führe ich sorgfältig Buch -- fragt, und ich zeige Euch, was aus Euch geworden ist.'),
    (601107, 'zhCN',
     '啊，又一位想让命运屈从于自己意志的冒险者。把你想重新塑造词缀的物品交给我，只需付一笔费用，我就让你看到其中新的可能。又或者，你想审视的是自己的潜力？你的成长我也一直仔细记录着——开口问吧，我会让你看看你已成为怎样的人。',
     '啊，又一位想让命运屈从于自己意志的冒险者。把你想重新塑造词缀的物品交给我，只需付一笔费用，我就让你看到其中新的可能。又或者，你想审视的是自己的潜力？你的成长我也一直仔细记录着——开口问吧，我会让你看看你已成为怎样的人。'),
    (601107, 'zhTW',
     '啊，又一位想讓命運屈從於自己意志的冒險者。把你想重新塑造詞綴的物品交給我，只需付一筆費用，我就讓你看見其中新的可能。又或者，你想審視的是自己的潛力？你的成長我也一直仔細記錄著——開口問吧，我會讓你看看你已成為怎樣的人。',
     '啊，又一位想讓命運屈從於自己意志的冒險者。把你想重新塑造詞綴的物品交給我，只需付一筆費用，我就讓你看見其中新的可能。又或者，你想審視的是自己的潛力？你的成長我也一直仔細記錄著——開口問吧，我會讓你看看你已成為怎樣的人。');

-- Option names match the addon's own words (Locales/*.lua REFORGE, PROG_TITLE).
INSERT INTO `gossip_menu_option_locale` (`MenuID`, `OptionID`, `Locale`, `OptionText`)
VALUES
    (601107, 0, 'deDE', 'Umschmieden'),
    (601107, 1, 'deDE', 'Spielerfortschritt'),
    (601107, 0, 'zhCN', '重铸'),
    (601107, 1, 'zhCN', '玩家进阶'),
    (601107, 0, 'zhTW', '重鑄'),
    (601107, 1, 'zhTW', '玩家進階');

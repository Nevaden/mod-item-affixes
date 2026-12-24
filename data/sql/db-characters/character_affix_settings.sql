-- Per-player Item Affixes options, set from the addon's options panel
-- (Interface > AddOns > Item Affixes, or /affixes options).
CREATE TABLE IF NOT EXISTS `character_affix_settings` (
  `guid`      INT UNSIGNED     NOT NULL COMMENT 'characters.guid',
  `roll_mode` TINYINT UNSIGNED NOT NULL DEFAULT '0' COMMENT '0=server default (ItemAffixes.LootMode), 1=manual pick, 2=auto-roll',
  `bots_roll` TINYINT UNSIGNED NOT NULL DEFAULT '1' COMMENT '1=bots this player commands roll affixes on their gear',
  PRIMARY KEY (`guid`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='Per-player Item Affixes options';

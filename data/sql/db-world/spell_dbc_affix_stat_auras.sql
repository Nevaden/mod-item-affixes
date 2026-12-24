-- Hidden passive carrier auras for generic stat affixes (server-side only).
-- The amount is set in code (Aura::GetEffect(0)->ChangeAmount) to the summed
-- affix value, so the core keeps it through UpdateSpeed / UpdateMaxHealth,
-- instead of SetSpeed / SetMaxHealth which the core overwrites.
--
--   600010  Affix: Move Speed   EffectAura 129 = SPELL_AURA_MOD_SPEED_ALWAYS (player)
--   600011  Affix: Pet Health   EffectAura 133 = SPELL_AURA_MOD_INCREASE_HEALTH_PERCENT (pet)
--
--   Attributes   0xC0 = SPELL_ATTR0_PASSIVE | SPELL_ATTR0_DO_NOT_DISPLAY (passive auras are not sent to the client)
--   DurationIndex  21 = infinite, RangeIndex 1 = self, ImplicitTargetA_1 1 = TARGET_UNIT_CASTER
--   EquippedItemClass -1 = no item requirement

INSERT INTO `spell_dbc` (
    `ID`, `Attributes`, `CastingTimeIndex`, `DurationIndex`, `RangeIndex`,
    `EquippedItemClass`, `Effect_1`, `EffectBasePoints_1`, `ImplicitTargetA_1`, `EffectAura_1`,
    `SpellIconID`, `Name_Lang_enUS`, `Name_Lang_Mask`
) VALUES
    (600010, 192, 1, 21, 1, -1, 6, 0, 1, 129, 1, 'Affix: Move Speed', 1),
    (600011, 192, 1, 21, 1, -1, 6, 0, 1, 133, 1, 'Affix: Pet Health', 1)
ON DUPLICATE KEY UPDATE
    `Attributes`         = VALUES(`Attributes`),
    `CastingTimeIndex`   = VALUES(`CastingTimeIndex`),
    `DurationIndex`      = VALUES(`DurationIndex`),
    `RangeIndex`         = VALUES(`RangeIndex`),
    `EquippedItemClass`  = VALUES(`EquippedItemClass`),
    `Effect_1`           = VALUES(`Effect_1`),
    `EffectBasePoints_1` = VALUES(`EffectBasePoints_1`),
    `ImplicitTargetA_1`  = VALUES(`ImplicitTargetA_1`),
    `EffectAura_1`       = VALUES(`EffectAura_1`),
    `SpellIconID`        = VALUES(`SpellIconID`),
    `Name_Lang_enUS`     = VALUES(`Name_Lang_enUS`),
    `Name_Lang_Mask`     = VALUES(`Name_Lang_Mask`);

/*
 * CooldownCompat.h — one place for the spell-cooldown calls this module makes,
 * so it builds against both cooldown APIs AzerothCore has had:
 *
 *  - SpellHistory (ported from TrinityCore in AC #28578, Dec 2026): cooldowns live
 *    in Unit::GetSpellHistory(); Player::AddSpellCooldown / HasSpellCooldown /
 *    GetSpellCooldownDelay / RemoveSpellCooldown and Creature::m_CreatureSpellCooldowns
 *    are gone.
 *  - The older per-class API those names belonged to.
 *
 * Detected by whether SpellHistory.h exists, so no build flag is needed. Remove the
 * legacy branch once every core this module targets has SpellHistory.
 */

#ifndef MOD_ITEM_AFFIXES_COOLDOWN_COMPAT_H
#define MOD_ITEM_AFFIXES_COOLDOWN_COMPAT_H

#include "Creature.h"
#include "GameTime.h"
#include "Player.h"

#if __has_include("SpellHistory.h")
#include "SpellHistory.h"
#include <chrono>
#include <vector>
#define AFX_HAS_SPELL_HISTORY 1
#else
#define AFX_HAS_SPELL_HISTORY 0
#endif

namespace AfxCooldown
{
    // Remaining cooldown of spellId on player in ms (0 = ready).
    inline uint32 GetRemaining(Player* player, uint32 spellId)
    {
#if AFX_HAS_SPELL_HISTORY
        return player->GetSpellHistory()->GetRemainingCooldown(spellId);
#else
        return player->HasSpellCooldown(spellId) ? player->GetSpellCooldownDelay(spellId) : 0;
#endif
    }

    // Clears spellId's cooldown on the server and the player's action bar.
    inline void Clear(Player* player, uint32 spellId)
    {
#if AFX_HAS_SPELL_HISTORY
        player->GetSpellHistory()->ResetCooldown(spellId, true);
#else
        player->RemoveSpellCooldown(spellId, true);
#endif
    }

    // Puts spellId on cooldown for remainingMs, server-side and on the action bar.
    inline void Start(Player* player, uint32 spellId, uint32 remainingMs)
    {
#if AFX_HAS_SPELL_HISTORY
        player->GetSpellHistory()->AddCooldown(spellId, 0, std::chrono::milliseconds(remainingMs));
        // AddCooldown is server-side only; the old AddSpellCooldown(..., true) also told the client.
        WorldPacket data;
        player->BuildCooldownPacket(data, SPELL_COOLDOWN_FLAG_NONE, spellId, remainingMs);
        player->SendDirectMessage(&data);
#else
        player->AddSpellCooldown(spellId, 0, remainingMs, true);
#endif
    }

    // Shortens every active cooldown on a (pet) creature by reduceMs.
    // Callers should batch: with SpellHistory each changed cooldown sends the owner one
    // SMSG_MODIFY_COOLDOWN, which also keeps the pet bar's cooldown display correct.
    inline void ReduceAll(Creature* creature, uint32 reduceMs)
    {
        if (!reduceMs)
            return;
#if AFX_HAS_SPELL_HISTORY
        SpellHistory* history = creature->GetSpellHistory();
        // Collect first: ModifyCooldown erases entries that reach zero.
        std::vector<uint32> active;
        for (auto const& [spellId, entry] : history->GetSpellCooldowns())
            active.push_back(spellId);
        for (uint32 spellId : active)
            history->ModifyCooldown(spellId, -int32(reduceMs));
#else
        uint32 now = uint32(GameTime::GetGameTimeMS().count());
        for (auto& [spellId, cooldown] : creature->m_CreatureSpellCooldowns)
        {
            if (cooldown.end > now)
                cooldown.end = (cooldown.end > now + reduceMs) ? (cooldown.end - reduceMs) : now;
        }
#endif
    }
}

#endif // MOD_ITEM_AFFIXES_COOLDOWN_COMPAT_H

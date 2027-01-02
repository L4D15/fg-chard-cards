# Pathfinder 2E adapter

Living document for what ChatCards supports on the Pathfinder 2E ruleset
(PFRPG2) and how the adapter is wired. Adapter script:
`scripts/chatcards_pf2.lua` (`ChatCardsPF2`), gated on
`ChatCardsManager.isRuleset("PFRPG2")`. Written against PFRPG2 release 21c
(2026-10-06).

**Status: phases 1 to 3 of 4 done.** Phase 1 (roll, damage, applied and
notice cards), phase 2 (spell and activity cards with action rows,
activity result texts) and phase 3 (card buttons: Roll Damage on Strikes,
Apply Dying, Roll Recovery Check, Apply All Actions, the players-roll-
their-saves prompt, and the Hero Point reroll in the card's radial menu)
are done and verified in FG. Phase 4 is polish. Card buttons only offer an
action to whoever may take it; nothing is applied on its own, even where
the rules say it happens automatically.

The same scenes with and without ChatCards are in the
[README](../README.md#before-and-after).

## What gets a card

| In game | Card | Notes |
| --- | --- | --- |
| Strike / spell attack / combat maneuver | Roll card | Title "Melee Strike", "Ranged Strike", "Spell Attack" or "Combat Maneuver". "Target: Goblin (AC 18)": the AC (and "vs 18") only on the GM's copy unless the target is on the players' side; the outcome reaches players only as SHRR allows, the GM's copy always has it (private card update). Modifier line: weapon bonus, Effects, MAP, range or volley penalty, and each entry of the modifier box by its own name ("Longbow +7 · Flanking +2"). Outcome Critical Hit / Hit / Miss / Critical Miss (only against a target, as in the ruleset). Pills: Nat 20 / Nat 1, Off-guard, Cover (lesser/greater), Concealed, Hidden, Blinded, Dazzled, Agile, Keen, Volley, the flat check DC a hit needs, and the weapon traits that change the roll or the hit (Agile, Backstabber, Deadly, Fatal, Forceful, Sweep, Volley…; the rest stay on the sheet). Strike 2/3 from the sheet show the MAP the stored total already includes (-5/-10, -4/-8 agile) |
| Miss-chance flat check (concealed DC 5, hidden DC 11) | Roll card | Title "Flat Check", "DC: 5 (Concealed)", the weapon, outcome Hit / Critical Hit / Miss |
| Skill and Perception checks | Roll card | Title "Athletics Check". "DC: 18" and the degree of success when the roll had a DC (the GM's action DC or the party sheet's). Pills: Nat 20/1, proficiency rank, Assurance, Assist, degree changes from SKILLRESULT effects |
| Initiative | Roll card | Title "Initiative", the skill it was rolled with on the modifier line, proficiency pill |
| Ability checks (party sheet) | Roll card | Title "Strength Check", DC and degree |
| Saving throw | Roll card | Title "Reflex Save", "DC: 22 vs Mage" for a save against a caster (an NPC's DC only on the GM's copy: players read "vs Mage"), degree. Pills: Nat 20/1, Basic, proficiency, the effect's traits. The host has the last word (Evasion, Improved Evasion, SAVERESULT effects, what the degree means for a basic save): it rewrites the card's outcome and adds Evasion / Half Damage / No Damage / Double Damage pills |
| Skill actions vs DC (Demoralize, Trip, Recall Knowledge…) | Roll card | Title from the action, "Target: Goblin" (or "Intimidation vs. Will"), modifier line, proficiency, MAP and trait pills. The degree arrives from the host, which works out the DC from the target's defense; the host's update also writes "Target: Goblin (Will DC 13)", the DC on the GM's copy only for NPC targets |
| Flat checks (persistent damage, NPC automation) | Roll card | "DC: 15", "Persistent damage: 1d6 fire", degree, Ends pill when the effect ends |
| Recovery check (dying PC) | Roll card | "DC: 12", degree. Pills: Dying 2 → 1, Stable, Wounded 0 → 1, Dead! |
| Damage roll | Damage card | Title "Damage" or "Critical Damage", weapon/spell and formula, per-type totals on the modifier line ("Slashing 9 · Slashing (critical) 6"). Pills: Critical, Deadly d8, Fatal d10, Half, Not Critical, Persistent 1d6 fire. Result drags onto a token to apply the total shown (the source's effects are not added again) A roll on several targets is one card that names them all ("Targets: Goblin 1, Goblin 2"), except those hidden in the combat tracker |
| Healing / temporary HP / shield repair | Heal card | Same shape; the pill names what is restored |
| Damage / healing applied | Applied card | "**Goblin** takes **12 damage**." / "recovers **8 HP**" / "gains **5 temporary HP**". Chips: the health status (Dying, Heavy…) first, then Shield Destroyed/Broken, Immune, Resisted, Weakness, No Damage / Half / Double (from a basic save), Shield Block, Shield absorbed, Temp HP absorbed, Not wounded. Notes: shield HP, excess damage, effect bonuses, Fast healing / Regeneration. The players' short copy reads "takes damage" |
| Turn | System card | "It's Valeros's turn (Speed 25 ft.)" and, with the RSHE option, "Effects: Hunt Prey, Precision (Hunter's Edge)": each effect by the character-sheet ability it comes from, else its plain-words name (the code stays in the combat tracker) |
| Hero Points | System card | "Valeros gains a Hero Point." (party sheet), "… now has no Hero Points.", "Valeros spends a Hero Point." (double-click on the sheet) |
| Effect applied | Effect card in plain words; the effect code stays in the combat tracker | "**Valeros** gains the effect **Frightened 2.**" with what it means under it ("-2 status penalty to all checks and DCs; drops by 1 at the end of each turn."). Conditions (Player Core wording, with their value), bonus tags (ATK, AC, SAVE, FORT/REF/WILL, SKILL with its skill, INIT, DMG, HEAL, ability checks, with bonus type), RESIST / WEAK / IMMUNE, cover, concealment, persistent damage, fast healing, regeneration. "Bless; ATK: 1 status" → **Bless**, "+1 status bonus to attack rolls."; several conditions get a line each. An effect with any clause it doesn't know (custom tags, IF/IFT conditions) shows only its name, or its whole text when it has none |
| Effect ends / expires / Frightened counts down / weaker persistent damage refused | Effect card | "The effect **Frightened 2** on **Valeros** was reduced to Frightened 1." / "… ended." / "… expired." / "… was not applied: a higher value exists." Named the same way as when applied, without the meaning |
| Spell cast (the sheet's Cast button, or the spell name's use button) | Power card | Title from the spell, with the cost when it spent Focus Points ("Elemental Toss (1 Focus Point)"). Folded description: Range / Area / Targets / Defense / Duration line, the effect text, Heightened. One row per rollable piece, rolled through `SpellManager.onSpellAction` like the sheet: Attack ("Ranged Spell +7", the real bonus), Save ("Ref DC 17 (B)"), Damage, Heal, Effect, Check. Row results: attack total tinted by hit/miss, each target's save total (green = saved, "Crit" on criticals, hidden from players as SHRR hides the save result), damage/heal total, ✓ for an applied effect, "DC 17" for an untargeted save. NPC casts are GM-only. One card per cast, however many targets it has |
| Activity use (the activity's use button: "Activity used = …") | Power card | Same card as a spell, sent by the host for the acting player (header names the player). Folded description: action cost and traits, Trigger, Requirements, the text, the four degrees. Rows as for spells; an action that applies on one degree (or range) sits in that degree's section, under a coloured header ("Critical Success", "Failure or worse"), with Apply All Actions after the sections. Once the check or save resolves, the sections each target landed in stay open with the targets' names on the header ("Success · Arabus, Lovreal") and the rest fold into "+ 2 other results" ("+ 2 results (none apply)" when none matched), which any client can open. Check rows read "Medicine DC 15" and get the check's total, in its degree's colour ("40 Crit ✓"; a check against a DC the host works out is written by the host). Effect rows say what the effect does, like the effect cards ("Bless (1 min): +1 status bonus to attack rolls") |
| Activity result text (`chatresult_*`, actions set to show it) | On the roll card | A "Result:" line with the activity's text for the degree (a critical falling back to its plain degree), added by the host with the degree; the chat message is dropped |
| Spell save with no target | Roll card | Title "Reflex Save", the spell, "17 / DC" in the result box, Basic / DC Effects / trait pills. Replaces PF2's `[SAVE VS]` line, which the d20 SAVE tag dropped |
| Everything else | Core cards | Generic rolls, effects applied/expired, table rolls, speech, story, system notices |

## Card buttons (phase 3)

A button only offers an action to whoever may take it (the GM, or the
owner of the character concerned); nothing is applied until it is pressed.

| Button | Card | Shown | Pressing it |
| --- | --- | --- | --- |
| Roll Damage / Roll Critical Damage | Strike card from a PC weapon | To the attacker's owner and the GM, on a Hit or Critical Hit, and also when the outcome is hidden from that client (SHRR), so the button does not give the result away | Rolls the weapon's damage the way its sheet button does. The card's outcome sets or clears the ruleset's crit state first, so the order the buttons are pressed in doesn't matter. The button becomes "Damage N" / "Critical damage N" on every copy of the card |
| Apply Dying N | Applied damage card of a PC at 0 HP, whose first note says why: "Down to 0 HP and unconscious: Dying 1" (with "(critical hit)" and "+ Wounded 1 = Dying 2" where they apply) | To the PC's owner and the GM, while `hp.dying` is 0 | Sets `hp.dying` to 1 (2 when the damage was critical) plus the PC's Wounded value, and adds Unconscious. The ruleset leaves this to the table |
| Apply (power card row: "By each target's result") | Spell or activity card, when the record has the sheet's Apply All Actions option | To whoever gets the card's rows | The ruleset's Apply All Actions (`SpellManager.onSpellAction` with `applyallactions` for an activity, `alleffects` on a spell's cast action): each target gets the Effect / Heal / Damage rows meant for the degree it rolled on the last check or save of that power |
| Roll Fortitude / Reflex / Will Save | A prompt card ("Arabus must roll a Reflex save against Electric Arc.", Basic pill) that replaces the notice of the `PCROLL` effect, when the "players roll their own saves" option (PCRL) is on and the GM triggers a save | To the target's owner and the GM, while the effect has no result yet | The ruleset's own save roll (`ActionSave.performRoll`), which picks up the PCROLL effect; the host resolves it against the DC only it knows. "Save rolled" once the effect carries its `[RES:...]` |
| Roll Recovery Check | A card under the turn card when the active PC is dying ("Dalia is Dying 1. Recovery check: flat DC 11") | To the PC's owner and the GM | The ruleset's recovery check (`ActionRecovery.performRoll`), which updates Dying/Wounded itself |

**Hero Point reroll** lives in the card's right-click menu ("Reroll with a
Hero Point"), not on a button, to keep the cards quiet. Offered on a PC's
attack, skill, save, skill-action, ability and initiative cards, on the
client that rolled them (it keeps the resolved roll, the last 50), to the
owner or the GM while the PC has Hero Points, once per card. It spends the
point as the sheet does (its own message, one point less) and throws the
same roll again through `ActionsManager.roll`: fresh dice, the same
modifiers and target, without running the modifier handlers twice. The new
card carries a "Hero Point" pill; the rules' "take the new result" is the
table's to honour.

Wiring: `CharManager.getWeaponAttackRollStructures` (wrap) tags the attack
action with its weapon's path; `ActionAttack.getRoll` (wrap) copies it to
the roll (`sCCWeapon`), and the Strike builder puts
`pf2_strikedamage:<path>` in the card's actions. `ActionDamage.getRoll`
(wrap) stamps a damage roll started from a card with that card's id, and
the damage handler reports the total back (`sendCardActionDone`). The
PCRL prompt is sent by the host (every client drops the effect notice):
the power's name comes from `EffectManagerPFRPG2.setPCRollData` (wrap),
since the ruleset keeps it in a local table by the effect's id. The
Dying and recovery buttons sit on locally formatted cards (from chat
messages), so a press shows as done on the pressing client; elsewhere,
Dying reads as applied from `hp.dying` itself.

## How it is wired

PF2 decides most degrees of success inside its result handlers and prints
them into chat text, often in a second message sent from the host. The
adapter keeps its d20 rolls on the core's generic path and fills their cards
with `ChatCardsCore.setRollCardBuilder` (`buildRollCard`, one builder per
roll type): it runs after the roll resolved, with `rRoll` mutated by the
ruleset (`sResult`, `sSaveResult`, `aMessages`, `nTarget`) and the messages
the handler sent. The card supersedes those messages (`sSupersede*`), so the
roll's own text never shows twice.

| Seam | What it captures |
| --- | --- |
| `ChatCardsCore.setRollCardBuilder` | Every roll type except damage/heal: attack, grapple, critconfirm, misschance, skill, init, ability, save, vsdc, flatcheck, recovery |
| `ActorManager2.getDefenseValue` (wrap) | The attack's AC (plus the defender's DEF effects, as `onAttack` adds them): the ruleset keeps it in a local. Stashed keyed by the roll table |
| `ActionSave.notifyApplySave` (wrap, roller) | Mints the save card's id (`rRoll.sCCCardId`) and lets it ride the desc to the host as `[CCCARD id]` (the OOB carries the desc, not custom fields) |
| `ActionSave.applySave` (wrap, host) | Strips the marker, runs the ruleset's resolution with `ActionsManager.outputResult` captured, and rewrites the card (`ChatCardsManager.sendCardFieldsUpdate`): final degree plus Evasion / damage pills. Sent to everyone only when the ruleset shows the result line to players (`getShowResultToPlayer`, not a dice-tower roll) |
| `ActionVsDC.notifyApplyVsDC` / `applyVsDC` (wraps) | Same as saves: the marker rides the `sDesc` argument; the degree closes the host's result line, unbracketed |
| Result handlers `damage` / `heal` (re-registered around `ActionDamage.onDamage` / `ActionHeal.onHeal`) | Card before resolution (the roll precedes its applied card), once per roll: the ruleset resolves a multi-target roll once per target and prints it for the first |
| Message formatters | Applied damage/healing, PF2's turn line, Hero Points, PF2's effect notices |
| `ChatCardsManager.setEffectDescriber` | The effect cards' name and meaning line (`describeEffect`), for the core's applied and expired notices and PF2's own |
| Result handler `cast` (replaces `ActionSpell.onSpellCast`) | The cast announcement becomes `ChatCardsCore.sendPowerCard` for the action's spell (`DB.getChild(nodeAction, "...")`), once per cast; a cast from a card row (marked roll) sends nothing |
| `ChatManager.Message` (wrap) | The spell-name use button prints the name (plus `[n FOCUS POINT]`) through it; when the text names one of the actor's spells, the power card replaces it. Not enough Focus Points keeps the native warning |
| Result handler `spellsave` (around `ActionSpell.onSpellSave`) | Targeted: the original (the target's save prompt). Untargeted: the DC card, and "DC n" into a card row |
| `ChatCardsCore.setPowerActionHandler` | The power card's rows: icon, text, tooltip and roll for PF2's action nodes (`getSpellActionIcon/Text/Tooltip`, `performSpellAction`); `setPowerRowBuilder` splits a cast into Attack and Save rows (subrolls `atk` / `save`), puts an action with a `resultstate` in that degree's section and Apply All Actions in the footer |
| `ChatCardsCore.setPowerRowGroups` | The degrees and ranges of `resultstate` as row sections (`_tRowGroups`); the Attack, Save and Check rows report each target's degree (`getDegreeOutcome`), so the card keeps that degree's section open and folds the rest |
| `ChatCardsCore.setPowerDescriptionBuilder` | The folded description from PF2's spell fields |
| Message formatter `Activity used = ` | The activity's use message (sent with a shortcut to the activity) becomes `sendPowerCard` from the host; every client drops the message |
| `ChatCardsCore.setPowerNameFormatter` | NPC spell names, stored in lower case, are capitalised on the card |
| `getActivityResultText` (in `onApplyVsDC` / `onApplySave`) | The activity result text, rebuilt from the action node like the ruleset does, rides the host's card update as `sResult1` |
| `ChatCardsManager.registerDescMarkTypes` | `castsave` / `spellsave` carry the row marker in their desc to the target's save, which reports into the Save row from the save builder |

Both notify functions are called unqualified from their own script, which
resolves through the package table, so the wraps are seen (the same holds
for the apply functions their OOB handlers call).

The update can outrun the card it rewrites (the host may resolve before the
roller's card reaches it), so `ChatCardsManager` keeps updates for unknown
card ids in a short list that `addCard` drains.

## Message vocabulary registered

- **Roll tags**: `CM`, `RECOVERY`, `FLAT`, `ABILITY` (on top of the
  d20-family defaults). `CAST` is left alone until the power cards exist
  (phase 2): it is the spell-cast announcement.
- **Skip patterns**: the attack result line (`Attack (M) (Longsword) [25] ->
  [at Goblin] [HIT]` and the players' short copy), the save result line
  (`[Valeros] Save [18] -> [vs Mage] [SUCCESS]`) and the skill-action result
  line (contains `[SKILL]` or `[VsDC]` and the total in brackets).
- **Formatters**: `Damage|Shared Damage|Heal|Temporary hit points|Fast
  healing|Regeneration [n] -> [to X]` (applied card), `[TURN] X - SPEED: n`,
  the `distributed_heropoints_*` and "is using a Hero Point" texts, and
  `Effect ['X'] -> [ENDS]` / `[VALUE REDUCED]` / `[HIGHER VALUE EXISTS]`.

## Ruleset facts worth remembering (from the pak)

- `GameSystem.getd20CheckResult(nDie, nTotal, nDC, nCrit)` returns
  "CRITICAL SUCCESS" / "SUCCESS" / "FAILURE" / "CRITICAL FAILURE" (or "").
  Attacks map it to `rRoll.sResult` crit / hit / miss / fumble.
- The attack's main message never carries the outcome: `applyAttack` (host,
  via the `applyatk` OOB) prints it as a separate line, only with a target.
- The skill check's DC is deliberately not printed (players should not see
  it), but `rRoll.nTarget` holds it on the roller. The card shows it.
- With "players roll PC saves" (PCRL) the save's DC lives only on the host
  (`EffectManagerPFRPG2.getPCRollDC`); the roller's card shows no outcome
  until the host's update.
- Persistent damage is taken out of the damage roll (`rRoll.sPERSEffects`)
  and applied as `PERS:` effects when the damage lands; a chat drag loses it.
- Dying, wounded and doomed are not applied on damage by the ruleset;
  recovery checks move dying/wounded on the sheet.

## Known gaps

- NPC abilities have no announcement of their own: PF2 rolls the attacks,
  damage, saves and effects clicked in the ability text, which get their
  roll cards.
- An NPC's spell DC is 0 (on the card and in the save) until its sheet's
  Spells tab has been shown once: the ruleset computes it in that tab.
- A multi-target damage/heal card names only the first target.
- Visibility follows the ruleset: NPC AC and DCs never reach players;
  outcomes follow SHRR (and the target's visibility) for Strikes, saves and
  skill actions. The GM's copy gets hidden fields through a private card
  update (`revealToGM`). Other rolls (skill vs a GM DC, flat checks) still
  show their outcome to everyone.
- Pills never wrap, so a row wider than the card stretches it past the
  chat: `fitTagsToRow` drops trailing pills past a measured width budget.
  Pills a host update appends (Evasion, Half Damage) are not re-measured.
- Shield repair, stored/combined damage and XP awards stay plain notices.
- Rerolled damage (`reroll*` types) is not re-carded (as on Daggerheart).
- Verified in FG (Kingmaker, host, via the fg-bridge test bridge): PC
  Strikes 1-3 against a target (AC, outcome, MAP, traits), NPC Strike (Nat
  20, Critical Hit), weapon damage and the applied card, critical damage
  (Deadly d10, per-type totals), drag-to-apply of a damage card onto the
  combat tracker, skill check, initiative, saves (plain and against a
  caster's DC, with Basic), Demoralize (target's Will DC, Untrained,
  degree from the host), a recovery check (Dying 1->2), and SHRR off/on
  (players' copy without NPC AC/DC or hidden outcomes; GM's copy complete).
- Spell cards verified in FG: Electric Arc (sheet cast with target, Save
  and Damage rows from the card, the target's critical failure doubling the
  damage, untargeted save DC card), Elemental Toss (use button with Focus
  Point cost, Attack row "Ranged Spell +7" reporting a miss, unfolded
  description), Bless (Effect row on two targets, ✓), Heal (Heal row on two
  targets).
- Activity cards verified in FG: Treat Wounds (Check row against Arabus,
  total in the row, "Result:" line on a critical success; degree labels on
  the Heal/Damage rows). NPC spells: Goblin Pyro's Breathe Fire (Save row
  against Arabus) and Grease (title capitalised, description with list
  items and "Cast (2 actions)").
- Verified with a player connected (two FG instances, SHRR on and off): what
  each side reads on Strikes, saves and damage, and the player's own presses
  on a spell card's Save and Damage rows and on Roll Damage.
- Not yet verified in play: secret (dice-tower) skill actions.

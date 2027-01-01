# Daggerheart adapter

Living document for what ChatCards supports on the Daggerheart ruleset and
how the adapter is wired. Adapter script: `scripts/chatcards_dh.lua`
(`ChatCardsDH`), gated on `ChatCardsManager.isRuleset("Daggerheart")`.
Written against the Daggerheart ruleset build 2026-08-09.

## What gets a card

| In game | Card | Notes |
| --- | --- | --- |
| Trait / action roll (untargeted duality) | Attack-type card | Title "Action Roll", trait on the modifier line, "Difficulty: 13" when the roll had one, outcome Success/Failure/Critical! |
| Attack against a target | Attack-type card | Title "Attack", "Target: Acid Burrower (Difficulty 14)" / "Target: Razir (Evasion 11)" and the formula "d12+d12+2 vs 14": shown to everyone only for targets on the players' side, otherwise on the GM's copy alone (private card update, as PF2 does with AC) |
| Reaction roll | Roll card | Title "Reaction Roll", "Difficulty: 14", the trait on the modifier line ("Agility -1"), outcome Success/Failure/Partial (half save)/Critical!. With no Difficulty the line reads "Difficulty: none set": the ruleset compared against 0 (a PC reacting to a power that names the adversary's Difficulty finds none on the PC, nor on the desktop tracker) and the roll always succeeds |
| Hope / fear gained or spent | Resource card | "**Adolfoss** has gained **1 hope**" on gold card art, "**The GM** has spent **2 fear**" on dark indigo (light text) — from duality-roll riders, the GM fear pool, actor-held pools, and the manual trackers (`stepResourceAdjustment` / `stepFearAdjustment` wraps, carding the actual clamped change read before/after). Adjacent cards with the same name, verb and resource merge their amounts ("gained 1 fear" twice reads "gained 2 fear"); any other card in between breaks the run, and prompts never merge |
| HP / stress marked or cleared (manual trackers) | System-style card | "**Adolfoss** has marked **2 stress**" — same sentence shape and adjacent-merge rule, on the neutral system card (bookkeeping, not economy) |
| Roll with fear (auto-gain off) | Fear card, GM-only prompt | "**Adolfoss** has rolled with **fear**" plus a "Gain 1 Fear" row, drawn like a power card's rows (the ruleset's gain-fear icon, light text on the indigo art); the hope prompt's "Gain 1 Hope" and the crit prompt's "Clear 1 Stress" are rows of the same kind; pressing adds the point (capped like the ruleset's HRAG auto-gain) and turns the card into the gained notice in place |
| Experience spent (next-roll modifier) | Effect-style card | "**Bodyguard** experience will apply **+1** to next roll of **Romualda**" — name bold, bonus coloured like other bonuses, actor linked; a DC-gated mod that missed reads "failed to apply" |
| Damage roll | Damage card | Weapon/action label, type pills including resources (Stress, Armor, Hope, Fear; no "Damage" pill, the title says it), result drags onto a token to apply |
| Healing / clearing | Heal card | Same shape; the resource pill says what is restored |
| Effect applied / expired | Effect card | Unnamed effects are named after their owning power (`[from ...]` via the `ActionPower.performAction` stamp). The rules line is in plain words (`describeEffect`): "Vulnerable: rolls against them have advantage.", the advantage/bonus tags, resistances, "Temporary: lasts until cleared." for `[TEMP]`; an effect with a clause it can't read keeps its name |
| "Send to chat" sheet button | Power card | A speech-bubble button merged into the sheet's power rows (domain-card features, class/subclass/ancestry/community features): name, description, rollable action rows reporting results back onto the card (their text in plain words: "Spellcast Roll +2 · Far", "Attack +3 · Very Close", "Spend 1 Hope", "Mark 1 Stress", "Clear 2 HP", "Damage 1d8+2 magic", "Reaction Roll Agility · Difficulty 14", "Effect Bolt Beacon: Vulnerable (temporary)"; a diceless resource row pressed without a target reads "1 (no target)"), title linking to the record (card/feature/subfeature per node kind) |
| Everything else | Core cards | Generic rolls, table rolls, speech, story, system notices — manager + `ChatCardsCore` |

**Power cards have no native trigger on this system** — nothing in
Daggerheart calls `PowerManagerCore.usePower` (abilities roll straight
from their action buttons), so there is no announcement moment to hook.
Instead the extension merges its own "send to chat" button into the
sheet's power rows (`power_item_dh` / `power_subitem_dh`, see
`common/sheet_chatcards_dh.xml` — anchored to the item window's centre,
the one reference that lines up across nesting levels and ignores the
right-chain buttons' visibility), which sends the card via
`ChatCardsDH.sendSheetPowerCard`. Row splitting reads
the action node's own fields (`subroll` on attacks — "", save, mod —
and `resource` on damage/heal), mirroring the sheet's
`power_action_mini.getActionData`, through
`ChatCardsCore.setPowerRowBuilder`.

The same file carries two more sheet adjustments: the features sublist's
right indent is zeroed so sub-row gears align with the item rows' (the
centre-anchored controls are compensated), and every other list row gets
a translucent black stripe (`cc_rowshade`, 10% opacity — restriped from
`ChatCardsDH.updateListStripes` on layout, walking the row tree
depth-first so the shade alternates over the rows as the eye reads
them, nested feature rows continuing their card's count).

## Duality rendering

The system's signature mechanic gets the card treatment:

- **Die glyphs**: the hope and fear dice are tinted gold (`FFF9B70D`) and
  indigo (`FF251566`) — the ruleset's own 3D-die body colours. Mechanism:
  `encodeDualityDice` finds the pair via `DiceManager2.collectHopeFear`
  and prefixes their types (`hd12` / `fd12`) in the card's encoded dice
  string; the action card tints any prefix registered through
  `ChatCardsCore.registerDieStyles`. Only PC duality rolls have the pair.
- **Pills**: Hope (green) / Fear (red) for which die won
  (`rRoll.sDuality`), plus Critical! on doubles (`rRoll.bCritical`), plus
  Advantage/Disadvantage from the roll flags. The outcome slot keeps the
  short Success/Failure word so it fits the result box.
- Crit detection is the ruleset's (`sResult`/`bCritical` are read, never
  recomputed): doubles for PCs, the `atkcrit` threshold on a d20 for NPCs.

## Hook points

| Seam | What it captures |
| --- | --- |
| `ActionAttack.onAttackResolve` (wrap) | Both duality roll shapes ride the `attack` type: targeted = vs `nDefenseVal` (`sResult` hit/miss/crit), untargeted = vs DC `nTarget` (`sResult` success/failure/crit). `sDuality`, `bCritical`, `sLabel` are set by then |
| Result handler `save` (re-registered around `ActionSave.onSave`) | Reactions resolve AND apply inside `onSave` (`applySave` sets `sResult`, including `half_success`), so the card is sent after it returns |
| Result handlers `damage` / `heal` (re-registered around `ActionDamageD20.onRoll`) | Same CoreRPG seam as 5E — Daggerheart wires damage and heal through `registerStandardDamageHealHandlers`. Card before resolution, so the roll precedes its apply banner |
| `ActionPower.performAction` (wrap) | Effect-origin stamp. The wrap receives the *action node*; its owning power is the grandparent (power → actions list → action) |
| `ActionHealthDH.applyFearAndMessage` (wrap) | The GM fear pool: fear-resource damage spends from it, fear healing feeds it. Called late-bound (via the package table), so a wrap works; runs on the host |
| `onHealthApplySetHealth` (GameManager function re-registered) | Actor-held pools (a PC's hope). The ruleset registered `applySetHealthDefault` by REFERENCE at init, so wrapping the global would miss — the GameManager function is re-registered with a wrapper that calls the original and re-reads the leftover `nPrevWounds`/`nWounds` pairs |
| `ActionMod.onModResolve` (wrap) | Next-roll modifiers. `ActionMod.onRoll` runs outside `ActionsManager.resolveAction` (no generic card fires); this seam runs right after `checkModResult` decided whether `rRoll.nTotal` reached the modifier stack (`sResult` "fail" = DC-gated miss). The stack change is local to the rolling client; the card broadcasts like the message it replaces |

## Message vocabulary registered

- **Roll tags**: `ACTION`, `REACTION`, `MOD` — Daggerheart overrides
  CoreRPG's tag strings (`action_attack_tag` = ACTION, `action_save_tag`
  = REACTION), so its roll texts don't match the d20-family defaults;
  `MOD` drops the "[MOD] Bodyguard [ADDED TO MODIFIER STACK]" message the
  experience card replaces.
- **Skip patterns for resource texts**: `[FEAR] Spends/Gains` (literals
  in `applyFearAndMessage`) and the localized `[Hope]`/`[Fear]`
  `Gains`/`Spends` notifications — the resource cards replace them. Note
  a message combining a wound mark with a hope change is dropped whole
  (rare: hope actions are usually pure).
- **Skip pattern**: `^Reaction%s` — reaction *results* are plain
  "Reaction [12][vs. DC 14] -> [for X]" lines with no bracketed tag, so
  they can't ride the roll-tag vocabulary. Skip patterns are never
  applied to speech-mode messages.
- **Apply banners**: Regeneration ("recovers N hit points"); Damage and
  Heal become applied cards (`chatcard_applied`, the banner formatter
  returns its table), worded in HP from the apply message's HP line
  (`[Wound] Marks 2 (Major)` / `[Wound] Clears 3`): "**Razir** marks **2
  HP**." with why under it, "11 damage: Major (thresholds 7 / 14).", the
  severity as a chip, "Marked 1 Armor Slot." when armor took a slot, and
  at the last HP "Last HP marked: Razir must make a death move." (an
  adversary: "defeated"), with a "0 HP" chip. Resisted damage: "marks no
  HP", "7 damage, resisted.". Heals: "**Razir** clears **3 HP**." The
  message's own number is the HP marked, so the damage before thresholds
  rides a `[CCDMG damage|major|severe|hpleft|pc]` tag that
  `onApplySetHealth` adds to the label (the thresholds only for PCs; an
  adversary's stay with the GM). The players' short copy has no HP line
  and keeps the plain "takes damage".
- **Resource-only damage/heal** (hope, fear, stress — "DMG: 1 Stress
  [SELF]"): no roll card when diceless (the power card row still shows
  the amount); the apply message is tagged `[CCECONOMY]` on its label and
  dropped, and the resource card tells it ("has marked 1 stress", "has
  spent 1 hope", "has no hope to spend" when the cost cannot be paid).

## Ruleset facts worth remembering (from the pak)

- Trait rolls are built with `rAction.type = "attack"` (`char_main.lua`,
  experience entries too) — there is no separate check action type.
- `rRoll.sDuality` is decided in `DiceManager2.decodeDice` during
  `setupDHRollResolve`, comparing the hope and fear die values; equal
  values set `bCritical` instead.
- Damage/heal clause data (`rRoll.clauses`, carrying `dmgtype`) rides the
  throw as `rRoll.sClauseData` (`UtilityManager.encodeTableToString`) and
  is consumed at mod time. The cards re-encode it (`sRollClauses`) so
  drag-to-apply can restore it — the drop's mod phase decodes it exactly
  as for a fresh roll.
- `DataCommon.rolls_resources` = hp, stress, armor, hope, fear; damage
  and heal clauses can name resources as their type, which is where the
  resource pills come from.
- Domain **card** records carry no rules text of their own — the text and
  the actions live on their `.features` children (each opening the
  "subfeature" class from the sheet). The sheet row's name link opens
  "card" for `cardlist` entries and "feature" otherwise, which is where
  the power card's title-link class comes from.
- Damage converts to HP marks via thresholds
  (`ActionDamage.collectConvertedDamage`: minor 1 / major 2 / severe 3,
  massive 4 with the homebrew option) — the card shows the rolled total,
  the apply banner what landed.
- Rerolls (`reroll*` types, `RerollManager.onReRoll`) strip the prefix
  and re-enter the real resolution *mutating `rRoll.sType` in place*, so
  by the time the core's dedicated-type check runs, the type is the real
  one — rerolled attacks card correctly with no special handling.
  Rerolled damage/heal go through `ActionDamage.onDamage` /
  `ActionHealD20.onHeal` directly (not the result handlers), so they do
  NOT produce a fresh card.

## Known gaps

- Countdowns and dice trackers get no dedicated cards.
- A power card sent for a domain **card** row (the card node itself, not
  one of its features) shows name only: the card record carries no text or
  actions of its own — send the feature rows for the full experience.
  Aggregating a card's features onto one power card is a candidate
  improvement.
- Rerolled damage/heal update the applied result but not the card (see
  above).
- Colossus segment subtargets (`sSubtargetPath` thresholds) untested.

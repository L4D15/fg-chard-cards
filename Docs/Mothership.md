# Mothership adapter

Living document for what ChatCards supports on the Mothership ruleset and
how the adapter is wired. Adapter script: `scripts/chatcards_mothership.lua`
(`ChatCardsMothership`), gated on `ChatCardsManager.isRuleset("Mothership")`.
Written against the Mothership ruleset v2024-06-11 (by Obmug) and the
"Mothership en español" extension v1.0.

**Language.** Every card speaks the table's language: Spanish when
"Mothership en español" is loaded, English otherwise. The texts below are
the English ones. The adapter keeps a Spanish dictionary keyed by the
English text (`_tSpanish`, string.format patterns where a value goes in)
and words everything through `ChatCardsMothership.L(sText, ...)`: titles,
outcomes ("Fallo crítico", "¡Pánico!", "Superada"), tags, sentences,
notes and button labels. It also sets `ChatCardsManager.setTextTranslator`,
so the generic cards' own words ("Tirada de dados", "Modificador",
"Resultado:", the effect cards' sentence) follow. The wound type picker
names its types in Spanish too ("Contundente", "Disparo"…), which is also
how Mothership en español finds their tables. Comparisons inside the
adapter (the Panic Check tag, "Armor destroyed", the panic outcome) go
through `L` as well, so both languages read the same.

**Chat window.** Mothership's chat frame (`chatbox_ms`) has a 12-14px
border, so the adapter tightens the chat's content insets
(`ChatCardsManager.setChatInsets`: 13px left, 15px right, 18px top, 16px
for the scrollbar) instead of CoreRPG's 28/28/32 and 20.

## What gets a card

| In game | Card | Notes |
| --- | --- | --- |
| Stat check | Roll card | Title "Strength Check", "Roll under 37", outcome Critical Success / Success / Failure / Critical Failure. Buttons for the stress the roll gives (with the ruleset's stress option off) and, on a critical failure, the panic check; see "Roll card buttons" below |
| Save | Roll card | Title "Sanity Save", same shape (and the same buttons) |
| Rest save | Roll card | Title "Rest Save"; stress removed as a "-2 Stress" tag |
| Attack | Roll card | Title "Attack", weapon line, "Roll under 45, at Ripley" with a target |
| `/mother N label` | Roll card | Title from the label ("Roll" without one) |
| Panic check | Roll card | Title "Panic Check", "Roll over stress 6", outcome Panic! / Passed, the panic table's effect as result lines |
| Damage roll (sheet or `/motherdmg`) | Roll card | Title "Damage", label line, Wounds / Anti-Armor / Bleed / Crit / xN tags. The result drags onto a token or CT entry to apply it, like a damage entry in native chat |
| Tray dice | Generic roll card | Plus Advantage/Disadvantage tags. The total drags off: onto a number field (a stat, a save, Health…) it becomes the field's value; onto a token or CT entry it is applied as plain damage (`ActionDamage.notifyApplyDamage` with `[DAMAGE]`, no source), so armour and wounds apply and the applied card follows |
| Damage / healing applied | Applied card (`chatcard_applied`) | "**Ripley** takes **7 damage** out of 16." — what got through the armour against what was rolled ("no damage" when it all stopped; the "out of" only when something did), target linked to their sheet. Wound damage counts the wounds actually marked ("**1 wound** out of 3" when DR or the last wound box stopped the rest); healing reads "recovers **5 health**". Chips: wounds marked ("+1 Wound", red, first), "Armor reduced 2" and "Armor blocked 7" green, "Armor destroyed" red. Other notes on lines under the sentence: the wound table's result, roll on the wound table, death save, status. The players' short copy (no amount) reads "Ripley takes damage" |

Tags read from the result messages: `+N Stress` and `+N Min Stress` (red),
`-N Stress` (green), `Max Stress` (red, with the "convert to stat/save
loss" instruction as a result line when the ruleset gives one), `Panic!`
(red: a critical failure triggered a panic check, which gets its own card),
`-1 Max Wounds`, `New Condition`, Advantage / Disadvantage / Safe, and the desktop modifier buttons (`+5`, `-10`). Unknown short tokens
are shown as neutral tags rather than lost.

## How it is wired

Mothership decides the outcome, stress and panic inside its result
handlers and writes them only into the chat message, so there is no
structured result to hook. The adapter therefore claims no roll types: its
rolls stay on the core's generic path, and `ChatCardsCore.setRollCardBuilder`
registers `buildRollCard`, which gets the roll plus the messages its result
handler sent (recorded by the core around `ActionsManager.resolveAction`)
and parses them. Hooking the core seam rather than the ruleset's handlers
also survives the Spanish extension replacing them (it swaps the `stress`
and damage handlers).

Ruleset facts the parser relies on:

- check/save/attack/`mother` are d100 roll-under. `vs N` in the desc is the
  final target: the modifier stack moves the target, not the roll, so the
  card shows no modifier line (`bNoModLine`). A d100 result of 100 counts
  as 0.
- `MothershipRoller.onRoll` appends the result tag to `rRoll.sDesc`; stress
  and `[PANIC CHECK]` notes go only into the message, on new lines.
- Rest saves reuse the save desc (`[SAVE vs N] Rest`).
- Panic checks are type `stress`: d20 against current stress, result
  `success` / `panic`; the effect text follows the result tag.
- Damage types are `msdamage`, `msdamage10` and `motherdmg`. A dropped
  damage result resolves through the ruleset's own `onDamage` (re-carding
  is skipped by `sChatCardsRedrop`), so armour, wounds and crits apply
  exactly as from native chat. The drop re-runs the mod handler, which
  would double an advantage roll's (already kept) dice, so the dragged desc
  loses its `[ADV]`/`[DIS]` tags.
- Advantage/disadvantage doubles the dice; `ActionsManager2.decodeAdvantage`
  then *removes* the losing set from `aDice` and notes only its total
  (`[DROPPED N]`). The adapter wraps it (`onDecodeAdvantage`) to keep the
  whole throw, in roll order, as `rRoll.sChatCardsDice` with the removed
  dice marked dropped; the card's dice row shows it (`tExtra.sDice`), the
  discarded dice dimmed as on 5E, so `[DROPPED N]` gets no tag. The drag roll still carries only the
  kept dice (`sRollDice`).

**Wound rolls from the applied card.** With the ruleset's automatic wound
rolls (HRWND) off, its default, a PC that takes a wound gets `[ROLL WOUND]`
per wound and nothing else; the wound type (the weapon's crit, `[CRIT:
Gunshot [+]]`) is in the damage roll's desc, not in the apply message. On
the host the adapter re-registers the apply OOB's handler
(`ActionDamage.OOB_MSGTYPE_APPLYDMG`) to note the hit's crit type from the
OOB's `sDamage` and hand over to `ActionDamage.handleApplyDamage` (the
Spanish extension's when loaded: it loads first and sets it). Wrapping
`applyDamage` would not work: FG scripts call their own functions
unqualified, past a replacement from outside. It also wraps
`ActionsManager.outputResult` to append `[CCWOUND <id>|<type>]` to the GM's (full) copy of an apply
message that asks for a wound roll. Every client's applied card reads it:
"Roll on the wound table (Gunshot [+])", and the shared id becomes the
card's `sCardId`. The GM and the character's owner get **Roll Wound** /
**Roll 2 Wounds**; the press throws real dice, like a roll on a table from the tables list:
a roll of type `ccmswound` (a dedicated type, so no generic card), one d10
per wound and table (read 0-9, a 10 is 0, as the ruleset's tables are
numbered), two for a type with `[+]`/`[-]` (higher/lower kept); "X and Y"
rolls both tables, "X or Y" picks one at random as the ruleset does. The
presser's client throws them; its result handler sends the plan and the
values to the host (OOB `chatcards_mswound`: the wound tables may not be
shared with players, and the effects write the sheet and CT), which does
what HRWND would have done with the thrown values: the type's table
(Mothership en español's `tWoundTypes` when loaded, else
`DataCommon.crit_woundtable`) read by `TableManager.getResults`,
`ActionDamage.applyWoundEffects` with HREFF on, a fatal injury fills the
wound track. A card for everyone ("**Ripley** suffers **a
wound** (Gunshot [+])." with "Severity: effect" and the effects' notes),
and every copy of the applied card shows "Wound: Serious" in red. Players
only see the button when the results are shown to them (the short copy
they get otherwise carries no notes); the GM always does.

A hit with no wound type (an NPC whose "Wound Type" field is empty, a
tray total dropped on a token) still gets the marker, with an empty type.
Its button opens a small picker window (`chatcards_woundpicker`: Blunt
Force, Bleeding, Gunshot, Fire/Explosives, Gore, the ruleset's names,
which Mothership en español maps to its tables); the pick sends the same
request and puts the card in its pending state
(`ChatCardsManager.setCardActionPending`). Until a pick the button stays:
the action's `fRun` returns `false`, "nothing happened yet".

**Death save.** When the apply message asks for one (`[ROLL DEATH SAVE]`
/ `[TIRA SALVACIÓN DE MUERTE]`), the applied card offers the GM and the
character's owner (like the wound button; nobody else)
**Roll Death Save** (`mothership_deathsave`) on a row of its own, under the
wound's (the applied card's `sActions` lists rows separated by `;`, the
parts of a row joined by `+`, up to three rows of two parts, the first
sharing the chips' row unless it starts with `!`; the marker is added for a death save too, so the
card has its id). In Mothership 1e the Warden rolls it in secret and
reveals it when someone checks the character's vitals, so the roll is a
secret throw (`rRoll.bSecret`: players see no dice) made on the GM's
client: a player's press sends `chatcards_msdeathsave` to the host, which
throws it (once per applied card, so a GM and a player pressing together
roll once) of type
`ccmsdeathsave` (dedicated, no generic card), read 0-9 on the 1e table (0
unconscious, 1-2 unconscious and dying, 3-4 comatose, 5-9 dead; in
Spanish alongside Mothership en español, from its rules text: there is no
table record). The result is a death save card (`mothership_deathsave`,
`chatcard_applied`) for everyone, with its own `sCardId`: the GM's copy
in clear ("**Ripley** death save: **Dead (7)**." and the effect), the
players' copies hidden: "???" for both the outcome and its effect, so
not even the text's length gives it away (`sendCardOOB(tFields, bSecret,
tUsers)` sends each version to its users). On the GM's copy sit two buttons:
**Reveal to Owner** (`mothership_revealdeathowner`, only when the
character has an owner) and **Reveal to All** (`mothership_revealdeathall`).
A reveal is a card update with `sReveal = "1"`, `sRevealAmount` and
`sRevealNotes` to those users, and `chatcard_applied.updateCard` swaps the
"???" for the clear text. The buttons turn into "Revealed to
<user>" / "Revealed to everyone". The applied card's note follows the
same split: "Death save: Dead (7)" for the GM, "Death save: ?" for each
player until it is revealed to them. The host keeps the outcomes in
memory by result card id: after a reload the reveal buttons are gone.

**Recording a wound.** The ruleset keeps only the wound count (`wounds`,
`maxwounds`, `injury`); the wound table's result (severity and effect) is
chat text, stored nowhere. With HREFF on, `applyWoundEffects` applies the
mechanical parts it recognises (bleeding, 1d5 stress with HRSTR on too, +1
minimum stress, -1d10 Strength, -2d10 Body Save; the original ruleset's
version floors the stat/save losses with `math.min(…, 0)` and reads an
undefined `nodeSource` for minimum stress, both fixed in Mothership en
español); narrative effects are left to the table. The wound card
therefore offers **Record Wound** (`mothership_recordwound`, GM or the
sheet's owner, on their own client): each wound, "Severity: effect", as an
entry of the sheet's conditions list (`conditionlist`, where the ruleset
puts a panic effect's new condition). The card carries the wounds
(`sWounds`) and the actor (`sActorNode`); `fDone` checks the list, so a
wound already there (pressed elsewhere, or typed by hand) reads "Recorded
in conditions".

**Broken armour on NPCs.** `[ARMOR DESTROYED]` only changes a sheet whose
armour is an inventory item: `destroyArmor` unequips a PC's worn armour,
and contractors (Health 0) get their AP zeroed. An NPC with Health keeps
its armour as numbers on its record (`armorpoints` / `damagereduction`, the
CT's Arm and DR), which nothing touches, so the hit is announced and
nothing changes. The applied card therefore offers the GM an **Apply Broken
Armor** button (`registerCardAction`, shown only on the host, for an NPC in
the CT that still has Arm or DR and no broken-armour effect yet; flush
right on a row of its own, after the wound and death save rows: its spec
is `"!mothership_brokenarmor"`, and the leading `!` keeps a row off the
chips' row in `chatcard_applied`, where its label would overlap the
three armour chips). Once pressed, or on any later card whose
target already has the effect, it gives way to a plain "Broken Armor
applied" note. Pressing
it adds the effect "Broken Armor" ("Armadura rota" alongside Mothership en
español), stores the Arm/DR it takes as fields of the effect node
(`chatcards_brokenarmor_ap` / `_dr`, so the NPC's stats never show in the
effect name) and sets both to 0. Deleting the effect gives them back (a DB
`onDelete` handler on the CT effects, since the CT deletes effects without
going through EffectManager's expiry), only to a field still at 0. An
effect with negative modifiers would not work: the ruleset's damage code
reads the two fields directly and never consults effects.

The amount in the apply message is what was rolled (wound damage: in
wounds). What landed is derived from the notes: minus the `ARMOR REDUCED
DAMAGE BY n` and `ARMOR BLOCKED n DAMAGE` amounts (bleed skips armour and
carries neither); wounds are counted from their notes, one per wound
marked (`[WOUND]` on NPCs, `[WOUND: …]` or `[ROLL WOUND]` on PCs).

**Roll card buttons: stress and panic.** A roll card offers, in play
order, the stress its roll gives or takes and then the panic check a
critical failure calls for (`tExtra.tActions`, specs
`mothership_stress:+1` / `:-2` and `mothership_panic`; `sendRollCard`
mints an `sCardId` for any card with actions). Shown to the GM and the
character's owner; a later button waits until the earlier one is pressed,
so the panic check rolls against the stress just gained.

- **Stress** (`Add 1 Stress`, `Remove 2 Stress`): only with the ruleset's
  "Stress: Apply Stress changes" option (HRSTR) **off**. On (its default),
  the ruleset changes the sheet itself on a failed check or save, a rest
  save, a panic effect, and the tag reports it; the stress card is still
  sent, after the roll's own card (`tExtra.fAfterCard`, which the core
  runs once the roll card is out), reading the stress the ruleset left. Off, it only writes the
  tag, which the button turns into the change: stress within the
  character's minimum stress and the cap (20), a `chatcard_applied` card
  for everyone ("**Ripley** gains **1 stress**." with "Stress now 6 (min
  0, max 20)", and how much went over the cap to convert into a stat or
  save loss), and the button becomes "+1 Stress applied (now 6)". Applied
  on the presser's client (a player may write their own sheet).
- **Panic** (`Roll Panic Check`): only with the automatic panic option
  (HRPAN) off, its default. Rolls `ActionPanic.getRoll` (replaced by
  Mothership en español with its Spanish roll) stamped with
  `sChatCardsPanicCard` = the card id; the stamp survives the throw, and
  when that panic roll is carded the adapter reports its outcome into the
  card through `ChatCardsManager.sendCardActionDone` (a `chatcards_update`
  OOB, applied by the action card's `updateCard`). Until then the pressing
  client shows "Rolling Panic Check...". A panic check rolled from the
  sheet instead leaves the button as it was.

Applied damage and healing come from the ruleset's `applyDamage` →
`messageDamage` (`Damage [16] -> [to X] [notes]`; Spanish `Daño [16] -> [a
X] [notes]`, wound damage as `2W` / `2 Her.`). They open with no bracketed
label, so the manager's apply banners cannot match them; the adapter
registers a message formatter (`ChatCardsManager.registerMessageFormatter`)
that words the banner and its notes.

Vocabulary registered with the manager:

- Roll tags `ROLL` and `PANIC` (CHECK, SAVE, ATTACK and DAMAGE are common).
- Skip patterns for the Spanish copies ("Mothership en español" re-adds a
  translated copy of every bracketed message: `[TIRADA…`, `[ATAQUE…`,
  `[SALVACIÓN…`, `[DAÑO…`) and for the attack results applied to a target
  (`Attack [23] -> [at Ripley] Success`, `Ataque [23] -> [contra …] …`),
  since the attack card already shows the outcome and target.

## Known gaps

- Card text is in English, as everywhere in ChatCards; Spanish result text
  from the extension (panic effects, the max-stress instruction) is shown
  as written.

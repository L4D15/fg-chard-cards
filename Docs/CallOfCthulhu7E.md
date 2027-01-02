# Call of Cthulhu 7E adapter

What ChatCards supports on the Call of Cthulhu 7E ruleset and how the
adapter is wired. Adapter script: `scripts/chatcards_coc.lua`
(`ChatCardsCoC`), gated on `ChatCardsManager.isRuleset("CallOfCthulhu7E")`.
Written against the ruleset's 2026-09-07 release (by DIE Hard Gaming).

**Status.** Tested in a campaign from the GM's side and a player's, with
Pulp Cthulhu damage, chase speed checks on foot and driving, and vehicle
armour included.

**What players see.** As the ruleset does it: damage an enemy takes shows
its amount, but what its armour absorbed and its wounds only reach the GM;
the GM's rolls follow the *Show GM rolls* option, and those of a
combatant hidden on the tracker stay with the GM.

## What gets a card

| In game | Card | Notes |
| --- | --- | --- |
| Skill, characteristic, Sanity, Luck, Realization | Roll card | The skill or check as title, "Target 60% (hard 30, extreme 12)", the ruleset's outcome. With a set difficulty, its single target and a Hard / Extreme tag |
| Attack | Roll card | The weapon as title; "at Harvey" with a target; "#2" for a volley's later attacks |
| Chase speed check | Roll card | "Speed Check" / "Drive Check" |
| d100 button, tray dice | Roll card | Tray totals drag onto number fields, or onto a combatant as damage |
| Bonus / penalty dice | Tag | "Bonus die", "2 penalty dice"; the discarded tens dice stay in the row, dimmed |
| Damage roll | Roll card | Weapon and dice, tags for Extreme, Impales and the damage bonus. The result drags onto a token or CT entry. Extreme damage that is a fixed number is carded too |
| Damage applied | Applied card | "**Harvey** takes **7 damage** out of 9", with Major Wound, Instant Death, armour and status tags |
| Temporary / indefinite insanity, session Sanity reset | Applied card | In the character's name |

**Spending Luck.** When the ruleset says Luck can improve a roll ("Spend 5
of your 50 luck to succeed"), an investigator's card offers it as a button:
"Spend 5 Luck: Success". The GM and the character's own player see it while
enough Luck is left; pressing it takes the points from the sheet and notes
the new result on every copy. It does not turn on the extreme damage
toggle. An NPC's offer stays a line of text. The ruleset's *Allow PCs to
Spend Luck* option turns the offers off.

## How it is wired

The ruleset writes its outcomes only into the chat message, so the adapter
registers a roll card builder (`ChatCardsCore.setRollCardBuilder`) that
reads the roll and those messages. Its words are compared through
`Interface.getString`, so translated strings keep matching; the adapter's
own words are English.

- `tExtra.nTotal`: bonus and penalty dice are resolved inside the result
  handler, after CoreRPG worked out `rRoll.nTotal`.
- `ChatCardsCore.registerDicelessRollTypes`: extreme damage that does not
  impale is the weapon's maximum, a roll without dice.
- The builder returns `false` for a damage roll's second and later targets:
  one card for the roll, an applied card per target.
- `tExtra.sRollDice = "-"`: the damage drags off as a fixed number. Dropped
  with its dice, the ruleset would halve a half damage bonus again.
- `setLateMessageTest`: the damage applied and the insanity a roll causes
  read after its card. `registerLateOOBTypes` holds the ruleset's apply
  request the same way, for a player's roll that the host applies.
- `setChatInsets`: the chat frame has a green rule across its top, which
  the cards start under.

## Card theme

*Mythos* (Options > ChatCards > Card theme): aged paper, green ink, sage
banners. Parchment works too, but its mauve effect cards and grey notices
sit badly on the ruleset's tan chat. Generated from our parchment art by
`Design/gen_mythos_theme.py`; it uses none of the ruleset's graphics.

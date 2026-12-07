# ChatCards

A Fantasy Grounds Unity extension that replaces the chat log with a card-style
message display — rolls, spells, speech and system messages each rendered as
their own card, in the spirit of modern VTT chat streams.

> **Status: early development (v0.3).** Playable and actively tested in 5E,
> Daggerheart and Mothership campaigns, but expect rough edges and visual placeholder art.

## What you get

- **Roll cards** — attacks, damage, healing, saves, ability and skill checks
  each get a card with the actor's portrait, per-die results, the total, and
  the outcome (hit/miss vs AC, success/failure vs DC). Modifiers are itemized
  ("Rapier +5 · Bless +1d4"), and keyword chips call out Advantage /
  Disadvantage, damage types and weapon properties.
- **Spell & power cards** — using a power announces it on a card with its
  name (linked to the record), a foldable description, and the power's
  actions as rollable rows. Rolls made from a row report their results back
  onto the card — for everyone at the table, including saves rolled by other
  players.
- **Drag & drop works like native chat** — damage and heal results drag from
  the card onto a token to apply them; record links dropped into chat become
  shared link cards; dice, numbers and strings drop onto the card list as
  they did onto the chat window.
- **Speech & story** — talk, emotes, OOC and whispers show as speech bubbles
  with character portraits; story text becomes narration cards. Character
  names link to their sheets (respecting GM-only records).
- **System messages, readable** — turn and round changes, applied and expired
  effects, and "takes N damage" results are rewritten as plain sentences on
  compact banners instead of bracket-tag chatter. Table rolls show their
  drawn results right on the roll card, and `/help` (or `/commands`) lists
  every chat command — including ones other extensions add.
- **Card themes** — the GM picks the cards' look under Options → ChatCards →
  *Card theme* (Parchment, Dark or Dark Terminal, for now) to match the campaign's Fantasy
  Grounds theme; the whole table sees the same one, and cards already in
  the chat switch along.
- **Nothing breaks** — the engine's real chat log stays alive underneath
  (hidden), so `/log` export, secret-roll handling and other extensions keep
  working. Secret rolls and GM-only messages keep their reach.

## Ruleset support

ChatCards is built on CoreRPG with per-system adapters:

| Ruleset | Support |
| --- | --- |
| [5E](Docs/DnD5E.md) | Full: dedicated attack/damage/heal/save/check cards, spell cards with action rows, effect origins |
| [Daggerheart](Docs/Daggerheart.md) | Full: duality action/attack cards (Hope/Fear die tints, tags and crits), reaction, damage, heal and experience cards, effect origins, and ability cards with rollable action rows via a "send to chat" button added to the character sheet |
| [Mothership](Docs/Mothership.md) | Roll cards with the result on them: checks, saves, rest saves, attacks and `/mother` rolls show their target number and outcome (critical success to critical failure), with stress gained or lost, panic checks triggered and advantage as tags; panic checks show the panic effect; damage rolls show wounds, anti-armor, bleed and crit tags. Applied damage cards with armour outcomes and card buttons for stress, panic checks, wound rolls (recorded as conditions), Broken Armor and a secret death save the GM reveals. With the "Mothership en español" extension every card reads in Spanish |
| Other CoreRPG-based rulesets | Generic: speech, story, system and table cards, plus a generic card for every dice roll |

Support for another system means writing one adapter script — see
[COLLABORATING.md](COLLABORATING.md).

## Installation

Download `ChatCards.ext` from the
[latest release](https://github.com/L4D15/fg-chard-cards/releases/latest),
drop it into your Fantasy Grounds `extensions/` folder and enable
**ChatCards** in the campaign's extension list.

## For contributors

Work in a clone **outside** the Fantasy Grounds data folder, and build into it:

```sh
tools/build.sh               # builds dist/ChatCards.ext and copies it into FG's extensions/
tools/build.sh --no-deploy   # build only
```

The target defaults to `~/.smiteworks/fgdata/extensions`; set `FG_EXTENSIONS`
to point elsewhere (e.g. on Windows/macOS). Release CI runs the same script.

Implementation details — architecture, code conventions, how to add a
ruleset adapter, restyling — live in [COLLABORATING.md](COLLABORATING.md).
Design documentation (reference mockup, decision log) lives in
[`Design/`](Design/README.md).

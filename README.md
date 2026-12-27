# Blades

A first-person melee combat prototype for Roblox, written in Luau. You fight training dummies, bots or other players with directional swings, parries, feints and stamina.

This repo holds the scripts only.

## What's in it

- **Attacks:** four strikes (right, left, overhead, under) and a stab. Mouse movement picks the direction.
- **Defence:** directional parry with four guards, plus chambers and ripostes.
- **Tricks:** feints, morphs (switching attack mid-windup) and five named combos.
- **Stamina:** run out while parrying and you are disarmed.
- **Kills:** a killing cut takes off the limb it hits; the body ragdolls and drops its weapon.
- **Weapons:** longsword, greatsword, battleaxe, messer (one-handed).
- **Armour:** leather, hunter, plate.
- **Modes:** training dummies, and Red vs Blue team battles with 1–8 bots a side that players can join.
- **Bots:** four difficulties (Easy, Normal, Hard, Brutal). Team bots advance in a line, surround, flank and weigh the odds.

## Controls

| Action | Mouse / keyboard | Gamepad |
|---|---|---|
| Attack | Left mouse | R2 |
| Parry | Right mouse | L2 |
| Stab | Middle mouse or F | R1 |
| Feint | Q | B |
| Swing / guard direction | Mouse movement | Right stick |
| Help | H | Select |
| Menu | M | Y |

## Layout

| Folder | Goes in | Holds |
|---|---|---|
| `src/shared` | `ReplicatedStorage.Blades` | Combat rules, config, swing maths, bot AI, sound cues |
| `src/client` | `StarterPlayerScripts` | Input, first-person viewmodel, HUD, menu, effects |
| `src/server` | `ServerScriptService` | Hit validation, loadout, armour, ragdoll, battles |
| `tests` | `ServerStorage.BladesTests` | One self-contained test module per system |

Every tunable number lives in `src/shared/Config.luau`.

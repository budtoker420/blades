# Blades

A first-person melee combat prototype for Roblox, written in Luau. You fight training dummies, bots or other players with directional swings, parries, feints and stamina.

This repo holds the scripts only. The weapon and armour models are built by the Blender scripts in `tools/blender/` and are not checked in.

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
| `tools/studio` | run in Studio | Place setup and model install scripts |
| `tools/blender` | run with Blender | Procedural weapon and armour builders |

Every tunable number lives in `src/shared/Config.luau`.

## Setup

There is no sync tool; scripts are copied into the place by hand.

1. Copy each `src` folder into the location in the table above.
2. Run `tools/studio/setup.luau` in Studio (Edit mode). It creates the input actions and remotes, and is safe to rerun.
3. Build the models, from the repo root:
   ```
   blender --background --factory-startup --python tools/blender/build_weapons.py -- assets/weapons
   blender --background --factory-startup --python tools/blender/build_armor.py -- assets/armor
   ```
4. Import the resulting `.glb` files with File > Import 3D, then run `tools/studio/install_weapons.luau` and `tools/studio/install_armor.luau`.

The game expects R6 avatars and a `workspace.TrainingGround.Dummies` folder for the training dummies.

## Tests

Tests run inside Studio in Edit mode, from the command bar:

```lua
local T = require(game.ServerStorage.BladesTests.CombatRules:Clone())
print(T.run().report)
```

Each test module returns `{ passed, failed, report }` and cleans up after itself.

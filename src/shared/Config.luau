--!strict
-- Tunable combat numbers. Times are seconds, distances are studs.
-- Timings start from Mordhau's longsword (550 / 525 / 700 ms strike) and are
-- shortened a little; every value here is meant to be tuned by feel.

local Config = {}

Config.EyeHeight = 1.5 -- eye above HumanoidRootPart centre (R6)
Config.BladeSamples = 7 -- points along the blade that are swept each step
Config.SubstepHz = 240 -- hit sweep resolution during release
Config.MaxSubsteps = 8

Config.Actions = {
	Right = { kind = "Strike", windup = 0.50, release = 0.42, recovery = 0.60, damage = 40 },
	Left = { kind = "Strike", windup = 0.50, release = 0.42, recovery = 0.60, damage = 40 },
	Overhead = { kind = "Strike", windup = 0.52, release = 0.40, recovery = 0.65, damage = 45 },
	Under = { kind = "Strike", windup = 0.48, release = 0.40, recovery = 0.58, damage = 35 },
	Stab = { kind = "Stab", windup = 0.55, release = 0.28, recovery = 0.60, damage = 32 },
	-- Parry (Mordhau: 325 ms window, ~600-675 ms recovery, ~1000 ms in all).
	-- The block is active from the press: windup (the raise, animation only)
	-- + release = the 0.325 s block window. A parry that blocked nothing holds
	-- the fighter to the end of recovery, 1.0 s in all (no attack, no parry);
	-- one that blocked something may be cut short at once by a riposte or
	-- another parry (CombatRules), so only a whiff pays the recovery.
	Parry = { kind = "Parry", windup = 0.08, release = 0.245, recovery = 0.675, damage = 0 },
}

Config.ZoneMultiplier = { Head = 1.5, Torso = 1.0 }
Config.LimbMultiplier = 0.75

Config.HitStop = 0.07 -- attacker freeze on a connecting hit
Config.ParriedStun = 0.70 -- no attack this long after being parried or chambered
Config.ParriedParryLock = 0.20 -- but a parry is allowed again after this (defend the riposte)
Config.InputBuffer = 0.25 -- how early the next input may be queued
Config.ParryFacingDot = 0.3 -- defender must face the attacker this much

-- Rules below are applied by CombatRules (shared by client and server).
-- Mordhau reference values (longsword) are noted where one was found.

-- Camera turn limit while attacking, degrees per second; X = yaw, Y = pitch.
-- A phase with no entry is not limited. Mordhau longsword: 253.75 / 177.625
-- (strike), stab Y 199.5; the cap holds while swinging, not in recovery.
-- Ours are about 25% tighter than Mordhau's, so wild drags and accels are
-- reined in.
Config.TurnCap = {
	Strike = { Windup = { X = 190, Y = 134 }, Release = { X = 190, Y = 134 } },
	Stab = { Windup = { X = 190, Y = 150 }, Release = { X = 190, Y = 150 } },
	-- lifted the moment the parry blocks something (Mordhau does the same)
	Parry = { Windup = { X = 248, Y = 180 }, Release = { X = 248, Y = 180 } },
}

Config.Feint = {
	Cutoff = 0.05, -- no feint in the last 50 ms of windup (Mordhau)
	Lockout = 0.35, -- no attack this long after a feint (Mordhau 350-400 ms)
	RecoverTime = 0.32, -- drawn only: the sword checks and returns to guard over this long
}

Config.Morph = {
	Cutoff = 0.15, -- morph window closes earlier than the feint window
	Keep = 0.5, -- the new attack keeps this share of the windup progress
}

Config.Combo = {
	-- release end to the next release start when an attack is chained
	-- (Mordhau longsword combo 710 ms strike / 775-815 ms stab, scaled to
	-- these shorter swings); recovery + a fresh windup takes 1.1 s
	Time = { Strike = 0.65, Stab = 0.73 },
	LateInput = 0.10, -- a combo may still be input this far into recovery
}

-- Named combos: chained attacks (Config.Combo) thrown in a listed order. The
-- last attack of a sequence is its finisher. Speed scales the finisher's
-- Combo.Time (it comes out sooner) and needs nothing but the sequence, so
-- client and server always agree on the timing. Damage multiplies what the
-- finisher does and Drain is extra stamina it costs to parry or chamber;
-- both need NeedHits of the sequence's earlier attacks to have landed.
-- A chain that ends with a longer sequence counts as the longer one. Every
-- number is a proposal, tuned by feel.
Config.Combos = {
	NeedHits = 1,
	List = {
		{ name = "Cleaver", sequence = { "Right", "Left", "Overhead" }, Damage = 1.35 },
		{ name = "Undertow", sequence = { "Left", "Right", "Under" }, Damage = 1.15, Drain = 15 },
		{ name = "Skewer", sequence = { "Overhead", "Under", "Stab" }, Speed = 0.75, Damage = 1.15 },
		{ name = "Reaper", sequence = { "Under", "Overhead", "Left" }, Speed = 0.8, Drain = 12 },
		{ name = "Executioner", sequence = { "Stab", "Right", "Left", "Overhead" }, Damage = 1.6, Drain = 10 },
	},
}

Config.Riposte = {
	Window = 0.60, -- an attack this soon after a successful parry is a riposte
	WindupScale = 0.75, -- riposte windup relative to a normal one
}

Config.Chamber = {
	-- at the moment the incoming attack connects, the chamberer's own attack
	-- (same stab, or the same strike: mirror images meet head on) must have
	-- begun after it and no longer ago than this
	Window = 0.30,
}

Config.Parry = {
	ConeDeg = 75, -- the blade must come from within this angle of the defender's view
	LateTolerance = 0.10, -- latency slack on the end of the block window (network delay, not scaled with the window)
	SuccessExtend = 0.10, -- a successful parry keeps blocking this much longer
	Buffered = false, -- false: a parry pressed while locked out is dropped, never queued (no mashing)
	MashLock = 0.5, -- each parry press during a failed parry's lockout keeps parry locked this long after that press
	-- Directional parrying: a parry is a guard held on one side, and it only
	-- stops the attacks that arrive there; any other attack lands as if there
	-- were no parry. The guard follows the mouse (ParryLeft = mouse moved
	-- left, ParryHigh = up). Sides are the defender's own: an attacker's Right
	-- strike starts on the attacker's right, so it arrives on the left of a
	-- defender facing them. A thrust comes down the centre line and is beaten
	-- aside by either side guard (it is the fastest attack; two answers of
	-- four keep it fair). false: only the plain "Parry" exists and stops all.
	Directional = true,
	Guards = { -- guard action -> the attacks it stops
		ParryLeft = { Right = true, Stab = true },
		ParryRight = { Left = true, Stab = true },
		ParryHigh = { Overhead = true },
		ParryLow = { Under = true },
	},
	DefaultGuard = "ParryLeft", -- with the mouse still (stops the still-mouse strike, Right)
}

-- Every guard is the same parry in time; only what it stops differs. The
-- plain "Parry" stays as the undirected one (stops everything): the rules
-- and their tests use it, and players may only send it while Directional is off.
for guard in Config.Parry.Guards do
	Config.Actions[guard] = table.clone(Config.Actions.Parry)
end

-- A killing cut takes off the limb it lands on (head, arm or leg).
Config.Dismember = {
	Enabled = true,
	StabSevers = false, -- thrusts kill without taking a limb
	Fling = 10, -- studs/s away from the attacker
	Lift = 16, -- studs/s upward
	Scatter = 4, -- random sideways studs/s
	Spin = 14, -- rad/s tumble
	Lifetime = 12, -- seconds a severed limb stays on the ground
	BleedTime = 6, -- seconds the wound keeps bleeding
}

-- A kill drops the body as a ragdoll (BladesRagdoll). A dummy lies down, out
-- of the fight, then stands up whole (limbs, armour, health, stamina) in one
-- step; a player's body lies there until the respawn.
Config.Ragdoll = {
	DownTime = 3.0, -- seconds a killed dummy lies down before it stands up
	DuelPause = 2.5, -- bot duel: seconds from a kill to the next round (the loser lies down for it)
	Push = 8, -- studs/s away from the blow
	Lift = 3, -- studs/s upward
	Topple = 3, -- rad/s tipping the body over away from the blow
	-- the weapon falls out of the hands as a loose copy (BladesWeaponDrop)
	WeaponPush = 4, -- studs/s away from the blow
	WeaponLift = 5, -- studs/s upward, when there was a blow
	WeaponSpin = 6, -- rad/s tumble
	WeaponLifetime = 20, -- seconds a dead player's weapon lies at most (the respawn takes it sooner)
}

Config.Flinch = {
	Lockout = 0.30, -- no attack this long after being flinched (parry allowed)
}

-- Stamina is meant to run out: a fight is also a fight over who tires first.
-- Nothing regenerates while a fighter keeps acting (every spend restarts
-- RegenDelay), so the numbers below are what an exchange costs outright.
-- Rough budget from full: a defender who only parries is disarmed by the
-- eighth strike; an attacker who only swings pays a third of that per
-- attack, twice over for hitting nothing; landing a hit pays back, and a
-- riposte is free, so the way out of a stamina hole is to hit back.
-- Values start from Mordhau's longsword and are tuned by feel.
Config.Stamina = {
	Max = 100,
	RegenDelay = 1.6, -- after any spend (Mordhau patch 10: 1.3)
	RegenRate = 9, -- per second
	AttackCost = { Strike = 5, Stab = 4 }, -- throwing an attack, landed or not (a riposte is free)
	HitGain = 10, -- landing a hit gives this back
	MissCost = { Strike = 9, Stab = 9 }, -- on top of AttackCost, for hitting nothing
	MissStreakMult = 2, -- consecutive misses in one combo cost double
	FeintCost = 10,
	MorphCost = 7,
	Drain = { Strike = 24, Stab = 22 }, -- what parrying this attack costs...
	ParryNegation = 11, -- ...minus this (longsword)
	ChamberCost = 16, -- chambering an attack costs this instead
	EasyParryWindow = 0.5, -- a parry this soon after a successful one is free
	JumpCost = 13,
	JumpGrace = 0.5, -- no jump is charged this soon after spawning
	DisarmTime = 1.5, -- parrying or chambering with too little stamina
}

-- Movement while fighting: multipliers of WalkSpeed, applied by
-- CombatRules.moveScale on the server and predicted on the owning client.
-- Mordhau's patch notes confirm that being parried / blocked, hit (flinched)
-- and disarmed slow you, that backpedal has its own speed, and that an attack
-- lunges forward as it enters release while you move forward; they give no
-- numbers for any of it, so every value here is a proposal, tuned by feel.
Config.Movement = {
	WalkSpeed = 16, -- Humanoid.WalkSpeed at full speed (Roblox default)
	Smooth = 0.12, -- seconds: speed eases toward its target, so it reads as weight
	-- per action kind and phase; a phase with no entry is full speed
	Action = {
		Strike = { Windup = 0.8, Release = 0.7, Recovery = 0.85 },
		Stab = { Windup = 0.8, Release = 0.7, Recovery = 0.85 },
		-- a whiffed parry's long recovery costs time, not much speed
		Parry = { Windup = 0.8, Release = 0.8, Recovery = 0.9 },
	},
	-- timed slows; the strongest active one holds
	Parried = { Scale = 0.55, Time = 0.7 }, -- own swing parried or chambered
	Hit = { Scale = 0.6, Time = 0.4 }, -- taking a hit, flinched or not
	Disarmed = { Scale = 0.5 }, -- for Stamina.DisarmTime
	-- by the angle between moving and facing, at all times (not only while
	-- attacking): sideways x Strafe, backwards x Back, blended in between.
	-- Mordhau's backpedal is markedly slow and its strafe somewhat slow.
	Strafe = 0.75,
	Back = 0.6,
	-- release lunge: a half-sine speed pulse over the start of release when
	-- moving forward (Mordhau: same for every weapon since patch 19, at most 120 cm)
	Lunge = { Time = 0.18, Scale = 1.8, MinForward = 0.5 },
	-- Sprint: not implemented. Mordhau has a partial sprint that accelerates
	-- to a full one; add Sprint = { Scale, ... } here when it is.
}

-- Armour sets, worn as the character attribute Armor = "<set name>" (set by
-- the server only; absent = none). Damage = multiplier of the damage taken
-- per attack kind, after the zone multiplier; MoveScale = multiplier of walk
-- speed on top of every Movement rule (CombatRules.moveScale), so the server
-- and the owning client apply the same slow. Plate stops a cut better than a
-- thrust (the point finds the gaps); leather costs no speed. Hunter is
-- leather of another cut: it only looks different, so it shares Leather's
-- entry (and its sounds, Sounds.Material). Every value here is a proposal,
-- tuned by feel.
local leather = { Damage = { Strike = 0.85, Stab = 0.90 }, MoveScale = 1.0 }
Config.Armor = {
	Leather = leather,
	Hunter = leather,
	Plate = { Damage = { Strike = 0.55, Stab = 0.70 }, MoveScale = 0.85 },
}

-- The order menus list the armour sets in (after None), lightest first; a set
-- missing here comes after these, by name.
Config.ArmorOrder = { "Leather", "Hunter", "Plate" }

-- Server-side checks on client-reported hits.
Config.Validation = {
	EarlyTolerance = 0.15, -- hit may arrive this long before release opens
	LateTolerance = 0.40, -- or this long after it closes (latency + hit-stop)
	RangeTolerance = 3.5, -- slack on top of the weapon's geometric reach
	StartTolerance = 0.10, -- next action may start this early
	InputSlack = 0.08, -- feint / morph / combo windows are this lenient on the server
	DriftGrace = 0.40, -- a client whose own action differs from the server's for this long takes the server's
	TurnFactor = 1.35, -- attacker yaw travel may exceed the turn cap by this factor...
	-- ...plus this, before a hit is rejected (25 went 45 when TurnCap was
	-- tightened, keeping the old room for uncapped turning in recovery)
	TurnSlackDeg = 45,
}

-- Dummy behaviour, switched on per dummy with attributes:
-- AutoAttack (attacks), AutoDefend (parries / chambers), FaceTarget (turns).
Config.Dummy = {
	AttackInterval = { 2.0, 3.6 },
	StabChance = 0.25,
	FeintChance = 0.2,
	MorphChance = 0.15,
	ComboChance = 0.25,
	ParryChance = 0.55,
	ChamberChance = 0.25,
	ReactJitter = 0.06, -- random error on defensive timing
	GuardRead = 0.85, -- chance a parrying bot or dummy picks a guard that stops the attack
	ComboFollow = 0.7, -- chance a chaining bot continues a named combo (Config.Combos) when one fits
	-- Duel difficulty (BotBrain.skilled): how a level bends a bot's personality.
	-- Reaction / Timing / Tempo multiply its reaction time, timing error (and
	-- aim wobble) and idle gap between attacks; Tricks multiplies its feints,
	-- morphs and chambers; Parry is the most often it parries at all; Riposte
	-- how often it answers a parry; GuardRead how often it picks the right
	-- guard. Punish: chance it attacks at once when the opponent cannot defend
	-- (a parry that caught nothing, a missed swing, disarmed). Adapt: how much
	-- it favours the attacks that have been landing in this duel. Dodge: chance
	-- it also steps out of reach of an attack it has seen coming. Mind: how
	-- much it plays the opponent (BotBrain "Mind": switching sides when
	-- parried, set-ups, feinting more at one who bites, guarding later once
	-- baited); a bot without a level has Dummy.Mind. ParryFloor (optional):
	-- the least share of Parry any personality gets (1: all parry at the cap;
	-- without it a personality keeps its own share, 0.76 to 1). ManipTurn
	-- (optional): the level's own Dummy.ManipTurn, the furthest its accels
	-- and drags turn (ManipControl turns them only as far as still lands).
	-- Evade: chance it steps back out of reach of a swing it reads it can make
	-- miss (a whiff it then punishes), instead of guarding; a personality's
	-- agility bends it. Footwork (0 to 1): how much it attacks with its feet
	-- (Footwork: entries, circling to the opponent's side).
	Levels = {
		Easy = { Reaction = 1.4, Timing = 1.5, Tempo = 1.4, Tricks = 0.6, Parry = 0.6, Riposte = 0.4, GuardRead = 0.6, Punish = 0, Adapt = 0, Dodge = 0, Mind = 0.15, Manip = 0, ManipRead = 0.1, Evade = 0.05, Footwork = 0.1 },
		Normal = { Reaction = 1, Timing = 1, Tempo = 1, Tricks = 1, Parry = 0.85, GuardRead = 0.85, Punish = 0.35, Adapt = 0.3, Dodge = 0.1, Mind = 0.5, Manip = 0.2, ManipRead = 0.35, Evade = 0.25, Footwork = 0.4 },
		Hard = { Reaction = 0.75, Timing = 0.6, Tempo = 0.75, Tricks = 1.3, Parry = 0.93, Riposte = 0.85, GuardRead = 0.95, Punish = 0.75, Adapt = 0.7, Dodge = 0.3, Mind = 0.8, Manip = 0.45, ManipRead = 0.65, ManipTurn = { Yaw = 60, Pitch = 30 }, Evade = 0.45, Footwork = 0.7 },
		Brutal = { Reaction = 0.55, Timing = 0.35, Tempo = 0.55, Tricks = 1.5, Parry = 0.98, Riposte = 0.97, GuardRead = 0.99, Punish = 0.95, Adapt = 1, Dodge = 0.5, Mind = 1, Manip = 0.7, ManipRead = 0.9, ManipTurn = { Yaw = 75, Pitch = 45 }, Evade = 0.6, Footwork = 0.85 },
		-- as near perfect as the rules let a bot be: every chance just short of
		-- certain (values above 1 do nothing more), every personality parrying
		-- at the cap, and accels and drags turned as far as a player turns them
		Master = {
			Reaction = 0.2,
			Timing = 0.1,
			Tempo = 0.2,
			Tricks = 2,
			Parry = 0.995,
			ParryFloor = 1,
			Riposte = 0.99,
			GuardRead = 0.995,
			Punish = 1,
			Adapt = 1,
			Dodge = 0.95,
			Mind = 1,
			Manip = 0.95,
			ManipRead = 0.99,
			ManipTurn = { Yaw = 90, Pitch = 60 },
			Evade = 0.8,
			Footwork = 1,
		},
	},
	LevelOrder = { "Easy", "Normal", "Hard", "Brutal", "Master" },
	ChallengeLevel = "Hard", -- a bot that duels a player, unless told otherwise
	Mind = 0.5,
	Evade = 0.2, -- a bot without a level (Levels' Evade)
	Footwork = 0.4, -- a bot without a level (Levels' Footwork)
	-- Swing manipulation: turning into a swing makes its blade arrive early
	-- (an accel), turning away makes it late (a drag). Manip: chance a bot
	-- does one or the other with an attack (a level's Manip, else this).
	-- ManipTurn: the furthest it turns, degrees, yaw and pitch, both used
	-- whatever the strike; it turns at the turn cap like anyone, and only as
	-- far as the blade still lands, ManipMargin studs further off than the
	-- opponent stands (ManipControl plays the rest of the swing forward each
	-- frame). Measured (tests/ManipControl), a longsword from 4 studs:
	-- Hard's 60 / 30 drags a sideways strike about 0.18 s, an Overhead 0.14
	-- and an Under 0.11, and accels a sideways strike 0.09 s; Master's
	-- 90 / 60 drags a sideways strike 0.18 s and accels it 0.12 s, an Under
	-- 0.17 s, about what a player gets. ManipRead: chance a
	-- bot times its parry on the swing as it really comes; otherwise it
	-- parries by habit, early or late, and an accel or a drag that goes the
	-- other way gets through.
	Manip = 0.2,
	ManipRead = 0.35,
	-- (Pitch 20 went 16 with the tighter TurnCap: at 134 deg/s a battleaxe
	-- Under dragged 20 degrees could not come back in time from range)
	ManipTurn = { Yaw = 40, Pitch = 16 },
	ManipMargin = 0.25,
	-- an accel lands no sooner than this into the release (seconds) while it
	-- can land later: one that meets the target as the release opens does
	-- it from inside the target's body (an Under turned up most of all)
	ManipEarliest = 0.06,
	TurnRate = 120, -- degrees per second when FaceTarget is on
	SightRange = 14,
}

-- What the in-game menu offers (BladesMenu on the client, BladesLoadout on
-- the server). Options are per player and kept between visits; the server
-- clamps them to these ranges.
Config.Options = {
	-- how much mouse movement picks a strike or guard side: 2 = half as much
	DirectionSensitivity = { Default = 1, Min = 0.25, Max = 3 },
	FieldOfView = { Default = 85, Min = 60, Max = 130 }, -- degrees (85 is what the game has always used)
}
Config.Loadout = {
	Dummies = true, -- anyone may choose a training dummy's weapon and armour
	Cooldown = 0.2, -- seconds between a player's loadout requests
}

-- Team battle: two teams of bots fight it out, and players may join either
-- side. Started, joined and stopped from the in-game menu (Remotes.Battle);
-- run by BladesServer. Contract:
--   Remotes.Battle (RemoteEvent), client -> server:
--     ("Start", teamSize) / ("Stop") / ("Join", teamName) / ("Leave")
--   server -> one client: ("Notice", text) when a request was refused or did something
--   TrainingGround attributes: BattleRunning (bool), BattleSize (bots per team
--     before players join), BattleScore<Team> (kills, e.g. BattleScoreRed)
--   Player attribute BattleTeam: the team they joined (nil: not in the battle)
--   combatant model attribute BattleTeam: the side a battle bot or a joined
--     player's character fights for. Teammates' blades pass through each other.
-- A player who joins takes the place of one of that team's bots, so the
-- sides stay even.
Config.Battle = {
	Teams = { "Red", "Blue" },
	Colors = { Red = Color3.fromRGB(205, 62, 55), Blue = Color3.fromRGB(58, 112, 214) },
	TeamSize = 4, -- bots per team by default
	MinTeamSize = 1,
	MaxTeamSize = 8,
	Level = "Normal", -- Config.Dummy.Levels: how well battle bots fight
	Template = "Dummy2", -- the training dummy battle bots are cloned from
	Weapons = { "Longsword", "Greatsword", "Battleaxe", "Messer" }, -- dealt out at random
	-- what each team wears (Config.Armor sets), so the sides read apart; a
	-- joined player too, their own choice going back on when they leave
	Armor = { Red = "Leather", Blue = "Hunter" },
	Ahead = 30, -- studs in front of the player who starts it: the field's centre
	Gap = 50, -- studs between the two team lines at the start (room to march up in line)
	Spacing = 5, -- studs between neighbours in a line
	Radius = 55, -- bots keep within this of the field's centre
	RespawnDelay = 5, -- seconds a killed bot lies down before it comes back at its team's line
	Cooldown = 1, -- seconds between a player's battle requests
	-- How a team fights together (BattleTactics, on BotBrain's team helpers).
	-- Speeds are shares of the walk speed; distances studs; angles degrees.
	Tactics = {
		-- the lines walk up together and break off only when the enemy is close
		AdvanceSpeed = 0.45, -- the line's pace
		LineSlack = 2.5, -- how far a bot may get ahead of its line's slowest
		EngageRange = 12, -- an enemy this close breaks a bot out of the line
		-- several on one enemy spread round it instead of queueing
		MaxPerTarget = 2, -- bots on one enemy; the next waits a step back as a reserve
		ReserveGap = 3, -- how much further off than its measure a reserve waits
		ReservePenalty = 3, -- extra "attackers" a full enemy counts as when picking targets
		SlotSpread = 110, -- between neighbours round one enemy
		SlotGain = 2.5, -- circling per radian off its slot (1/s)
		SlotSpeed = 0.6, -- fastest it circles to its slot
		-- enemies kept in front: one at its side or back is stepped away from
		FrontArc = 70, -- either side of its target that counts as in front
		FlankRadius = 9, -- a non-target enemy this close is a threat
		FlankPush = 0.8,
		-- the odds where it stands
		OddsRadius = 12, -- fighters counted round it
		RetreatPush = 0.5, -- toward its teammates when outnumbered
		OutnumberedRange = 1.5, -- further off it stands when outnumbered
		PressGap = 0.7, -- its attack gap when it has the numbers...
		HoldGap = 1.8, -- ...and when outnumbered
		-- teammates' room
		Spacing = 4.5, -- teammates keep this far apart
		SpacingPush = 0.6,
	},
}

-- Weapons -----------------------------------------------------------------------------
-- Everything above describes the longsword. Each other weapon lists only what
-- differs: a table here is merged over the table of the same name above
-- (Actions per action, Stamina, Combo, TurnCap, Movement ...), so a weapon
-- is read as "the longsword, except". Config.forWeapon(name) gives the
-- merged parameters; the rules are always handed those of the fighter they
-- act for (CombatRules takes the attacker's and the defender's separately).
--   Asset        the model in ReplicatedStorage.Assets
--   Blade        where it hits, studs from the grip along the weapon: Base to
--                Tip, and Edge off the axis (an axe's edge stands off its
--                haft). The model's own attributes win once it is imported.
--                Span / TipSpan: how far the drawn hitting part reaches along
--                UpVector from the weapon's axis, { lo, hi }, at Base and at
--                Tip (the sweep casts down those sides too: Sweep.outline).
--                Measured off the models' blade meshes, plus about 0.05 stud.
--                Swords: widest about 0.09 either side near the guard,
--                narrowing to the point. Messer: its straight back 0.07 behind
--                the axis, its belly up to 0.11 ahead of it two thirds of the
--                way up. Axe: the edge (0.60) down to the
--                haft (+-0.064) and the head's socket round it, which lead
--                its thrust; the beard below the haft (to -0.23) is left out.
--                Blades are under 0.08 thick (the axe head 0.14), so
--                thickness is not swept.
--                Weapons are installed 1.25 times life size (an R6 avatar's
--                limbs are a stud thick; tools/studio/install_weapons.luau,
--                SCALE), and these numbers are at that scale.
--   ArmorPierce  share of the target's armour this weapon ignores (0 to 1)
--   Stance       how it is held (SwingMath): Pos / Dir = the grip and the way
--                the weapon points at rest, in eye space (x right, y up,
--                -z ahead); Scale widens every swing about that rest. Taken
--                from Mordhau duel footage: the greatsword rests low with
--                the blade up and to the right like the longsword, a little
--                lower and further out; the battleaxe is carried upright at
--                the right side, head high, and swings the widest arcs.
--   Hands        how many hands hold it (SwingMath.grip): 2, or 1 for a weapon
--                held in the right hand alone, at its pivot, with the left
--                arm free (SwingMath.offHand, ThirdPerson).
-- Timings, damage and stamina keep Mordhau's ratios to its longsword (the
-- community stat sheet of patch 7 brought forward through the patch notes
-- to patch 30), applied to this game's longsword numbers:
-- Greatsword (Mordhau: strike windup x1.03, release x1.05, combo x1.07, stab
-- windup x1.10 and release x0.93, miss cost 10 against 8, the same drain and
-- negation, about a tenth more damage and more than that through armour):
-- the longsword made longer and a little slower, with the stronger thrust.
-- Battleaxe (strike windup x1.12, the same release, stab windup x0.89; the
-- same strike damage on bare flesh but x1.3 to x1.4 through plate; a stab
-- worth a quarter of the longsword's): the armour breaker, slow to start,
-- with a thrust that is only a poke. Its extra parry drain is this game's
-- own addition (Mordhau's is the longsword's), for the weight of an axe.
-- Recovery after a miss was 700 ms for all three at patch 7 and has since
-- been tied to length and speed; the longer recoveries here are a guess.
-- Messer: the first one-handed weapon, and this game's own numbers (Mordhau's
-- messer is a two-hander with a one-handed alternate grip; no stat sheet was
-- used). Shorter than the longsword and quicker in every swing and combo, a
-- cleaver whose cuts hit as hard as the longsword's on bare flesh; its thrust
-- is weak, it has no way through armour, and one hand soaks up less of a
-- blow, so parrying with it costs more (ParryNegation). Stance from Mordhau
-- messer footage: carried upright in the right hand, higher than the
-- longsword and a little further right, the left hand open in front of the
-- chest. (Further right or closer in, its Left strike falls short of its
-- Right: tests/BotBrain's accel and drag checks.)
Config.DefaultWeapon = "Longsword"
Config.WeaponOrder = { "Longsword", "Greatsword", "Battleaxe", "Messer" }
Config.Weapons = {
	Longsword = {
		Asset = "Longsword",
		Blade = { Base = 0.4321, Tip = 3.6769, Edge = 0, Span = { -0.15, 0.15 }, TipSpan = { -0.07, 0.07 } },
		ArmorPierce = 0,
		Hands = 2,
	},
	Greatsword = {
		Asset = "Greatsword",
		Blade = { Base = 0.7106, Tip = 4.6609, Edge = 0, Span = { -0.15, 0.15 }, TipSpan = { -0.05, 0.05 } },
		ArmorPierce = 0.15,
		Stance = { Pos = { 0.36, -1.02, -1.40 }, Dir = { 0.44, 0.82, -0.36 }, Scale = 1.06 },
		Actions = {
			Right = { windup = 0.515, release = 0.44, recovery = 0.69, damage = 44 },
			Left = { windup = 0.515, release = 0.44, recovery = 0.69, damage = 44 },
			Overhead = { windup = 0.535, release = 0.42, recovery = 0.74, damage = 50 },
			Under = { windup = 0.495, release = 0.42, recovery = 0.67, damage = 39 },
			Stab = { windup = 0.605, release = 0.26, recovery = 0.69, damage = 38 },
		},
		Combo = { Time = { Strike = 0.70, Stab = 0.83 } },
		Stamina = {
			AttackCost = { Strike = 6, Stab = 5 },
			MissCost = { Strike = 11, Stab = 11 },
		},
	},
	Battleaxe = {
		Asset = "Battleaxe",
		Blade = { Base = 2.7863, Tip = 3.7034, Edge = 0.6009, Span = { -0.15, 0.65 }, TipSpan = { -0.10, 0.65 } },
		ArmorPierce = 0.5,
		Stance = { Pos = { 0.66, -1.05, -1.22 }, Dir = { 0.10, 0.97, -0.22 }, Scale = 1.10 },
		Actions = {
			Right = { windup = 0.56, release = 0.42, recovery = 0.72, damage = 42 },
			Left = { windup = 0.56, release = 0.42, recovery = 0.72, damage = 42 },
			Overhead = { windup = 0.58, release = 0.40, recovery = 0.77, damage = 47 },
			Under = { windup = 0.54, release = 0.40, recovery = 0.70, damage = 37 },
			Stab = { windup = 0.49, release = 0.28, recovery = 0.62, damage = 9 },
		},
		Combo = { Time = { Strike = 0.68, Stab = 0.73 } },
		Stamina = {
			AttackCost = { Strike = 6, Stab = 4 },
			MissCost = { Strike = 10, Stab = 9 },
			Drain = { Strike = 27, Stab = 20 },
		},
	},
	Messer = {
		Asset = "Messer",
		Hands = 1,
		Blade = { Base = 0.2699, Tip = 3.0209, Edge = 0, Span = { -0.12, 0.15 }, TipSpan = { -0.05, 0.05 } },
		ArmorPierce = 0,
		Stance = { Pos = { 0.46, -0.80, -1.30 }, Dir = { 0.10, 0.96, -0.26 }, Scale = 1.0 },
		Actions = {
			Right = { windup = 0.46, release = 0.40, recovery = 0.56, damage = 41 },
			Left = { windup = 0.46, release = 0.40, recovery = 0.56, damage = 41 },
			Overhead = { windup = 0.48, release = 0.38, recovery = 0.60, damage = 46 },
			Under = { windup = 0.44, release = 0.38, recovery = 0.54, damage = 36 },
			Stab = { windup = 0.52, release = 0.27, recovery = 0.58, damage = 24 },
		},
		Combo = { Time = { Strike = 0.60, Stab = 0.70 } },
		Stamina = {
			AttackCost = { Strike = 4, Stab = 4 },
			MissCost = { Strike = 8, Stab = 8 },
			ParryNegation = 8,
		},
	},
}

local function merged(base: any, over: any): any
	local out = table.clone(base)
	for key, value in over do
		local b = base[key]
		out[key] = if type(value) == "table" and type(b) == "table" then merged(b, value) else value
	end
	return out
end

Config.Weapon = Config.DefaultWeapon -- the weapon these parameters are for

local forWeapon: { [string]: any } = {}

-- (re)builds P, the parameters of weapon `name`, in place
local function fill(P: any, name: string)
	table.clear(P)
	for key, value in Config.Weapons[name] do
		local base = (Config :: any)[key]
		P[key] = if type(value) == "table" and type(base) == "table" then merged(base, value) else value
	end
	P.Weapon = name
	if P.Actions then
		-- every guard is this weapon's parry in time
		for guard in Config.Parry.Guards do
			P.Actions[guard] = table.clone(P.Actions.Parry)
		end
	end
end

-- Parameters for a weapon: this table bent by Config.Weapons[name]. The
-- default weapon, an unknown name or nil: this table itself. Do not write to
-- what it returns.
function Config.forWeapon(name: any): any
	local def = if type(name) == "string" then Config.Weapons[name] else nil
	if not def or name == Config.DefaultWeapon then
		return Config
	end
	local P = forWeapon[name]
	if not P then
		P = setmetatable({}, { __index = Config })
		fill(P, name)
		forWeapon[name] = P
	end
	return P
end

-- default-weapon scalars, so P.ArmorPierce / P.Blade / P.Asset read on any P
local lifted: { [string]: boolean } = {}
for key, value in Config.Weapons[Config.DefaultWeapon] do
	if (Config :: any)[key] == nil then
		(Config :: any)[key] = value
		lifted[key] = true
	end
end

-- Brings everything derived from the numbers above back in line after one of
-- them was changed at run time (Tuning, for the debug menu): the guards'
-- copies of Parry, the default weapon's scalars and every weapon's merged
-- parameters. Each forWeapon table keeps its identity; the tables inside it
-- are new, so read through it each time and do not hold on to them.
function Config.rebuild()
	local parry = Config.Actions.Parry
	for guard in Config.Parry.Guards do
		local g = (Config.Actions :: any)[guard]
		if g then
			table.clear(g)
			for key, value in parry :: any do
				g[key] = value
			end
		else
			(Config.Actions :: any)[guard] = table.clone(parry)
		end
	end
	for key in lifted do
		(Config :: any)[key] = (Config.Weapons[Config.DefaultWeapon] :: any)[key]
	end
	for name, P in forWeapon do
		fill(P, name)
	end
end

return Config

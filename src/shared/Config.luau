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
	-- windup = raise, release = the window in which hits are blocked
	Parry = { kind = "Parry", windup = 0.08, release = 0.42, recovery = 0.35, damage = 0 },
}

Config.ZoneMultiplier = { Head = 1.5, Torso = 1.0 }
Config.LimbMultiplier = 0.75

Config.HitStop = 0.07 -- attacker freeze on a connecting hit
Config.ParriedStun = 0.70 -- attacker lockout after being parried
Config.InputBuffer = 0.25 -- how early the next input may be queued
Config.ParryFacingDot = 0.3 -- defender must face the attacker this much

-- Server-side checks on client-reported hits.
Config.Validation = {
	EarlyTolerance = 0.15, -- hit may arrive this long before release opens
	LateTolerance = 0.40, -- or this long after it closes (latency + hit-stop)
	RangeTolerance = 3.5, -- slack on top of the weapon's geometric reach
	StartTolerance = 0.10, -- next action may start this early
}

Config.DummyAttackInterval = 3.5

return Config

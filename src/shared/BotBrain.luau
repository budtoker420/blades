--!strict
-- Decisions for bot duels: two dummies fighting each other with the real
-- combat rules. Pure: no Instances, services or clocks. The caller passes
-- positions, times, Config (P) and a random source (anything with
-- NextNumber / NextInteger, such as a Random), so tests can drive every
-- choice. BladesServer owns the side effects: moving the rig, feeding the
-- chosen inputs through CombatRules and sweeping the blades.
--
-- A bot is imperfect on purpose: it notices an attack only after its
-- reaction time, sometimes does not try to defend, times parries with an
-- error, aims with a wobble, and has its own style from a personality seed.

local BotBrain = {}

local STRIKES = { "Right", "Left", "Overhead", "Under" }
BotBrain.Strikes = STRIKES

BotBrain.RootHeight = 3 -- R6: HumanoidRootPart centre above the feet (legs 2 + half a root)
BotBrain.ArenaRadius = 12 -- bots stay this close to the midpoint of their start spots
BotBrain.StartGap = 9 -- distance between the two start spots
BotBrain.MinSeparation = 2.6 -- roots never get closer than this (bodies do not overlap)
BotBrain.SafeRange = 7.5 -- where a tired bot backs off to (out of reach of a lunge)
BotBrain.MoveAccelTime = 0.12 -- seconds: walk velocity eases toward the steer (time constant)
-- Holding range (steer): the walk toward / away from the opponent is
-- RangeGain x (distance off its range, less RangeSlack) plus a share of the
-- speed the opponent is opening (or closing) the distance at, as the bot sees
-- it (OppVelTime: how long its read of their footwork lags). A step of
-- theirs that is already bringing the distance back to its range is not
-- followed (else it overshoots when they stop).
BotBrain.RangeGain = 3.5 -- 1/s: studs/s of walk per stud off range
BotBrain.RangeSlack = 0.2 -- studs: this close to its range is close enough
BotBrain.FollowOut = 1.0 -- share matched of a step away: it walks them down
BotBrain.FollowIn = 0.85 -- share matched of a step in: it gives ground...
-- ...but not while their strike or stab is coming: its mind is on its guard,
-- and a player who steps in with a swing should find it there
BotBrain.FollowInSwing = 0.2
-- against another bot, both ways: two followers echo each other, so a drift
-- they share fades with a time constant of (read + accel lag) / (1 - share):
-- 1.8 s at 0.85, 0.55 s at this
BotBrain.FollowBot = 0.5
BotBrain.OppVelTime = 0.15 -- seconds (time constant)
BotBrain.OppVelJump = 4 -- studs: a move longer than this in one step is a teleport, not a step
BotBrain.MaxStepDt = 0.1 -- a longer frame (a hitch) moves and turns a bot this long at most
BotBrain.StopSpeed = 0.05 -- studs/s: slower than this counts as standing still
-- MoveVelocity attribute updates (clients animate the walk from it)
BotBrain.SendInterval = 1 / 15 -- seconds between updates at most...
BotBrain.SendSpeed = 0.5 -- ...and only for a speed change above this (studs/s)...
BotBrain.SendAngle = 10 -- ...or a turn of the direction above this (degrees)

export type Rng = { NextNumber: (any) -> number, NextInteger: (any, number, number) -> number }

export type Traits = {
	reaction: number, -- seconds from an attack starting to the bot noticing it
	reactionJitter: number,
	parrySkill: number, -- chance to try a parry against a noticed attack
	chamberSkill: number, -- chance to try a chamber instead (when free to)
	timingError: number, -- spread of the defensive timing, seconds
	feint: number, -- chances of a follow-up on the bot's own attack
	morph: number,
	combo: number,
	stab: number, -- share of stabs among its attacks
	favourite: string, -- a strike it likes to repeat
	tempo: number, -- typical idle gap between attacks, seconds
	riposte: number, -- chance to riposte after a successful parry
	range: number, -- root-to-root distance it fights at
	turnRate: number, -- deg/s when not capped by an attack
	aimError: number, -- degrees of aim wobble
	lowStamina: number, -- backs off below this...
	recoverTo: number, -- ...until it has this much again
	moveScale: number, -- share of Config.Movement.WalkSpeed: bots walk as fast as players
	circleSpeed: number, -- studs/s sideways while in range
	circleDir: number, -- +1 / -1
	parryHabit: number, -- 0 guards early (nervous), 1 late: where an unread swing finds it
	-- set by a difficulty level (BotBrain.skilled); absent on a plain personality
	parryCap: number?, -- parrySkill never goes above this (0.85 without a level)
	guardRead: number?, -- chance to pick a guard that stops the attack (else Dummy.GuardRead)
	punish: number?, -- chance to attack at once into an opening
	adapt: number?, -- how much it favours the attacks that have been landing
	dodge: number?, -- chance to also step out of reach of a noticed attack
	mind: number?, -- 0 to 1: how much it plays the opponent (Mind); else Dummy.Mind
	manip: number?, -- chance to accel or drag an attack; else Dummy.Manip
	manipRead: number?, -- chance to time a parry on the swing as it really comes; else Dummy.ManipRead
	parryFloor: number?, -- least share of parryCap it parries at, whatever its personality or mood
	manipTurn: any?, -- its own Dummy.ManipTurn ({ Yaw, Pitch }, the furthest it turns); else Dummy.ManipTurn
	evade: number?, -- chance to step out of a swing it can make miss; else Dummy.Evade
	footwork: number?, -- 0 to 1: how much it attacks with its feet (Footwork); else Dummy.Footwork
	agility: number?, -- its own light-footedness: scales evade and footwork (0.75 to 1.25)
}

-- What a bot has learned in this duel: per attack, how often it threw it and
-- how often it landed.
export type Memory = { [string]: { n: number, hits: number } }

export type Plan = { input: string, at: number, kind: string }

local function lerp(a: number, b: number, u: number): number
	return a + (b - a) * u
end

-- A stable number for a name, so a bot keeps its style between duels.
function BotBrain.seedOf(name: string): number
	local h = 5381
	for i = 1, #name do
		h = (h * 33 + string.byte(name, i)) % 2147483647
	end
	return h
end

-- The fighter a seed describes; the same seed always gives the same traits.
function BotBrain.personality(seed: number): Traits
	local r = Random.new(seed)
	local function range(lo: number, hi: number): number
		return lerp(lo, hi, r:NextNumber())
	end
	return {
		reaction = range(0.15, 0.28),
		reactionJitter = range(0.03, 0.08),
		parrySkill = range(0.65, 0.85),
		chamberSkill = range(0.06, 0.14),
		timingError = range(0.06, 0.14),
		feint = range(0.12, 0.28),
		morph = range(0.06, 0.18),
		combo = range(0.15, 0.35),
		stab = range(0.15, 0.35),
		favourite = STRIKES[r:NextInteger(1, #STRIKES)],
		tempo = range(0.4, 1.2),
		riposte = range(0.45, 0.85),
		range = range(4.0, BotBrain.FarRange),
		turnRate = range(220, 340),
		aimError = range(3, 10),
		lowStamina = range(22, 35),
		recoverTo = range(55, 80),
		moveScale = range(0.94, 1.0),
		circleSpeed = range(0.8, 2.2),
		circleDir = if r:NextNumber() < 0.5 then -1 else 1,
		parryHabit = range(0, 0.4), -- most fighters guard too soon rather than too late
		agility = range(0.75, 1.25), -- (drawn last: the earlier traits of a seed stay as they were)
	}
end

-- A round's mood: the personality with its chances and timings nudged by up
-- to +-amount (relative), so the same pair does not fight every round alike.
-- Keeps personality()'s guarantees: no perfect parry, chances summing below 1.
local VARIED = {
	"reaction",
	"parrySkill",
	"chamberSkill",
	"timingError",
	"feint",
	"morph",
	"combo",
	"stab",
	"tempo",
	"riposte",
	"aimError",
}
function BotBrain.vary(traits: Traits, rng: Rng, amount: number): Traits
	local t = table.clone(traits) :: any
	for _, key in VARIED do
		t[key] = (traits :: any)[key] * (1 + (rng:NextNumber() * 2 - 1) * amount)
	end
	local cap = traits.parryCap or 0.85
	t.parrySkill = math.min(t.parrySkill, cap)
	if traits.parryFloor then
		t.parrySkill = math.max(t.parrySkill, cap * traits.parryFloor)
	end
	t.chamberSkill = math.max(0, math.min(t.chamberSkill, cap + 0.1 - t.parrySkill))
	local follow = t.feint + t.morph + t.combo
	if follow > 0.95 then
		t.feint, t.morph, t.combo = t.feint * 0.95 / follow, t.morph * 0.95 / follow, t.combo * 0.95 / follow
	end
	return t :: Traits
end

-- A personality bent by a difficulty level (a Config.Dummy.Levels entry);
-- the personality itself when there is none. Keeps who the bot is: a level
-- scales what the personality has, so two bots of a level still differ.
function BotBrain.skilled(traits: Traits, level: any): Traits
	if type(level) ~= "table" then
		return traits
	end
	local t = table.clone(traits) :: any
	local function scale(key: string, by: number?)
		if by then
			t[key] *= by
		end
	end
	scale("reaction", level.Reaction)
	scale("reactionJitter", level.Reaction)
	scale("timingError", level.Timing)
	scale("aimError", level.Timing)
	scale("tempo", level.Tempo)
	scale("feint", level.Tricks)
	scale("morph", level.Tricks)
	scale("chamberSkill", level.Tricks)
	if level.Parry then
		-- personalities parry 0.65 to 0.85 of the time: the same share of the level's cap
		t.parryCap = level.Parry
		t.parrySkill = level.Parry * math.max(level.ParryFloor or 0, math.min(1, traits.parrySkill / 0.85))
		t.parryFloor = level.ParryFloor
	end
	if level.Riposte then
		t.riposte = level.Riposte
	end
	t.guardRead = level.GuardRead
	t.punish = level.Punish
	t.adapt = level.Adapt
	t.dodge = level.Dodge
	t.mind = level.Mind
	t.manip = level.Manip
	t.manipRead = level.ManipRead
	t.manipTurn = level.ManipTurn
	t.evade = level.Evade
	t.footwork = level.Footwork
	t.chamberSkill = math.max(0, math.min(t.chamberSkill, (t.parryCap or 0.85) + 0.1 - t.parrySkill))
	local follow = t.feint + t.morph + t.combo
	if follow > 0.95 then
		t.feint, t.morph, t.combo = t.feint * 0.95 / follow, t.morph * 0.95 / follow, t.combo * 0.95 / follow
	end
	return t :: Traits
end

-- Turning -----------------------------------------------------------------------

-- Yaw (radians, as BladesServer's yawOf) of a fighter at `from` looking at `to`.
function BotBrain.yawToward(from: Vector3, to: Vector3): number
	local d = to - from
	return math.atan2(-d.X, -d.Z)
end

-- Turn rate for this moment: the bot's own, capped while attacking exactly as
-- a player's camera is (cap = CombatRules.turnCap, nil when not capped).
function BotBrain.turnRate(own: number, cap: { X: number, Y: number }?): number
	return if cap then math.min(own, cap.X) else own
end

-- Yaw after turning toward `want` for dt at no more than rateDeg deg/s.
function BotBrain.turnStep(yaw: number, want: number, rateDeg: number, dt: number): number
	local diff = (want - yaw + math.pi) % (2 * math.pi) - math.pi
	local step = math.rad(math.max(rateDeg, 0)) * math.max(dt, 0)
	return yaw + math.clamp(diff, -step, step)
end

-- Movement ------------------------------------------------------------------------

-- Tired-bot hysteresis: true while it should keep away and regenerate.
function BotBrain.regenMode(regen: boolean, stamina: number, traits: Traits): boolean
	if regen then
		return stamina < traits.recoverTo
	end
	return stamina < traits.lowStamina
end

local FLAT = Vector3.new(1, 0, 1)
-- share of the move speed kept in each phase of the bot's own action (attacks
-- slow you down, as in Mordhau)
local PHASE_SPEED = { Windup = 0.45, Release = 0.45, Recovery = 0.6 }

export type SteerContext = {
	pos: Vector3,
	opp: Vector3,
	center: Vector3,
	radius: number,
	range: number, -- distance to hold
	speed: number, -- full move speed
	-- how eagerly it closes the distance to `range`, 0 to 1 (an intent's
	-- speed scale; nil = 1). Following the opponent's own steps is not scaled:
	-- a cautious bot still keeps up with them
	pace: number?,
	circle: number, -- signed sideways speed
	-- the opponent's horizontal velocity as the bot sees it (trackVelocity);
	-- nil: it only reacts to the distance
	oppVel: Vector3?,
	follow: number?, -- share of oppVel it matches, both ways (nil = FollowOut / FollowIn)
	followIn: number?, -- share of a step in it matches, over `follow` (FollowInSwing while they swing)
	-- the bot's own phase (Idle / Windup / Release / Recovery) for a simple
	-- slow-down; nil when the caller scales speed itself (CombatRules.moveStep)
	phase: string?,
}

-- The distance a bot holds before its intent moves it in or out: its own
-- range against a player, the mean of both ranges against another bot. Two
-- bots that each hold their own range and step with each other never agree:
-- the one that wants it longer keeps giving ground, the other keeps
-- following, and they chase round the arena edge.
function BotBrain.measure(own: number, theirs: number?): number
	return if theirs then (own + theirs) / 2 else own
end

-- A weapon's own measure: studs added to a personality's range (4.0 to
-- FarRange, set for a TunedBlade-stud blade) for the blade it carries, so a
-- longer weapon stands further off. MeasurePerStud of range per stud of
-- blade, but never so far that the far end of the range is out past the
-- weapon's reach (Weapons.geometry: grip plus blade) less ReachSpare: a short
-- weapon held close in (the messer) would only graze the far end of its
-- range late in a swing, where bots do not expect its blade (hitEta).
-- Measured (tests, "hitEta"): the longsword, greatsword and battleaxe keep
-- their blade-length measure (the cap is 0.04 to 0.3 studs beyond it); the
-- messer's is capped, 0.19 studs nearer than its blade alone gives.
BotBrain.TunedBlade = 2.9415
BotBrain.MeasurePerStud = 0.85
BotBrain.FarRange = 4.9
BotBrain.ReachSpare = 0.1
function BotBrain.extraMeasure(geom: { tip: number, reach: number }): number
	local byBlade = (geom.tip - BotBrain.TunedBlade) * BotBrain.MeasurePerStud
	return math.min(byBlade, geom.reach - BotBrain.FarRange - BotBrain.ReachSpare)
end

-- Wanted horizontal velocity: close in to `range`, back off when nearer,
-- step with the opponent (follow them out as they back off, give ground as
-- they come in), drift sideways, and keep off the arena edge.
function BotBrain.steer(c: SteerContext): Vector3
	local to = (c.opp - c.pos) * FLAT
	local d = to.Magnitude
	local dir = if d > 1e-3 then to / d else Vector3.new(0, 0, -1)
	local side = Vector3.new(-dir.Z, 0, dir.X)
	local gap = d - c.range
	local off = math.sign(gap) * math.max(0, math.abs(gap) - BotBrain.RangeSlack)
	-- how fast they are opening the distance (negative: closing it)
	local opening = if c.oppVel then (c.oppVel * FLAT):Dot(dir) else 0
	if opening * gap < 0 then
		opening = 0 -- their step is already mending the distance
	end
	local follow = if opening > 0
		then c.follow or BotBrain.FollowOut
		else c.followIn or c.follow or BotBrain.FollowIn
	local radial = math.clamp(off * BotBrain.RangeGain * (c.pace or 1) + opening * follow, -c.speed, c.speed)
	local v = dir * radial + side * c.circle
	local fromC = (c.pos - c.center) * FLAT
	local edge = fromC.Magnitude - (c.radius - 2.5)
	if edge > 0 and fromC.Magnitude > 1e-3 then
		v -= fromC.Unit * c.speed * math.min(1, edge / 2)
	end
	local limit = c.speed * (PHASE_SPEED[c.phase or "Idle"] or 1)
	if v.Magnitude > limit then
		v = v.Unit * limit
	end
	return v
end

-- Moves pos by vel for dt on the ground plane (Y is kept), then keeps it at
-- least minSep from every obstacle and inside the arena. A move that cannot
-- satisfy both is not made (the bot stays where it was).
function BotBrain.stepPosition(
	pos: Vector3,
	vel: Vector3,
	dt: number,
	center: Vector3,
	radius: number,
	obstacles: { Vector3 },
	minSep: number
): Vector3
	local p = pos + vel * FLAT * dt
	for _, o in obstacles do
		local off = (p - o) * FLAT
		if off.Magnitude < minSep then
			local away = if off.Magnitude > 1e-3 then off.Unit else ((pos - o) * FLAT)
			if away.Magnitude < 1e-3 then
				away = Vector3.new(1, 0, 0)
			end
			p = Vector3.new(o.X, p.Y, o.Z) + away.Unit * minSep
		end
	end
	local fromC = (p - center) * FLAT
	if fromC.Magnitude > radius then
		p = Vector3.new(center.X, p.Y, center.Z) + fromC.Unit * radius
	end
	for _, o in obstacles do
		local now = ((p - o) * FLAT).Magnitude
		local before = ((pos - o) * FLAT).Magnitude
		if now < minSep - 1e-3 and now < before then
			return pos
		end
	end
	return Vector3.new(p.X, pos.Y, p.Z)
end

-- The opponent's horizontal velocity as the bot sees it, from where they were
-- (`last`, nil at first) and are now (`pos`) dt later: eased over tau, so a
-- step is read a moment after it is taken and a single jerk barely shows. A
-- jump longer than OppVelJump (a respawn, a teleport) starts the read over.
function BotBrain.trackVelocity(seen: Vector3, last: Vector3?, pos: Vector3, dt: number, tau: number): Vector3
	if not last or dt <= 0 then
		return if last then seen * FLAT else Vector3.zero
	end
	local step = (pos - last) * FLAT
	if step.Magnitude > BotBrain.OppVelJump then
		return Vector3.zero
	end
	return BotBrain.accelerate(seen, step / dt, dt, tau)
end

-- The dt one movement step uses: a hitch is not made up in one jump.
function BotBrain.stepDt(dt: number): number
	return math.clamp(dt, 0, BotBrain.MaxStepDt)
end

-- Horizontal velocity eased from `current` toward `target` for dt (time
-- constant tau), so speed ramps up and down instead of stepping. Frame-rate
-- independent: two half steps land where one whole step does. Settles on an
-- exact zero once a stopping bot is slower than StopSpeed.
function BotBrain.accelerate(current: Vector3, target: Vector3, dt: number, tau: number): Vector3
	local c, goal = current * FLAT, target * FLAT
	local v = if tau <= 0 then goal elseif dt <= 0 then c else goal + (c - goal) * math.exp(-dt / tau)
	if goal.Magnitude < 1e-6 and v.Magnitude < BotBrain.StopSpeed then
		return Vector3.zero
	end
	return v
end

-- Horizontal velocity of the move actually made from `from` to `to` in dt:
-- an exact zero for no move (a refused step) or one slower than StopSpeed.
function BotBrain.flatVelocity(from: Vector3, to: Vector3, dt: number): Vector3
	if dt <= 0 then
		return Vector3.zero
	end
	local v = (to - from) * FLAT / dt
	return if v.Magnitude < BotBrain.StopSpeed then Vector3.zero else v
end

-- Whether to write velocity v when `sent` was the last one written, `since`
-- seconds ago. A stop (exact zero) goes out at once; anything else at most
-- once per SendInterval, and only a start from zero or a change of speed
-- above SendSpeed or of direction above SendAngle.
function BotBrain.shouldSend(sent: Vector3, v: Vector3, since: number): boolean
	if v == sent then
		return false
	end
	if v == Vector3.zero then
		return true
	end
	if since < BotBrain.SendInterval then
		return false
	end
	if sent == Vector3.zero or math.abs(v.Magnitude - sent.Magnitude) > BotBrain.SendSpeed then
		return true
	end
	-- a turn of a crawl is not worth an update; the speed check covers it
	return v.Magnitude >= BotBrain.SendSpeed and v.Unit:Dot(sent.Unit) < math.cos(math.rad(BotBrain.SendAngle))
end

-- Two start spots `gap` apart on the line between two points, centred on
-- their midpoint. Returns the midpoint and both spots (ground plane only;
-- the caller drops them onto the terrain).
function BotBrain.startSpots(a: Vector3, b: Vector3, gap: number): (Vector3, Vector3, Vector3)
	local mid = (a + b) / 2
	local d = (b - a) * FLAT
	local dir = if d.Magnitude > 1e-3 then d.Unit else Vector3.new(0, 0, -1)
	return mid, mid - dir * gap / 2, mid + dir * gap / 2
end

-- Team battle ---------------------------------------------------------------------------
-- Which enemy a battle bot fights. Each candidate costs its flat distance,
-- plus TargetCrowd per teammate already on it (so a team spreads over the
-- enemy line rather than all piling onto the nearest), less TargetStick for
-- the one it is already fighting (no flip-flopping between two at about the
-- same distance) and TargetThreat for one swinging at it right now (it turns
-- to face the blow). Beyond TargetSight a candidate is not seen at all,
-- unless it is the one swinging.
export type TargetCandidate = {
	key: any, -- whatever identifies it (the server passes the Model)
	pos: Vector3, -- its root position
	attackers: number, -- the chooser's teammates already on it (not counting the chooser)
	threat: boolean, -- winding up / releasing an attack at the chooser, within reach
}

BotBrain.TargetSight = 90 -- studs: farther candidates are ignored unless they are a threat
BotBrain.TargetCrowd = 5 -- studs of cost per teammate already on a candidate
BotBrain.TargetStick = 6 -- studs of bonus for the current target
BotBrain.TargetThreat = 8 -- studs of bonus for one attacking the chooser

-- The key of the cheapest candidate; ties go to the nearer one. nil when
-- none is eligible.
function BotBrain.pickTarget(pos: Vector3, current: any?, candidates: { TargetCandidate }): any?
	local best: any? = nil
	local bestCost, bestDist = math.huge, math.huge
	for _, c in candidates do
		local dist = ((c.pos - pos) * FLAT).Magnitude
		if dist <= BotBrain.TargetSight or c.threat then
			local cost = dist + c.attackers * BotBrain.TargetCrowd
			if current ~= nil and c.key == current then
				cost -= BotBrain.TargetStick
			end
			if c.threat then
				cost -= BotBrain.TargetThreat
			end
			if cost < bestCost - 1e-9 or (math.abs(cost - bestCost) <= 1e-9 and dist < bestDist) then
				best, bestCost, bestDist = c.key, cost, dist
			end
		end
	end
	return best
end

-- `count` spots `spacing` apart on the line through `center` at right angles
-- to `facing` (flattened; zero means -Z), centred on `center`, all at its
-- height. Ordered left to right as seen looking along `facing`.
function BotBrain.lineSpots(center: Vector3, facing: Vector3, count: number, spacing: number): { Vector3 }
	local spots = {}
	if count <= 0 then
		return spots
	end
	local f = facing * FLAT
	f = if f.Magnitude > 1e-6 then f.Unit else Vector3.new(0, 0, -1)
	local right = f:Cross(Vector3.yAxis) -- facing -Z, right is +X
	for i = 1, count do
		table.insert(spots, center + right * ((i - (count + 1) / 2) * spacing))
	end
	return spots
end

-- Team helpers (BattleTactics plans with these). All on the ground plane:
-- heights are ignored and every velocity returned has Y = 0.

-- An angle in degrees wrapped into (-180, 180].
local function wrap180(deg: number): number
	local a = deg % 360
	return if a > 180 then a - 360 else a
end

-- The line's front (studs advanced from where it started) walks on at
-- `speed` (studs/s), but never gets more than `slack` ahead of its least
-- advanced member (`progress`: each member's studs advanced), so the line
-- waits for its stragglers. It never moves back. No members: it just walks.
function BotBrain.advanceFront(front: number, progress: { number }, dt: number, speed: number, slack: number): number
	local want = front + speed * math.max(dt, 0)
	if #progress > 0 then
		local slowest = math.huge
		for _, p in progress do
			slowest = math.min(slowest, p)
		end
		want = math.min(want, slowest + slack)
	end
	return math.max(front, want)
end

-- Flat velocity toward `goal`: RangeGain studs/s per stud off it, at most
-- `speed`; zero once within RangeSlack (close enough, no dithering).
function BotBrain.seek(pos: Vector3, goal: Vector3, speed: number): Vector3
	local off = (goal - pos) * FLAT
	local d = off.Magnitude
	if d <= BotBrain.RangeSlack then
		return Vector3.zero
	end
	return off / d * math.min(d * BotBrain.RangeGain, math.max(speed, 0))
end

-- Signed angle in degrees from flat direction `ref` to flat direction `v`, in
-- (-180, 180]. Positive turns counterclockwise seen from above (a turn about
-- +Y by the right-hand rule, +X toward -Z: CFrame.Angles(0, rad, 0)). A bot
-- circling with a positive `circle` (steer) raises its bearing as seen from
-- its opponent. Either one of zero length: 0.
function BotBrain.bearingOffset(ref: Vector3, v: Vector3): number
	local a, b = ref * FLAT, v * FLAT
	if a.Magnitude < 1e-6 or b.Magnitude < 1e-6 then
		return 0
	end
	local cross = a.Z * b.X - a.X * b.Z
	local dot = a.X * b.X + a.Z * b.Z
	return wrap180(math.deg(math.atan2(cross, dot)))
end

-- The slot bearings (degrees from the reference direction) for `count`
-- fighters round one enemy, `spread` apart, centred on 0, ascending:
-- 1 -> {0}, 2 -> {-spread/2, spread/2}, 3 -> {-spread, 0, spread}... The
-- spread shrinks to 360 / count when that many would not fit round it.
function BotBrain.slotAngles(count: number, spread: number): { number }
	local angles = {}
	count = math.floor(count)
	if count <= 0 then
		return angles
	end
	local s = math.clamp(spread, 0, 360 / count)
	for i = 1, count do
		table.insert(angles, (i - (count + 1) / 2) * s)
	end
	return angles
end

-- Who stands where round one enemy at `oppPos`. `positions` are the fighters
-- on it; `ref` the flat direction from the enemy that slot 0 lies along (the
-- planner passes the way toward its attackers' middle). The `max` nearest
-- get slots, handed out in the order they already stand round it (by
-- bearing, ascending), so none has to cross another to reach its own; the
-- rest get nil: reserves. The list returned lines up with `positions`.
function BotBrain.assignSlots(oppPos: Vector3, ref: Vector3, positions: { Vector3 }, spread: number, max: number): { number? }
	local slots: { number? } = {}
	local n = #positions
	local k = math.clamp(math.floor(max), 0, n)
	if k == 0 then
		return slots
	end
	local order = {}
	local dist = {}
	for i, p in positions do
		order[i] = i
		dist[i] = ((p - oppPos) * FLAT).Magnitude
	end
	table.sort(order, function(a, b)
		if dist[a] ~= dist[b] then
			return dist[a] < dist[b]
		end
		return a < b
	end)
	local chosen = {}
	local bearing = {}
	for j = 1, k do
		local i = order[j]
		chosen[j] = i
		bearing[i] = BotBrain.bearingOffset(ref, positions[i] - oppPos)
	end
	table.sort(chosen, function(a, b)
		if bearing[a] ~= bearing[b] then
			return bearing[a] < bearing[b]
		end
		return a < b
	end)
	local angles = BotBrain.slotAngles(k, spread)
	for j, i in chosen do
		slots[i] = angles[j]
	end
	return slots
end

BotBrain.SlotTolerance = 2 -- degrees: this close to its slot is there

-- The circling speed (steer's `circle`: positive along `side`) that carries
-- `pos` round `opp` to the bearing `slotDeg` from `ref` (as seen from the
-- opponent, the bearing of pos - opp). Takes the short way round; the
-- further off, the faster: gain x the error in radians x the distance (the
-- arc still to walk), up to maxSpeed. Zero within SlotTolerance.
function BotBrain.slotCircle(pos: Vector3, opp: Vector3, ref: Vector3, slotDeg: number, gain: number, maxSpeed: number): number
	local from = (pos - opp) * FLAT
	local d = from.Magnitude
	if d < 1e-6 then
		return 0
	end
	local err = wrap180(slotDeg - BotBrain.bearingOffset(ref, from))
	if math.abs(err) <= BotBrain.SlotTolerance then
		return 0
	end
	return math.sign(err) * math.min(math.max(maxSpeed, 0), gain * math.abs(math.rad(err)) * d)
end

-- Extra velocity away from enemies at its side or back. Each of `others`
-- (enemies but its target) within `radius` and more than `arc` degrees off
-- the way to `target` pushes it straight away from itself, the harder the
-- closer (1 - d / radius) and the further round behind ((angle - arc) /
-- (180 - arc)); the sum times `speed`, capped at `speed`. One on the very
-- same spot gives no direction and is left out, as is everything when the
-- target is on its spot too.
BotBrain.FlankFloor = 0.4 -- share of the push an enemy just outside the arc already gives (it fades no further)
function BotBrain.flankPush(pos: Vector3, target: Vector3, others: { Vector3 }, arc: number, radius: number, speed: number): Vector3
	local ahead = (target - pos) * FLAT
	if ahead.Magnitude < 1e-6 or arc >= 180 or radius <= 0 then
		return Vector3.zero
	end
	local sum = Vector3.zero
	for _, o in others do
		local off = (o - pos) * FLAT
		local d = off.Magnitude
		if d > 1e-6 and d < radius then
			local angle = math.abs(BotBrain.bearingOffset(ahead, off))
			if angle > arc then
				local outside = BotBrain.FlankFloor + (1 - BotBrain.FlankFloor) * (angle - arc) / (180 - arc)
				sum -= off / d * ((1 - d / radius) * outside)
			end
		end
	end
	local v = sum * speed
	if v.Magnitude > speed then
		v = v.Unit * speed
	end
	return v
end

-- The odds where it stands: itself and its `allies` (not counting itself)
-- within `radius`, less the `enemies` within it.
function BotBrain.localOdds(pos: Vector3, allies: { Vector3 }, enemies: { Vector3 }, radius: number): number
	local odds = 1
	for _, a in allies do
		if ((a - pos) * FLAT).Magnitude <= radius then
			odds += 1
		end
	end
	for _, e in enemies do
		if ((e - pos) * FLAT).Magnitude <= radius then
			odds -= 1
		end
	end
	return odds
end

-- Flat velocity toward the middle of its `allies` at `speed`: falling back on
-- its team when outnumbered. Zero with no allies or within 2 studs of it.
function BotBrain.retreatPush(pos: Vector3, allies: { Vector3 }, speed: number): Vector3
	if #allies == 0 then
		return Vector3.zero
	end
	local sum = Vector3.zero
	for _, a in allies do
		sum += a
	end
	local off = (sum / #allies - pos) * FLAT
	if off.Magnitude <= 2 then
		return Vector3.zero
	end
	return off.Unit * speed
end

-- Room between teammates: away from each mate closer than `want`, at (1 -
-- d / want) x speed, summed and capped at `speed`. A mate on the very same
-- spot pushes along +X (so two stacked bots part).
function BotBrain.spacingPush(pos: Vector3, mates: { Vector3 }, want: number, speed: number): Vector3
	local sum = Vector3.zero
	for _, m in mates do
		local off = (pos - m) * FLAT
		local d = off.Magnitude
		if d < want then
			local away = if d > 1e-6 then off / d else Vector3.xAxis
			sum += away * ((1 - d / want) * speed)
		end
	end
	if sum.Magnitude > speed then
		sum = sum.Unit * math.max(speed, 0)
	end
	return sum
end

-- Fighting ---------------------------------------------------------------------------

-- Share of its release at which a plain strike's blade first reaches a
-- fighter at the bots' fighting distance (4.0 to 4.9 studs plus the weapon's
-- extraMeasure): measured for every weapon within 0.02 s (tests, "hitEta").
-- A blow from above arrives last, it has the furthest to come down.
BotBrain.HitShare = { Right = 0.57, Left = 0.57, Overhead = 0.67, Under = 0.6 }

-- When the blade of an attack released at releaseAt is expected to arrive.
function BotBrain.hitEta(action: string, releaseAt: number, P: any): number
	local cfg = P.Actions[action]
	local share = if cfg.kind == "Stab" then 0.3 else (BotBrain.HitShare[action] or 0.57)
	return releaseAt + cfg.release * share
end

-- How long before the expected hit a parry is pressed: the middle of the
-- block window the rules allow (from the press to parryUntil +
-- Parry.LateTolerance), so an error either way is forgiven equally.
function BotBrain.parryLead(P: any): number
	local cfg = P.Actions.Parry
	return (cfg.windup + cfg.release + P.Parry.LateTolerance) / 2
end

-- The guard a bot raises against `action` (Config.Parry.Guards): one that
-- stops it, or with chance 1 - Dummy.GuardRead a misread, one that does not.
-- The plain "Parry" when parrying is not directional.
function BotBrain.chooseGuard(action: string, rng: Rng, P: any, readChance: number?): string
	local guards = P.Parry.Directional and P.Parry.Guards
	if not guards then
		return "Parry"
	end
	local right, wrong = {}, {}
	for guard, stops in guards do
		if P.Actions[guard] then
			table.insert(if stops[action] then right else wrong, guard)
		end
	end
	if #right == 0 then
		return "Parry"
	end
	table.sort(right)
	table.sort(wrong)
	local read = readChance or (if P.Dummy and P.Dummy.GuardRead then P.Dummy.GuardRead else 1)
	local pool = if #wrong > 0 and rng:NextNumber() >= read then wrong else right
	return pool[math.min(#pool, math.floor(rng:NextNumber() * #pool) + 1)]
end

-- A symmetric error in [-spread, spread], peaked at zero.
local function wobble(rng: Rng, spread: number): number
	return (rng:NextNumber() + rng:NextNumber() - 1) * spread
end

export type DefendContext = {
	t: number, -- now (the moment the bot has noticed the attack)
	action: string, -- the incoming attack
	hitAt: number, -- when its blade is expected to arrive
	lead: number?, -- how long before that the guard goes up (parryLeadFor); nil = centred
	free: boolean, -- the bot is idle and may start an attack (a chamber)
	stamina: number,
}

-- How the bot answers an attack it has just noticed: a parry, a chamber (the
-- matching attack started just before the blade arrives), or nothing.
function BotBrain.defend(c: DefendContext, traits: Traits, rng: Rng, P: any): Plan?
	if c.free and c.stamina > P.Stamina.FeintCost and rng:NextNumber() < traits.chamberSkill then
		local at = c.hitAt - 0.15 + wobble(rng, traits.timingError)
		return { input = c.action, at = math.max(c.t, at), kind = "Chamber" }
	end
	if rng:NextNumber() < traits.parrySkill then
		local at = c.hitAt - (c.lead or BotBrain.parryLead(P)) + wobble(rng, traits.timingError * 1.5)
		return { input = BotBrain.chooseGuard(c.action, rng, P, traits.guardRead), at = math.max(c.t, at), kind = "Parry" }
	end
	return nil
end

-- A planned answer to attack `key` is dropped once the bot has seen that
-- attack change (feint or morph); until then it still goes ahead, which is
-- how a feint baits a parry.
function BotBrain.keepPlan(planKey: string?, currentKey: string?, changedAt: number, reaction: number, t: number): boolean
	if planKey == nil or planKey == currentKey then
		return true
	end
	return t - changedAt < reaction
end

-- Reading a swing on its way -----------------------------------------------------------
-- A bot no longer judges an attack once, the moment it notices it: it keeps
-- reading it until the blade has passed. A swing thrown from out of reach is
-- harmless until its fighter walks it in (the trick of starting early and
-- stepping in with an accel), so the bot plays the swing forward every frame
-- (BladesServer, ManipControl.landsAt) from the distance it will be at, and
-- answers once the blade would really meet it. Two answers:
--   step out  back off far enough that the blade passes short (a whiff),
--             then punish the miss; only when its back step outruns their
--             step in by the time the release is over (canEvade). A step
--             out that stops working (they chase) falls back on a guard.
--   guard     a parry or a chamber (defend), timed on the blow as read. A
--             bot that reads turns (manipRead) times it on their turn as it
--             is going, and keeps re-timing it as long as the guard is not
--             yet up; one that does not assumes a plain swing.
-- Everything here is seen a little late: ReadLag of its reaction time. A
-- player hits what their screen shows, the bot ViewLag behind itself: its
-- own steps count that much late in both the read and the step out, and a
-- step out not clear by the time the guard is needed guards as well.

BotBrain.EvadeMargin = 0.5 -- studs: past their reach a step out aims for (the blade's far end, the root's spread)
BotBrain.EvadeLag = 0.12 -- seconds of a step out lost to easing into it (MoveAccelTime, the walk's own Smooth)
-- studs nearer than it will stand that a read swing is played at: a graze
-- counts, and on a player's screen its arms and blade are out where the
-- server's parts (a body at rest) are not (0.2 let good accels and drags in)
BotBrain.ContactSlack = 0.5
BotBrain.ReadTurnMax = 90 -- degrees: the furthest a read carries the attacker's turn on
BotBrain.ReadLag = 0.5 -- share of its reaction time a re-read lags behind (a swing it already watches)
BotBrain.Retime = 0.025 -- seconds: a planned guard moves only for a change of the read larger than this
BotBrain.ReadAhead = 1.5 -- studs: past their reach (and what their step brings) a swing is not read at all
BotBrain.EvadePace = 3 -- steer's pace while stepping out: full backpedal from a stud off its range
BotBrain.EvadeOvershoot = 1.2 -- studs a step out aims past where it needs to be (evadeRange)
-- A player's hit is decided on their own screen, where a bot stands where
-- it stood this long ago (replication and interpolation): what the bot does
-- with its feet counts that much late against a player.
BotBrain.ViewLag = 0.15
-- A step out still guards (a backup) once the blow, as read, is this close
-- to needing the guard raised: it never gives up the parry to a back step
-- that is not yet clear.
BotBrain.GuardMargin = 0.04

-- The studs a release lunge (Config.Movement.Lunge) adds to a fighter
-- walking forward at `speed`: the half-sine pulse's extra over its Time.
function BotBrain.lungeReach(P: any, speed: number): number
	local L = P.Movement and P.Movement.Lunge
	if not L or speed <= 0 then
		return 0
	end
	return speed * (L.Scale - 1) * L.Time * 2 / math.pi
end

-- Where their turn is heading: from `off` degrees (off facing the bot, +left)
-- at `rate` deg/s for `left` more seconds, no further than ReadTurnMax.
function BotBrain.readGoal(off: number, rate: number, left: number): number
	return math.clamp(off + rate * math.max(0, left), -BotBrain.ReadTurnMax, BotBrain.ReadTurnMax)
end

-- The distance their blade is played at: root to root now, less what the
-- two close (closing, studs/s, negative while they part) before the contact
-- `ahead` seconds from now, less a forward fighter's lunge, less ContactSlack.
function BotBrain.contactDistance(dist: number, closing: number, ahead: number, lunge: number): number
	local d = dist - closing * math.max(0, ahead) - lunge - BotBrain.ContactSlack
	return math.max(BotBrain.MinSeparation, d)
end

export type EvadeContext = {
	dist: number, -- root to root now
	closing: number, -- studs/s they walk toward the bot (its own steps not counted)
	back: number, -- studs/s it backs off at (the movement rules' backpedal)
	left: number, -- seconds until the blade has passed (their release ends)
	lunge: number, -- studs their release lunge adds
	reach: number, -- their weapon's reach (Weapons.geometry)
	room: number, -- studs it can back off before the arena's edge
	lag: number?, -- seconds its steps count late (ViewLag against a player)
}

-- The distance left between them when the blade has passed, if the bot
-- backs straight off from now.
function BotBrain.evadeGap(c: EvadeContext): number
	local run = math.max(0, c.left - BotBrain.EvadeLag - (c.lag or 0))
	local travel = math.min(c.back * run, math.max(0, c.room))
	return c.dist + travel - math.max(0, c.closing) * math.max(0, c.left) - c.lunge
end

-- Whether backing off makes the swing pass short.
function BotBrain.canEvade(c: EvadeContext): boolean
	return BotBrain.evadeGap(c) >= c.reach + BotBrain.EvadeMargin
end

-- The range a stepping-out bot holds: beyond their reach and what their
-- step and lunge still bring in before the blade has passed, and
-- EvadeOvershoot past that: steer slows down as it nears its range, and a
-- step out has to go at full speed until it is clear (measured: aiming at
-- the bare distance, a Messer stab from 5.2 studs still met a bot that had
-- crept the last 0.25 studs).
function BotBrain.evadeRange(c: EvadeContext): number
	return c.reach + BotBrain.EvadeMargin + BotBrain.EvadeOvershoot + math.max(0, c.closing) * math.max(0, c.left) + c.lunge
end

-- The chance a bot steps out of a swing it can make miss: its level's (or
-- Dummy.Evade) bent by its own agility.
function BotBrain.evadeChance(traits: Traits, P: any): number
	local base = traits.evade or (P.Dummy and P.Dummy.Evade) or 0
	return math.clamp(base * (traits.agility or 1), 0, 1)
end

-- A read made `lag` seconds ago, from reads { { at, hit } } (oldest first):
-- the newest no younger than that, else the oldest. Drops reads older than
-- the one returned. nil when there are none.
export type Read = { at: number, hit: number? }
function BotBrain.laggedRead(reads: { Read }, t: number, lag: number): Read?
	local pick = nil
	local n = 0
	for i, r in reads do
		if r.at <= t - lag then
			pick, n = r, i
		end
	end
	if pick then
		for _ = 1, n - 1 do
			table.remove(reads, 1)
		end
		return pick
	end
	return reads[1]
end

-- then_: after a feint, the attack to throw the moment its lockout ends
export type Follow = { input: string, frac: number?, combo: boolean?, then_: string? }

local function otherKind(action: string, rng: Rng): string
	if action == "Stab" then
		return STRIKES[rng:NextInteger(1, #STRIKES)]
	end
	return "Stab"
end

local function pickAttack(traits: Traits, rng: Rng): string
	if rng:NextNumber() < traits.stab then
		return "Stab"
	end
	if rng:NextNumber() < 0.35 then
		return traits.favourite
	end
	return STRIKES[rng:NextInteger(1, #STRIKES)]
end

-- Notes an attack thrown (hit = false) or one that landed (hit = true).
function BotBrain.remember(memory: Memory, action: string, hit: boolean)
	local m = memory[action]
	if not m then
		m = { n = 0, hits = 0 }
		memory[action] = m
	end
	if hit then
		m.hits += 1
	else
		m.n += 1
	end
end

-- How well an attack has been doing: its share of throws that landed,
-- starting from one in two so an untried attack is neither shunned nor loved.
function BotBrain.landRate(memory: Memory, action: string): number
	local m = memory[action]
	if not m then
		return 0.5
	end
	return (math.min(m.hits, m.n) + 1) / (m.n + 2)
end

-- The attack the bot has learned to favour: with chance traits.adapt, the
-- one that has been landing most (a little noise keeps it from one note);
-- nil when it does not go by what it learned this time.
function BotBrain.pickLearned(traits: Traits, rng: Rng, memory: Memory?): string?
	local adapt = traits.adapt or 0
	if not memory or adapt <= 0 or rng:NextNumber() >= adapt then
		return nil
	end
	local best, bestScore = nil, -1
	for _, action in { "Right", "Left", "Overhead", "Under", "Stab" } do
		local score = BotBrain.landRate(memory, action) + rng:NextNumber() * 0.2
		if score > bestScore then
			best, bestScore = action, score
		end
	end
	return best
end

-- The bot's next attack and what it means to do with it: feint it or morph
-- it at `frac` of the windup, or chain a combo. No tricks on a riposte (the
-- rules forbid them) or when the stamina would not cover them. memory: what
-- the bot has learned in this duel (pickLearned), if it learns.
function BotBrain.chooseAttack(traits: Traits, rng: Rng, riposte: boolean, stamina: number, P: any, memory: Memory?): (string, Follow?)
	local action = BotBrain.pickLearned(traits, rng, memory) or pickAttack(traits, rng)
	if riposte then
		return action, nil
	end
	local r = rng:NextNumber()
	local spare = stamina - P.Stamina.MissCost.Strike
	if r < traits.feint then
		if spare > P.Stamina.FeintCost then
			return action, { input = "Feint", frac = lerp(0.3, 0.75, rng:NextNumber()) }
		end
	elseif r < traits.feint + traits.morph then
		if spare > P.Stamina.MorphCost then
			return action, { input = otherKind(action, rng), frac = lerp(0.2, 0.6, rng:NextNumber()) }
		end
	elseif r < traits.feint + traits.morph + traits.combo then
		return action, { input = pickAttack(traits, rng), combo = true }
	end
	return action, nil
end

-- The attack that carries a chain on toward a named combo (Config.Combos):
-- the next step of the sequence whose opening the chain's latest attacks
-- match furthest, picked among equals by the rng. nil when none fits.
function BotBrain.comboNext(history: { string }, rng: Rng, P: any): string?
	local list = P.Combos and P.Combos.List
	local best, bestLen = {}, 0
	if list then
		local h = #history
		for _, def in list do
			local seq = def.sequence
			for k = math.min(#seq - 1, h), 1, -1 do
				local same = true
				for i = 1, k do
					if history[h - k + i] ~= seq[i] then
						same = false
						break
					end
				end
				if same then
					if k > bestLen then
						best, bestLen = {}, k
					end
					if k == bestLen then
						table.insert(best, seq[k + 1])
					end
					break
				end
			end
		end
	end
	if #best == 0 then
		return nil
	end
	return best[math.min(#best, math.floor(rng:NextNumber() * #best) + 1)]
end

-- Mind ---------------------------------------------------------------------------------
-- What makes a bot fight a person rather than a clock. Three things:
--   * an intent it moves by for a second or two (stalk outside reach, press
--     in, flank, bait a swing by stepping in and out, reset after an
--     exchange), chosen from the situation, so its feet say what it wants;
--   * the attacks it picks: it stops repeating what keeps getting parried,
--     shows an attack twice to then fake it and come from the other side,
--     and follows a feint with a quick attack elsewhere;
--   * what it has learned of the opponent: it feints more at one who bites
--     and less at one who does not, and parries later once feints have
--     drawn its guard.
-- `level` (0 to 1, Traits.mind) scales the second and third; the footwork is
-- everyone's. All of it is plain data and pure functions, driven by the server.

export type ScriptStep = { action: string, feint: boolean?, then_: string? }
export type Mind = {
	level: number,
	intent: string,
	since: number, -- when the intent began...
	until_: number, -- ...and when it runs out
	side: number, -- +1 / -1: the way it circles for this intent
	script: { ScriptStep }, -- a set-up in progress: the attacks it means to throw next
	last: { string }, -- its latest attacks, newest last
	stuffed: { [string]: number }, -- per attack: how much it has been parried lately
	feints: number, -- feints thrown...
	bites: number, -- ...and those the opponent raised a guard at
	baited: number, -- how sorely the opponent's feints have drawn its own guard
	habit: number, -- 0 guards early, 1 late (starts at Traits.parryHabit; drags and accels move it)
	manips: { string }, -- its own latest accels / drags, newest last
}

-- range: studs added to the bot's fighting distance; circle / speed: scale of
-- its sideways and its walking speed; gap: scale of the pause between its
-- attacks; reach: how far outside its distance it will still start an attack
-- (it closes the rest during the windup); time: how long the intent lasts.
BotBrain.Intents = {
	Stalk = { range = 1.3, circle = 0.6, speed = 0.7, gap = 1.5, reach = 0.6, time = { 0.9, 1.8 } },
	Press = { range = -0.3, circle = 0.35, speed = 1.0, gap = 0.45, reach = 1.6, time = { 1.3, 2.4 } },
	Flank = { range = 0.5, circle = 1.9, speed = 1.0, gap = 0.9, reach = 1.0, time = { 0.9, 1.6 } },
	-- steps in to draw a swing or a guard, then out again; throws nothing real
	Bait = { range = 1.9, circle = 0.3, speed = 1.0, gap = 99, reach = -99, time = { 1.0, 1.4 } },
	Reset = { range = 2.3, circle = 0.8, speed = 1.0, gap = 99, reach = -99, time = { 0.6, 1.1 } },
}
BotBrain.BaitIn = 0.45 -- share of a Bait spent stepping in
local INTENT_ORDER = { "Stalk", "Press", "Flank", "Bait", "Reset" }
local ATTACKS = { "Right", "Left", "Overhead", "Under", "Stab" }
local OPPOSITE = { Right = "Left", Left = "Right", Overhead = "Under", Under = "Overhead" }

function BotBrain.newMind(level: number?, t: number?, habit: number?): Mind
	return {
		level = math.clamp(level or 0.5, 0, 1),
		intent = "Stalk",
		since = t or 0,
		until_ = t or 0,
		side = 1,
		script = {},
		last = {},
		stuffed = {},
		feints = 0,
		bites = 0,
		baited = 0,
		habit = math.clamp(habit or 0.2, 0, 1),
		manips = {},
	}
end

-- event: what just happened to the bot, if anything: "hurt" (took a hit),
-- "landed" (its hit landed), "stuffed" (its attack was parried), "blocked"
-- (it parried theirs).
export type Situation = { stamina: number, oppStamina: number, event: string? }

-- How much the bot wants each intent now.
function BotBrain.intentWeights(mind: Mind, s: Situation, traits: Traits): { [string]: number }
	local w = { Stalk = 1.0, Press = 1.0, Flank = 0.6, Bait = 0.2 + 0.6 * mind.level, Reset = 0.2 }
	-- a quick-tempered bot presses more
	w.Press *= math.clamp(0.8 / math.max(traits.tempo, 0.2), 0.6, 2.2)
	if s.event == "hurt" then
		w.Reset *= 6
		w.Press *= 0.5
	elseif s.event == "landed" then
		w.Press *= 3
	elseif s.event == "stuffed" then
		w.Reset *= 2.5
		w.Flank *= 1.6
		w.Bait *= 1.6
		w.Press *= 0.5
	elseif s.event == "blocked" then
		w.Press *= 2.5
	end
	if s.oppStamina < 30 then
		w.Press *= 2.5 -- they are winded: no rest for them
	end
	if s.stamina < 35 then
		w.Stalk *= 2
		w.Reset *= 2
		w.Press *= 0.4
		w.Bait *= 0.3
	end
	-- not the same thing twice running, unless it is working
	if s.event ~= "landed" then
		w[mind.intent] *= 0.35
	end
	return w
end

local function roulette(order: { string }, weights: { [string]: number }, rng: Rng): string
	local total = 0
	for _, name in order do
		total += math.max(weights[name] or 0, 0)
	end
	local r = rng:NextNumber() * total
	for _, name in order do
		r -= math.max(weights[name] or 0, 0)
		if r < 0 then
			return name
		end
	end
	return order[#order]
end

-- Chooses the bot's next intent and starts it at t.
function BotBrain.nextIntent(mind: Mind, s: Situation, traits: Traits, rng: Rng, t: number): string
	local name = roulette(INTENT_ORDER, BotBrain.intentWeights(mind, s, traits), rng)
	local span = BotBrain.Intents[name].time
	mind.intent = name
	mind.since = t
	mind.until_ = t + lerp(span[1], span[2], rng:NextNumber())
	if rng:NextNumber() < 0.45 then
		mind.side = -mind.side
	end
	return name
end

-- The bot's feet at t: studs to add to its fighting distance, its signed
-- circling scale and its walking-speed scale. A Bait steps in close for its
-- first BaitIn, then out; a small sway rides on every intent so a bot that
-- holds its ground still looks alive.
function BotBrain.footwork(mind: Mind, t: number): (number, number, number)
	local I = BotBrain.Intents[mind.intent] or BotBrain.Intents.Stalk
	local range = I.range
	if mind.intent == "Bait" then
		local span = math.max(mind.until_ - mind.since, 1e-3)
		if (t - mind.since) / span < BotBrain.BaitIn then
			range = 0.1
		end
	end
	local sway = if mind.intent == "Stalk" or mind.intent == "Flank" then 0.3 else 0.12
	range += sway * math.sin(t * 6.9 + mind.side * 1.3)
	return range, I.circle * mind.side, I.speed
end

-- Whether the intent lets the bot start an attack from `dist` when its
-- fighting distance is `range`, and the scale of its pause between attacks.
function BotBrain.attackWindow(mind: Mind, dist: number, range: number): (boolean, number)
	local I = BotBrain.Intents[mind.intent] or BotBrain.Intents.Stalk
	return dist <= range + I.reach, I.gap
end

-- Notes for the mind. An attack thrown fades older grudges a little.
function BotBrain.noteAttack(mind: Mind, action: string)
	table.insert(mind.last, action)
	if #mind.last > 4 then
		table.remove(mind.last, 1)
	end
	for key, value in mind.stuffed do
		mind.stuffed[key] = value * 0.85
	end
end
function BotBrain.noteStuffed(mind: Mind, action: string)
	mind.stuffed[action] = (mind.stuffed[action] or 0) + 1
end
function BotBrain.noteLanded(mind: Mind, action: string)
	mind.stuffed[action] = math.max(0, (mind.stuffed[action] or 0) - 0.5)
end
function BotBrain.noteFeint(mind: Mind, bit: boolean)
	if bit then
		mind.bites += 1
	else
		mind.feints += 1
		if mind.feints > 12 then -- forget old habits: the opponent learns too
			mind.feints /= 2
			mind.bites /= 2
		end
	end
end
function BotBrain.noteBaited(mind: Mind)
	mind.baited = math.min(3, mind.baited + 1)
end
function BotBrain.noteParried(mind: Mind)
	mind.baited = math.max(0, mind.baited - 0.5)
end

-- How often the bot feints: its own rate, bent by how the opponent has taken
-- its feints so far (half as often at one who never bites, twice at one who
-- always does; one in two is assumed before anything is known).
function BotBrain.feintRate(mind: Mind, traits: Traits): number
	local bite = (math.min(mind.bites, mind.feints) + 1) / (mind.feints + 2)
	local bent = lerp(0.5, 2.0, bite)
	return math.min(0.6, traits.feint * (1 + (bent - 1) * mind.level))
end

-- How much later the bot raises its guard once feints have drawn it: the
-- later the guard, the less a feint finds it, and its window still covers
-- the blow.
function BotBrain.parryDelay(mind: Mind): number
	return math.min(0.11, 0.04 * mind.baited) * mind.level
end

-- How much the bot wants each attack now: its own leanings (stab share, a
-- favourite), what has been landing (memory), less of what keeps getting
-- parried, and not the same attack over and over.
function BotBrain.attackWeights(mind: Mind, traits: Traits, memory: Memory?): { [string]: number }
	local w = {}
	local n = #mind.last
	local last, before = mind.last[n], mind.last[n - 1]
	for _, a in ATTACKS do
		local base = if a == "Stab" then traits.stab else (1 - traits.stab) / 4
		if a == traits.favourite then
			base *= 1.6
		end
		if memory and (traits.adapt or 0) > 0 then
			base *= lerp(1, 0.5 + BotBrain.landRate(memory, a), traits.adapt or 0)
		end
		base /= 1 + 1.5 * (mind.stuffed[a] or 0) * mind.level
		if a == last then
			base *= if a == before then 0.2 else 1 - 0.6 * mind.level
		end
		w[a] = base
	end
	-- an attack just parried: come from the other side next
	if last and OPPOSITE[last] and (mind.stuffed[last] or 0) >= 1 then
		w[OPPOSITE[last]] *= 1 + mind.level
	end
	return w
end

function BotBrain.pickDirection(mind: Mind, traits: Traits, rng: Rng, memory: Memory?): string
	return roulette(ATTACKS, BotBrain.attackWeights(mind, traits, memory), rng)
end

-- The side a faked attack is followed from.
function BotBrain.otherSide(action: string, traits: Traits): string
	return OPPOSITE[action] or traits.favourite
end

-- The bot's next attack with a mind: a step of the set-up it is running, or
-- a fresh choice that may start one. Set-up ("show it twice, fake the third,
-- come from the other side"): the attack now and the same again as plain
-- attacks, then that attack feinted with otherSide to follow. Otherwise as
-- chooseAttack, with the feint rate bent by what the opponent does about
-- feints, and a feint sometimes followed at once by an attack elsewhere.
function BotBrain.planAttack(mind: Mind, traits: Traits, rng: Rng, riposte: boolean, stamina: number, P: any, memory: Memory?): (string, Follow?)
	local spare = stamina - P.Stamina.MissCost.Strike
	local step = if riposte then nil else table.remove(mind.script, 1)
	if step then
		if step.feint and spare > P.Stamina.FeintCost then
			return step.action, { input = "Feint", frac = lerp(0.5, 0.72, rng:NextNumber()), then_ = step.then_ }
		end
		return step.action, nil
	end
	local action = BotBrain.pickDirection(mind, traits, rng, memory)
	if riposte then
		return action, nil
	end
	local r = rng:NextNumber()
	local setUp = 0.22 * mind.level
	local feint = BotBrain.feintRate(mind, traits)
	local morph = traits.morph * (0.7 + 0.6 * mind.level)
	if r < setUp then
		if spare > P.Stamina.FeintCost + 2 * P.Stamina.MissCost.Strike then
			mind.script = { { action = action }, { action = action, feint = true, then_ = BotBrain.otherSide(action, traits) } }
		end
		return action, nil
	end
	r -= setUp
	if r < feint then
		if spare > P.Stamina.FeintCost then
			local follow: Follow = { input = "Feint", frac = lerp(0.3, 0.75, rng:NextNumber()) }
			if rng:NextNumber() < 0.6 * mind.level then
				follow.then_ = BotBrain.otherSide(action, traits)
			end
			return action, follow
		end
	elseif r < feint + morph then
		if spare > P.Stamina.MorphCost then
			return action, { input = otherKind(action, rng), frac = lerp(0.2, 0.6, rng:NextNumber()) }
		end
	elseif r < feint + morph + traits.combo then
		return action, { input = BotBrain.pickDirection(mind, traits, rng, memory), combo = true }
	end
	return action, nil
end

-- Swing manipulation ---------------------------------------------------------------------
-- A blade is carried by the view: turn into a swing and it arrives early (an
-- accel), turn away and it arrives late (a drag). Bots do both, and are
-- beaten by both: a bot that does not read the swing guards by habit, early
-- or late, and its window is open on that side only.

-- How long before the expected blow an unread guard goes up, as a share of
-- the block window: an early guard leaves little of its window after the
-- blow (a drag outlasts it), a late one little before (an accel beats it).
-- Measured (tests, "unread guard"): a plain strike lands within 0.015 s of
-- hitEta; from the middle of the bots' range a good drag (up to 60 degrees,
-- at the turn cap) 0.1 to 0.13 s after it, a good sideways accel 0.07 to
-- 0.1 s before it (from the far end, less). With the 0.425 s
-- window that leaves 0.064 s after the blow for an early guard and 0.051 s
-- before it for a late one: past a plain swing by about the bots' own timing
-- error, short of a good drag or accel.
BotBrain.EarlyLead = 0.85
BotBrain.LateLead = 0.12

-- How long before the expected blow this bot raises its guard. With chance
-- traits.manipRead (else Dummy.ManipRead) it reads the swing and centres its
-- window on it, which no accel or drag escapes; otherwise it goes by habit.
function BotBrain.parryLeadFor(mind: Mind, traits: Traits, rng: Rng, P: any): number
	if BotBrain.readsTurn(traits, rng, P) then
		return BotBrain.parryLead(P)
	end
	return BotBrain.habitLead(mind, P)
end

-- Whether it reads this swing's turn (rolled once a swing): traits.manipRead, else Dummy.ManipRead.
function BotBrain.readsTurn(traits: Traits, rng: Rng, P: any): boolean
	local read = traits.manipRead or (P.Dummy and P.Dummy.ManipRead) or 0
	return rng:NextNumber() < read
end

-- How long before the blow an unread guard goes up, by its habit.
function BotBrain.habitLead(mind: Mind, P: any): number
	local cfg = P.Actions.Parry
	local window = cfg.windup + cfg.release + P.Parry.LateTolerance
	return window * lerp(BotBrain.EarlyLead, BotBrain.LateLead, math.clamp(mind.habit, 0, 1))
end

-- A blow that came after its guard had closed (a drag) makes the bot guard
-- later; one that came before its guard was up (an accel) makes it guard
-- sooner. As much as it has a mind.
function BotBrain.noteDragged(mind: Mind)
	mind.habit = math.clamp(mind.habit + 0.3 * mind.level, 0, 1)
end
function BotBrain.noteRushed(mind: Mind)
	mind.habit = math.clamp(mind.habit - 0.3 * mind.level, 0, 1)
end

-- which way each strike's blade travels: { yaw, pitch }, +yaw = to the
-- fighter's left, +pitch = up
local TRAVEL = { Right = { 1, 0 }, Left = { -1, 0 }, Overhead = { 0, -1 }, Under = { 0, 1 } }

-- Whether the bot manipulates this attack: "Accel", "Drag" or nil. With
-- chance traits.manip (else Dummy.Manip); one or the other evenly, but never
-- the same a third time running. Only a strike that travels can be turned
-- with or against: a thrust has nothing to turn into, a parry nothing to land.
function BotBrain.chooseManip(mind: Mind, traits: Traits, rng: Rng, action: string, P: any): string?
	local chance = traits.manip or (P.Dummy and P.Dummy.Manip) or 0
	if not TRAVEL[action] or rng:NextNumber() >= chance then
		return nil
	end
	local kind = if rng:NextNumber() < 0.5 then "Accel" else "Drag"
	local n = #mind.manips
	if mind.manips[n] == kind and mind.manips[n - 1] == kind then
		kind = if kind == "Accel" then "Drag" else "Accel"
	end
	table.insert(mind.manips, kind)
	if #mind.manips > 4 then
		table.remove(mind.manips, 1)
	end
	return kind
end

-- How a manipulating bot turns (as far as still lands, played forward each
-- frame) is ManipControl's; how far at most is its level's ManipTurn.
-- NearRange: where it steps in to while it does (manipRange).
BotBrain.NearRange = 3.6

-- Idle gap before the next attack, around the bot's tempo.
function BotBrain.attackGap(traits: Traits, rng: Rng): number
	return traits.tempo * lerp(0.5, 1.5, rng:NextNumber())
end

-- The range a bot holds while its own accel or drag is on its way: a step
-- in to NearRange, as a player's footwork does, for the arc gives a turn
-- more time the nearer it lands. range: what it holds for a plain swing;
-- extra: the weapon's extraMeasure. Held RangeSlack nearer, as steer stops
-- that far short of a range it closes on (tests, "footwork": in by the
-- release, and held there through it). Measured with Master's turn
-- (ManipControl, margin 0.25): a longsword's sideways drag lands 0.176 s
-- late from 3.6, 0.166 from 4.0 and 0.096 from 4.45, its accel 0.11 /
-- 0.1 / 0.073 s sooner, an Under drag 0.125 / 0.071 / 0.038; from 3.2 a
-- battleaxe Overhead drag misses, so it steps no nearer than NearRange, nor
-- out from a nearer range. A plain swing keeps its own small step: the
-- longer one is the tell a human reads, the same as a player's.
function BotBrain.manipRange(kind: string?, range: number, extra: number): number
	if kind ~= "Accel" and kind ~= "Drag" then
		return range
	end
	return math.min(range, BotBrain.NearRange - BotBrain.RangeSlack + extra)
end

-- "Dummy2 3 : 1 Dummy3"
function BotBrain.scoreText(a: string, scoreA: number, scoreB: number, b: string): string
	return string.format("%s %d : %d %s", a, scoreA, scoreB, b)
end

return BotBrain

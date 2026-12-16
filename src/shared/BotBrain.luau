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
	moveSpeed: number, -- studs/s
	circleSpeed: number, -- studs/s sideways while in range
	circleDir: number, -- +1 / -1
	-- set by a difficulty level (BotBrain.skilled); absent on a plain personality
	parryCap: number?, -- parrySkill never goes above this (0.85 without a level)
	guardRead: number?, -- chance to pick a guard that stops the attack (else Dummy.GuardRead)
	punish: number?, -- chance to attack at once into an opening
	adapt: number?, -- how much it favours the attacks that have been landing
	dodge: number?, -- chance to also step out of reach of a noticed attack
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
		range = range(4.0, 4.9),
		turnRate = range(220, 340),
		aimError = range(3, 10),
		lowStamina = range(22, 35),
		recoverTo = range(55, 80),
		moveSpeed = range(6, 8),
		circleSpeed = range(0.8, 2.2),
		circleDir = if r:NextNumber() < 0.5 then -1 else 1,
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
		t.parrySkill = level.Parry * math.min(1, traits.parrySkill / 0.85)
	end
	if level.Riposte then
		t.riposte = level.Riposte
	end
	t.guardRead = level.GuardRead
	t.punish = level.Punish
	t.adapt = level.Adapt
	t.dodge = level.Dodge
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
	circle: number, -- signed sideways speed
	-- the bot's own phase (Idle / Windup / Release / Recovery) for a simple
	-- slow-down; nil when the caller scales speed itself (CombatRules.moveStep)
	phase: string?,
}

-- Wanted horizontal velocity: close in to `range`, back off when nearer, drift
-- sideways, and keep off the arena edge.
function BotBrain.steer(c: SteerContext): Vector3
	local to = (c.opp - c.pos) * FLAT
	local d = to.Magnitude
	local dir = if d > 1e-3 then to / d else Vector3.new(0, 0, -1)
	local side = Vector3.new(-dir.Z, 0, dir.X)
	local gap = d - c.range
	local radial = 0
	if gap > 0.4 then
		radial = math.min(1, gap / 1.5)
	elseif gap < -0.4 then
		radial = math.max(-1, gap / 1.5)
	end
	local v = dir * radial * c.speed + side * c.circle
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

-- Fighting ---------------------------------------------------------------------------

-- When the blade of an attack released at releaseAt is expected to arrive.
function BotBrain.hitEta(action: string, releaseAt: number, P: any): number
	local cfg = P.Actions[action]
	local share = if cfg.kind == "Stab" then 0.3 else 0.55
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
		local at = c.hitAt - BotBrain.parryLead(P) + wobble(rng, traits.timingError * 1.5)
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

export type Follow = { input: string, frac: number?, combo: boolean? }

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

-- Idle gap before the next attack, around the bot's tempo.
function BotBrain.attackGap(traits: Traits, rng: Rng): number
	return traits.tempo * lerp(0.5, 1.5, rng:NextNumber())
end

-- "Dummy2 3 : 1 Dummy3"
function BotBrain.scoreText(a: string, scoreA: number, scoreB: number, b: string): string
	return string.format("%s %d : %d %s", a, scoreA, scoreB, b)
end

return BotBrain

--!strict
-- How a duel bot attacks with its feet (ReplicatedStorage.Blades.Footwork).
-- Pure: no Instances, services or clocks; positions, times, P (Config for the
-- bot's weapon) and a random source (NextNumber / NextInteger) are passed in,
-- as BotBrain's are. BotBrain says what range a bot holds and when it may
-- attack; this says how it closes for each attack and where it goes round the
-- opponent while blades are out:
--
--   entries (chosen per attack, weighted by skill and a personality lean):
--     Straight  today's approach: nothing changes.
--     Angle     cuts sideways round the opponent just before attacking, to the
--               side they are already turned away from (else against the way
--               they are turning, else its own side), and waits to attack
--               until it is AngleGoal degrees off their facing (or AngleTime
--               has passed). Against someone who tracks it OppReact late the
--               cut keeps it (speed / distance) x OppReact off their facing.
--     Long      stands off out of its normal attack distance, starts the
--               windup from there and walks in through it, so the walk and the
--               release lunge carry it into range: the blade lands while the
--               opponent was still reading the swing as out of reach. How far
--               out is measured (longStart: the movement rules played forward
--               for every attack of the weapon), never further than LongMax.
--               No accel or drag on a Long swing (ManipControl plans a turn
--               for the distance as it stands, not one closing at full walk).
--   side pressure: during its own windup and release (not a Long one, not
--     while it accels or drags), during the opponent's windup (with the way
--     their blade travels, so it has to chase) and their recovery (to their
--     weaker side), it circles round them. Bounded so its own blade still
--     lands: the bearing turns at speed / distance, at most TurnShare of its
--     turn cap, and the speed asked is at most PressureShare of the sideways
--     walk the movement rules allow in that phase (Strafe x the phase's
--     share), so steer's range hold keeps room under the rules' cap.
--
--   local st = Footwork.new(lean)            -- per bot; lean -1 (Angle) .. 1 (Long)
--   local out = Footwork.step(st, ctx, rng)  -- every frame
--
-- Integration in BladesServer fightStep (one call a frame):
--   * call Footwork.step once a frame AFTER the attack code (the plans loop,
--     the bait and "attack when idle ..." blocks) and BEFORE "face the
--     opponent": so a swing started this frame is seen at once (its entry is
--     fixed, out.manip is right for the manip roll below it). Keep the result
--     as bot.fw; the attack gate reads the previous frame's bot.fw.
--   * attack gate ("attack when idle, rested, in range"): with
--       local fw = bot.fw
--       local attacks = BotBrain.Intents[mind.intent].reach > -50  -- not a Bait / Reset
--     use (mayAttack or (fw and fw.startFrom and attacks and dist <= fw.startFrom))
--     and not (fw and fw.hold), in place of mayAttack.
--   * manip roll ("bot.manip = BotBrain.chooseManip(...)"): only when out.manip.
--   * range: when out.range is set it replaces the range passed to steer (the
--     whole `range = extra + if swinging ... else bot.rangeNow` expression),
--     unless bot.regen, a dodge, a backoff or the lead's own defensive step
--     is on (those win); pass pace = out.pace when out.pace is set.
--   * circle: when out.circle is set it replaces `circle` (bot.circleNow),
--     unless bot.regen or tac.circle (those win). It is already the full
--     signed speed: do not scale it by circleScale.
--   * nothing else: steer, moveStep, the turn (at the cap, toward the bearing
--     plus ManipControl's turn) and the arena edge stay as they are.
-- Context: Footwork.Context below; every distance is root to root, flat.

local BotBrain = require(script.Parent:WaitForChild("BotBrain"))

local Footwork = {}

Footwork.Entries = { "Straight", "Angle", "Long" }

-- Choosing an entry. Weight = base + perSkill x skill, then the lean (-1..1)
-- moves up to LeanShare of the Angle weight to Long (lean > 0) or back. An
-- entry chosen twice running has its weight cut by (skill) the third time: a
-- skilled bot never goes the same way three times, a clumsy one often does.
Footwork.Weights = {
	Straight = { 1.0, -0.75 },
	Angle = { 0.1, 0.5 },
	Long = { 0.05, 0.55 },
}
Footwork.LeanShare = 0.35

Footwork.Lead = 0.7 -- seconds before its next attack is due that the entry's approach takes over
Footwork.FaceDeadband = 10 -- degrees: this close to their facing line, it has no side yet by their facing

-- Angle: a sideways cut just before attacking.
Footwork.AngleGoal = 18 -- degrees off the opponent's facing before it attacks...
Footwork.AngleTime = 0.6 -- ...or this long into the cut, whichever comes first
Footwork.CutShare = 0.9 -- share of the sideways walk speed the cut uses
-- The opponent model the measures use: someone who turns toward where they
-- saw it this long ago, at no more than their turn cap (a player's reaction
-- to a change of direction; BotBrain's reactions are 0.15 to 0.28 s).
Footwork.OppReact = 0.2

-- Long: starting the windup from outside its attack distance.
Footwork.LongLand = 4.45 -- the base distance (root to root less extraMeasure) it plans to be at when its blade is due (BotBrain.hitEta): the middle of the bots' fighting range
Footwork.LongMin = 0.8 -- studs past its attack distance a Long entry starts at least...
Footwork.LongMax = 3.0 -- ...and at most (at skill 1; LongMax x (0.5 + skill / 2) below), never past longStart
-- the attacks a Long entry must land with, whichever the bot then picks
Footwork.LongActions = { "Right", "Left", "Overhead", "Under", "Stab" }

-- Side pressure.
Footwork.PressureShare = 0.8 -- share of the sideways walk the rules allow in the phase
Footwork.TurnShare = 0.6 -- share of its turn rate (its cap while attacking) the bearing may use
Footwork.PressureFloor = 0.25 -- share of the bound a skill-0 bot circles at (1 at skill 1)
Footwork.EdgeRoom = 3 -- studs: this close to the arena edge it does not circle outward

Footwork.Frame = 1 / 60 -- seconds: the step longStart plays the movement rules forward in

-- which way each strike's blade travels in its swinger's view: +1 to the
-- swinger's left (a positive yaw; the way BotBrain.bearingOffset grows),
-- -1 to their right, 0 up or down (BotBrain / ManipControl TRAVEL)
Footwork.Travel = { Right = 1, Left = -1, Overhead = 0, Under = 0, Stab = 0 }

export type Rng = { NextNumber: (any) -> number, NextInteger: (any, number, number) -> number }

export type Context = {
	t: number, -- now
	pos: Vector3, -- own root
	opp: Vector3, -- opponent's root
	oppLook: Vector3, -- opponent's facing, flat (unit or not)
	oppTurn: number?, -- their yaw rate, deg/s, + the way bearingOffset grows (their left); nil: unknown
	dist: number?, -- flat distance (computed when nil)
	range: number, -- the range it holds now (bot.rangeNow)
	window: number, -- the distance its intent lets it start an attack from (traits.range + Intents[intent].reach)
	extra: number, -- BotBrain.extraMeasure(geom)
	walk: number, -- its full walk speed (walk x traits.moveScale)
	turnRate: number, -- its own turn rate, deg/s (traits.turnRate)
	P: any, -- own weapon's parameters
	seq: number?, -- own action's seq (s.seq)
	action: string?, -- own action (s.action), nil when idle
	phase: string?, -- its phase (Rules.phaseOf), nil when idle
	stopped: boolean?, -- own action parried / chambered (s.stopped)
	cap: number?, -- own yaw cap now, deg/s (Rules.turnCap(s, t, P).X), nil: uncapped
	manip: boolean?, -- an accel or drag of its own is running (bot.manip set for this swing)
	due: number, -- seconds until its next attack is due (bot.nextAttack - t; <= 0: due)
	oppAction: string?, -- their action
	oppPhase: string?, -- its phase
	oppSeq: number?, -- its seq (os_.seq)
	oppCap: number?, -- their yaw cap now, deg/s (Rules.turnCap(os_, t, OP).X), nil: uncapped
	center: Vector3, -- arena
	radius: number,
	skill: number, -- 0 (Easy ~0.1) .. 1 (Master)
}

export type Out = {
	entry: string, -- the swing's entry while it swings, else the next attack's
	range: number?, -- range for steer (replaces it), nil: keep yours
	pace: number?, -- steer pace with that range, nil: keep yours
	circle: number?, -- signed circle speed for steer (replaces it), nil: keep yours
	startFrom: number?, -- it may start an attack from this distance (Long), nil: no change
	hold: boolean, -- do not start an attack yet (an Angle cut still under way)
	manip: boolean, -- false: no accel or drag for the swing in progress
}

export type State = {
	lean: number,
	entry: string, -- for the next attack
	depth: number?, -- a Long entry's start distance (set when it is chosen)
	last: { string }, -- latest entries, newest last
	seq: number?, -- own action seq last seen
	swing: string, -- the entry of the swing in progress
	swingSide: number,
	approach: boolean, -- the entry's approach has begun
	cutAt: number,
	side: number, -- +1 / -1: the way it circles (positive: steer's +circle)
	oppSeq: number?, -- their attack it last picked a side for
	oppSide: number,
	chosen: boolean,
}

local function sign(x: number): number
	return if x < 0 then -1 else 1
end

local function lerp(a: number, b: number, u: number): number
	return a + (b - a) * u
end

function Footwork.new(lean: number?): State
	return {
		lean = math.clamp(lean or 0, -1, 1),
		entry = "Straight",
		depth = nil,
		last = {},
		seq = nil,
		swing = "Straight",
		swingSide = 1,
		approach = false,
		cutAt = 0,
		side = 1,
		oppSeq = nil,
		oppSide = 1,
		chosen = false,
	}
end

-- Entry weights for a skill (0..1) and a lean (-1 Angle .. 1 Long).
function Footwork.weights(skill: number, lean: number?): { [string]: number }
	local s = math.clamp(skill, 0, 1)
	local l = math.clamp(lean or 0, -1, 1)
	local w = {}
	for name, ab in Footwork.Weights do
		w[name] = math.max(0, ab[1] + ab[2] * s)
	end
	w.Angle *= 1 - Footwork.LeanShare * l
	w.Long *= 1 + Footwork.LeanShare * l
	return w
end

-- Movement ----------------------------------------------------------------------

-- The range a Long swing holds: it walks in at full pace to where an accel
-- or drag would (BotBrain.manipRange), so it is still closing when its blade
-- is due rather than braking short of it.
function Footwork.longHold(extra: number): number
	return BotBrain.NearRange - BotBrain.RangeSlack + extra
end

-- The distance, `at` seconds after starting `action` from `start` closing at
-- v0 (studs/s, + in), walking straight at a standing opponent while holding
-- `hold`: steer's radial hold (RangeGain, RangeSlack, pace 1), the movement
-- rules (P.Movement: the phase's share eased over Smooth, backpedal, the
-- release lunge) and the eased walk (MoveAccelTime), frame by frame as
-- BladesServer moves a bot.
function Footwork.closeIn(P: any, action: string, walk: number, start: number, hold: number, at: number, v0: number?): number
	local M = P.Movement
	local cfg = P.Actions[action]
	local byKind = M and M.Action[cfg.kind]
	local d, v, smooth, t = start, v0 or 0, 1, 0
	while t < at - 1e-9 do
		local dt = math.min(Footwork.Frame, at - t)
		local gap = d - hold
		local off = sign(gap) * math.max(0, math.abs(gap) - BotBrain.RangeSlack)
		local want = math.clamp(off * BotBrain.RangeGain, -walk, walk)
		local phase = if t < cfg.windup then "Windup" elseif t < cfg.windup + cfg.release then "Release" else "Recovery"
		local target = byKind and byKind[phase] or 1
		local forward = if want > 0.1 then 1 elseif want < -0.1 then -1 else 0
		if M and forward < 0 then
			target *= M.Back
		end
		if M and M.Smooth > 0 then
			smooth = target + (smooth - target) * math.exp(-dt / M.Smooth)
		else
			smooth = target
		end
		local cap = walk * smooth
		want = math.clamp(want, -cap, cap)
		v = want + (v - want) * math.exp(-dt / BotBrain.MoveAccelTime)
		local lunge = 1
		local L = M and M.Lunge
		if L and phase == "Release" and forward >= L.MinForward then
			local x = (t - cfg.windup) / L.Time
			if x >= 0 and x < 1 then
				lunge = 1 + (L.Scale - 1) * math.sin(math.pi * x)
			end
		end
		d = math.max(d - v * lunge * dt, BotBrain.MinSeparation)
		t += dt
	end
	return d
end

-- The furthest a Long entry may start (root to root) for the bot's blade to
-- be within LongLand (+ extra) of the opponent when it is due (hitEta), from
-- standing (v0 = 0) or closing at v0: the nearest of every attack in
-- LongActions the weapon has, so any attack it then picks lands.
local starts: { [any]: { [string]: number } } = setmetatable({}, { __mode = "k" }) :: any
function Footwork.longStart(P: any, walk: number, extra: number, v0: number?): number
	-- worked out once per weapon, walk and measure (and the timings, so a
	-- number tuned at run time is picked up)
	local A, M = P.Actions, P.Movement
	local key = string.format(
		"%.4f|%.4f|%.4f|%.4f|%.4f|%.4f|%.4f|%.4f",
		walk,
		extra,
		v0 or 0,
		A.Right.windup + A.Overhead.windup + A.Under.windup + A.Stab.windup,
		A.Right.release + A.Overhead.release + A.Under.release + A.Stab.release,
		if M then M.Action.Strike.Windup + M.Action.Strike.Release + M.Action.Stab.Release else 0,
		if M then M.Lunge.Scale + M.Lunge.Time + M.Smooth else 0,
		Footwork.LongLand
	)
	local byP = starts[P]
	if not byP then
		byP = {}
		starts[P] = byP
	end
	local known = byP[key]
	if known then
		return known
	end
	local hold = Footwork.longHold(extra)
	local land = Footwork.LongLand + extra
	local best = math.huge
	for _, action in Footwork.LongActions do
		local cfg = P.Actions[action]
		if cfg then
			local at = BotBrain.hitEta(action, cfg.windup, P)
			local lo, hi = land, land + 30
			for _ = 1, 26 do
				local mid = (lo + hi) / 2
				if Footwork.closeIn(P, action, walk, mid, hold, at, v0) <= land then
					lo = mid
				else
					hi = mid
				end
			end
			best = math.min(best, lo)
		end
	end
	byP[key] = best
	return best
end

-- The sideways walk speed the movement rules allow its own phase (Strafe x
-- the phase's share; Idle: Strafe alone).
function Footwork.strafeSpeed(P: any, walk: number, action: string?, phase: string?): number
	local M = P.Movement
	if not M then
		return walk
	end
	local share = 1
	local cfg = action and P.Actions[action]
	if cfg and phase then
		local byKind = M.Action[cfg.kind]
		share = byKind and byKind[phase] or 1
	end
	return walk * share * M.Strafe
end

-- The fastest it may circle at `dist` and keep facing the opponent with turn
-- rate `rate` (deg/s): the bearing turns at speed / distance, kept to
-- TurnShare of the rate.
function Footwork.turnBound(rate: number, dist: number): number
	return Footwork.TurnShare * math.rad(math.max(rate, 0)) * math.max(dist, 0)
end

-- Geometry ------------------------------------------------------------------------

-- Degrees from the opponent's facing to the bearing of the bot as seen from
-- them; + the way steer's +circle moves it (their left).
function Footwork.offFacing(pos: Vector3, opp: Vector3, oppLook: Vector3): number
	return BotBrain.bearingOffset(oppLook, pos - opp)
end

-- A circle sign that does not walk it out of the arena: near the edge, a way
-- round that heads outward is turned back.
local function keepIn(c: Context, side: number): number
	local fromC = (c.pos - c.center) * Vector3.new(1, 0, 1)
	if fromC.Magnitude < c.radius - Footwork.EdgeRoom or fromC.Magnitude < 1e-3 then
		return side
	end
	local to = (c.opp - c.pos) * Vector3.new(1, 0, 1)
	if to.Magnitude < 1e-3 then
		return side
	end
	local dir = to.Unit
	local tangent = Vector3.new(-dir.Z, 0, dir.X) * side
	if tangent:Dot(fromC.Unit) > 0.3 then
		return -side
	end
	return side
end

-- The side to go round them: further from their facing if they are already
-- turned away; else against the way they are turning; else its own.
function Footwork.pickSide(c: Context, own: number): number
	local off = Footwork.offFacing(c.pos, c.opp, c.oppLook)
	local side = own
	if math.abs(off) > Footwork.FaceDeadband then
		side = sign(off)
	elseif c.oppTurn and math.abs(c.oppTurn) > 30 then
		side = -sign(c.oppTurn)
	end
	return keepIn(c, side)
end

-- Choosing ------------------------------------------------------------------------

-- Picks the entry for its next attack (and a Long entry's start distance).
-- `window`: the distance its intent lets it attack from now.
function Footwork.choose(st: State, c: Context, rng: Rng): string
	local w = Footwork.weights(c.skill, st.lean)
	local n = #st.last
	if n >= 2 and st.last[n] == st.last[n - 1] then
		local e = st.last[n]
		w[e] *= 1 - math.clamp(c.skill, 0, 1)
	end
	-- a Long entry only where it has room to be one
	local depth = nil
	if w.Long > 0 then
		local most = Footwork.longStart(c.P, c.walk, c.extra) - c.window
		local room = math.min(most, Footwork.LongMax * (0.5 + 0.5 * math.clamp(c.skill, 0, 1)))
		if c.window <= 0 or room < Footwork.LongMin then
			w.Long = 0
		else
			depth = c.window + lerp(Footwork.LongMin, room, rng:NextNumber())
		end
	end
	local total = 0
	for _, name in Footwork.Entries do
		total += w[name]
	end
	local r = rng:NextNumber() * total
	local pick = "Straight"
	for _, name in Footwork.Entries do
		r -= w[name]
		if r < 0 then
			pick = name
			break
		end
	end
	st.entry = pick
	st.depth = if pick == "Long" then depth else nil
	st.approach = false
	st.chosen = true
	table.insert(st.last, pick)
	if #st.last > 4 then
		table.remove(st.last, 1)
	end
	return pick
end

-- Per frame -----------------------------------------------------------------------

local function attacking(P: any, action: string?): boolean
	local cfg = action and P.Actions[action]
	return cfg ~= nil and (cfg.kind == "Strike" or cfg.kind == "Stab")
end

-- How fast side pressure circles: the bound for the phase and turn rate, by skill.
function Footwork.pressureSpeed(c: Context, rate: number, action: string?, phase: string?, dist: number): number
	local bound = math.min(Footwork.PressureShare * Footwork.strafeSpeed(c.P, c.walk, action, phase), Footwork.turnBound(rate, dist))
	return bound * lerp(Footwork.PressureFloor, 1, math.clamp(c.skill, 0, 1))
end

function Footwork.step(st: State, c: Context, rng: Rng): Out
	local dist = c.dist or ((c.opp - c.pos) * Vector3.new(1, 0, 1)).Magnitude
	local out: Out = { entry = st.entry, hold = false, manip = true }
	if not st.chosen then
		Footwork.choose(st, c, rng)
		out.entry = st.entry
	end

	-- a new attack of its own: it was approached with st.entry (a Long one
	-- only if it really started from out past its window); the next attack
	-- gets a new entry
	if c.action and c.seq ~= st.seq then
		st.seq = c.seq
		if attacking(c.P, c.action) then
			local entry = st.entry
			if entry == "Long" and dist <= c.window + 0.05 then
				entry = "Straight"
			end
			st.swing = entry
			st.swingSide = if st.approach then st.side else Footwork.pickSide(c, st.side)
			Footwork.choose(st, c, rng)
		end
	end

	local swinging = attacking(c.P, c.action) and not c.stopped and (c.phase == "Windup" or c.phase == "Release")
	if swinging then
		out.entry = st.swing
		if st.swing == "Long" then
			-- straight in at full pace; no manipulation
			out.range = Footwork.longHold(c.extra)
			out.pace = 1
			out.circle = 0
			out.manip = false
		elseif not c.manip then
			out.circle = st.swingSide * Footwork.pressureSpeed(c, c.cap or c.turnRate, c.action, c.phase, dist)
		end
		return out
	end
	if c.action then
		return out -- its own recovery, a parry: the server's footwork
	end

	-- their swing coming: circle with their blade's travel so it has to chase
	local theirs = attacking(c.P, c.oppAction)
	if theirs and c.oppPhase == "Windup" then
		if c.oppSeq ~= st.oppSeq then
			st.oppSeq = c.oppSeq
			local travel = Footwork.Travel[c.oppAction :: string] or 0
			st.oppSide = keepIn(c, if travel ~= 0 then travel else Footwork.pickSide(c, st.side))
		end
		out.circle = st.oppSide * Footwork.pressureSpeed(c, c.turnRate, nil, nil, dist)
		return out
	elseif theirs and c.oppPhase == "Release" then
		return out -- on its guard: the defence's footwork
	end

	-- the approach for its next attack
	if c.due <= Footwork.Lead then
		if not st.approach then
			st.approach = true
			st.cutAt = c.t
			st.side = Footwork.pickSide(c, st.side)
		end
		if st.entry == "Angle" then
			local speed = math.min(Footwork.CutShare * Footwork.strafeSpeed(c.P, c.walk, nil, nil), Footwork.turnBound(c.turnRate, dist))
			-- keep going the way it cut, unless the edge turns it back
			st.side = keepIn(c, st.side)
			out.circle = st.side * speed
			local off = Footwork.offFacing(c.pos, c.opp, c.oppLook)
			out.hold = math.abs(off) < Footwork.AngleGoal and c.t - st.cutAt < Footwork.AngleTime
		elseif st.entry == "Long" and st.depth and c.window > 0 then
			-- stand off at its start distance (stepping out to it if nearer), then go
			out.range = (st.depth :: number) - BotBrain.RangeSlack
			out.startFrom = st.depth
			out.manip = false
		end
		return out
	end

	-- they are recovering: round to their weaker side
	if theirs and c.oppPhase == "Recovery" then
		out.circle = Footwork.pickSide(c, st.side) * Footwork.pressureSpeed(c, c.turnRate, nil, nil, dist)
	end
	return out
end

return Footwork

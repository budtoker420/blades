--!strict
-- How a bot turns a swing it drags or accels (ReplicatedStorage.Blades.ManipControl).
-- A blade is carried by the view: turn against a swing and it arrives late
-- (a drag), turn with it and it arrives early (an accel). How far either can
-- go is set by the swing's arc, not by the turn cap: a drag turned away and
-- held too long carries the blade past the target, an accel turned too far
-- with the blade puts the target behind where the arc begins. A player feels
-- that edge out; a bot works it out, every frame of the swing, by playing the
-- rest of the swing forward from where it stands. Both axes turn: the one
-- the blade travels along (yaw for a Right or a Left, pitch for an Overhead
-- or an Under) and the other, which moves the arc's path past the target
-- (most of all for an Under, and for a level whose main turn is short):
--   drag   first picks where to turn to (`goal`): of a few, against the
--          blade and to either side, the one whose latest sweep back that
--          still lands lands latest. That takes some frames (PickPerFrame
--          a frame), turning away along the main axis meanwhile. Then it
--          turns there at the cap and holds, as long as sweeping back from
--          the next frame on still lands; then sweeps back to face the
--          target. On one axis the best any capped turn can do, found by a
--          search over every path, is a hold and one sweep back like this
--          (tests/ManipControl).
--   accel  each frame, a frame toward each of a few goals (with the blade,
--          held, or back to facing, each with the other axis to either
--          side, level, or held), then held there: whichever lands soonest,
--          but not sooner than `earliest` into the release on the target
--          where it stands while another choice lands after it (a blade
--          that meets the target as the release opens comes from inside
--          it: a bot leaves that alone).
-- The blade is SwingMath's pose in the fighter's view, its edge line and
-- the sides of its outline as Sweep casts them. The target is what the
-- server's rays would hit: the opponent's own parts as they stand this frame
-- (query.target, from targetFrom), else an R6 fighter at rest; `margin`
-- studs further off than it stands, so a step back still meets the blade.
-- A real fighter is wider than one at rest (an arm out, a blade raised to
-- swing), so a drag held against it meets it sooner. An accel plays up to
-- 12 swings forward a frame, a drag one (and some 10 while it picks), each
-- some hundred poses (cached), only while a bot manipulates.
--   local st = ManipControl.new()
--   local yawDeg, pitchDeg = ManipControl.step(st, query)   every frame of the swing

local Blades = script.Parent
local SwingMath = require(Blades:WaitForChild("SwingMath"))
local Sweep = require(Blades:WaitForChild("Sweep"))
local Weapons = require(Blades:WaitForChild("Weapons"))

local ManipControl = {}

-- which way each strike's blade travels: { yaw, pitch }, +yaw = to the
-- fighter's left, +pitch = up
ManipControl.TRAVEL = { Right = { 1, 0 }, Left = { -1, 0 }, Overhead = { 0, -1 }, Under = { 0, 1 } }

ManipControl.Frame = 1 / 60 -- seconds: the step a turn is played forward in
ManipControl.Scan = 0.004 -- seconds between the poses a contact is looked for at
ManipControl.PickPerFrame = 1 -- a drag's goals weighed a frame while it picks (some 2 ms each)
ManipControl.Bisect = 7 -- halvings of the latest sweep back a drag's goal is weighed by
-- a drag's goals: along the main axis against the blade, and to the other
-- axis's side, as shares of the level's turn on each (level ones first: an
-- even score keeps the one-axis turn)
ManipControl.DragGoals = {
	{ 1, 0 }, { 1, -0.5 }, { 1, 0.5 }, { 1, -1 }, { 1, 1 },
	{ 0.6, 0 }, { 0.6, -0.5 }, { 0.6, 0.5 }, { 0.6, -1 }, { 0.6, 1 },
	{ 0.3, 0 }, { 0.3, -0.5 }, { 0.3, 0.5 }, { 0.3, -1 }, { 0.3, 1 },
}

-- the target, an R6 fighter at rest, in its root's frame: centre, half size
ManipControl.BODY = {
	{ Vector3.new(0, 0, 0), Vector3.new(1, 1, 0.5) }, -- torso
	{ Vector3.new(0, 1.5, 0), Vector3.new(1, 0.5, 0.5) }, -- head
	{ Vector3.new(-1.5, 0, 0), Vector3.new(0.5, 1, 0.5) }, -- arms
	{ Vector3.new(1.5, 0, 0), Vector3.new(0.5, 1, 0.5) },
	{ Vector3.new(-0.5, -2, 0), Vector3.new(0.5, 1, 0.5) }, -- legs
	{ Vector3.new(0.5, -2, 0), Vector3.new(0.5, 1, 0.5) },
}

export type State = {
	back: boolean, -- a drag sweeping back
	expected: number?, -- seconds into the release it last expected the blade to land
	goal: { number }?, -- a drag's goal once picked: { yaw, pitch } degrees off facing
	pick: { i: number, best: { number }?, score: number? }?, -- a drag's pick so far
}

-- a box of the target in the frame that faces it from the swinger's root
-- (origin at the root, -Z toward the target's root): its CFrame and half size
export type Box = { cf: CFrame, half: Vector3 }

export type Query = {
	kind: string, -- "Accel" / "Drag"
	action: string, -- a strike: Right, Left, Overhead, Under
	weapon: string?,
	cfg: { windup: number, release: number }, -- the action's timings (P.Actions[action])
	el: number, -- seconds into the action
	yaw: number, -- degrees it is turned off facing the target, +left
	pitch: number, -- degrees it looks up
	distance: number, -- studs, root to root on the flat
	rise: number?, -- studs the target's root is above its own
	turn: { Yaw: number, Pitch: number }, -- the furthest it turns, degrees
	rate: { Yaw: number, Pitch: number }, -- the fastest it turns, deg/s (the cap)
	margin: number?, -- studs further off than it stands that the blade must still reach
	target: { Box }?, -- the opponent's parts (targetFrom); nil: an R6 fighter at rest
	earliest: number?, -- seconds into the release an accel lands at the soonest (default 0)
}

function ManipControl.new(): State
	return { back = false, expected = nil, goal = nil, pick = nil }
end

-- The target's boxes from its parts: `facing` is the frame at the swinger's
-- root turned to face the target's root (CFrame.new(rootPos) *
-- CFrame.Angles(0, bearing, 0)); parts: what a ray may hit (CanQuery).
function ManipControl.targetFrom(facing: CFrame, parts: { BasePart }): { Box }
	local boxes = table.create(#parts)
	for _, part in parts do
		if part.Parent and part.CanQuery then
			table.insert(boxes, { cf = facing:ToObjectSpace(part.CFrame), half = part.Size / 2 })
		end
	end
	return boxes
end

-- what landsAt tests against: each box's inverse (margin applied) and half
-- size, and a sphere around them all to skip far poses cheaply
type Prepared = { inv: { CFrame }, half: { Vector3 }, centre: Vector3, radius: number }
local function prepare(q: Query): Prepared
	local push = CFrame.new(0, 0, -(q.margin or 0))
	local inv, half = {}, {}
	local function add(cf: CFrame, h: Vector3)
		local at = push * cf
		table.insert(inv, at:Inverse())
		table.insert(half, h)
	end
	if q.target and #q.target > 0 then
		for _, box in q.target do
			add(box.cf, box.half)
		end
	else
		local root = Vector3.new(0, q.rise or 0, -q.distance)
		for _, box in ManipControl.BODY do
			add(CFrame.new(root + box[1]), box[2])
		end
	end
	local lo, hi = Vector3.one * math.huge, -Vector3.one * math.huge
	for i, v in inv do
		local c = v:Inverse().Position
		local h = half[i].Magnitude
		lo, hi = lo:Min(c - Vector3.one * h), hi:Max(c + Vector3.one * h)
	end
	local centre = (lo + hi) / 2
	local radius = 0
	for i, v in inv do
		radius = math.max(radius, (v:Inverse().Position - centre).Magnitude + half[i].Magnitude)
	end
	return { inv = inv, half = half, centre = centre, radius = radius }
end

-- whether segment a..b crosses the box (slabs)
local function crosses(a: Vector3, b: Vector3, centre: Vector3, half: Vector3): boolean
	local t0, t1 = 0, 1
	local d = b - a
	for axis = 1, 3 do
		local c = if axis == 1 then centre.X elseif axis == 2 then centre.Y else centre.Z
		local h = if axis == 1 then half.X elseif axis == 2 then half.Y else half.Z
		local o = if axis == 1 then a.X elseif axis == 2 then a.Y else a.Z
		local v = if axis == 1 then d.X elseif axis == 2 then d.Y else d.Z
		local lo, hi = c - h, c + h
		if math.abs(v) < 1e-9 then
			if o < lo or o > hi then
				return false
			end
		else
			local u0, u1 = (lo - o) / v, (hi - o) / v
			if u0 > u1 then
				u0, u1 = u1, u0
			end
			t0, t1 = math.max(t0, u0), math.min(t1, u1)
			if t0 > t1 then
				return false
			end
		end
	end
	return true
end

-- the blade's hitting lines in the view, unturned, at a millisecond of the
-- action (pairs of points: the edge line, then the outline's sides); kept
-- per weapon, action and timings (a live tune changes them)
local poses: { [string]: { [number]: { Vector3 } } } = {}
local function bladeAt(action: string, ms: number, weapon: string?, cfg: any): { Vector3 }
	local key = string.format("%s|%s|%.4f|%.4f", tostring(weapon), action, cfg.windup, cfg.release)
	local byMs = poses[key]
	if not byMs then
		byMs = {}
		poses[key] = byMs
	end
	local seg = byMs[ms]
	if not seg then
		local g = Weapons.geometry(weapon)
		local pose = SwingMath.poseAt(action, ms / 1000, weapon)
		seg = { pose * Vector3.new(0, g.edge, -g.base), pose * Vector3.new(0, g.edge, -g.tip) }
		for _, l in Sweep.outline(g.edge, g.span, g.tipSpan) do
			table.insert(seg, pose * Vector3.new(0, l[1], -g.base))
			table.insert(seg, pose * Vector3.new(0, l[2], -g.tip))
		end
		byMs[ms] = seg
	end
	return seg
end
-- drops the kept poses (after a weapon's animation changes)
function ManipControl.forget()
	table.clear(poses)
end

-- distance from point p to segment a..b
local function toSegment(p: Vector3, a: Vector3, b: Vector3): number
	local d = b - a
	local len2 = d:Dot(d)
	local u = if len2 > 1e-9 then math.clamp((p - a):Dot(d) / len2, 0, 1) else 0
	return (a + d * u - p).Magnitude
end

-- whether the blade `t` seconds into the action touches the prepared
-- target, the fighter turned yaw / pitch (degrees)
local function touchesPrepared(action: string, weapon: string?, cfg: any, t: number, tg: Prepared, yaw: number, pitch: number): boolean
	local seg = bladeAt(action, math.floor(t * 1000 + 0.5), weapon, cfg)
	local eye = SwingMath.eyeFromRoot(CFrame.Angles(0, math.rad(yaw), 0), math.rad(pitch))
	for k = 1, #seg, 2 do
		local a, b = eye * seg[k], eye * seg[k + 1]
		if toSegment(tg.centre, a, b) <= tg.radius then
			for i, inv in tg.inv do
				if crosses(inv * a, inv * b, Vector3.zero, tg.half[i]) then
					return true
				end
			end
		end
	end
	return false
end

-- whether the blade `t` seconds into the action touches an R6 fighter at
-- rest `d` studs ahead and `rise` up, the fighter turned yaw / pitch (degrees)
function ManipControl.touches(action: string, weapon: string?, cfg: any, t: number, d: number, rise: number, yaw: number, pitch: number): boolean
	local tg = prepare({ distance = d, rise = rise } :: any)
	return touchesPrepared(action, weapon, cfg, t, tg, yaw, pitch)
end

-- the same against a target's boxes (targetFrom), where they stand
function ManipControl.touchesBoxes(action: string, weapon: string?, cfg: any, t: number, boxes: { Box }, yaw: number, pitch: number): boolean
	local tg = prepare({ distance = 0, target = boxes } :: any)
	return touchesPrepared(action, weapon, cfg, t, tg, yaw, pitch)
end

-- One axis of a turn played forward: from `from` (degrees) toward `first`
-- for one frame, then toward `after`, at `rate` deg/s.
local function along(from: number, first: number, after: number, rate: number, dt: number): number
	local step = rate * ManipControl.Frame
	local a = from + math.clamp(first - from, -step, step)
	local left = dt - ManipControl.Frame
	if left <= 0 then
		return from + math.clamp(first - from, -rate * dt, rate * dt)
	end
	return a + math.clamp(after - a, -rate * left, rate * left)
end

-- Seconds into the release of the first touch if the fighter, from where it
-- is now, turns toward `first` (yaw, pitch) for a frame and then toward
-- `after`; nil when the blade never meets the target before `stop` seconds
-- into the action.
local function firstTouch(q: Query, first: { number }, after: { number }, tg: Prepared, stop: number): number?
	local cfg = q.cfg
	local t = math.max(q.el, cfg.windup)
	while t < stop do
		local dt = t - q.el
		local yaw = along(q.yaw, first[1], after[1], q.rate.Yaw, dt)
		local pitch = along(q.pitch, first[2], after[2], q.rate.Pitch, dt)
		if touchesPrepared(q.action, q.weapon, cfg, t, tg, yaw, pitch) then
			return t - cfg.windup
		end
		t += ManipControl.Scan
	end
	return nil
end

-- Seconds into the release of the first touch if the fighter, from where it
-- is now, turns toward `first` (yaw, pitch) for a frame and then toward
-- `after`; nil when the blade never meets the target in the release.
function ManipControl.landsAt(q: Query, first: { number }, after: { number }, prepared: Prepared?): number?
	return firstTouch(q, first, after, prepared or prepare(q), q.cfg.windup + q.cfg.release)
end

-- Seconds into the release of the first touch if the fighter, from where it
-- is now, turns toward `goal` at the cap until `until_` seconds into the
-- action and from then back to face the target; nil when it never touches.
local function playout(q: Query, tg: Prepared, goal: { number }, until_: number): number?
	local cfg = q.cfg
	local t = math.max(q.el, cfg.windup)
	local stop = cfg.windup + cfg.release
	local function leg(from: number, to: number, rate: number, out: number, home: number): number
		local a = from + math.clamp(to - from, -rate * out, rate * out)
		return a + math.clamp(-a, -rate * home, rate * home)
	end
	while t < stop do
		local out = math.max(0, math.min(t, until_) - q.el)
		local home = math.max(0, t - math.max(until_, q.el))
		local yaw = leg(q.yaw, goal[1], q.rate.Yaw, out, home)
		local pitch = leg(q.pitch, goal[2], q.rate.Pitch, out, home)
		if touchesPrepared(q.action, q.weapon, cfg, t, tg, yaw, pitch) then
			return t - cfg.windup
		end
		t += ManipControl.Scan
	end
	return nil
end

-- How late a drag toward `goal` lands: the latest sweep back that still
-- lands on the target `margin` further off (tgFar), played against it where
-- it stands (tgNear); nil when no sweep back lands.
local function dragScore(q: Query, tgFar: Prepared, tgNear: Prepared, goal: { number }): number?
	local stop = q.cfg.windup + q.cfg.release
	local lo, hi = q.el, stop
	if not playout(q, tgFar, goal, lo) then
		return nil
	end
	if playout(q, tgFar, goal, hi) then
		lo = hi
	else
		for _ = 1, ManipControl.Bisect do
			local mid = (lo + hi) / 2
			if playout(q, tgFar, goal, mid) then
				lo = mid
			else
				hi = mid
			end
		end
	end
	return playout(q, tgNear, goal, lo)
end

-- Where the fighter wants to be turned this frame (yaw, pitch degrees off
-- facing the target): see the top of the module.
function ManipControl.step(st: State, q: Query): (number, number)
	local travel = ManipControl.TRAVEL[q.action]
	local cfg = q.cfg
	if not travel or q.el >= cfg.windup + cfg.release then
		return 0, 0
	end
	-- a goal from shares of the level's turn along the blade's travel (main)
	-- and across it (side): degrees { yaw, pitch }
	local sideways = travel[2] == 0
	local function goalOf(main: number, side: number): { number }
		if sideways then
			return { travel[1] * main * q.turn.Yaw, side * q.turn.Pitch }
		end
		return { side * q.turn.Yaw, travel[2] * main * q.turn.Pitch }
	end
	local facing = { 0, 0 }
	local tg = prepare(q)
	if q.kind == "Drag" then
		if st.back then
			return 0, 0
		end
		-- its goal, weighed a few a frame (meanwhile it turns along the main axis)
		if not st.goal then
			local pick = st.pick or { i = 1, best = nil, score = nil }
			st.pick = pick
			local nearQ = table.clone(q)
			nearQ.margin = 0
			local near = prepare(nearQ)
			for _ = 1, ManipControl.PickPerFrame do
				local share = ManipControl.DragGoals[pick.i]
				if not share then
					break
				end
				local goal = goalOf(-share[1], share[2])
				local score = dragScore(q, tg, near, goal)
				if score and (pick.score == nil or score > pick.score + 1e-6) then
					pick.best, pick.score = goal, score
				end
				pick.i += 1
			end
			if pick.i > #ManipControl.DragGoals then
				st.goal = pick.best or goalOf(-1, 0)
				st.pick = nil
			end
		end
		local goal = st.goal or goalOf(-1, 0)
		-- one frame further toward it, then back: does that still land?
		local at = ManipControl.landsAt(q, goal, facing, tg)
		if at then
			st.expected = at
			return goal[1], goal[2]
		end
		st.back = true
		return 0, 0
	elseif q.kind == "Accel" then
		-- a frame toward each goal, then held: whichever lands soonest (the
		-- one-axis ones first, so an even landing keeps their choice), not
		-- sooner than `earliest` on the target where it stands (no margin)
		-- while another lands after it, else the one touching it latest
		local sy, sp = q.rate.Yaw * ManipControl.Frame, q.rate.Pitch * ManipControl.Frame
		local function toward(goal: { number }): { number }
			return { q.yaw + math.clamp(goal[1] - q.yaw, -sy, sy), q.pitch + math.clamp(goal[2] - q.pitch, -sp, sp) }
		end
		local here = { q.yaw, q.pitch }
		local function share(v: number, of: number): number
			return if of ~= 0 then v / of else 0
		end
		local hereMain = if sideways then share(q.yaw * travel[1], q.turn.Yaw) else share(q.pitch * travel[2], q.turn.Pitch)
		local hereSide = if sideways then share(q.pitch, q.turn.Pitch) else share(q.yaw, q.turn.Yaw)
		local goals = { goalOf(1, 0), here, facing }
		for _, main in { 1, hereMain, 0 } do
			for _, side in { -1, 0, 1, hereSide } do
				table.insert(goals, goalOf(main, side))
			end
		end
		local earliest = q.earliest or 0
		local near: Prepared? = nil
		if earliest > 0 and q.el < cfg.windup + earliest then
			local nearQ = table.clone(q)
			nearQ.margin = 0
			near = prepare(nearQ)
		end
		-- (at: the touch on the target `margin` further off; early: the touch
		-- where it stands, when sooner than `earliest`)
		local best, bestAt, bestEarly = nil, nil :: number?, nil :: number?
		local tried = {}
		for _, goal in goals do
			local next = toward(goal)
			local key = string.format("%.3f|%.3f", next[1], next[2])
			if not tried[key] then
				tried[key] = true
				local at = firstTouch(q, next, next, tg, cfg.windup + cfg.release)
				if at then
					local early = if near then firstTouch(q, next, next, near, cfg.windup + earliest - 1e-6) else nil
					local take
					if bestAt == nil then
						take = true
					elseif (early == nil) ~= (bestEarly == nil) then
						take = early == nil
					elseif early == nil then
						take = at < bestAt - 1e-6
					else
						take = early > (bestEarly :: number) + 1e-6
					end
					if take then
						best, bestAt, bestEarly = goal, at, early
					end
				end
			end
		end
		st.expected = bestAt
		if best then
			return best[1], best[2]
		end
		return 0, 0
	end
	return 0, 0
end

return ManipControl

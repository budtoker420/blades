--!strict
-- How a bot turns a swing it drags or accels (ReplicatedStorage.Blades.ManipControl).
-- A blade is carried by the view: turn against a swing and it arrives late
-- (a drag), turn with it and it arrives early (an accel). How far either can
-- go is set by the swing's arc, not by the turn cap: a drag turned away and
-- held too long carries the blade past the target, an accel turned too far
-- with the blade puts the target behind where the arc begins. A player feels
-- that edge out; a bot works it out, every frame of the swing, by playing the
-- rest of the swing forward from where it stands:
--   drag   turns away at the cap and holds, as long as sweeping back from the
--          next frame on still lands; then sweeps back to face the target.
--          The best any capped turn can do, found by a search over every
--          path, is a hold and one sweep back like this (tests/ManipControl).
--   accel  turns with the blade at the cap as long as the blade then lands
--          no later than it would from where it is, holding there otherwise,
--          and turns back to face the target if even that would miss.
-- The blade is SwingMath's pose in the fighter's view, its edge line and
-- the sides of its outline as Sweep casts them. The target is what the
-- server's rays would hit: the opponent's own parts as they stand this frame
-- (query.target, from targetFrom), else an R6 fighter at rest; `margin`
-- studs further off than it stands, so a step back still meets the blade.
-- A real fighter is wider than one at rest (an arm out, a blade raised to
-- swing), so a drag held against it meets it sooner. Up to three swings
-- played forward a frame, each some hundred poses (cached), only while a
-- bot manipulates.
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
}

function ManipControl.new(): State
	return { back = false, expected = nil }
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
-- `after`; nil when the blade never meets the target in the release.
function ManipControl.landsAt(q: Query, first: { number }, after: { number }, prepared: Prepared?): number?
	local cfg = q.cfg
	local tg = prepared or prepare(q)
	local from = math.max(q.el, cfg.windup)
	local stop = cfg.windup + cfg.release
	local t = from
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

-- Where the fighter wants to be turned this frame (yaw, pitch degrees off
-- facing the target): see the top of the module.
function ManipControl.step(st: State, q: Query): (number, number)
	local travel = ManipControl.TRAVEL[q.action]
	local cfg = q.cfg
	if not travel or q.el >= cfg.windup + cfg.release then
		return 0, 0
	end
	local function off(a: number): { number }
		return { travel[1] * a * q.turn.Yaw, travel[2] * a * q.turn.Pitch }
	end
	local facing = { 0, 0 }
	local tg = prepare(q)
	if q.kind == "Drag" then
		if not st.back then
			-- one frame further away, then back: does that still land?
			local at = ManipControl.landsAt(q, off(-1), facing, tg)
			if at then
				st.expected = at
				return off(-1)[1], off(-1)[2]
			end
			st.back = true
		end
		return 0, 0
	elseif q.kind == "Accel" then
		-- a frame further with the blade, none, or a frame back toward facing,
		-- each then held: whichever lands soonest (further when as soon)
		local sy, sp = q.rate.Yaw * ManipControl.Frame, q.rate.Pitch * ManipControl.Frame
		local function toward(goal: { number }): { number }
			return { q.yaw + math.clamp(goal[1] - q.yaw, -sy, sy), q.pitch + math.clamp(goal[2] - q.pitch, -sp, sp) }
		end
		local best, bestAt = nil, math.huge
		for _, goal in { off(1), { q.yaw, q.pitch }, facing } do
			local next = toward(goal)
			local at = ManipControl.landsAt(q, next, next, tg)
			if at and at < bestAt - 1e-6 then
				best, bestAt = goal, at
			end
		end
		st.expected = if best then bestAt else nil
		if best then
			return best[1], best[2]
		end
		return 0, 0
	end
	return 0, 0
end

return ManipControl

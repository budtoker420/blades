--!strict
-- Pure pose maths shared by the first-person viewmodel, third-person
-- rendering and the hit sweep, so what is drawn is exactly what is tested.
--
-- Every pose is the sword's pivot CFrame in "eye space": the eye looks down
-- -Z, +X is right, +Y is up. The sword pivot sits at the grip centre, its
-- LookVector points at the tip and its UpVector points along a cutting edge.
--
-- An action is authored in two separate parts, so the shape of the motion
-- and its rhythm can be tuned on their own:
--   * a path: key poses (grip position, blade direction) joined by a
--     centripetal Catmull-Rom spline, which runs through every key on smooth
--     arcs without loops or overshoot, measured by arc length;
--   * a timing: some keys carry a time, in phases (0..1 windup, 1..2
--     release, 2..3 recovery), and how far along the path the sword is at
--     any moment is a monotone cubic through those times. It never runs
--     backwards and its speed changes smoothly, so how fast the blade moves
--     depends only on the timed keys, not on how the shape keys are spaced.
-- During a strike the blade's turn runs a little behind the hands early in
-- the release and a little ahead of them late in it (a wrist whip); the hit
-- sweep uses exactly this pose.

local Config = require(script.Parent.Config)

local SwingMath = {}

type Key = { at: number?, pos: Vector3?, dir: Vector3?, edge: Vector3?, ease: number?, calm: boolean?, free: boolean? }

local function v(x: number, y: number, z: number): Vector3
	return Vector3.new(x, y, z)
end

local function orthoEdge(dir: Vector3, edge: Vector3): Vector3
	local e = edge - dir * edge:Dot(dir)
	if e.Magnitude < 1e-4 then
		e = Vector3.yAxis - dir * dir.Y
		if e.Magnitude < 1e-4 then
			e = Vector3.zAxis
		end
	end
	return e.Unit
end

local function sword(pos: Vector3, dir: Vector3, edge: Vector3): CFrame
	local d = dir.Unit
	return CFrame.lookAlong(pos, d, orthoEdge(d, edge))
end

-- Rest pose: hands low and right of centre, blade rising up and to the right.
local IDLE_POS = v(0.4, -0.95, -1.32)
local IDLE_DIR = v(0.42, 0.84, -0.34).Unit
local IDLE_EDGE = v(-0.45, 0, -0.9)
local IDLE = sword(IDLE_POS, IDLE_DIR, IDLE_EDGE)
SwingMath.Idle = IDLE

-- Key helpers. P is a shape key (no time); T is a shape key the timing
-- passes through at `at`. ease scales the speed there: 0 stops dead on it,
-- below 1 lingers, above 1 rushes through.
local function P(pos: Vector3, dir: Vector3, edge: Vector3?): Key
	return { pos = pos, dir = dir, edge = edge }
end
local function T(at: number, pos: Vector3, dir: Vector3, ease: number?, edge: Vector3?): Key
	return { at = at, pos = pos, dir = dir, ease = ease, edge = edge }
end
local function REST(at: number): Key
	return { at = at, ease = 0 }
end
-- leaving or coming back to rest: the edge faces as it does at rest, so the
-- blade does not roll on its way in or out
local function calm(k: Key): Key
	k.calm = true
	return k
end
-- no edge of its own: the roll between its neighbours is shared out evenly
local function free(k: Key): Key
	k.free = true
	return k
end

-- Strikes give the axis the blade turns about; each key's cutting edge is
-- the way that turn moves the blade, so the edge always leads the cut.
type Spec = { axis: Vector3?, edge: Vector3?, keys: { Key }, whip: number? }

local SPECS: { [string]: Spec } = {
	-- blade travels from the right, across the centre line, out to the left
	Right = {
		axis = v(-0.25, 1, 0),
		keys = {
			REST(0),
			calm(P(v(0.66, -0.84, -1.2), v(0.62, 0.78, -0.08))),
			T(0.7, v(0.86, -0.6, -1.0), v(0.72, 0.62, 0.3)),
			T(1.0, v(0.94, -0.52, -0.95), v(0.74, 0.5, 0.45), 0),
			P(v(0.82, -0.6, -1.22), v(0.95, 0.24, -0.1)),
			P(v(0.5, -0.72, -1.55), v(0.66, 0.06, -0.75)),
			P(v(0.12, -0.78, -1.72), v(-0.08, -0.02, -1)),
			P(v(-0.3, -0.84, -1.55), v(-0.72, -0.14, -0.68)),
			T(2.1, v(-0.62, -0.8, -1.2), v(-0.94, -0.26, -0.22)),
			T(2.28, v(-0.68, -0.84, -1.14), v(-0.92, -0.34, -0.1), 0),
			free(P(v(-0.48, -0.92, -1.18), v(-0.8, 0.1, -0.5))),
			free(T(2.72, v(-0.1, -1.0, -1.26), v(-0.2, 0.78, -0.55))),
			REST(3),
		},
	},
	-- blade rises over the right shoulder and drives down the centre line
	Overhead = {
		axis = v(-1, 0, 0.12),
		keys = {
			REST(0),
			calm(P(v(0.6, -0.72, -1.18), v(0.4, 0.9, -0.05))),
			T(0.7, v(0.62, -0.36, -1.0), v(0.3, 0.82, 0.5)),
			T(1.0, v(0.6, -0.3, -0.96), v(0.26, 0.72, 0.64), 0),
			P(v(0.46, -0.3, -1.22), v(0.16, 0.98, 0.12)),
			P(v(0.3, -0.42, -1.5), v(0.08, 0.72, -0.68)),
			P(v(0.18, -0.58, -1.62), v(0.03, 0.12, -1)),
			P(v(0.04, -0.74, -1.56), v(-0.16, -0.42, -0.89)),
			T(2.1, v(-0.12, -0.84, -1.42), v(-0.42, -0.62, -0.66)),
			T(2.28, v(-0.16, -0.88, -1.36), v(-0.48, -0.68, -0.55), 0),
			free(P(v(0.08, -0.96, -1.34), v(-0.05, -0.05, -1))),
			free(T(2.72, v(0.28, -0.98, -1.32), v(0.3, 0.66, -0.68))),
			REST(3),
		},
	},
	-- blade comes up from low right, rising through the centre to the left
	Under = {
		axis = v(1, 0.35, 0),
		keys = {
			REST(0),
			calm(P(v(0.7, -1.0, -1.15), v(0.85, 0.4, -0.2))),
			T(0.7, v(0.84, -0.98, -1.0), v(0.78, -0.4, 0.4)),
			T(1.0, v(0.88, -0.98, -0.96), v(0.66, -0.56, 0.5), 0),
			P(v(0.72, -1.0, -1.22), v(0.66, -0.72, -0.2)),
			P(v(0.42, -0.94, -1.55), v(0.3, -0.42, -0.86)),
			P(v(0.14, -0.86, -1.68), v(-0.12, -0.02, -1)),
			P(v(-0.18, -0.7, -1.56), v(-0.42, 0.45, -0.78)),
			T(2.1, v(-0.44, -0.52, -1.32), v(-0.42, 0.82, -0.38)),
			T(2.28, v(-0.5, -0.5, -1.22), v(-0.36, 0.9, 0.1), 0),
			free(P(v(-0.24, -0.72, -1.22), v(-0.12, 0.96, -0.1))),
			free(T(2.72, v(0.12, -0.9, -1.28), v(0.22, 0.92, -0.3))),
			REST(3),
		},
	},
	-- draw back to the hip, drive straight out along the centre line, hold
	Stab = {
		edge = v(-1, 0.2, 0),
		keys = {
			REST(0),
			P(v(0.52, -0.92, -1.1), v(0.05, 0.55, -0.85)),
			T(0.7, v(0.56, -0.66, -0.84), v(-0.14, 0.02, -1)),
			T(1.0, v(0.56, -0.62, -0.74), v(-0.16, -0.02, -1), 0),
			T(1.6, v(0.3, -0.72, -1.72), v(-0.08, 0.03, -1)),
			T(2.05, v(0.28, -0.71, -1.78), v(-0.07, 0.04, -1), 0),
			P(v(0.34, -0.8, -1.6), v(0.0, 0.3, -0.95)),
			P(v(0.4, -0.92, -1.36), v(0.3, 0.72, -0.62)),
			REST(3),
		},
	},
	-- snap up to a guard across the body, hold it firm, lower it
	Parry = {
		edge = v(0.55, 0.4, -0.7), -- half towards the eye, so the flat reads
		whip = 0,
		keys = {
			REST(0),
			T(1.0, v(0.32, -0.55, -1.12), v(-0.62, 0.78, -0.06), 0.4),
			T(1.3, v(0.3, -0.58, -1.15), v(-0.6, 0.8, -0.08), 0.2),
			T(2.0, v(0.31, -0.6, -1.15), v(-0.58, 0.8, -0.08), 0.2),
			P(v(0.38, -0.78, -1.24), v(-0.1, 0.92, -0.3)),
			REST(3),
		},
	},
}

-- Directional guards (Config.Parry.Guards): the same snap, hold and lower as
-- Parry, each held where the attacks it stops arrive, so a fighter's guard
-- can be read from across the fight.
local function guard(pos: Vector3, dir: Vector3, edge: Vector3, back: Vector3): Spec
	return {
		edge = edge,
		whip = 0,
		keys = {
			REST(0),
			T(1.0, pos, dir, 0.4),
			T(1.3, pos + v(-0.01, -0.03, -0.03), dir, 0.2),
			T(2.0, pos + v(0, -0.05, -0.03), dir, 0.2),
			P(pos:Lerp(IDLE_POS, 0.6), back),
			REST(3),
		},
	}
end
-- blade upright on the left, hands low: stops what arrives from the left
SPECS.ParryLeft = guard(v(-0.42, -0.72, -1.12), v(-0.16, 0.98, -0.1), v(-0.75, 0, -0.65), v(0.1, 0.94, -0.3))
-- the same on the right
SPECS.ParryRight = guard(v(0.66, -0.72, -1.12), v(0.16, 0.98, -0.1), v(0.75, 0, -0.65), v(0.34, 0.9, -0.3))
-- blade level above the eyes, hilt to the right: stops the overhead
SPECS.ParryHigh = guard(v(0.78, -0.12, -1.14), v(-0.97, 0.22, -0.06), v(0, 0.7, -0.7), v(-0.1, 0.92, -0.3))
-- hanging guard, point down and left across the legs: stops the rising cut
SPECS.ParryLow = guard(v(0.62, -0.62, -1.1), v(-0.7, -0.68, -0.2), v(-0.5, -0.4, -0.75), v(0.3, 0.6, -0.6))

-- Left is Right reflected through the centre line.
do
	local right = SPECS.Right
	local keys = {}
	for i, k in right.keys do
		keys[i] = {
			at = k.at,
			pos = k.pos and k.pos * v(-1, 1, 1),
			dir = k.dir and k.dir * v(-1, 1, 1),
			ease = k.ease,
			calm = k.calm,
			free = k.free,
			mirror = true,
		} :: any
	end
	SPECS.Left = { axis = right.axis, keys = keys, mirror = true } :: any
end

-- Path ---------------------------------------------------------------------------

local BLADE_MARK = 2.9 -- arc length is measured at the grip and at this point along the blade
local SAMPLES = 40 -- arc-length table samples per path segment
local WHIP = 0.035 -- seconds the blade's turn trails (then leads) the hands

type Track = {
	pos: { Vector3 }, -- per key, with one mirrored key added at each end
	dir: { Vector3 },
	edge: { Vector3 }, -- the cutting edge wanted at each key
	roll: { number }, -- per key: that edge's roll about the blade from ref, radians
	knot: { number }, -- centripetal spline parameter per key
	n: number, -- number of real keys
	arcS: { number }, -- arc-length table: spline parameter ...
	arcL: { number }, -- ... the arc length reached there ...
	ref: { Vector3 }, -- ... and an edge carried along the path without rolling
	tT: { number }, -- timing knots: seconds ...
	tL: { number }, -- ... arc length ...
	tM: { number }, -- ... slope (arc length per second) ...
	tC: { number }, -- ... and the time integral of arc length up to each knot
	whip: number,
	r0: number, -- whip window in seconds
	r1: number,
}

-- Barry-Goldman form of the Catmull-Rom spline over keys i-1 .. i+2.
local function cr(k: { number }, a: { Vector3 }, i: number, s: number): Vector3
	local t0, t1, t2, t3 = k[i - 1], k[i], k[i + 1], k[i + 2]
	local p0, p1, p2, p3 = a[i - 1], a[i], a[i + 1], a[i + 2]
	local a1 = p0 * ((t1 - s) / (t1 - t0)) + p1 * ((s - t0) / (t1 - t0))
	local a2 = p1 * ((t2 - s) / (t2 - t1)) + p2 * ((s - t1) / (t2 - t1))
	local a3 = p2 * ((t3 - s) / (t3 - t2)) + p3 * ((s - t2) / (t3 - t2))
	local b1 = a1 * ((t2 - s) / (t2 - t0)) + a2 * ((s - t0) / (t2 - t0))
	local b2 = a2 * ((t3 - s) / (t3 - t1)) + a3 * ((s - t1) / (t3 - t1))
	return b1 * ((t2 - s) / (t2 - t1)) + b2 * ((s - t1) / (t2 - t1))
end
local function crn(k: { number }, a: { number }, i: number, s: number): number
	local t0, t1, t2, t3 = k[i - 1], k[i], k[i + 1], k[i + 2]
	local p0, p1, p2, p3 = a[i - 1], a[i], a[i + 1], a[i + 2]
	local a1 = p0 * ((t1 - s) / (t1 - t0)) + p1 * ((s - t0) / (t1 - t0))
	local a2 = p1 * ((t2 - s) / (t2 - t1)) + p2 * ((s - t1) / (t2 - t1))
	local a3 = p2 * ((t3 - s) / (t3 - t2)) + p3 * ((s - t2) / (t3 - t2))
	local b1 = a1 * ((t2 - s) / (t2 - t0)) + a2 * ((s - t0) / (t2 - t0))
	local b2 = a2 * ((t3 - s) / (t3 - t1)) + a3 * ((s - t1) / (t3 - t1))
	return b1 * ((t2 - s) / (t2 - t1)) + b2 * ((s - t1) / (t2 - t1))
end

-- Arrays are offset by one so the mirrored end keys sit at 1 and n + 2.
local function segmentOf(track: Track, s: number): number
	local k = track.knot
	local i = 2
	while i < track.n and s > k[i + 1] do
		i += 1
	end
	return i
end

-- Grip, blade direction and edge at spline parameter s, which lies a
-- fraction u of the way from arc-table sample j to the next. The edge is
-- the rolling-free edge carried along the path, turned by a roll that is
-- splined between the keys, so the blade only rolls as the keys ask and
-- always the short way round.
local function shapeAt(track: Track, s: number, j: number, u: number): (Vector3, Vector3, Vector3)
	local i = segmentOf(track, s)
	s = math.clamp(s, track.knot[i], track.knot[i + 1])
	local pos, dir = cr(track.knot, track.pos, i, s), cr(track.knot, track.dir, i, s)
	dir = dir.Magnitude > 1e-4 and dir.Unit or IDLE_DIR
	local R = track.ref
	local ref = orthoEdge(dir, R[j]:Lerp(R[math.min(j + 1, #R)], u))
	local roll = crn(track.knot, track.roll, i, s)
	return pos, dir, ref * math.cos(roll) + dir:Cross(ref) * math.sin(roll)
end

-- how far the sword moves between two poses: the mean of how far the grip
-- and the tip move, so neither a turn about the grip nor one about the tip
-- counts as standing still
local function moved(p0: Vector3, d0: Vector3, p1: Vector3, d1: Vector3): number
	return ((p1 - p0).Magnitude + (p1 + d1.Unit * BLADE_MARK - p0 - d0.Unit * BLADE_MARK).Magnitude) / 2
end

-- spline parameter at arc length L, and where it falls in the arc table
local function paramAt(track: Track, L: number): (number, number, number)
	local S, A = track.arcS, track.arcL
	local lo, hi = 1, #A
	if L <= A[1] then
		return S[1], 1, 0
	elseif L >= A[hi] then
		return S[hi], hi, 0
	end
	while hi - lo > 1 do
		local mid = (lo + hi) // 2
		if A[mid] <= L then
			lo = mid
		else
			hi = mid
		end
	end
	local span = A[hi] - A[lo]
	local u = span > 1e-9 and (L - A[lo]) / span or 0
	return S[lo] + (S[hi] - S[lo]) * u, lo, u
end

-- Timing --------------------------------------------------------------------------

-- Time integral of the arc length reached by time t, where the arc length
-- is a monotone cubic Hermite through the timing knots.
local function integralAt(track: Track, t: number): number
	local T, L, M, C = track.tT, track.tL, track.tM, track.tC
	local n = #T
	if t <= T[1] then
		return L[1] * (t - T[1])
	elseif t >= T[n] then
		return C[n] + L[n] * (t - T[n])
	end
	local i = 1
	while i < n - 1 and t >= T[i + 1] do
		i += 1
	end
	local h = T[i + 1] - T[i]
	local u = (t - T[i]) / h
	local u2, u3, u4 = u * u, u * u * u, u * u * u * u
	return C[i]
		+ h
			* (
				L[i] * (u4 / 2 - u3 + u)
				+ M[i] * h * (u4 / 4 - 2 * u3 / 3 + u2 / 2)
				+ L[i + 1] * (u3 - u4 / 2)
				+ M[i + 1] * h * (u4 / 4 - u3 / 3)
			)
end

-- Arc length reached at time t: the cubic averaged over a short window,
-- which keeps it monotone and makes the speed change without corners.
local SMOOTH = 0.06
local function lengthAt(track: Track, t: number): number
	return (integralAt(track, t + SMOOTH / 2) - integralAt(track, t - SMOOTH / 2)) / SMOOTH
end

-- A weapon's stance (Config.Weapons[...].Stance): where it rests, and how
-- far its swings carry. Every key of every action is moved with it: a key
-- sits at the stance's rest plus `scale` times its offset from the
-- longsword's rest, so a heavier weapon swings wider arcs from its own guard.
type Stance = { pos: Vector3, dir: Vector3, edge: Vector3, scale: number, idle: CFrame }
local DEFAULT_STANCE: Stance = { pos = IDLE_POS, dir = IDLE_DIR, edge = IDLE_EDGE, scale = 1, idle = IDLE }

local function stanceOf(P: any): Stance
	local s = P.Stance
	if type(s) ~= "table" then
		return DEFAULT_STANCE
	end
	local pos = if s.Pos then v(s.Pos[1], s.Pos[2], s.Pos[3]) else IDLE_POS
	local dir = if s.Dir then v(s.Dir[1], s.Dir[2], s.Dir[3]).Unit else IDLE_DIR
	return { pos = pos, dir = dir, edge = IDLE_EDGE, scale = s.Scale or 1, idle = sword(pos, dir, IDLE_EDGE) }
end

local function buildTrack(spec: Spec, cfg: any, stance: Stance): Track
	local w, r, c = cfg.windup, cfg.release, cfg.recovery
	local function seconds(at: number): number
		if at <= 1 then
			return at * w
		elseif at <= 2 then
			return w + (at - 1) * r
		end
		return w + r + (at - 2) * c
	end

	local n = #spec.keys
	local pos, dir, edge = {}, {}, {}
	for i, k in spec.keys do
		local p, d, e = stance.pos, stance.dir, stance.edge
		if k.pos and k.dir then
			p, d = stance.pos + (k.pos - IDLE_POS) * stance.scale, k.dir.Unit
			if k.calm then
				e = stance.edge
			elseif k.edge then
				e = k.edge
			elseif spec.axis then
				local axis = spec.axis
				if (k :: any).mirror then -- turn as Right does, then reflect the result
					e = axis:Cross(d * v(-1, 1, 1)) * v(-1, 1, 1)
				else
					e = axis:Cross(d)
				end
			elseif spec.edge then
				e = spec.edge
			end
		end
		pos[i + 1], dir[i + 1], edge[i + 1] = p, d, orthoEdge(d, e)
	end
	-- mirrored end keys, so the spline leaves and reaches rest along the path
	pos[1], dir[1], edge[1] = pos[2] * 2 - pos[3], dir[2] * 2 - dir[3], edge[2] * 2 - edge[3]
	pos[n + 2], dir[n + 2], edge[n + 2] = pos[n + 1] * 2 - pos[n], dir[n + 1] * 2 - dir[n], edge[n + 1] * 2 - edge[n]

	-- centripetal knots from how far the sword moves between keys
	local knot = { 0 }
	for i = 2, n + 2 do
		local d = moved(pos[i - 1], dir[i - 1], pos[i], dir[i])
		knot[i] = knot[i - 1] + math.max(math.sqrt(d), 1e-3)
	end

	local track: Track = {
		pos = pos, dir = dir, edge = edge, roll = {}, knot = knot, n = n,
		arcS = {}, arcL = {}, ref = {}, tT = {}, tL = {}, tM = {}, tC = {},
		whip = (spec.whip or WHIP),
		r0 = w, r1 = w + r,
	}

	-- arc-length table, the arc length at each key, and an edge carried
	-- along the path by the smallest turn that keeps it square to the blade
	local keyL, keyJ = { [2] = 0 }, { [2] = 1 }
	local S, A, R = track.arcS, track.arcL, track.ref
	local lastP, lastD = pos[2], dir[2]
	local acc = 0
	S[1], A[1], R[1] = knot[2], 0, edge[2]
	for i = 2, n do
		for j = 1, SAMPLES do
			local s = knot[i] + (knot[i + 1] - knot[i]) * j / SAMPLES
			local p, d = cr(knot, pos, i, s), cr(knot, dir, i, s)
			acc += moved(lastP, lastD, p, d)
			lastP, lastD = p, d
			S[#S + 1], A[#A + 1], R[#R + 1] = s, acc, orthoEdge(d.Unit, R[#R])
		end
		keyL[i + 1], keyJ[i + 1] = acc, #S
	end
	-- each key's edge as a roll from the carried edge, unwound so the blade
	-- turns the short way between keys
	local roll = track.roll
	local last
	for i = 2, n + 1 do
		if not spec.keys[i - 1].free then
			local d, ref, e = dir[i], R[keyJ[i]], edge[i]
			local a = math.atan2(e:Dot(d:Cross(ref)), e:Dot(ref))
			if last then
				a = roll[last] + (a - roll[last] + math.pi) % (2 * math.pi) - math.pi
				for f = last + 1, i - 1 do
					roll[f] = roll[last] + (a - roll[last]) * (knot[f] - knot[last]) / (knot[i] - knot[last])
				end
			end
			roll[i], last = a, i
		end
	end
	roll[1], roll[n + 2] = 2 * roll[2] - roll[3], 2 * roll[n + 1] - roll[n]

	-- timing knots, with Fritsch-Carlson slopes (monotone, no overshoot)
	local TT, TL, ease = track.tT, track.tL, {}
	for i, k in spec.keys do
		if k.at then
			TT[#TT + 1] = seconds(k.at)
			TL[#TL + 1] = keyL[i + 1]
			ease[#ease + 1] = k.ease or 1
		end
	end
	local m = #TT
	local delta = {}
	for i = 1, m - 1 do
		delta[i] = (TL[i + 1] - TL[i]) / (TT[i + 1] - TT[i])
	end
	for i = 1, m do
		local slope
		if i == 1 or i == m then
			slope = 0
		else
			local a, b = delta[i - 1], delta[i]
			if a <= 0 or b <= 0 then
				slope = 0
			else
				local ha, hb = TT[i] - TT[i - 1], TT[i + 1] - TT[i]
				local w1, w2 = 2 * hb + ha, hb + 2 * ha
				slope = (w1 + w2) / (w1 / a + w2 / b)
			end
		end
		track.tM[i] = slope * ease[i]
	end
	local TM, TC = track.tM, track.tC
	TC[1] = 0
	for i = 1, m - 1 do
		local h = TT[i + 1] - TT[i]
		TC[i + 1] = TC[i] + h * ((TL[i] + TL[i + 1]) / 2 + h * (TM[i] - TM[i + 1]) / 12)
	end
	-- the whip runs from the start of the release to the next timed key
	for i = 1, m - 1 do
		if math.abs(TT[i] - w) < 1e-6 then
			track.r1 = TT[i + 1]
		end
	end
	return track
end

-- Tracks are the same paths for every weapon, timed by that weapon's
-- actions (Config.forWeapon): a heavier weapon swings the same arc slower.
local TRACK_SETS: { [string]: { [string]: Track } } = {}
local STANCES: { [string]: Stance } = {}
local function tracksFor(weapon: string?): ({ [string]: Track }, any, Stance)
	local P = Config.forWeapon(weapon)
	local key = P.Weapon or "default"
	local set = TRACK_SETS[key]
	if not set then
		local stance = stanceOf(P)
		set = {}
		for name, spec in SPECS do
			local cfg = P.Actions[name]
			if cfg then
				set[name] = buildTrack(spec, cfg, stance)
			end
		end
		TRACK_SETS[key] = set
		STANCES[key] = stance
	end
	return set, P, STANCES[key]
end
tracksFor(nil)

-- The rest pose of a weapon (eye space): where its swings start and end.
-- SwingMath.Idle is the default weapon's.
function SwingMath.idleOf(weapon: string?): CFrame
	local _, _, stance = tracksFor(weapon)
	return stance.idle
end

local function evaluate(track: Track, t: number): CFrame
	local pos, dir, edge = shapeAt(track, paramAt(track, lengthAt(track, t)))
	-- the blade's turn trails the hands into the cut and runs ahead out of it
	local r0, r1 = track.r0, track.r1
	if track.whip > 0 and t > r0 and t < r1 then
		local u = (t - r0) / (r1 - r0)
		local lag = track.whip * math.sin(2 * math.pi * u) * math.sin(math.pi * u)
		local _, d2, e2 = shapeAt(track, paramAt(track, lengthAt(track, t - lag)))
		dir, edge = d2, e2
	end
	if dir.Magnitude < 1e-4 then
		dir = IDLE_DIR
	end
	return sword(pos, dir, edge)
end

-- `weapon` (here and below): the weapon whose timing applies; nil = the default.
function SwingMath.duration(action: string, weapon: string?): number
	local cfg = Config.forWeapon(weapon).Actions[action]
	if not cfg then
		return 0
	end
	return cfg.windup + cfg.release + cfg.recovery
end

-- Returns the eye-space sword pose, the phase name and progress through it.
-- Phases: "Idle", "Windup", "Release", "Recovery".
function SwingMath.poseAt(action: string, t: number, weapon: string?): (CFrame, string, number)
	local tracks, P, stance = tracksFor(weapon)
	local cfg = P.Actions[action]
	local track = tracks[action]
	if not cfg or not track or t < 0 or t >= cfg.windup + cfg.release + cfg.recovery then
		return stance.idle, "Idle", 0
	end
	local w, r, c = cfg.windup, cfg.release, cfg.recovery
	local pose = evaluate(track, t)
	if t < w then
		return pose, "Windup", t / w
	elseif t < w + r then
		return pose, "Release", (t - w) / r
	end
	return pose, "Recovery", (t - w - r) / c
end

-- Feint recovery ------------------------------------------------------------------
-- A feint drops the attack at once in the rules; on screen the hands check
-- the swing and bring the sword back to guard. The sword leaves the cut at
-- the windup's own speed and brakes to a stop over FeintCheck seconds,
-- carrying a little further along the windup path; under that, it travels
-- the windup path backwards to rest, eased in and out (minimum-jerk in arc
-- length), so the grip and the blade come home on the arcs they went out on.
-- All of it takes Config.Feint.RecoverTime. Both views draw it from here.
SwingMath.FeintCheck = 0.08 -- seconds the hands take to brake the feinted swing
local FEINT_RECOVER = 0.32 -- used when Config.Feint has no RecoverTime

function SwingMath.feintRecoverTime(): number
	local f = Config.Feint
	return if f and typeof(f.RecoverTime) == "number" then f.RecoverTime else FEINT_RECOVER
end

-- The pose `since` seconds after `action` was feinted `cut` seconds into its
-- windup, and how far the return to rest has got (0 at the cut, 1 at rest).
-- At since = 0 it is exactly poseAt(action, cut); from RecoverTime on it is
-- the rest pose.
function SwingMath.feintPose(action: string, cut: number, since: number, weapon: string?): (CFrame, number)
	local tracks, P, stance = tracksFor(weapon)
	local cfg = P.Actions[action]
	local track = tracks[action]
	local total = SwingMath.feintRecoverTime()
	if not cfg or not track or since >= total or total <= 0 then
		return stance.idle, 1
	end
	since = math.max(since, 0)
	cut = math.clamp(cut, 0, cfg.windup)
	local L0 = lengthAt(track, cut)
	-- the windup's speed at the cut (arc length per second)
	local h = 1e-3
	local lo = math.max(cut - h, 0)
	local v0 = math.max(0, (lengthAt(track, cut + h) - lengthAt(track, lo)) / (cut + h - lo))
	-- braking: speed falls from v0 to 0 as (1 - s/a)^2, carrying v0 * a / 3,
	-- never past the end of the windup
	local a = math.min(SwingMath.FeintCheck, total * 0.4)
	local room = math.max(lengthAt(track, cfg.windup) - L0, 0)
	if v0 * a / 3 > room then
		a = 3 * room / v0
	end
	local s = math.min(since, a)
	local carried = if a > 0 then v0 * (s - s * s / a + s * s * s / (3 * a * a)) else 0
	-- the return runs the whole time, minimum-jerk (smootherstep), from the
	-- furthest the brake would carry the sword; it starts so gently that
	-- the brake reads first
	local u = since / total
	local back = u * u * u * (10 + u * (6 * u - 15))
	local L = math.max(L0 + carried - (L0 + v0 * a / 3) * back, 0)
	local pos, dir, edge = shapeAt(track, paramAt(track, L))
	return sword(pos, dir, edge), back
end

function SwingMath.eyeFromRoot(rootCFrame: CFrame, pitch: number): CFrame
	return rootCFrame * CFrame.new(0, Config.EyeHeight, 0) * CFrame.Angles(pitch, 0, 0)
end

-- Furthest the grip ever gets from the eye, measured over every action of
-- a weapon (its stance moves and widens the swings).
local MAX_GRIP: { [string]: number } = {}
local function maxGripOf(weapon: string?): number
	local tracks, P, stance = tracksFor(weapon)
	local key = P.Weapon or "default"
	local far = MAX_GRIP[key]
	if not far then
		far = stance.pos.Magnitude
		for action in tracks do
			local total = SwingMath.duration(action, weapon)
			for i = 0, 1000 do
				local pose = SwingMath.poseAt(action, total * i / 1000, weapon)
				far = math.max(far, pose.Position.Magnitude)
			end
		end
		MAX_GRIP[key] = far
	end
	return far
end

-- Furthest the blade tip can get from the eye, for server range checks.
function SwingMath.maxReach(bladeTip: number, weapon: string?): number
	return maxGripOf(weapon) + 0.05 + bladeTip
end

-- Forgets everything built from Config's timings and stances (tracks, rest
-- poses, reach), so the next use rebuilds it: after Tuning changed a number
-- at run time, and in tests.
function SwingMath.refresh()
	table.clear(TRACK_SETS)
	table.clear(STANCES)
	table.clear(MAX_GRIP)
end

-- First-person arms ------------------------------------------------------------
-- Two-bone arms: an upper arm from a shoulder below and beside the view to
-- the elbow, and a forearm (the Robloxian 2.0 arm mesh, fist and all) from
-- the elbow to the grip. Each elbow is solved by IK and bends down and out.
-- The shoulders turn with the hands as the chest would, and slide forward
-- when the hands reach further than the arm. The wrist is the fist mesh, so
-- the forearm leans towards square with the grip to keep it straight.
-- A one-handed weapon (Config.Weapons[...].Hands = 1) is held by the right
-- hand alone, at its pivot; the left arm is free and is carried as a
-- counterweight (SwingMath.offHand).
SwingMath.Arms = {
	Width = 0.46, -- forearm part is Width x length x Width; the mesh fits a 1x2x1 arm
	UpperWidth = 0.5,
	Upper = 1.05, -- shoulder to elbow
	Fore = 1.25, -- elbow to the grip point in the fist
	Hand = v(0.14, -1.26, 0), -- knuckles of the 2.0 arm mesh's fist, in unscaled mesh units
	RightHand = 0.2, -- grip point from the sword pivot towards the tip
	LeftHand = -0.2,
	OneHand = 0, -- the right hand's grip point on a one-handed weapon
	-- The free hand of a one-handed weapon, eye space: where it floats with
	-- the weapon at rest and the way its thumb points (OffDir: up and inward,
	-- so the palm faces in and down, a loose guard; only its part square to
	-- the forearm counts). It goes against the
	-- sword hand: OffCross is added as the sword hand crosses to the left by
	-- OffCrossAt studs (the free hand draws back to the hip, out of the
	-- blade's way), OffCoil as the sword hand is drawn back toward the eye by
	-- OffCoilAt (the free hand reaches forward as the shoulders coil).
	OffHand = v(-0.56, -0.8, -1.3),
	OffDir = v(0.6, 0.55, 0.55),
	OffPole = v(-0.6, -0.9, 0.15), -- the free arm's elbow hangs down and a little out, loose
	-- drawn, the free hand trails where it belongs on a soft spring (offHandTrail)
	OffFreq = 3.2, -- Hz
	OffDamp = 0.7, -- damping ratio (1 = no overshoot)
	OffCross = v(-0.4, -0.3, 0.4),
	OffCrossAt = 1.2,
	OffCoil = v(0.12, 0.1, -0.3),
	OffCoilAt = 0.4,
	OffClear = 0.6, -- and it keeps this far from the weapon (OffBack behind the pivot to OffBlade up it)
	OffBack = 0.3,
	OffLeft = 0.15, -- and at least this far to the left of the sword hand
	OffBlade = 3,
	RightShoulder = v(1.05, -1.6, 0.3),
	LeftShoulder = v(-1.05, -1.6, 0.3),
	Spine = v(0, 0, 0.35), -- the chest turns about a vertical axis through here
	Turn = 0.45, -- how much of the hands' bearing the chest follows
	RightPole = v(0.5, -1, 0.1), -- elbows bend this way
	LeftPole = v(-0.5, -1, 0.1),
	Wrist = 0.15, -- 0: forearm as the IK lays it, 1: square with the grip
	WristLock = 0.4, -- more squaring as the blade comes in line with the forearm
	FistTurn = math.rad(1100), -- fastest a fist turns about its forearm, rad/s
}

export type ArmRig = {
	rightFore: CFrame,
	leftFore: CFrame,
	rightUpper: CFrame,
	leftUpper: CFrame,
	rightUpperLength: number,
	leftUpperLength: number,
	foreLength: number, -- part length of the forearm mesh
	rightHand: Vector3, -- where each fist is (on the grip, or the free hand)
	leftHand: Vector3,
}

-- Where the hands hold a weapon, studs from its pivot toward the tip: the
-- right hand's point, then the left's (nil: one-handed, the left arm is free).
function SwingMath.grip(weapon: string?): (number, number?)
	local A = SwingMath.Arms
	if Config.forWeapon(weapon).Hands == 1 then
		return A.OneHand, nil
	end
	return A.RightHand, A.LeftHand
end

local function ramp(x: number): number
	x = math.clamp(x, 0, 1)
	return x * x * (3 - 2 * x)
end

-- The free hand of a one-handed weapon for an eye-space weapon pose: its
-- position, LookVector the way the fist faces. A smooth function of the pose
-- alone, so it never jumps while the pose does not.
function SwingMath.offHand(pose: CFrame, weapon: string?): CFrame
	local A = SwingMath.Arms
	local _, _, stance = tracksFor(weapon)
	local d = pose.Position - stance.pos
	local at = A.OffHand + A.OffCross * ramp(-d.X / A.OffCrossAt) + A.OffCoil * ramp(d.Z / A.OffCoilAt)
	return CFrame.lookAlong(SwingMath.offHandClear(at, pose), A.OffDir.Unit)
end

-- A place for the free hand made safe for a weapon pose: to the left of the
-- sword hand and clear of the weapon.
function SwingMath.offHandClear(at: Vector3, pose: CFrame): Vector3
	local A = SwingMath.Arms
	-- never across the sword arm: it stays to the left of the sword hand
	at = v(math.min(at.X, pose.Position.X - A.OffLeft), at.Y, at.Z)
	-- out of the weapon's way: straight away from the nearest point of it
	local look = pose.LookVector
	local along = math.clamp((at - pose.Position):Dot(look), -A.OffBack, A.OffBlade)
	local away = at - (pose.Position + look * along)
	local gap = away.Magnitude
	if gap < A.OffClear then
		at += (if gap > 1e-4 then away / gap else v(-1, 0, 0)) * (A.OffClear - gap)
	end
	return at
end

-- Drawing only: the free hand as it trails its place (offHand) on a soft
-- spring, so it swings and settles like a loose arm instead of being bolted
-- to the pose; it is still kept left of the sword hand and clear of the
-- weapon. `state` is kept by the caller between frames ({} to start, or
-- after a respawn or a weapon change). Stepped in fixed steps: the same at
-- any frame rate.
export type OffHandState = { at: Vector3?, vel: Vector3? }
function SwingMath.offHandTrail(state: OffHandState, pose: CFrame, weapon: string?, dt: number): Vector3
	local A = SwingMath.Arms
	local target = SwingMath.offHand(pose, weapon).Position
	local at, vel = state.at, state.vel or Vector3.zero
	if not at or dt <= 0 or dt > 0.25 or (at - target).Magnitude > 3 then
		at, vel = target, Vector3.zero
	else
		local w = 2 * math.pi * A.OffFreq
		local left = dt
		while left > 1e-6 do
			local h = math.min(1 / 240, left)
			left -= h
			vel += ((target - at) * (w * w) - vel * (2 * A.OffDamp * w)) * h
			at += vel * h
		end
		local safe = SwingMath.offHandClear(at, pose)
		if safe ~= at then
			-- pushed out of the way: it does not keep moving into the weapon
			local push = safe - at
			local n = push.Unit
			vel -= n * math.min(vel:Dot(n), 0)
			at = safe
		end
	end
	state.at, state.vel = at, vel
	return at
end

-- R6 arm orientation for a segment: +Y runs from `from` to `to`, the part
-- faces `front`.
local function segment(from: Vector3, to: Vector3, front: Vector3): CFrame
	local up = to - from
	up = up.Magnitude > 1e-4 and up.Unit or Vector3.yAxis
	local f = front - up * front:Dot(up)
	if f.Magnitude < 1e-3 then
		f = Vector3.new(0, 0, -1) - up * -up.Z
	end
	return CFrame.lookAlong((from + to) / 2, f.Unit, up)
end

local function solveArm(
	hand: Vector3, -- where the fist is
	look: Vector3, -- the way the weapon (or a free fist) points out of it
	shoulder: Vector3,
	pole: Vector3,
	side: number,
	last: Vector3?,
	dt: number?,
	free: boolean? -- a free hand: nothing in it to square the wrist to
)
	local A = SwingMath.Arms
	local reach = A.Upper + A.Fore
	local toHand = hand - shoulder
	local d = toHand.Magnitude
	if d > reach * 0.98 then -- shoulder reaches forward
		shoulder = hand - toHand.Unit * reach * 0.98
		toHand = hand - shoulder
		d = reach * 0.98
	end
	local axis = toHand.Unit
	-- elbow from the law of cosines, bending towards the pole
	local cosA = math.clamp((A.Upper * A.Upper + d * d - A.Fore * A.Fore) / (2 * A.Upper * d), -1, 1)
	local bend = pole - axis * pole:Dot(axis)
	bend = bend.Magnitude > 1e-4 and bend.Unit or Vector3.yAxis:Cross(axis).Unit
	local elbow = shoulder + axis * (A.Upper * cosA) + bend * (A.Upper * math.sqrt(1 - cosA * cosA))
	-- the wrist squares the forearm a little to the grip
	local fore = (elbow - hand).Unit
	if not free then
		local along = fore:Dot(look)
		fore = fore - look * along * (A.Wrist + A.WristLock * math.clamp((math.abs(along) - 0.5) / 0.4, 0, 1))
		fore = fore.Magnitude > 1e-4 and fore.Unit or Vector3.yAxis
		elbow = hand + fore * A.Fore
	end
	-- forearm part: fist on the grip, blade out of the front of the fist.
	-- When the blade sweeps across the line of the forearm that front turns
	-- half round in an instant, so given last frame's front the fist turns
	-- towards it no faster than FistTurn.
	local front = look - fore * look:Dot(fore)
	if last and dt and front.Magnitude > 1e-4 then
		local prev = last - fore * last:Dot(fore)
		if prev.Magnitude > 1e-3 then
			prev = prev.Unit
			local cur = front.Unit
			local turn = math.atan2(fore:Dot(prev:Cross(cur)), prev:Dot(cur))
			local most = A.FistTurn * dt
			if math.abs(turn) > most then
				turn = math.sign(turn) * most
				front = prev * math.cos(turn) + fore:Cross(prev) * math.sin(turn)
			end
		end
	end
	if front.Magnitude < 1e-3 then
		front = Vector3.new(0, 0, -1) - fore * -fore.Z
	end
	local rot = CFrame.lookAlong(Vector3.zero, front.Unit, fore)
	-- the mesh runs from its top (y = 1, the elbow) to the knuckles (Hand.Y)
	local partLength = A.Fore / ((1 - A.Hand.Y) / 2)
	local fist = Vector3.new(A.Hand.X * side * A.Width, A.Hand.Y * partLength / 2, A.Hand.Z * A.Width)
	local foreCF = rot + (hand - rot:VectorToWorldSpace(fist))
	-- upper arm: the same mesh turned round, its fist hidden at the shoulder,
	-- facing across the plane the arm bends in
	local upperCF = segment(shoulder, elbow, axis:Cross(bend):Cross(elbow - shoulder))
	return foreCF, upperCF, (shoulder - elbow).Magnitude, partLength
end

local function shoulders(pose: CFrame): (Vector3, Vector3)
	local A = SwingMath.Arms
	local mid = pose.Position - A.Spine
	local yaw = math.atan2(-mid.X, -mid.Z) * A.Turn
	local turn = CFrame.new(A.Spine) * CFrame.Angles(0, yaw, 0) * CFrame.new(-A.Spine)
	return turn * A.RightShoulder, turn * A.LeftShoulder
end

-- Eye-space CFrames for every arm segment for a given eye-space sword pose.
-- Pass last frame's rig and the frame time to keep the fists from flipping
-- round when the blade crosses the line of a forearm. `weapon`: the weapon
-- held (nil = the default); a one-handed one leaves the left arm free, its
-- hand at `freeAt` if given (offHandTrail), else where offHand has it.
function SwingMath.viewmodelRig(pose: CFrame, last: ArmRig?, dt: number?, weapon: string?, freeAt: Vector3?): ArmRig
	local A = SwingMath.Arms
	local rs, ls = shoulders(pose)
	local right, left = SwingMath.grip(weapon)
	local look = pose.LookVector
	local rh = pose.Position + look * right
	local lh, leftLook = rh, look
	if left then
		lh = pose.Position + look * left
	else
		local off = SwingMath.offHand(pose, weapon)
		lh, leftLook = freeAt or off.Position, off.LookVector
	end
	local rf, ru, rl, len = solveArm(rh, look, rs, A.RightPole, 1, last and last.rightFore.LookVector, dt)
	local lf, lu, ll =
		solveArm(lh, leftLook, ls, if left then A.LeftPole else A.OffPole, -1, last and last.leftFore.LookVector, dt, left == nil)
	return {
		rightHand = rh,
		leftHand = lh,
		rightFore = rf,
		leftFore = lf,
		rightUpper = ru,
		leftUpper = lu,
		rightUpperLength = rl,
		leftUpperLength = ll,
		foreLength = len,
	}
end

-- Eye-space CFrames for the right and left forearm parts (R6 arm
-- orientation: +Y towards the elbow) for a given eye-space sword pose.
function SwingMath.viewmodelArms(pose: CFrame, weapon: string?): (CFrame, CFrame)
	local rig = SwingMath.viewmodelRig(pose, nil, nil, weapon)
	return rig.rightFore, rig.leftFore
end

return SwingMath

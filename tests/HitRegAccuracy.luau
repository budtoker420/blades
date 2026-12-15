--!nonstrict
-- Hit-registration accuracy test for the Blades melee prototype.
--
-- Ground truth: the blade segment (BladeBase..BladeTip along the sword
-- pivot's LookVector) is sampled through the Release phase at truthHz from
-- the current SwingMath.poseAt, and tested exactly against every target
-- part's oriented box (slab test in the part's local space). Nothing here
-- hard-codes pose numbers, so it keeps measuring whatever SwingMath says.
--
-- System under test: the render-step loop of BladesClient, replayed
-- faithfully: elapsed += dt per frame, pose / phase at the frame time, the
-- camera kick applied to the eye during Release, then
-- steps = clamp(ceil(span * SubstepHz), 1, MaxSubsteps) sub-steps, each
-- posed at its sub-time, the eye lerped from last frame's eye, and
-- Sweep:step(eye * pose) against anchored copies of the targets (Edit mode,
-- real workspace raycasts). The first result on the target is what the
-- client would report (registerHit keeps the first result per target).
--
-- Modules are always fresh clones of ReplicatedStorage.Blades.{Config,
-- SwingMath, Sweep}. Targets live in workspace._PreviewHitTest, removed at
-- the end unless opts.keep.
--
-- opts.candidate = true also runs every case through a candidate fix
-- (HitReg.candidateStep and the fix branch of frameSteps), reported as
-- " +fix" cases, so a proposed change can be measured before it is made.
--
-- Run in Edit mode (command bar or execute_luau); it yields between batches:
--   local T = require(game.ServerStorage.BladesTests.HitRegAccuracy:Clone())
--   local res = T.run()          -- or T.run({ candidate = true, actions = { "Stab" } })
--   print(res.report)

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local HitReg = {}

-- Camera kick from BladesClient (pitch, yaw, roll in degrees at
-- mid-release). The client sweeps with the kicked camera, so the test does
-- too; set opts.kick = false to leave it out.
HitReg.Kick = {
	Right = Vector3.new(-0.6, 1.2, 2.2),
	Left = Vector3.new(-0.6, -1.2, -2.2),
	Overhead = Vector3.new(-2.4, 0, 0),
	Under = Vector3.new(1.8, 0, 0.6),
	Stab = Vector3.new(0, 0, 0),
}

local function range(a: number, b: number, step: number): { number }
	local t = {}
	for i = 0, math.floor((b - a) / step + 0.5) do
		t[#t + 1] = a + i * step
	end
	return t
end

HitReg.Defaults = {
	actions = { "Right", "Left", "Overhead", "Under", "Stab" },
	targets = { "Dummy", "PostV", "PostH" },
	truthHz = 4000, -- ground-truth sampling rate through Release
	origin = Vector3.new(500, 300, 0), -- ground level under the attacker
	angles = range(-120, 120, 15), -- degrees off the attacker's facing, + is right
	dummyDistances = range(1, 6, 0.25), -- root to root, studs
	postDistances = range(0.5, 5.5, 0.25),
	dummyYaws = { 0, 90 }, -- 0 faces the attacker, 90 is side-on
	cases = {
		{ name = "30fps", fps = 30 },
		{ name = "60fps", fps = 60 },
		{ name = "144fps", fps = 144 },
		{ name = "240fps", fps = 240 },
		{ name = "jit20-60", jitter = { 20, 60 }, seeds = 8 },
		-- attacker turning left at 180 deg/s and strafing right at 16 studs/s
		-- (centred on release start), and the mirror of that
		{ name = "mov60 tL sR", fps = 60, turn = 180, strafe = 16 },
		{ name = "mov60 tR sL", fps = 60, turn = -180, strafe = -16 },
	},
	ground = true, -- a queryable floor under everything, as in the real game
	kick = true,
	zoneTolerance = nil, -- seconds; default one sub-step (1 / SubstepHz)
	timingEvery = 5, -- live cost pass on every Nth in-reach dummy placement
	keep = false, -- keep workspace._PreviewHitTest afterwards
	candidate = false, -- also measure the candidate fix below (" +fix" cases)
}

HitReg.status = { phase = "idle", done = 0, total = 0 }

function HitReg.loadModules()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_HitRegModules"
	for _, name in { "Config", "SwingMath", "Sweep" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local ok, mods = pcall(function()
		return {
			Config = require(holder:FindFirstChild("Config")),
			SwingMath = require(holder:FindFirstChild("SwingMath")),
			Sweep = require(holder:FindFirstChild("Sweep")),
		}
	end)
	holder:Destroy()
	if not ok then
		error(mods, 0)
	end
	return mods
end

-- Geometry -------------------------------------------------------------------

-- Segment a..b (box-local space) against the box centred at the origin with
-- half extents hx, hy, hz.
local function segHitsBox(a: Vector3, b: Vector3, hx: number, hy: number, hz: number): boolean
	local t0, t1 = 0, 1
	local ax, ay, az = a.X, a.Y, a.Z
	local dx, dy, dz = b.X - ax, b.Y - ay, b.Z - az
	if math.abs(dx) < 1e-9 then
		if ax < -hx or ax > hx then
			return false
		end
	else
		local u, v = (-hx - ax) / dx, (hx - ax) / dx
		if u > v then
			u, v = v, u
		end
		if u > t0 then
			t0 = u
		end
		if v < t1 then
			t1 = v
		end
		if t0 > t1 then
			return false
		end
	end
	if math.abs(dy) < 1e-9 then
		if ay < -hy or ay > hy then
			return false
		end
	else
		local u, v = (-hy - ay) / dy, (hy - ay) / dy
		if u > v then
			u, v = v, u
		end
		if u > t0 then
			t0 = u
		end
		if v < t1 then
			t1 = v
		end
		if t0 > t1 then
			return false
		end
	end
	if math.abs(dz) < 1e-9 then
		if az < -hz or az > hz then
			return false
		end
	else
		local u, v = (-hz - az) / dz, (hz - az) / dz
		if u > v then
			u, v = v, u
		end
		if u > t0 then
			t0 = u
		end
		if v < t1 then
			t1 = v
		end
		if t0 > t1 then
			return false
		end
	end
	return true
end
HitReg.segHitsBox = segHitsBox

-- Candidate fix (measured only with opts.candidate; the game is untouched) ---

-- Sweep.step plus rays cast the other way. A ray reports nothing for a part
-- that contains its origin, so a blade that opens the sweep with its base
-- inside a target, or a sample that starts inside one, is blind to it. The
-- blade line is cast back from the tip on the first step, and each sample's
-- segment is cast back from where it is now when the forward ray missed, so
-- a sample leaving a part reports it.
function HitReg.candidateStep(self, swordCFrame: CFrame, out: { RaycastResult })
	local n = self.samples
	local cur = table.create(n)
	for i = 1, n do
		local along = self.base + (self.tip - self.base) * ((i - 1) / (n - 1))
		cur[i] = swordCFrame * Vector3.new(0, 0, -along)
	end

	local line = workspace:Raycast(cur[1], cur[n] - cur[1], self.params)
	if line then
		table.insert(out, line)
	end

	local prev = self.prev
	if not prev then
		local back = workspace:Raycast(cur[n], cur[1] - cur[n], self.params)
		if back then
			table.insert(out, back)
		end
	else
		for i = 1, n do
			local d = cur[i] - prev[i]
			if d.Magnitude > 1e-4 then
				local hit = workspace:Raycast(prev[i], d, self.params) or workspace:Raycast(cur[i], -d, self.params)
				if hit then
					table.insert(out, hit)
				end
			end
		end
	end
	self.prev = cur
end

-- Targets --------------------------------------------------------------------

local function spec(name: string, size: Vector3, offset: CFrame, truth: boolean?)
	return { name = name, size = size, offset = offset, truth = truth ~= false }
end

HitReg.Targets = {
	-- R6 part sizes; the root sits 3 studs above the ground
	Dummy = {
		rootHeight = 3,
		parts = {
			spec("Torso", Vector3.new(2, 2, 1), CFrame.identity),
			spec("Head", Vector3.new(2, 1, 1), CFrame.new(0, 1.5, 0)),
			spec("Right Arm", Vector3.new(1, 2, 1), CFrame.new(1.5, 0, 0)),
			spec("Left Arm", Vector3.new(1, 2, 1), CFrame.new(-1.5, 0, 0)),
			spec("Right Leg", Vector3.new(1, 2, 1), CFrame.new(0.5, -2, 0)),
			spec("Left Leg", Vector3.new(1, 2, 1), CFrame.new(-0.5, -2, 0)),
			-- queryable and coincident with Torso, as on the training dummies;
			-- not a damage zone, so truth ignores it and the game reporting
			-- it counts as a wrong zone
			spec("HumanoidRootPart", Vector3.new(2, 2, 1), CFrame.identity, false),
		},
	},
	-- thin vertical post standing on the ground
	PostV = { rootHeight = 4, parts = { spec("Post", Vector3.new(0.2, 8, 0.2), CFrame.identity) } },
	-- thin horizontal bar across the line to the attacker, at chest height
	PostH = { rootHeight = 3.5, parts = { spec("Bar", Vector3.new(6, 0.2, 0.2), CFrame.identity) } },
}

local function newPart(name: string, size: Vector3, parent: Instance): BasePart
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.Anchored = true
	p.CanCollide = false
	p.CanTouch = false
	p.CanQuery = false
	p.CastShadow = false
	p.CFrame = CFrame.new(0, -1000, 0)
	p.Parent = parent
	return p
end

-- Main -----------------------------------------------------------------------

local function merge(defaults, opts)
	local o = table.clone(defaults)
	for k, v in opts or {} do
		o[k] = v
	end
	return o
end

local function stats(list: { number })
	local n = #list
	if n == 0 then
		return { n = 0, mean = 0, p95 = 0, max = 0 }
	end
	local abs, sum = table.create(n), 0
	for i, v in list do
		sum += v
		abs[i] = math.abs(v)
	end
	table.sort(abs)
	return { n = n, mean = sum / n, p95 = abs[math.max(1, math.ceil(n * 0.95))], max = abs[n] }
end

function HitReg.run(opts)
	opts = merge(HitReg.Defaults, opts)
	local status = HitReg.status
	status.phase, status.done, status.total, status.error = "setup", 0, 0, nil

	local mods = HitReg.loadModules()
	local SM, C, Sweep = mods.SwingMath, mods.Config, mods.Sweep
	local asset = ReplicatedStorage:WaitForChild("Assets"):WaitForChild("Longsword")
	local BASE = asset:GetAttribute("BladeBase") :: number
	local TIP = asset:GetAttribute("BladeTip") :: number
	local SAMPLES = C.BladeSamples
	local zoneTol = opts.zoneTolerance or 1 / C.SubstepHz
	local origin: Vector3 = opts.origin
	local attRoot = CFrame.new(origin + Vector3.new(0, 3, 0)) -- facing -Z
	local hz = opts.truthHz

	local lastYield = os.clock()
	local function breathe()
		if os.clock() - lastYield > 0.03 then
			task.wait()
			lastYield = os.clock()
		end
	end

	-- eye functions ------------------------------------------------------
	local function eyeFn(case, action)
		local w = C.Actions[action].windup
		local kick = opts.kick and HitReg.Kick[action] or Vector3.zero
		local turn = math.rad(case.turn or 0)
		local strafe = case.strafe or 0
		return function(t: number, phase: string, progress: number): CFrame
			local root = attRoot
			if turn ~= 0 or strafe ~= 0 then
				local d = t - w
				root = (attRoot + Vector3.new(strafe * d, 0, 0)) * CFrame.Angles(0, turn * d, 0)
			end
			local eye = SM.eyeFromRoot(root, 0)
			if phase == "Release" then
				local k = math.sin(math.pi * progress)
				eye *= CFrame.Angles(math.rad(kick.X) * k, math.rad(kick.Y) * k, math.rad(kick.Z) * k)
			end
			return eye
		end
	end
	local function eyeKey(case)
		if case.turn or case.strafe then
			return string.format("turn%d strafe%d", case.turn or 0, case.strafe or 0)
		end
		return "static"
	end

	-- ground-truth blade paths, per action and eye motion
	local function truthPath(action, eye)
		local cfg = C.Actions[action]
		local w, r = cfg.windup, cfg.release
		local A, B, T = {}, {}, {}
		local lo, hi = Vector3.one * math.huge, -Vector3.one * math.huge
		for k = 0, math.ceil(r * hz) do
			local t = w + k / hz
			local pose, phase, progress = SM.poseAt(action, t)
			if phase == "Release" then
				local cf = eye(t, phase, progress) * pose
				local a, b = cf * Vector3.new(0, 0, -BASE), cf * Vector3.new(0, 0, -TIP)
				A[#A + 1], B[#B + 1], T[#T + 1] = a, b, t
				lo, hi = lo:Min(a, b), hi:Max(a, b)
			end
		end
		local pad = Vector3.one * 0.75 -- covers lerped-eye and chord deviation
		return { A = A, B = B, T = T, lo = lo - pad, hi = hi + pad }
	end

	-- One render frame of the client's hit sweep: emit(swordCFrame, t) per
	-- sub-step. With fix = false this is BladesClient as written; with
	-- fix = true it is the candidate loop, which sweeps exactly the part of
	-- the frame that overlaps Release (also the frame that leaves it), and
	-- starts from the release-start pose on the frame that enters it.
	local function frameSteps(fix, action, prevT, elapsed, phase, lastEye, e1, emit)
		local span = elapsed - prevT
		if not fix then
			if phase ~= "Release" then
				return
			end
			local n = math.clamp(math.ceil(span * C.SubstepHz), 1, C.MaxSubsteps)
			for i = 1, n do
				local a = i / n
				local st = prevT + span * a
				local p, ph = SM.poseAt(action, st)
				if ph == "Release" then
					local e = lastEye and lastEye:Lerp(e1, a) or e1
					emit(e * p, st)
				end
			end
			return
		end
		local cfg = C.Actions[action]
		local r0, r1 = cfg.windup, cfg.windup + cfg.release
		if elapsed <= r0 or prevT >= r1 then
			return
		end
		local t0, t1 = math.max(prevT, r0), math.min(elapsed, r1 - 1e-6)
		local n = math.clamp(math.ceil((t1 - t0) * C.SubstepHz), 1, C.MaxSubsteps)
		for i = (prevT < r0 and 0 or 1), n do
			local st = t0 + (t1 - t0) * (i / n)
			local p = SM.poseAt(action, st)
			local e = lastEye and lastEye:Lerp(e1, (st - prevT) / span) or e1
			emit(e * p, st)
		end
	end

	-- the client's frame loop, recorded as the list of Sweep steps it makes
	local function schedule(action, eye, nextDt, fix)
		local total = SM.duration(action)
		local steps = {}
		local elapsed, lastEye, frame = 0, nil, 0
		while true do
			local dt = nextDt()
			frame += 1
			local prevT = elapsed
			elapsed += dt
			if elapsed >= total then
				break
			end
			local _, phase, progress = SM.poseAt(action, elapsed)
			local e1 = eye(elapsed, phase, progress)
			frameSteps(fix, action, prevT, elapsed, phase, lastEye, e1, function(cf, st)
				steps[#steps + 1] = { cf = cf, t = st, ft = elapsed, frame = frame }
			end)
			lastEye = e1
		end
		return steps
	end

	local function dtSource(case, seed)
		if case.jitter then
			local rng = Random.new(seed)
			local lo, hi = 1 / case.jitter[2], 1 / case.jitter[1]
			return function()
				return rng:NextNumber(lo, hi)
			end
		end
		local dt = 1 / case.fps
		return function()
			return dt
		end
	end

	local cases = {}
	for _, case in opts.cases do
		cases[#cases + 1] = case
	end
	if opts.candidate then
		for _, case in opts.cases do
			local c = table.clone(case)
			c.name, c.fix = case.name .. " +fix", true
			cases[#cases + 1] = c
		end
	end

	status.phase = "paths"
	local paths, schedules, eyes = {}, {}, {}
	for _, action in opts.actions do
		paths[action], schedules[action], eyes[action] = {}, {}, {}
		for _, case in cases do
			local key = eyeKey(case)
			local eye = eyes[action][key] or eyeFn(case, action)
			eyes[action][key] = eye
			if not paths[action][key] then
				paths[action][key] = truthPath(action, eye)
			end
			local list = {}
			for s = 1, case.seeds or 1 do
				list[s] = schedule(action, eye, dtSource(case, s), case.fix)
			end
			schedules[action][case.name] = list
			breathe()
		end
	end

	-- scene --------------------------------------------------------------
	local old = workspace:FindFirstChild("_PreviewHitTest")
	if old then
		old:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = "_PreviewHitTest"
	local ground = newPart("Ground", Vector3.new(400, 2, 400), folder)
	ground.CFrame = CFrame.new(origin - Vector3.new(0, 1, 0))
	ground.CanQuery = opts.ground
	local instances = {}
	for _, tname in opts.targets do
		local model = Instance.new("Model")
		model.Name = tname
		local list = {}
		for _, s in HitReg.Targets[tname].parts do
			list[#list + 1] = { spec = s, part = newPart(s.name, s.size, model) }
		end
		model.Parent = folder
		instances[tname] = list
	end
	folder.Parent = workspace

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = {} -- the client excludes only its own character and viewmodel

	local function newSweep(fix)
		local sweep = Sweep.new(params, BASE, TIP, SAMPLES)
		if fix then
			(sweep :: any).step = HitReg.candidateStep
		end
		return sweep
	end
	-- runs the recorded Sweep steps until the first result on the target
	local function replay(steps, partByInst, fix)
		local sweep = newSweep(fix)
		local foreign = 0
		for _, s in steps do
			local out = {}
			sweep:step(s.cf, out)
			for _, r in out do
				local name = partByInst[r.Instance]
				if name then
					return name, s.t, s.ft, foreign
				elseif not r.Instance:IsDescendantOf(folder) then
					foreign += 1
				end
			end
		end
		return nil, nil, nil, foreign
	end

	local function truthFor(path, parts, c: Vector3, R: number)
		local first, firstT, firstPart, touching = {}, nil, nil, 0
		local A, B, T = path.A, path.B, path.T
		local reach = R + (TIP - BASE) / 2
		for k = 1, #T do
			local a, b = A[k], B[k]
			if ((a + b) * 0.5 - c).Magnitude <= reach then
				local any = false
				for _, p in parts do
					if p.truth and segHitsBox(p.inv * a, p.inv * b, p.hx, p.hy, p.hz) then
						any = true
						if not first[p.name] then
							first[p.name] = T[k]
							if not firstT then
								firstT, firstPart = T[k], p.name
							end
						end
					end
				end
				if any then
					touching += 1
				end
			end
		end
		return { first = first, firstT = firstT, firstPart = firstPart, contact = touching / hz }
	end

	local function segTouches(cf: CFrame, parts): string?
		local a, b = cf * Vector3.new(0, 0, -BASE), cf * Vector3.new(0, 0, -TIP)
		for _, p in parts do
			if p.truth and segHitsBox(p.inv * a, p.inv * b, p.hx, p.hy, p.hz) then
				return p.name
			end
		end
		return nil
	end

	-- results --------------------------------------------------------------
	local rows, rowOrder = {}, {}
	local function rowOf(tname, action, case)
		local key = tname .. "|" .. action .. "|" .. case
		local row = rows[key]
		if not row then
			row = {
				target = tname, action = action, case = case,
				n = 0, P = 0, G = 0, TP = 0, FN = 0, FP = 0, zone = 0, hrp = 0, strict = 0, late = 0,
				errs = {}, clean = {}, lats = {}, causes = {}, foreign = 0,
			}
			rows[key] = row
			rowOrder[#rowOrder + 1] = key
		end
		return row
	end
	local fnCases, fpCases, zoneCases, errCases = {}, {}, {}, {}

	-- placements -----------------------------------------------------------
	local function placementsFor(tname)
		local t = HitReg.Targets[tname]
		local list = {}
		local dists = tname == "Dummy" and opts.dummyDistances or opts.postDistances
		local yaws = tname == "Dummy" and opts.dummyYaws or { 0 }
		local ap = attRoot.Position
		for _, yaw in yaws do
			for _, ang in opts.angles do
				for _, d in dists do
					local th = math.rad(ang)
					local pos = ap + Vector3.new(math.sin(th), 0, -math.cos(th)) * d
					pos = Vector3.new(pos.X, origin.Y + t.rootHeight, pos.Z)
					local cf = CFrame.lookAt(pos, Vector3.new(ap.X, pos.Y, ap.Z)) * CFrame.Angles(0, math.rad(yaw), 0)
					list[#list + 1] = {
						root = cf,
						label = string.format("%s ang=%+d d=%.2f yaw=%d", tname, ang, d, yaw),
						ang = ang, d = d, yaw = yaw,
					}
				end
			end
		end
		return list
	end

	local total = 0
	for _, tname in opts.targets do
		total += #placementsFor(tname)
	end
	status.phase, status.total = "measuring", total

	local timingPlacements = {}

	for _, tname in opts.targets do
		local inst = instances[tname]
		local partByInst = {}
		for _, e in inst do
			e.part.CanQuery = true
			partByInst[e.part] = e.spec.name
		end
		local placements = placementsFor(tname)
		for pi, pl in placements do
			-- place the target and gather its boxes
			local parts, centre = {}, Vector3.zero
			for _, e in inst do
				local cf = pl.root * e.spec.offset
				e.part.CFrame = cf
				parts[#parts + 1] = {
					name = e.spec.name, truth = e.spec.truth, inv = cf:Inverse(),
					hx = e.spec.size.X / 2, hy = e.spec.size.Y / 2, hz = e.spec.size.Z / 2,
					pos = cf.Position, rad = e.spec.size.Magnitude / 2,
				}
				centre += cf.Position
			end
			centre /= #parts
			local R = 0
			for _, p in parts do
				R = math.max(R, (p.pos - centre).Magnitude + p.rad)
			end
			if tname == "Dummy" and pi % opts.timingEvery == 0 and pl.d <= 4 then
				timingPlacements[#timingPlacements + 1] = pl
			end

			for _, action in opts.actions do
				local truths, near = {}, {}
				for key, path in paths[action] do
					local closest = centre:Max(path.lo):Min(path.hi)
					near[key] = (closest - centre).Magnitude <= R
					truths[key] = near[key] and truthFor(path, parts, centre, R)
						or { first = {}, contact = 0 }
				end
				for _, case in cases do
					local key = eyeKey(case)
					local truth = truths[key]
					local list = schedules[action][case.name]
					local steps = list[(pi - 1) % #list + 1]
					local gName, gT, gFT, foreign
					if near[key] then
						gName, gT, gFT, foreign = replay(steps, partByInst, case.fix)
					end
					local inside = near[key] and #steps > 0 and segTouches(steps[1].cf, parts) ~= nil
					local row = rowOf(tname, action, case.name)
					row.n += 1
					row.foreign += foreign or 0
					local tHit, gHit = truth.firstT ~= nil, gName ~= nil
					if tHit then
						row.P += 1
					end
					if gHit then
						row.G += 1
					end
					if tHit and not gHit then
						row.FN += 1
						local cause
						local w = C.Actions[action].windup
						if #steps == 0 then
							cause = "no sweep steps"
						elseif inside then
							cause = "blade already in target at first sweep step"
						elseif truth.firstT < steps[1].t then
							cause = "contact over before first swept sub-step (release head)"
						elseif truth.firstT > steps[#steps].t then
							cause = "contact after last swept sub-step (release tail)"
						else
							ground.CanQuery = false
							local again = replay(steps, partByInst, case.fix)
							ground.CanQuery = opts.ground
							if again then
								cause = "floor hit first"
							elseif truth.contact <= 0.005 then
								cause = "graze, <=5 ms contact (sample spacing / chord)"
							else
								cause = "other"
							end
						end
						row.causes[cause] = (row.causes[cause] or 0) + 1
						fnCases[#fnCases + 1] = {
							where = pl.label, action = action, case = case.name, cause = cause,
							truthMs = (truth.firstT - w) * 1000, part = truth.firstPart,
							contactMs = truth.contact * 1000,
							firstStepMs = steps[1] and (steps[1].t - w) * 1000,
							lastStepMs = steps[#steps] and (steps[#steps].t - w) * 1000,
						}
					elseif gHit and not tHit then
						row.FP += 1
						fpCases[#fpCases + 1] = {
							where = pl.label, action = action, case = case.name, part = gName,
							gameMs = (gT - C.Actions[action].windup) * 1000,
						}
					elseif tHit and gHit then
						row.TP += 1
						local err, lat = gT - truth.firstT, gFT - truth.firstT
						row.errs[#row.errs + 1] = err
						row.lats[#row.lats + 1] = lat
						-- late: the blade already touched the target at the first sweep
						-- step and the hit came more than a sub-step after real contact,
						-- i.e. the rays started inside and it was found on another face
						local late = inside and err > zoneTol
						if late then
							row.late += 1
						else
							row.clean[#row.clean + 1] = err
						end
						errCases[#errCases + 1] = { where = pl.label, action = action, case = case.name, err = err, inside = late }
						if gName == "HumanoidRootPart" then
							row.hrp += 1
						end
						local ft = truth.first[gName]
						if not ft or ft > truth.firstT + zoneTol then
							row.zone += 1
							zoneCases[#zoneCases + 1] = {
								where = pl.label, action = action, case = case.name,
								game = gName, truth = truth.firstPart, inside = late,
								gapMs = ft and (ft - truth.firstT) * 1000 or nil,
							}
						end
						if gName ~= truth.firstPart then
							row.strict += 1
						end
					end
				end
			end
			status.done += 1
			breathe()
		end
		for _, e in inst do
			e.part.CanQuery = false
			e.part.CFrame = CFrame.new(0, -1000, 0)
		end
	end

	-- live cost pass: the client's loop (or the candidate), timed per frame
	-- that sweeps, with os.clock around the sub-step loop
	status.phase = "timing"
	local costs = {}
	do
		local inst = instances.Dummy
		if inst then
			for _, e in inst do
				e.part.CanQuery = true
			end
			for _, case in cases do
				local frameCosts, subTotal = {}, 0
				for ti, pl in timingPlacements do
					for _, e in inst do
						e.part.CFrame = pl.root * e.spec.offset
					end
					for _, action in opts.actions do
						local eye = eyes[action][eyeKey(case)]
						local nextDt = dtSource(case, ti)
						local sweep = newSweep(case.fix)
						local total2 = SM.duration(action)
						local elapsed, lastEye = 0, nil
						local results, count = {}, 0
						local function emit(cf)
							count += 1
							sweep:step(cf, results)
						end
						while true do
							local dt = nextDt()
							local prevT = elapsed
							elapsed += dt
							if elapsed >= total2 then
								break
							end
							local _, phase, progress = SM.poseAt(action, elapsed)
							local e1 = eye(elapsed, phase, progress)
							count = 0
							local c0 = os.clock()
							frameSteps(case.fix, action, prevT, elapsed, phase, lastEye, e1, emit)
							local c1 = os.clock()
							if count > 0 then
								frameCosts[#frameCosts + 1] = c1 - c0
								subTotal += count
							end
							table.clear(results)
							lastEye = e1
						end
					end
					breathe()
				end
				local s = stats(frameCosts)
				costs[#costs + 1] = {
					case = case.name, frames = s.n, meanUs = s.mean * 1e6, p95Us = s.p95 * 1e6, maxUs = s.max * 1e6,
					subPerFrame = s.n > 0 and subTotal / s.n or 0,
				}
			end
		end
	end

	if not opts.keep then
		folder:Destroy()
	end

	-- report -----------------------------------------------------------------
	status.phase = "report"
	local lines = {}
	local function add(...)
		lines[#lines + 1] = string.format(...)
	end
	local function pct(a, b)
		return b > 0 and string.format("%.1f%%", 100 * a / b) or "-"
	end
	add("Hit-registration accuracy  truth %d Hz, SubstepHz %d, MaxSubsteps %d, BladeSamples %d, blade %.3f..%.3f, zone tol %.1f ms",
		hz, C.SubstepHz, C.MaxSubsteps, SAMPLES, BASE, TIP, zoneTol * 1000)
	add("Rows: n placements | P truth hits | G game hits | FN | FP | zone: wrong first part (of which HumanoidRootPart)"
		.. " | strict: first part differs at all | late: blade already in target at first sweep step and hit found > 1 sub-step late"
		.. " | err: game sub-step time - truth first contact, mean/p95|.|/max|.| ms, all hits and clean (not late) hits"
		.. " | lat: frame registration time - truth, mean/max ms")
	local agg = {}
	local function fold(ak, target, case, r)
		local a = agg[ak] or {
			target = target, case = case, n = 0, P = 0, FN = 0, FP = 0, TP = 0, zone = 0, hrp = 0, late = 0,
			errs = {}, clean = {}, lats = {}, causes = {}, foreign = 0,
		}
		agg[ak] = a
		for _, f in { "n", "P", "FN", "FP", "TP", "zone", "hrp", "late", "foreign" } do
			a[f] += r[f]
		end
		for _, f in { "errs", "clean", "lats" } do
			table.move(r[f], 1, #r[f], #a[f] + 1, a[f])
		end
		for c, k in r.causes do
			a.causes[c] = (a.causes[c] or 0) + k
		end
	end
	for _, key in rowOrder do
		local r = rows[key]
		local e, c, l = stats(r.errs), stats(r.clean), stats(r.lats)
		add("%-5s %-8s %-16s n=%4d P=%4d G=%4d FN=%3d FP=%2d zone=%3d(%d) strict=%3d late=%3d err %+.1f/%.1f/%.1f clean %+.2f/%.2f/%.2f lat %.1f/%.1f",
			r.target, r.action, r.case, r.n, r.P, r.G, r.FN, r.FP, r.zone, r.hrp, r.strict, r.late,
			e.mean * 1000, e.p95 * 1000, e.max * 1000, c.mean * 1000, c.p95 * 1000, c.max * 1000, l.mean * 1000, l.max * 1000)
		fold(r.target .. "|" .. r.case, r.target, r.case, r)
		fold("~all|" .. r.case, "all", r.case, r)
	end
	add("")
	add("Per target and case, all actions (FN rate of truth hits, FP rate of truth misses, zone and late rates of true hits):")
	local aggKeys = {}
	for k in agg do
		aggKeys[#aggKeys + 1] = k
	end
	table.sort(aggKeys)
	for _, k in aggKeys do
		local a = agg[k]
		local e, c, l = stats(a.errs), stats(a.clean), stats(a.lats)
		local causes = {}
		for cause, n in a.causes do
			causes[#causes + 1] = string.format("%s: %d", cause, n)
		end
		table.sort(causes)
		add("%-5s %-16s FN %4d/%4d (%s)  FP %2d/%4d (%s)  zone %3d/%4d (%s, HRP %d)  late %3d (%s)  err %+.1f/%.1f/%.1f  clean %+.2f/%.2f/%.2f  lat %.1f/%.1f ms  foreign %d  [%s]",
			a.target, a.case, a.FN, a.P, pct(a.FN, a.P), a.FP, a.n - a.P, pct(a.FP, a.n - a.P),
			a.zone, a.TP, pct(a.zone, a.TP), a.hrp, a.late, pct(a.late, a.TP),
			e.mean * 1000, e.p95 * 1000, e.max * 1000, c.mean * 1000, c.p95 * 1000, c.max * 1000,
			l.mean * 1000, l.max * 1000, a.foreign, table.concat(causes, "; "))
	end

	local function isFix(x)
		return string.find(x.case, "+fix", 1, true) ~= nil
	end
	local function listWorst(title, list, limit, cmp, fmt)
		for _, fix in { false, true } do
			local sel = {}
			for _, x in list do
				if isFix(x) == fix then
					sel[#sel + 1] = x
				end
			end
			if #sel > 0 then
				table.sort(sel, cmp)
				add("%s%s (%d):", title, fix and " [candidate fix]" or "", #sel)
				for i = 1, math.min(limit, #sel) do
					add("  " .. fmt(sel[i]))
				end
			end
		end
	end
	add("")
	listWorst("False negatives, longest real contact missed first", fnCases, 20, function(x, y)
		return x.contactMs > y.contactMs
	end, function(f)
		return string.format("%s %s %s: truth %s at %.1f ms into release, contact %.1f ms; sweep steps %.1f..%.1f ms; %s",
			f.where, f.action, f.case, tostring(f.part), f.truthMs, f.contactMs, f.firstStepMs or -1, f.lastStepMs or -1, f.cause)
	end)
	listWorst("False positives", fpCases, 10, function(x, y)
		return x.where < y.where
	end, function(f)
		return string.format("%s %s %s: game hit %s at %.1f ms into release", f.where, f.action, f.case, f.part, f.gameMs)
	end)
	listWorst("Wrong first part, largest gap first", zoneCases, 12, function(x, y)
		return (x.gapMs or 1e9) > (y.gapMs or 1e9)
	end, function(z)
		return string.format("%s %s %s: game %s, truth %s (game part first touched %s ms later)%s", z.where, z.action,
			z.case, z.game, tostring(z.truth), z.gapMs and string.format("%.1f", z.gapMs) or "never",
			z.inside and "; late, blade already in target at first sweep step" or "")
	end)
	listWorst("Largest first-contact time errors", errCases, 8, function(x, y)
		return math.abs(x.err) > math.abs(y.err)
	end, function(e)
		return string.format("%s %s %s: %+.2f ms%s", e.where, e.action, e.case, e.err * 1000,
			e.inside and " (late, blade already in target at first sweep step)" or "")
	end)
	local cleanCases = {}
	for _, e in errCases do
		if not e.inside then
			cleanCases[#cleanCases + 1] = e
		end
	end
	listWorst("Largest clean first-contact time errors", cleanCases, 5, function(x, y)
		return math.abs(x.err) > math.abs(y.err)
	end, function(e)
		return string.format("%s %s %s: %+.2f ms", e.where, e.action, e.case, e.err * 1000)
	end)
	add("")
	add("Sweep cost per frame that sweeps (os.clock around the sub-step loop incl. poseAt, Studio Edit VM, %d placements x %d actions):",
		#timingPlacements, #opts.actions)
	for _, c in costs do
		add("  %-16s frames=%5d  sub-steps/frame %.2f  mean %.1f us  p95 %.1f us  max %.1f us",
			c.case, c.frames, c.subPerFrame, c.meanUs, c.p95Us, c.maxUs)
	end

	status.phase = "done"
	return {
		report = table.concat(lines, "\n"),
		rows = rows,
		aggregate = agg,
		falseNegatives = fnCases,
		falsePositives = fpCases,
		wrongZone = zoneCases,
		costs = costs,
	}
end

return HitReg

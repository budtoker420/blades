--!nonstrict
-- Unit tests for the feint recovery: SwingMath.feintPose (the pull-back both
-- views draw) and ThirdPerson.solveAction with a feint, plus the first-person
-- pose blend it plays through (StarterPlayerScripts.ViewmodelFeel).
-- Runs in Edit mode; requires fresh clones so edited modules are the ones tested.
--   local T = require(game.ServerStorage.BladesTests.Feint:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- The contract: a feinted swing goes on from exactly where it was cut, brakes
-- a little further along its windup, then comes back along that windup path
-- to rest, eased in and out, arriving after Config.Feint.RecoverTime; never
-- a jump, never faster than a strike's own windup by much. A flinch (no
-- feint given) keeps the old quick fade. Whether it looks right needs eyes.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_FeintTest"
	for _, name in { "Config", "SwingMath", "ThirdPerson" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local feel = StarterPlayer.StarterPlayerScripts:FindFirstChild("ViewmodelFeel")
	assert(feel and feel:IsA("ModuleScript"), "missing StarterPlayerScripts.ViewmodelFeel")
	feel:Clone().Parent = holder
	local ok, mods = pcall(function()
		return {
			P = require(holder.Config),
			S = require(holder.SwingMath),
			TP = require(holder.ThirdPerson),
			VF = require(holder.ViewmodelFeel),
		}
	end)
	holder:Destroy()
	if not ok then
		error(mods, 0)
	end
	return mods
end

local function fmt(v)
	return typeof(v) == "string" and string.format("%q", v) or tostring(v)
end

local expect = {}
function expect.eq(a, b, what)
	if a ~= b then
		error(string.format("%sexpected %s, got %s", what and (what .. ": ") or "", fmt(b), fmt(a)), 2)
	end
end
function expect.near(a, b, what, tol)
	tol = tol or 1e-6
	if typeof(a) ~= "number" or math.abs(a - b) > tol then
		error(string.format("%sexpected %s (+-%g), got %s", what and (what .. ": ") or "", fmt(b), tol, fmt(a)), 2)
	end
end
function expect.truthy(v, what)
	if not v then
		error((what or "value") .. ": expected truthy, got " .. fmt(v), 2)
	end
end
function expect.atMost(a, b, what)
	if typeof(a) ~= "number" or a > b then
		error(string.format("%sexpected at most %s, got %s", what and (what .. ": ") or "", fmt(b), fmt(a)), 2)
	end
end

local ATTACKS = { "Right", "Left", "Overhead", "Under", "Stab" }
local CUTS = { 0.1, 0.3, 0.6, 0.9 } -- share of the windup
local RATES = { 30, 60, 144 } -- frames per second

-- the turn from a to b, radians (atan2 form: exact for small turns too)
local function angleBetween(a: CFrame, b: CFrame): number
	local _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = (a.Rotation:Inverse() * b.Rotation):GetComponents()
	local s = Vector3.new(r21 - r12, r02 - r20, r10 - r01).Magnitude / 2
	return math.atan2(s, (r00 + r11 + r22 - 1) / 2)
end

function Tests.run()
	local mods = load()
	local P, S, TP, VF = mods.P, mods.S, mods.TP, mods.VF
	local TIP = 2.9415 -- studs up the blade where speed is measured: the limits below were set for this length
	local lines, passed, failed = {}, 0, 0

	local function test(name, fn)
		local ok, err = pcall(fn)
		if ok then
			passed += 1
			table.insert(lines, "[PASS] " .. name)
		else
			failed += 1
			table.insert(lines, "[FAIL] " .. name .. " | " .. tostring(err))
		end
	end

	local function tipOf(p: CFrame): Vector3
		return p * Vector3.new(0, 0, -TIP)
	end
	local function gap(a: CFrame, b: CFrame): number -- grip plus tip distance
		return (a.Position - b.Position).Magnitude + (tipOf(a) - tipOf(b)).Magnitude
	end
	local total = S.feintRecoverTime()

	-- Timing --------------------------------------------------------------------------

	-- The recovery time is the Config value (a named, tunable constant).
	test("recover time is Config.Feint.RecoverTime", function()
		expect.truthy(typeof(P.Feint.RecoverTime) == "number", "Config.Feint.RecoverTime is set")
		expect.eq(total, P.Feint.RecoverTime, "feintRecoverTime")
		expect.truthy(total >= P.Feint.Lockout - 0.05 and total <= P.Feint.Lockout + 0.05, "about the feint lockout")
	end)

	-- At the cut the pull-back is exactly the pose the swing had there.
	test("starts at the cancel pose", function()
		for _, a in ATTACKS do
			for _, f in CUTS do
				local cut = f * P.Actions[a].windup
				local pose, back = S.feintPose(a, cut, 0)
				local want = S.poseAt(a, cut)
				expect.atMost((pose.Position - want.Position).Magnitude, 1e-5, `{a} {f} grip`)
				expect.atMost(angleBetween(pose, want), 1e-4, `{a} {f} turn`)
				expect.near(back, 0, `{a} {f} back`)
			end
		end
	end)

	-- From RecoverTime on it is the rest pose, and it gets there without a
	-- step (the frame before is already all but home).
	test("ends at rest, on time, without a step", function()
		for _, a in ATTACKS do
			for _, f in CUTS do
				local cut = f * P.Actions[a].windup
				local pose, back = S.feintPose(a, cut, total)
				expect.eq(pose, S.Idle, `{a} {f} at RecoverTime`)
				expect.eq(back, 1, `{a} {f} back at RecoverTime`)
				local late = S.feintPose(a, cut, total + 1)
				expect.eq(late, S.Idle, `{a} {f} after`)
				local almost = S.feintPose(a, cut, total - 1 / 60)
				expect.atMost(gap(almost, S.Idle), 0.02, `{a} {f} last frame before rest (grip + tip)`)
				-- and not there early: at 80% of the time it is still on its way
				-- (unless the cut was so early there is next to nothing to undo)
				local mid = S.feintPose(a, cut, total * 0.8)
				local start = S.feintPose(a, cut, 0)
				if gap(start, S.Idle) > 0.3 then
					expect.truthy(gap(mid, S.Idle) > 1e-3, `{a} {f} still moving at 80%`)
				end
			end
		end
	end)

	-- A different RecoverTime in Config changes how long it takes.
	test("duration follows the Config value", function()
		local saved = P.Feint.RecoverTime
		P.Feint.RecoverTime = 0.5
		local ok, err = pcall(function()
			expect.eq(S.feintRecoverTime(), 0.5, "feintRecoverTime")
			local cut = 0.6 * P.Actions.Left.windup
			expect.truthy(gap(S.feintPose("Left", cut, 0.45), S.Idle) > 1e-3, "not home at 0.45 s")
			expect.eq(S.feintPose("Left", cut, 0.5), S.Idle, "home at 0.5 s")
		end)
		P.Feint.RecoverTime = saved
		if not ok then
			error(err, 0)
		end
	end)

	-- Path and progress ----------------------------------------------------------------

	-- The return goes back along the windup path (never cutting through the
	-- body): every pose of it is a pose of the windup, the swing carries a
	-- little further first (never past the windup's end), then only ever
	-- heads home.
	test("returns along the windup path, monotone after a short carry", function()
		for _, a in { "Right", "Left", "Under", "Stab" } do
			local w = P.Actions[a].windup
			-- the path: rest, then the windup as it is timed
			local grid = { [-1] = S.Idle }
			local N = 1500
			for i = 0, N do
				grid[i] = S.poseAt(a, w * i / N)
			end
			local function where(pose: CFrame): (number, number)
				local best, at = math.huge, 0
				for i = -1, N do
					local d = gap(pose, grid[i])
					if d < best then
						best, at = d, i
					end
				end
				return math.max(at, 0) / N, best
			end
			for _, f in { 0.3, 0.6 } do
				local cut = f * w
				local peak, turned, last = 0, false, f
				for k = 1, 60 do
					local since = total * k / 60
					local pose = S.feintPose(a, cut, since)
					local at, off = where(pose)
					expect.atMost(off, 0.02, `{a} {f} on the windup path at {since}`)
					if at > last + 2 / N and turned then
						error(`{a} {f}: heads out again at {since} ({last} -> {at})`)
					end
					if at < last - 2 / N then
						turned = true
					end
					peak = math.max(peak, at)
					last = at
				end
				expect.truthy(peak >= f, `{a} {f} carries on a little`)
				expect.atMost(peak, math.min(f + 0.25, 1), `{a} {f} carry stays short`)
			end
		end
	end)

	-- How far home it is (`back`) only ever grows, from 0 to 1.
	test("return progress is monotone", function()
		for _, a in ATTACKS do
			local cut = 0.5 * P.Actions[a].windup
			local last = 0
			for k = 0, 100 do
				local _, back = S.feintPose(a, cut, total * k / 100)
				expect.truthy(back >= last - 1e-12, `{a} back at {k}%`)
				last = back
			end
			expect.eq(last, 1, `{a} back at the end`)
		end
	end)

	-- Speed ---------------------------------------------------------------------------

	-- Drawn frame by frame (the windup, then the pull-back), at several frame
	-- rates: no jump at the cut (the tip's velocity carries on: it changes by
	-- well under its own size, where a snap back reverses it), nothing faster
	-- than 42 studs/s at the tip (the old 0.14 s snap reached 56), no frame
	-- step of more than 0.7 studs at the tip at 60 fps.
	test("speed limits and continuity at the cut", function()
		for _, fps in RATES do
			local dt = 1 / fps
			for _, a in ATTACKS do
				for _, f in CUTS do
					local w = P.Actions[a].windup
					local n = math.max(math.floor(f * w / dt + 0.5), 2)
					local t = n * dt
					local before = S.poseAt(a, t - dt)
					local at = S.poseAt(a, t)
					local cut = t + dt / 2
					local v0 = (tipOf(at) - tipOf(before)) / dt
					local last = at
					local peak, peakTurn, worstStep, worstKink = 0, 0, 0, 0
					for k = 1, math.ceil((total + 0.1) / dt) do
						local pose = S.feintPose(a, cut, k * dt - dt / 2)
						local v = (tipOf(pose) - tipOf(last)) / dt
						if k == 1 then
							worstKink = (v - v0).Magnitude
						end
						peak = math.max(peak, v.Magnitude, ((pose.Position - last.Position) / dt).Magnitude)
						peakTurn = math.max(peakTurn, math.deg(angleBetween(last, pose)) / dt)
						worstStep = math.max(worstStep, (tipOf(pose) - tipOf(last)).Magnitude)
						last = pose
					end
					local tag = `{a} {f} @{fps}`
					expect.atMost(worstKink, 0.4 * v0.Magnitude + 2, tag .. " velocity change at the cut (studs/s)")
					expect.atMost(peak, 42, tag .. " peak speed (studs/s)")
					expect.atMost(peakTurn, 900, tag .. " peak turn (deg/s)")
					if fps == 60 then
						expect.atMost(worstStep, 0.7, tag .. " largest frame step (studs)")
					end
					expect.eq(last, S.Idle, tag .. " at rest")
				end
			end
		end
	end)

	-- Third person -----------------------------------------------------------------------

	local function thirdWindup(a: string, f: number, dt: number)
		local mem = { dt = dt }
		local n = math.max(math.floor(f * P.Actions[a].windup / dt + 0.5), 2)
		local last
		for i = 0, n do
			last = TP.solveAction(a, i * dt, 0, 0, mem)
		end
		return mem, n * dt + dt / 2, last
	end

	-- The body follows the same pull-back: no jump fade starts (the motion is
	-- continuous), the drawn sword keeps the same limits and reaches the same
	-- rest as an idle fighter, in the same time as first person.
	test("third person draws the same pull-back, no jump fade", function()
		local rest = TP.solveAction("", 0, 0, 0, nil).sword
		for _, fps in RATES do
			local dt = 1 / fps
			for _, a in ATTACKS do
				for _, f in CUTS do
					local mem, cut, sol = thirdWindup(a, f, dt)
					local last = sol.sword
					local peak = 0
					local tag = `{a} {f} @{fps}`
					for k = 1, math.ceil((total + 0.2) / dt) do
						local since = k * dt - dt / 2
						local s = TP.solveAction("", since, 0, 0, mem, nil, { action = a, cut = cut, since = since })
						if since < total then
							expect.truthy(mem.offset == nil, tag .. ` no jump fade at {since}`)
						end
						peak = math.max(peak, ((tipOf(s.sword) - tipOf(last)) / dt).Magnitude)
						last = s.sword
					end
					expect.atMost(peak, 42, tag .. " peak tip speed")
					expect.atMost(gap(last, rest), 0.01, tag .. " at rest")
					-- both views hold the sword the same way at the same moment
					-- (third person only moves it: eye height, carry, slide)
					for _, u in { 0.25, 0.5, 0.75 } do
						local since = total * u
						local fpPose = S.feintPose(a, cut, since)
						local tpPose = TP.solveAction("", since, 0, 0, nil, nil, { action = a, cut = cut, since = since })
						expect.atMost(angleBetween(fpPose, tpPose.sword), 1e-4, tag .. ` same blade turn at {u}`)
					end
				end
			end
		end
	end)

	-- A flinch is told apart by the caller: given no feint, the cancel is the
	-- old quick fade, exactly as before (same poses as a call without the
	-- argument), and it is home well before a feint would be.
	test("flinch path unchanged", function()
		local dt = 1 / 60
		local rest = TP.solveAction("", 0, 0, 0, nil).sword
		for _, a in ATTACKS do
			local memA = thirdWindup(a, 0.6, dt)
			local memB = thirdWindup(a, 0.6, dt)
			local home
			for k = 1, 40 do
				local since = k * dt
				local x = TP.solveAction("", since, 0, 0, memA, nil)
				local y = TP.solveAction("", since, 0, 0, memB, nil, nil)
				expect.truthy(gap(x.sword, y.sword) < 1e-9, `{a} same as before at {since}`)
				if not home and gap(x.sword, rest) < 0.01 then
					home = since
				end
			end
			expect.truthy(home and home <= 0.3, `{a} flinch home by 0.3 s ({home})`)
		end
		-- an out-of-date feint, or one given while an action plays, changes nothing
		local m1 = { dt = dt }
		local m2 = { dt = dt }
		local x = TP.solveAction("Right", 0.2, 0, 0, m1)
		local y = TP.solveAction("Right", 0.2, 0, 0, m2, nil, { action = "Left", cut = 0.2, since = 0.1 })
		expect.truthy(gap(x.sword, y.sword) < 1e-9, "feint ignored while an action plays")
		local z = TP.solveAction("", 0, 0, 0, nil, nil, { action = "Left", cut = 0.2, since = total })
		expect.truthy(gap(z.sword, rest) < 1e-9, "expired feint is rest")
	end)

	-- First person: the pull-back plays through the viewmodel's pose blend
	-- as the swing going on (same key, time running on), so the blend never
	-- adds a fade of its own; a new attack started mid-way blends from the
	-- pose on screen with no step.
	test("first person: no fade on the cut, no pop when an attack starts mid-way", function()
		local dt = 1 / 60
		for _, a in ATTACKS do
			for _, after in { 0.1, 0.18, 0.26 } do
				local blend = VF.blend()
				blend:jump(S.Idle)
				local key = "1:" .. a
				local n = math.floor(0.6 * P.Actions[a].windup / dt + 0.5)
				local drawn
				for i = 0, n do
					drawn = blend:step(dt, (S.poseAt(a, i * dt)), key, i * dt)
				end
				local cut = n * dt + dt / 2
				local steps, last = {}, drawn
				local startK = math.floor(after / dt)
				for k = 1, startK + 15 do
					local now = n * dt + k * dt -- the swing's own clock runs on
					local pose
					if k < startK then
						local authored = S.feintPose(a, cut, now - cut)
						pose = blend:step(dt, authored, key, now)
						expect.truthy(gap(pose, authored) < 1e-6, `{a} drawn as authored at frame {k}`)
					else
						if k == startK then
							blend:jump(last)
						end
						local t = (k - startK) * dt
						pose = blend:step(dt, (S.poseAt("Right", t)), "2:Right", t)
					end
					steps[k] = (tipOf(pose) - tipOf(last)).Magnitude
					last = pose
				end
				-- the start frame steps no further than the frames around it do
				local before = steps[startK - 1] or 0
				expect.atMost(steps[startK], before + 0.1, `{a} +{after}s: step at the new attack`)
			end
		end
	end)

	local report = table.concat(lines, "\n") .. string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests

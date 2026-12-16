--!nonstrict
-- Unit tests for the first-person viewmodel's secondary motion
-- (StarterPlayerScripts.ViewmodelFeel, Motion): turn lag, lean, float,
-- bob, idle drift, breathing, look shift, the draw and weapon weight.
-- Runs in Edit mode; requires fresh clones so edited modules are the ones tested.
--   local T = require(game.ServerStorage.BladesTests.ViewmodelFeel:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- The contract: drawing only (it never sees the hit sweep), at rest it is
-- the identity but for breathing and the idle drift, the same at any frame
-- rate, every effect goes back to rest, nothing pops, everything stays
-- small, and while a swing can hit the drawn blade stays near the true one.
-- Whether it feels right needs a playtest.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_ViewmodelFeelTest"
	for _, name in { "Config", "SwingMath" } do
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
function expect.atLeast(a, b, what)
	if typeof(a) ~= "number" or a < b then
		error(string.format("%sexpected at least %s, got %s", what and (what .. ": ") or "", fmt(b), fmt(a)), 2)
	end
end
function expect.near(a, b, what, tol)
	tol = tol or 1e-6
	if typeof(a) ~= "number" or math.abs(a - b) > tol then
		error(string.format("%sexpected %s (+-%g), got %s", what and (what .. ": ") or "", fmt(b), tol, fmt(a)), 2)
	end
end

local WEAPONS = { "Longsword", "Greatsword", "Battleaxe", "Messer" }
local RATES = { 30, 60, 144, 240 } -- frames per second (all divide by 6: inputs change on 1/6 s)

-- eye-space points the transforms are measured at: the hands, and about
-- where a raised blade's tip is
local PROBES = { Vector3.new(0.25, -0.8, -0.9), Vector3.new(0.35, 1.7, -1.8) }
local function dist(a: CFrame, b: CFrame): number
	local m = 0
	for _, p in PROBES do
		m = math.max(m, (a * p - b * p).Magnitude)
	end
	return m
end
local function angleOf(cf: CFrame): number
	local _, angle = cf.Rotation:ToAxisAngle()
	return math.abs(angle)
end

local function neutral()
	return {
		speed = 0,
		grounded = true,
		fall = 0,
		swinging = false,
		velocity = Vector3.zero,
		stamina = 1,
		weight = 1,
		hidden = false,
	}
end

-- A scripted run with every input changing, on frame times that every rate
-- in RATES lands on (multiples of 1/6 s). Frame i covers [i/fps, (i+1)/fps).
local function scripted(fps: number, i: number, level: boolean?)
	local function from(k: number): boolean -- at or after k/6 s
		return i * 6 >= fps * k
	end
	local function before(k: number): boolean
		return not from(k)
	end
	-- yaw: 2 rad/s from 1/6 to 4/6 s; eye taken at the frame's end
	local te = (i + 1) / fps
	local yaw = 2 * math.clamp(te - 1 / 6, 0, 0.5)
	local pitch = if not level and from(6) and before(15) then -0.9 else 0
	local input = neutral()
	if from(2) and before(6) then
		input.velocity = Vector3.new(8, 0, -12)
		input.speed = Vector2.new(8, 12).Magnitude
	end
	if from(7) and before(9) then
		input.grounded = false
		input.fall = if before(8) then -20 else 25
	end
	if from(10) and before(13) then
		input.swinging = true
	end
	if from(1) and before(16) then
		input.stamina = 0.1
	end
	input.weight = if before(12) then 1.4 else 0.7
	if i * 6 == fps * 3 then
		input.hit = Vector3.new(1, 0, 0)
	end
	local events = {}
	if i == 0 then
		events.draw = true
	end
	if i * 6 == fps * 12 then
		events.dip = true
	end
	return CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0), input, events
end

local function runScripted(VF, fps: number, seconds: number, level: boolean?): { [number]: CFrame }
	local m = VF.motion()
	local out = {}
	local dt = 1 / fps
	for i = 0, math.floor(seconds * fps + 0.5) - 1 do
		local eye, input, events = scripted(fps, i, level)
		if events.draw then
			m:equip()
		end
		if events.dip then
			m:equip(true)
		end
		local cf = m:step(dt, eye, input)
		if (i + 1) % fps == 0 then
			out[(i + 1) // fps] = cf
		end
	end
	return out
end

function Tests.run()
	local mods = load()
	local P, S, VF = mods.P, mods.S, mods.VF
	local T = VF.Tuning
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
	local function info(s)
		table.insert(lines, "[INFO] " .. s)
	end

	-- runs fn with Tuning values changed, then puts them back
	local function with(changes, fn)
		local saved = {}
		for k, v in changes do
			saved[k] = T[k]
			T[k] = v
		end
		local ok, err = pcall(fn)
		for k, v in saved do
			T[k] = v
		end
		if not ok then
			error(err, 0)
		end
	end
	local STILL = { Breath = 0, BreathPitch = 0, IdleDrift = Vector3.zero, IdleRoll = 0, IdlePitch = 0 }

	-- At rest -------------------------------------------------------------------------

	test("at rest: identity but for breathing and drift, within their amplitudes", function()
		local m = VF.motion()
		local posMax = T.Breath + T.IdleDrift.Magnitude
		local angMax = T.BreathPitch + math.sqrt(T.IdlePitch ^ 2 + T.IdleRoll ^ 2)
		local worstPos, worstAng = 0, 0
		for _ = 1, 60 * 20 do
			local cf = m:step(1 / 60, CFrame.identity, neutral())
			local hands = (cf * T.Pivot - T.Pivot).Magnitude
			worstPos, worstAng = math.max(worstPos, hands), math.max(worstAng, angleOf(cf))
		end
		expect.atMost(worstPos, posMax + 1e-6, "hands offset (studs)")
		expect.atMost(worstAng, angMax + 1e-6, "turn (rad)")
		expect.atLeast(worstPos, T.Breath * 0.5, "it does breathe")
		info(string.format("rest: hands move up to %.4f studs, %.3f deg", worstPos, math.deg(worstAng)))
		with(STILL, function()
			local n = VF.motion()
			for _ = 1, 600 do
				local cf = n:step(1 / 60, CFrame.identity, neutral())
				expect.atMost(dist(cf, CFrame.identity), 1e-9, "no breath or drift: identity")
			end
		end)
	end)

	test("only the old inputs: still works, same rest", function()
		with(STILL, function()
			local m = VF.motion()
			local cf
			for i = 1, 600 do
				cf = m:step(1 / 60, CFrame.Angles(0, math.min(i, 300) * 0.01, 0), {
					speed = if i < 300 then 12 else 0,
					grounded = i < 100 or i > 140,
					fall = if i < 120 then -15 else 20,
					swinging = i > 200 and i < 260,
					hit = if i == 230 then Vector3.new(0, -1, 0) else nil,
				})
				expect.truthy(typeof(cf) == "CFrame", "returns a CFrame")
			end
			expect.atMost(dist(cf, CFrame.identity), 1e-3, "at rest after (studs, probes)")
		end)
	end)

	-- Frame rate ----------------------------------------------------------------------

	test("same at 30, 60, 144 and 240 fps", function()
		local ref = runScripted(VF, 240, 3)
		local worst = 0
		for _, fps in RATES do
			local got = runScripted(VF, fps, 3)
			for s = 1, 3 do
				local d = dist(got[s], ref[s])
				worst = math.max(worst, d)
				expect.atMost(d, 0.004, `{fps} fps at {s} s (studs, probes)`)
			end
		end
		info(string.format("frame rate: worst gap to 240 fps %.5f studs", worst))
	end)

	-- Back to rest --------------------------------------------------------------------

	test("every effect goes back to rest", function()
		with(STILL, function()
			local m = VF.motion()
			for i = 0, 3 * 60 - 1 do
				local eye, input, events = scripted(60, i, false)
				if events.draw then
					m:equip()
				end
				if events.dip then
					m:equip(true)
				end
				m:step(1 / 60, eye, input)
			end
			local eye = CFrame.Angles(0, 1, 0)
			local cf
			for _ = 1, 4 * 60 do
				local input = neutral()
				input.weight = 0.7
				cf = m:step(1 / 60, eye, input)
			end
			expect.atMost(dist(cf, CFrame.identity), 1e-3, "offset after 4 s still (studs, probes)")
			expect.atMost(m.lift, 1e-4, "draw done")
			expect.atMost(m.lean.Magnitude, 1e-3, "lean settled")
			expect.atMost(m.tired, 0.05, "breath recovered")
		end)
	end)

	-- No pops -------------------------------------------------------------------------

	test("no pops on abrupt input changes", function()
		local m = VF.motion()
		local dt = 1 / 60
		local last = m:step(dt, CFrame.identity, neutral())
		local events = {
			{ "walk forward", function(i)
				i.velocity, i.speed = Vector3.new(0, 0, -16), 16
			end },
			{ "stop", function() end },
			{ "strafe right", function(i)
				i.velocity, i.speed = Vector3.new(16, 0, 0), 16
			end },
			{ "jump", function(i)
				i.grounded, i.fall = false, -40
			end },
			{ "fall", function(i)
				i.grounded, i.fall = false, 40
			end },
			{ "land", function() end },
			{ "swing", function(i)
				i.swinging = true
			end },
			{ "swing ends", function() end },
			{ "out of stamina", function(i)
				i.stamina = 0
			end },
			{ "heaviest weapon", function(i)
				i.weight = 3
			end },
			{ "lightest weapon", function(i)
				i.weight = 0
			end },
			{ "weapon change in view", "dip" },
			{ "camera cut 40 deg down", "look" },
		}
		local pitch = 0
		local worstEvent, worstAny = 0, 0
		for _, e in events do
			local name, change = e[1], e[2]
			if change == "dip" then
				m:equip(true)
			elseif change == "look" then
				pitch = -math.rad(40) -- past the turn lag's cut limit: only the look shift sees it
			end
			local steps = {}
			for f = 1, 45 do
				local input = neutral()
				if type(change) == "function" then
					change(input)
				end
				local cf = m:step(dt, CFrame.Angles(pitch, 0, 0), input)
				steps[f] = dist(cf, last)
				last = cf
			end
			-- the change itself: a small step, or one that only grows after
			-- (it starts from rest); a landing is a kick by design
			worstEvent = math.max(worstEvent, steps[1])
			if name ~= "land" then
				expect.truthy(steps[1] <= 0.012 or steps[1] <= steps[2], `{name}: step at the change {steps[1]}, then {steps[2]}`)
			end
			local most = 0
			for _, d in steps do
				most = math.max(most, d)
			end
			-- (the dip swings the whole arm: the blade tip, ~3.7 studs out, moves fastest)
			expect.atMost(most, if change == "dip" then 0.15 else 0.06, name .. ": largest frame step (studs)")
			worstAny = math.max(worstAny, if change == "dip" then 0 else most)
		end
		info(string.format("no pops: worst frame step at a change %.4f, anywhere but the dip %.4f studs (60 fps)", worstEvent, worstAny))
	end)

	-- Bounded -------------------------------------------------------------------------

	test("bounded over a long random run; blade near the sweep in release", function()
		local rng = Random.new(7)
		local m = VF.motion()
		local dt = 1 / 60
		local yaw, pitch = 0, 0
		local yawRate, pitchRate = 0, 0
		local input = neutral()
		local segment = 0
		local swingFor = 0
		local worstPos, worstAng, worstTip = 0, 0, 0
		-- release poses of every weapon: grip and blade tip, eye space
		local poses = {}
		for _, w in WEAPONS do
			local W = P.forWeapon(w)
			for _, a in { "Right", "Left", "Overhead", "Under", "Stab" } do
				local c = W.Actions[a]
				for _, u in { 0.1, 0.5, 0.9 } do
					table.insert(poses, { S.poseAt(a, c.windup + c.release * u, w), W.Blade.Tip })
				end
			end
		end
		for frame = 1, 60 * 240 do
			segment -= dt
			if segment <= 0 then
				segment = rng:NextNumber(0.15, 0.8)
				local fresh = neutral()
				local speed = rng:NextNumber(0, 20)
				local dir = rng:NextNumber(0, 2 * math.pi)
				fresh.velocity = Vector3.new(math.cos(dir) * speed, rng:NextNumber(-3, 3), math.sin(dir) * speed)
				fresh.speed = speed
				fresh.grounded = rng:NextNumber() > 0.25
				fresh.fall = if fresh.grounded then 0 else rng:NextNumber(-50, 60)
				fresh.swinging = rng:NextNumber() > 0.5
				fresh.stamina = rng:NextNumber()
				fresh.weight = rng:NextNumber(0.4, 2)
				input = fresh
				local cap = if fresh.swinging then 1 else 3
				yawRate = rng:NextNumber(-6, 6) * cap / 3
				pitchRate = rng:NextNumber(-3, 3) * cap / 3
			end
			-- swings hold the turn cap (Config.TurnCap: 190 / 134 deg/s)
			local yr = if input.swinging then math.clamp(yawRate, -math.rad(190), math.rad(190)) else yawRate
			local pr = if input.swinging then math.clamp(pitchRate, -math.rad(134), math.rad(134)) else pitchRate
			yaw += yr * dt
			pitch = math.clamp(pitch + pr * dt, -1.45, 1.45)
			if pitch == 1.45 or pitch == -1.45 then
				pitchRate = -pitchRate
			end
			local step = table.clone(input)
			if not input.swinging and rng:NextNumber() < 0.01 then
				step.hit = rng:NextUnitVector()
			end
			local cf = m:step(dt, CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0), step)
			worstPos = math.max(worstPos, dist(cf, CFrame.identity))
			worstAng = math.max(worstAng, angleOf(cf))
			swingFor = if input.swinging then swingFor + dt else 0
			-- a release starts a windup (>= 0.44 s) after the swing does
			if swingFor >= 0.44 then
				for _, pose in poses do
					local tip = Vector3.new(0, 0, -pose[2])
					local d = ((cf * pose[1]) * tip - pose[1] * tip).Magnitude
					worstTip = math.max(worstTip, d)
				end
			end
		end
		info(string.format(
			"random run: worst %.3f studs, %.2f deg; drawn vs swept tip in release %.3f studs",
			worstPos,
			math.deg(worstAng),
			worstTip
		))
		expect.atMost(worstPos, 0.5, "largest offset at the probes (studs)")
		expect.atMost(worstAng, math.rad(12), "largest turn (rad)")
		expect.atMost(worstTip, 0.16, "drawn tip vs the swept tip in release (studs)")
	end)

	-- The draw ------------------------------------------------------------------------

	test("a draw starts out of view low and settles", function()
		local tanV = math.tan(math.rad(85) / 2) -- PlayerOptions.ViewmodelFov
		local tanH = tanV * 16 / 9
		local function inView(p: Vector3): boolean
			if p.Z > -0.1 then
				return false
			end
			return math.abs(p.X) / -p.Z < tanH and math.abs(p.Y) / -p.Z < tanV
		end
		for _, w in WEAPONS do
			local W = P.forWeapon(w)
			local idle = S.idleOf(w)
			-- back in sight after being hidden: the first frame drawn
			local m = VF.motion()
			local ref = VF.motion()
			local hidden = neutral()
			hidden.hidden = true
			m:step(1 / 60, CFrame.identity, hidden)
			ref:step(1 / 60, CFrame.identity, neutral())
			local first = m:step(1 / 60, CFrame.identity, neutral())
			ref:step(1 / 60, CFrame.identity, neutral())
			local shown = first * idle
			for k = 0, 20 do
				local p = shown * Vector3.new(0, 0, -W.Blade.Tip * k / 20)
				expect.truthy(not inView(p), `{w}: blade point {k}/20 out of view at the first frame ({p})`)
			end
			-- up and settled: like a motion that never drew
			local cf, rc
			local settledAt
			for f = 1, 60 do
				cf = m:step(1 / 60, CFrame.identity, neutral())
				rc = ref:step(1 / 60, CFrame.identity, neutral())
				if not settledAt and dist(cf, rc) < 0.03 then
					settledAt = (f + 1) / 60
				end
			end
			expect.atMost(dist(cf, rc), 0.005, `{w}: settled after 1 s`)
			expect.truthy(settledAt and settledAt <= 0.45, `{w}: in place by 0.45 s ({settledAt})`)
			if w == "Longsword" then
				info(string.format("draw: within 0.03 studs of rest after %.2f s", settledAt))
			end
		end
		-- equip() called directly does the same
		local m = VF.motion()
		m:equip()
		expect.near(m.lift, 1, "lift at the start")
	end)

	-- Weight --------------------------------------------------------------------------

	test("weapon weight: heavier trails further and settles slower", function()
		local base = P
		local got = {}
		for _, w in WEAPONS do
			got[w] = VF.weaponWeight(P.forWeapon(w), base)
			expect.atLeast(got[w], T.WeightMin, w .. " weight")
			expect.atMost(got[w], T.WeightMax, w .. " weight")
		end
		expect.near(got.Longsword, 1, "longsword is 1", 1e-9)
		expect.truthy(got.Greatsword > 1.05 and got.Battleaxe > 1.05, "greatsword and battleaxe heavier")
		expect.truthy(got.Messer < 0.95, "messer lighter")
		expect.near(VF.weaponWeight(nil, base), 1, "no parameters: 1", 1e-9)
		expect.near(VF.weaponWeight({ Actions = {} }, base), 1, "partial parameters: 1", 1e-9)
		info(string.format(
			"weights: Greatsword %.2f, Battleaxe %.2f, Messer %.2f",
			got.Greatsword,
			got.Battleaxe,
			got.Messer
		))
		-- turning at a steady rate, then stopping
		local function trial(weight)
			local m = VF.motion()
			local peak, settle = 0, nil
			with(STILL, function()
				for f = 1, 120 do
					local input = neutral()
					input.weight = weight
					local cf = m:step(1 / 60, CFrame.Angles(0, math.min(f, 30) * 0.03, 0), input)
					local d = dist(cf, CFrame.identity)
					if f <= 30 then
						peak = math.max(peak, d)
					elseif not settle and d < 0.002 then
						settle = (f - 30) / 60
					end
				end
			end)
			return peak, settle or math.huge
		end
		local lightPeak, lightSettle = trial(0.7)
		local heavyPeak, heavySettle = trial(1.4)
		expect.truthy(heavyPeak > lightPeak * 1.2, `heavy trails further ({heavyPeak} vs {lightPeak})`)
		expect.truthy(heavySettle > lightSettle, `heavy settles slower ({heavySettle} vs {lightSettle})`)
	end)

	-- Each effect does what it says ------------------------------------------------------

	test("lean, float, look and breath go the right way", function()
		with(STILL, function()
			local function after(seconds, input, eye)
				local m = VF.motion()
				local cf
				for _ = 1, math.floor(seconds * 60) do
					cf = m:step(1 / 60, eye or CFrame.identity, input)
				end
				return cf, m
			end
			local hands = T.Pivot
			-- strafing right: the weapon slides left and rolls (tip trails left)
			local i = neutral()
			i.velocity, i.speed = Vector3.new(16, 0, 0), 16
			i.grounded = true
			local cf = after(1.5, i)
			local tip = cf * PROBES[2] - PROBES[2]
			expect.truthy(tip.X < -0.01, `strafe right: tip trails left ({tip})`)
			-- moving forward: pulled back toward the eye
			i = neutral()
			i.velocity, i.speed = Vector3.new(0, 0, -16), 16
			cf = after(1.5, i)
			expect.truthy((cf * hands - hands).Z > 0.01, "forward: hands pulled back")
			-- rising: hands float up; falling: they sink
			i = neutral()
			i.grounded, i.fall = false, -30
			cf = after(0.6, i)
			expect.truthy((cf * hands - hands).Y > 0.02, "rising: up")
			i.fall = 40
			cf = after(0.6, i)
			expect.truthy((cf * hands - hands).Y < -0.02, "falling: down")
			-- looking far down: toward the centre (left, up)
			cf = after(1, neutral(), CFrame.Angles(-math.rad(80), 0, 0))
			local at = cf * hands - hands
			expect.truthy(at.X < -0.02 and at.Y > 0.01, `look down: toward the centre ({at})`)
			-- swinging turns all that down
			i = neutral()
			i.velocity, i.speed, i.swinging = Vector3.new(16, 0, 0), 16, true
			local swingCf = after(1.5, i)
			local swingTip = swingCf * PROBES[2] - PROBES[2]
			expect.truthy(math.abs(swingTip.X) < math.abs(tip.X) * 0.6, "lean turned down in a swing")
		end)
		-- out of stamina: deeper, quicker breaths
		with({ IdleDrift = Vector3.zero, IdleRoll = 0, IdlePitch = 0 }, function()
			local function breathing(stamina)
				local m = VF.motion()
				local i = neutral()
				i.stamina = stamina
				local peak, crossings, lastY = 0, 0, 0
				for f = 1, 60 * 12 do
					local y = (m:step(1 / 60, CFrame.identity, i) * T.Pivot - T.Pivot).Y
					if f > 60 * 4 then
						peak = math.max(peak, math.abs(y))
						if (y > 0) ~= (lastY > 0) then
							crossings += 1
						end
					end
					lastY = y
				end
				return peak, crossings
			end
			local p1, c1 = breathing(1)
			local p0, c0 = breathing(0)
			expect.near(p1, T.Breath, "rested depth", 0.0015)
			expect.near(p0, T.Breath * T.TiredDepth, "out of breath depth", 0.003)
			expect.truthy(c0 >= c1 * 1.8, `quicker when out of breath ({c0} vs {c1} crossings)`)
		end)
	end)

	local report = table.concat(lines, "\n") .. string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests

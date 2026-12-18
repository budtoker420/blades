--!nonstrict
-- Unit tests for ReplicatedStorage.Blades.BotBrain (pure duel decisions).
-- Runs in Edit mode; requires fresh clones of Config, CombatRules, BotBrain,
-- SwingMath and Weapons so an edited module is always the one tested.
--   local T = require(game.ServerStorage.BladesTests.BotBrain:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- Random choices are driven by a scripted stand-in for Random, so every case
-- is deterministic.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_BotBrainTest"
	for _, name in { "Config", "CombatRules", "BotBrain", "SwingMath", "Weapons" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local ok, mods = pcall(function()
		return {
			P = require(holder.Config),
			R = require(holder.CombatRules),
			B = require(holder.BotBrain),
			SM = require(holder.SwingMath),
			W = require(holder.Weapons),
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
function expect.falsy(v, what)
	if v then
		error((what or "value") .. ": expected falsy, got " .. fmt(v), 2)
	end
end

-- A stand-in for Random that returns scripted values (then repeats the last).
local function scripted(numbers, integers)
	local i, j = 0, 0
	return {
		NextNumber = function()
			i += 1
			return numbers[math.min(i, #numbers)] or 0.5
		end,
		NextInteger = function(_, lo, hi)
			j += 1
			local v = integers and integers[math.min(j, #integers)] or lo
			return math.clamp(v, lo, hi)
		end,
	}
end

function Tests.run()
	local mods = load()
	local P, R, B = mods.P, mods.R, mods.B
	local SM, W = mods.SM, mods.W
	local lines, passed, failed = {}, 0, 0

	-- a test may return a note (what it measured), shown on its PASS line
	local function test(name, fn)
		local ok, err = pcall(fn)
		if ok then
			passed += 1
			table.insert(lines, "[PASS] " .. name .. (if typeof(err) == "string" then " | " .. err else ""))
		else
			failed += 1
			table.insert(lines, "[FAIL] " .. name .. " | " .. tostring(err))
		end
	end

	-- traits with every chance spelled out, so a case controls each roll
	local function traits(over)
		local t = B.personality(1)
		for k, v in over or {} do
			t[k] = v
		end
		return t
	end

	-- Personality -------------------------------------------------------------------

	-- The same seed always describes the same fighter.
	test("personality is deterministic per seed", function()
		local a, b = B.personality(42), B.personality(42)
		for k, v in a do
			expect.eq(b[k], v, k)
		end
	end)

	-- Different names give different fighters (no mirror matches).
	test("different names give different personalities", function()
		local a = B.personality(B.seedOf("Dummy2"))
		local b = B.personality(B.seedOf("Dummy3"))
		local differ = 0
		for k, v in a do
			if b[k] ~= v then
				differ += 1
			end
		end
		expect.truthy(differ >= 10, "traits that differ (" .. differ .. ")")
	end)

	-- Every trait stays in a range that makes a beatable but competent fighter.
	test("personality traits stay within sane bounds over many seeds", function()
		for seed = 1, 200 do
			local t = B.personality(seed)
			expect.truthy(t.reaction >= 0.1 and t.reaction <= 0.35, "reaction")
			expect.truthy(t.parrySkill > 0.3 and t.parrySkill < 0.9, "parrySkill (never perfect)")
			expect.truthy(t.chamberSkill + t.parrySkill < 1, "some attacks always go undefended")
			expect.truthy(t.feint + t.morph + t.combo < 1, "follow-up chances")
			expect.truthy(t.range > 3 and t.range < 5.5, "range inside blade reach")
			expect.truthy(t.lowStamina < t.recoverTo, "stamina hysteresis")
			expect.truthy(t.lowStamina > P.Stamina.FeintCost, "backs off before stamina is gone")
			expect.truthy(t.circleDir == 1 or t.circleDir == -1, "circleDir")
			expect.truthy(table.find(B.Strikes, t.favourite) ~= nil, "favourite is a strike")
		end
	end)

	-- A round's mood stays a sane fighter even at the extremes of the nudge.
	test("vary keeps the personality guarantees", function()
		for seed = 1, 50 do
			local base = B.personality(seed)
			for _, roll in { 0, 1 } do
				local t = B.vary(base, scripted({ roll }), 0.3)
				expect.truthy(t.parrySkill <= 0.85, "parry never perfect")
				expect.truthy(t.parrySkill + t.chamberSkill < 1, "some attacks go undefended")
				expect.truthy(t.feint + t.morph + t.combo < 1, "follow-up chances")
				expect.eq(t.range, base.range, "range is not varied")
				expect.eq(t.favourite, base.favourite, "favourite is kept")
			end
		end
	end)

	-- The nudge is relative and bounded by amount; the base is left alone.
	test("vary nudges by at most amount and does not touch the base", function()
		local base = B.personality(3)
		local before = base.tempo
		local up = B.vary(base, scripted({ 1 }), 0.2)
		local none = B.vary(base, scripted({ 0.5 }), 0.2)
		expect.near(up.tempo, before * 1.2, "tempo +20%")
		expect.near(none.tempo, before, "no nudge at the middle roll")
		expect.eq(base.tempo, before, "base unchanged")
	end)

	-- Turning -----------------------------------------------------------------------

	-- yawToward uses the server's yaw convention (CFrame.Angles(0, yaw, 0) looks at the target).
	test("yawToward matches CFrame.Angles yaw", function()
		local from, to = Vector3.new(1, 0, 2), Vector3.new(4, 5, -2)
		local look = CFrame.Angles(0, B.yawToward(from, to), 0).LookVector
		local want = ((to - from) * Vector3.new(1, 0, 1)).Unit
		expect.near(look:Dot(want), 1, "look along the target", 1e-6)
	end)

	-- A turn never exceeds rate * dt.
	test("turnStep limits the turn to rate * dt", function()
		local yaw = B.turnStep(0, math.rad(90), 100, 0.1)
		expect.near(math.deg(yaw), 10, "turned degrees", 1e-6)
	end)

	-- A small enough turn lands exactly on the target.
	test("turnStep reaches a close target", function()
		expect.near(B.turnStep(0.1, 0.12, 300, 0.1), 0.12, "yaw")
	end)

	-- Turning goes the short way round across +-180 degrees.
	test("turnStep takes the short way across the wrap", function()
		local yaw = B.turnStep(math.rad(170), math.rad(-170), 100, 0.05)
		expect.near(math.deg(yaw), 175, "short way", 1e-6)
	end)

	-- While attacking the bot obeys the same cap as a player's camera.
	test("turnRate is capped by the attack turn cap", function()
		expect.eq(B.turnRate(330, { X = 254, Y = 178 }), 254, "capped")
		expect.eq(B.turnRate(200, { X = 254, Y = 178 }), 200, "own rate is lower")
		expect.eq(B.turnRate(330, nil), 330, "no cap")
	end)

	-- The cap is the CombatRules one: a bot in its strike windup turns at most TurnCap.Strike.Windup.X.
	test("bot strike windup turn obeys Config.TurnCap", function()
		local s = R.new(0, P)
		R.input(s, "Right", 0, 1, P)
		local rate = B.turnRate(1000, R.turnCap(s, 0.1, P))
		local yaw = B.turnStep(0, math.pi, rate, 0.1)
		expect.near(math.abs(math.deg(yaw)), P.TurnCap.Strike.Windup.X * 0.1, "degrees in 0.1 s", 1e-6)
	end)

	-- Stamina ---------------------------------------------------------------------------

	-- Below lowStamina the bot backs off and keeps away until recoverTo.
	test("regenMode has hysteresis between lowStamina and recoverTo", function()
		local t = traits({ lowStamina = 30, recoverTo = 70 })
		expect.falsy(B.regenMode(false, 50, t), "fresh at 50")
		expect.truthy(B.regenMode(false, 29, t), "tired below 30")
		expect.truthy(B.regenMode(true, 50, t), "still tired at 50")
		expect.falsy(B.regenMode(true, 70, t), "rested at 70")
	end)

	-- Movement --------------------------------------------------------------------------

	local center = Vector3.new(0, 0, 0)
	local function ctx(over)
		local c = {
			pos = Vector3.new(0, 0, 0),
			opp = Vector3.new(0, 0, -10),
			center = center,
			radius = 12,
			range = 4.5,
			speed = 7,
			circle = 0,
			phase = "Idle",
		}
		for k, v in over or {} do
			c[k] = v
		end
		return c
	end

	-- Far away: walk straight at the opponent at full speed.
	test("steer approaches a distant opponent at full speed", function()
		local v = B.steer(ctx())
		expect.near(v.Magnitude, 7, "speed", 1e-4)
		expect.near(v.Unit:Dot(Vector3.new(0, 0, -1)), 1, "toward", 1e-4)
	end)

	-- Too close: back off.
	test("steer backs off when closer than range", function()
		local v = B.steer(ctx({ opp = Vector3.new(0, 0, -2.5) }))
		expect.truthy(v:Dot(Vector3.new(0, 0, -1)) < 0, "moving away")
	end)

	-- At range with no circling: stand.
	test("steer holds still at range", function()
		local v = B.steer(ctx({ opp = Vector3.new(0, 0, -4.5) }))
		expect.near(v.Magnitude, 0, "speed", 1e-6)
	end)

	-- At range with circling: move sideways only.
	test("steer circles sideways at range", function()
		local v = B.steer(ctx({ opp = Vector3.new(0, 0, -4.5), circle = 1.5 }))
		expect.near(v.Magnitude, 1.5, "speed", 1e-4)
		expect.near(v:Dot(Vector3.new(0, 0, -1)), 0, "no radial part", 1e-4)
	end)

	-- Attacking slows the feet.
	test("steer slows down during an attack", function()
		local idle = B.steer(ctx()).Magnitude
		local winding = B.steer(ctx({ phase = "Windup" })).Magnitude
		expect.truthy(winding < idle * 0.6, "windup speed " .. winding)
	end)

	-- Near the arena edge the steer pulls back in.
	test("steer pulls back toward the centre near the edge", function()
		-- at the edge, opponent further out: the edge pull must win
		local v = B.steer(ctx({ pos = Vector3.new(11.5, 0, 0), opp = Vector3.new(20, 0, 0) }))
		expect.truthy(v.X < 0.5, "outward speed " .. v.X)
	end)

	-- A step never leaves the arena.
	test("stepPosition stays inside the arena", function()
		local p = B.stepPosition(Vector3.new(11.9, 5, 0), Vector3.new(10, 0, 0), 0.1, center, 12, {}, 2.6)
		expect.truthy(((p - center) * Vector3.new(1, 0, 1)).Magnitude <= 12 + 1e-4, "inside")
		expect.eq(p.Y, 5, "height kept for the caller")
	end)

	-- A step never brings two fighters closer than minSep.
	test("stepPosition keeps the separation", function()
		local o = Vector3.new(0, 3, -3)
		local p = B.stepPosition(Vector3.new(0, 3, 0), Vector3.new(0, 0, -20), 0.1, center, 12, { o }, 2.6)
		expect.truthy(((p - o) * Vector3.new(1, 0, 1)).Magnitude >= 2.6 - 1e-4, "separation")
	end)

	-- Already too close (a teleport): moving away is allowed, closer is not.
	test("stepPosition lets an overlapping fighter move apart", function()
		local o = Vector3.new(0, 0, -1)
		local start = Vector3.new(0, 0, 0)
		local p = B.stepPosition(start, Vector3.new(0, 0, 5), 0.1, center, 12, { o }, 2.6)
		expect.truthy(((p - o) * Vector3.new(1, 0, 1)).Magnitude > 1, "not closer")
	end)

	-- Start spots face each other StartGap apart around the midpoint.
	test("startSpots are gap apart and centred", function()
		local mid, a, b = B.startSpots(Vector3.new(0, 0, -12), Vector3.new(0, 0, -16), 9)
		expect.near((mid - Vector3.new(0, 0, -14)).Magnitude, 0, "midpoint")
		expect.near((a - b).Magnitude, 9, "gap")
		expect.near(((a + b) / 2 - mid).Magnitude, 0, "centred")
	end)

	-- Team battle ------------------------------------------------------------------------

	local function cand(key, x, z, attackers, threat)
		return { key = key, pos = Vector3.new(x, 0, z), attackers = attackers or 0, threat = threat or false }
	end

	-- Teammates already on the nearest enemy push the bot onto another one.
	test("pickTarget spreads the team over crowded targets", function()
		local origin = Vector3.zero
		expect.eq(B.pickTarget(origin, nil, { cand("A", 10, 0, 0), cand("B", 14, 0, 0) }), "A", "no crowd")
		-- A: 10 + 2 x 5 = 20, B: 14
		expect.eq(B.pickTarget(origin, nil, { cand("A", 10, 0, 2), cand("B", 14, 0, 0) }), "B", "crowded")
		-- one teammate: A 15 against B 14
		expect.eq(B.pickTarget(origin, nil, { cand("A", 10, 0, 1), cand("B", 14, 0, 0) }), "B", "one on A")
		expect.eq(B.pickTarget(origin, nil, { cand("A", 10, 0, 1), cand("B", 16, 0, 0) }), "A", "B too far")
	end)

	-- The current target is kept against a slightly nearer one, not against a much nearer one.
	test("pickTarget sticks within TargetStick and yields beyond it", function()
		local origin = Vector3.zero
		local stick = B.TargetStick
		-- current at 14 (cost 14 - 6 = 8) against a fresh one at 10
		expect.eq(B.pickTarget(origin, "B", { cand("A", 10, 0), cand("B", 14, 0) }), "B", "holds")
		-- fresh one more than TargetStick nearer
		expect.eq(B.pickTarget(origin, "B", { cand("A", 14 - stick - 1, 0), cand("B", 14, 0) }), "A", "yields")
		-- a current target that is no longer a candidate is simply not chosen
		expect.eq(B.pickTarget(origin, "C", { cand("A", 10, 0), cand("B", 14, 0) }), "A", "gone")
	end)

	-- An enemy swinging at the bot draws it round, even from beyond sight.
	test("pickTarget turns to a threat", function()
		local origin = Vector3.zero
		-- B: 16 - 8 = 8 against A: 10
		expect.eq(B.pickTarget(origin, nil, { cand("A", 10, 0), cand("B", 0, 16, 0, true) }), "B", "threat")
		expect.eq(B.pickTarget(origin, nil, { cand("A", 10, 0), cand("B", 0, 19, 0, true) }), "A", "far threat")
		-- the threat bonus and stickiness stack against crowding
		-- B: 18 + 5 - 6 - 8 = 9 against A: 10
		expect.eq(B.pickTarget(origin, "B", { cand("A", 10, 0), cand("B", 0, 18, 1, true) }), "B", "stacked")
		local beyond = B.TargetSight + 10
		expect.eq(B.pickTarget(origin, nil, { cand("B", beyond, 0, 0, true) }), "B", "threat beyond sight")
	end)

	-- Candidates beyond TargetSight are not seen; height does not count.
	test("pickTarget ignores candidates beyond sight", function()
		local origin = Vector3.zero
		local sight = B.TargetSight
		expect.eq(B.pickTarget(origin, nil, { cand("A", sight + 1, 0) }), nil, "beyond")
		expect.eq(B.pickTarget(origin, "A", { cand("A", sight + 1, 0) }), nil, "beyond, current")
		expect.eq(B.pickTarget(origin, nil, { cand("A", sight, 0) }), "A", "at the limit")
		local high = { key = "H", pos = Vector3.new(sight - 1, 50, 0), attackers = 0, threat = false }
		expect.eq(B.pickTarget(origin, nil, { high }), "H", "flat distance")
		expect.eq(B.pickTarget(origin, nil, { cand("A", sight + 5, 0), cand("B", 30, 0, 5) }), "B", "far one skipped")
	end)

	-- Equal costs go to the nearer candidate, whatever the list order.
	test("pickTarget breaks ties toward the nearer", function()
		local origin = Vector3.zero
		-- A: 10 + 5 = 15, B: 15
		expect.eq(B.pickTarget(origin, nil, { cand("A", 10, 0, 1), cand("B", 15, 0) }), "A", "A first")
		expect.eq(B.pickTarget(origin, nil, { cand("B", 15, 0), cand("A", 10, 0, 1) }), "A", "B first")
	end)

	test("pickTarget of no candidates is nil", function()
		expect.eq(B.pickTarget(Vector3.zero, nil, {}), nil, "empty")
		expect.eq(B.pickTarget(Vector3.zero, "A", {}), nil, "empty with a current")
	end)

	-- A team's line: centred, evenly spaced, across the facing, left to right.
	test("lineSpots are centred, spaced and across the facing", function()
		local center = Vector3.new(10, 3, -20)
		local facing = Vector3.new(0, 5, -1) -- the Y part is ignored
		local spots = B.lineSpots(center, facing, 4, 5)
		expect.eq(#spots, 4, "count")
		local sum = Vector3.zero
		for i, s in spots do
			sum += s
			expect.near(s.Y, 3, "height " .. i)
			expect.near((s - center):Dot(Vector3.new(0, 0, -1)), 0, "perpendicular " .. i)
			if i > 1 then
				expect.near((s - spots[i - 1]).Magnitude, 5, "spacing " .. i)
				-- facing -Z, right is +X
				expect.truthy(s.X > spots[i - 1].X, "left to right " .. i)
			end
		end
		expect.near((sum / 4 - center).Magnitude, 0, "centred")
		local odd = B.lineSpots(center, facing, 3, 5)
		expect.near((odd[2] - center).Magnitude, 0, "odd count: middle spot on the centre")
		expect.near((odd[3] - odd[1]).Magnitude, 10, "odd count: ends")
	end)

	test("lineSpots order follows the facing; zero facing means -Z", function()
		local center = Vector3.new(0, 1, 0)
		-- facing +X, the right hand is +Z
		local east = B.lineSpots(center, Vector3.new(2, 0, 0), 2, 4)
		expect.near((east[1] - Vector3.new(0, 1, -2)).Magnitude, 0, "east left")
		expect.near((east[2] - Vector3.new(0, 1, 2)).Magnitude, 0, "east right")
		-- facing +Z, the right hand is -X
		local south = B.lineSpots(center, Vector3.new(0, 0, 3), 2, 4)
		expect.truthy(south[1].X > south[2].X, "south runs toward -X")
		local zero = B.lineSpots(center, Vector3.zero, 2, 4)
		local north = B.lineSpots(center, Vector3.new(0, 0, -1), 2, 4)
		for i = 1, 2 do
			expect.near((zero[i] - north[i]).Magnitude, 0, "zero facing " .. i)
		end
		expect.near((B.lineSpots(center, Vector3.zero, 1, 4)[1] - center).Magnitude, 0, "one spot")
		expect.eq(#B.lineSpots(center, Vector3.zero, 0, 4), 0, "none")
		expect.eq(#B.lineSpots(center, Vector3.zero, -2, 4), 0, "negative")
	end)

	-- Team helpers -----------------------------------------------------------------------

	local function flatGap(a, b)
		return ((a - b) * Vector3.new(1, 0, 1)).Magnitude
	end
	-- the point `r` from `o` at bearing `deg` from +X (bearingOffset's sense)
	local function at(deg, r, o)
		return (o or Vector3.zero) + CFrame.Angles(0, math.rad(deg), 0) * Vector3.new(r, 0, 0)
	end
	-- steer's sideways direction for a bot at pos facing opp
	local function sideOf(pos, opp)
		local dir = ((opp - pos) * Vector3.new(1, 0, 1)).Unit
		return Vector3.new(-dir.Z, 0, dir.X)
	end

	-- The line walks on at its pace, waits for its slowest, never steps back.
	test("advanceFront walks on, holds at the slowest + slack, never goes back", function()
		expect.near(B.advanceFront(4, {}, 0.5, 2, 2.5), 5, "no members: just walks")
		expect.near(B.advanceFront(4, { 10, 12 }, 0.5, 2, 2.5), 5, "members ahead: walks")
		-- slowest at 3.5 holds it at 6
		expect.near(B.advanceFront(5.5, { 3.5, 9 }, 1, 2, 2.5), 6, "held at slowest + slack")
		expect.near(B.advanceFront(6, { 3.5, 9 }, 1, 2, 2.5), 6, "stays held")
		expect.near(B.advanceFront(10, { 1 }, 1, 2, 2.5), 10, "never back")
		expect.near(B.advanceFront(4, { 10 }, 0, 2, 2.5), 4, "no time")
		-- stepped: it never passes slowest + slack while the slowest crawls
		local front = 0
		for i = 1, 100 do
			local slowest = i * 0.01
			front = B.advanceFront(front, { slowest, 50 }, 0.05, 3, 2)
			expect.truthy(front <= slowest + 2 + 1e-9, "ahead of slowest " .. i)
		end
		expect.near(front, 1 + 2, "rides at slowest + slack")
	end)

	-- Proportional to the way left, capped at speed, still when there.
	test("seek caps, slows near the goal and stops there", function()
		local far = B.seek(Vector3.zero, Vector3.new(20, 7, 0), 6)
		expect.near(far.Magnitude, 6, "capped")
		expect.near(far.X, 6, "toward the goal")
		expect.eq(far.Y, 0, "flat")
		local near = B.seek(Vector3.zero, Vector3.new(0, 0, -1), 6)
		expect.near(near.Magnitude, B.RangeGain, "gain x 1 stud")
		expect.near(near.Z, -B.RangeGain, "direction")
		expect.eq(B.seek(Vector3.zero, Vector3.new(B.RangeSlack * 0.9, 0, 0), 6), Vector3.zero, "within slack")
		expect.eq(B.seek(Vector3.new(1, 2, 3), Vector3.new(1, 9, 3), 6), Vector3.zero, "same spot, other height")
		-- stepped toward it, it arrives and stops
		local p = Vector3.new(10, 0, -4)
		for _ = 1, 200 do
			p += B.seek(p, Vector3.zero, 5) * 0.05
		end
		expect.truthy(flatGap(p, Vector3.zero) <= B.RangeSlack + 1e-6, "arrived")
	end)

	-- Counterclockwise from above is positive; matches CFrame.Angles and steer's side.
	test("bearingOffset sign, wrap and zero input", function()
		local x = Vector3.new(1, 0, 0)
		expect.near(B.bearingOffset(x, Vector3.new(0, 0, -1)), 90, "+X to -Z")
		expect.near(B.bearingOffset(x, Vector3.new(0, 0, 1)), -90, "+X to +Z")
		expect.near(B.bearingOffset(x, Vector3.new(-1, 0, 0)), 180, "behind is +180")
		expect.near(B.bearingOffset(x, Vector3.new(-1, 0, 1e-9)), -180, "just past behind", 1e-4)
		expect.near(B.bearingOffset(x, Vector3.new(3, 9, 0)), 0, "height ignored")
		expect.eq(B.bearingOffset(Vector3.zero, x), 0, "zero ref")
		expect.eq(B.bearingOffset(x, Vector3.new(0, 5, 0)), 0, "straight up is zero length")
		local rng = Random.new(3)
		for i = 1, 50 do
			local ref = Vector3.new(rng:NextNumber(-1, 1), 0, rng:NextNumber(-1, 1))
			local deg = rng:NextNumber(-179, 179)
			local v = CFrame.Angles(0, math.rad(deg), 0) * ref
			expect.near(B.bearingOffset(ref, v), deg, "CFrame yaw " .. i, 1e-4)
			expect.near(B.bearingOffset(v, ref), -deg, "antisymmetric " .. i, 1e-4)
		end
		-- a positive circle (steer) raises the bearing as seen from the opponent
		local opp = Vector3.new(2, 0, -3)
		local pos = at(30, 5, opp)
		local moved = pos + sideOf(pos, opp) * 0.01
		expect.truthy(B.bearingOffset(x, moved - opp) > B.bearingOffset(x, pos - opp), "circle sign")
	end)

	test("slotAngles are centred, ascending, symmetric and fit round", function()
		local function same(list, want, what)
			expect.eq(#list, #want, what .. " count")
			for i, w in want do
				expect.near(list[i], w, what .. " " .. i)
			end
		end
		same(B.slotAngles(1, 110), { 0 }, "one")
		same(B.slotAngles(2, 110), { -55, 55 }, "two")
		same(B.slotAngles(3, 110), { -110, 0, 110 }, "three")
		same(B.slotAngles(4, 110), { -135, -45, 45, 135 }, "four clamped to 90")
		expect.eq(#B.slotAngles(0, 110), 0, "none")
		expect.eq(#B.slotAngles(-3, 110), 0, "negative")
		for n = 1, 9 do
			local a = B.slotAngles(n, 110)
			local sum = 0
			for i, v in a do
				sum += v
				expect.near(v, -a[n + 1 - i], "symmetric " .. n)
				expect.truthy(v >= -180 and v <= 180, "within +-180 " .. n)
				if i > 1 then
					expect.truthy(v > a[i - 1], "ascending " .. n)
				end
			end
			expect.near(sum, 0, "centred " .. n)
		end
	end)

	-- The nearest get slots in the order they stand; the far one waits.
	test("assignSlots: nearest get slots in bearing order, the rest are reserves", function()
		local opp = Vector3.new(4, 0, 4)
		local x = Vector3.new(1, 0, 0)
		local pos = { at(40, 6, opp), at(-30, 5, opp), at(0, 9, opp), at(10, 5.5, opp) }
		local s = B.assignSlots(opp, x, pos, 110, 3)
		expect.near(s[1], 110, "highest bearing, highest slot")
		expect.near(s[2], -110, "lowest bearing, lowest slot")
		expect.eq(s[3], nil, "farthest is a reserve")
		expect.near(s[4], 0, "middle")
		local two = B.assignSlots(opp, x, pos, 110, 2)
		expect.eq(two[1], nil, "max 2: the third nearest waits")
		expect.near(two[2], -55, "max 2: lower")
		expect.near(two[4], 55, "max 2: upper")
		local none = B.assignSlots(opp, x, pos, 110, 0)
		for i = 1, 4 do
			expect.eq(none[i], nil, "max 0 " .. i)
		end
		expect.eq(next(B.assignSlots(opp, x, {}, 110, 2)), nil, "empty")
		local lone = B.assignSlots(opp, x, { opp }, 110, 2)
		expect.near(lone[1], 0, "one on the enemy's spot")
		local zeroRef = B.assignSlots(opp, Vector3.zero, { at(10, 5, opp), at(20, 5, opp) }, 110, 2)
		expect.truthy(zeroRef[1] and zeroRef[2], "zero ref still assigns")
		-- never crosses: slot order follows bearing order
		local rng = Random.new(11)
		for trial = 1, 40 do
			local ps = {}
			for i = 1, 5 do
				ps[i] = at(rng:NextNumber(-179, 179), rng:NextNumber(3, 8), opp)
			end
			local ref = Vector3.new(rng:NextNumber(-1, 1), 0, rng:NextNumber(-1, 1))
			local got = B.assignSlots(opp, ref, ps, 110, 3)
			local given = 0
			for i = 1, 5 do
				if got[i] then
					given += 1
					for j = 1, 5 do
						if got[j] and j ~= i then
							local bi, bj = B.bearingOffset(ref, ps[i] - opp), B.bearingOffset(ref, ps[j] - opp)
							if bi < bj then
								expect.truthy(got[i] < got[j], "order kept " .. trial)
							end
						end
					end
				else
					-- a reserve is no nearer than any slotted one
					for j = 1, 5 do
						if got[j] then
							expect.truthy(flatGap(ps[i], opp) >= flatGap(ps[j], opp) - 1e-9, "reserve farther " .. trial)
						end
					end
				end
			end
			expect.eq(given, 3, "three slotted " .. trial)
		end
	end)

	-- Walks a bot round opp by steer's circle and returns its final bearing.
	local function circleTo(startDeg, slotDeg, onStep)
		local opp, ref, r = Vector3.new(-3, 0, 6), Vector3.new(0, 0, 1), 5
		local pos = opp + CFrame.Angles(0, math.rad(startDeg), 0) * ref * r
		for _ = 1, 300 do
			local c = B.slotCircle(pos, opp, ref, slotDeg, 2.5, 6)
			pos += sideOf(pos, opp) * c * 0.05
			pos = opp + (pos - opp).Unit * r
			if onStep then
				onStep(B.bearingOffset(ref, pos - opp))
			end
		end
		return B.bearingOffset(ref, pos - opp)
	end

	test("slotCircle converges to its slot from either side", function()
		expect.near(circleTo(0, 60), 60, "from below", 2.5)
		expect.near(circleTo(120, 60), 60, "from above", 2.5)
		expect.near(circleTo(-150, 100), 100, "far round", 2.5)
		expect.near(circleTo(100, -100), -100, "past behind", 2.5)
	end)

	test("slotCircle takes the short way round", function()
		-- 170 to -170 is 20 degrees through the back, not 340 through the front
		local least = 180
		local final = circleTo(170, -170, function(b)
			least = math.min(least, math.abs(b))
		end)
		expect.near(math.abs(final), 170, "arrived", 2.5)
		expect.truthy(least > 160, "stayed round the back")
		local ref, opp = Vector3.new(1, 0, 0), Vector3.zero
		expect.truthy(B.slotCircle(at(170, 5), opp, ref, -170, 2.5, 6) > 0, "up through 180")
		expect.truthy(B.slotCircle(at(-170, 5), opp, ref, 170, 2.5, 6) < 0, "down through -180")
		expect.truthy(B.slotCircle(at(10, 5), opp, ref, -60, 2.5, 6) < 0, "down")
	end)

	test("slotCircle speed: gain x arc left, capped, zero when there", function()
		local ref, opp = Vector3.new(1, 0, 0), Vector3.zero
		expect.near(B.slotCircle(at(0, 5), opp, ref, 10, 2.5, 6), 2.5 * math.rad(10) * 5, "gain x error x distance")
		expect.near(B.slotCircle(at(0, 5), opp, ref, -10, 2.5, 6), -2.5 * math.rad(10) * 5, "negative")
		expect.near(B.slotCircle(at(0, 5), opp, ref, 90, 2.5, 6), 6, "capped")
		expect.eq(B.slotCircle(at(31, 5), opp, ref, 30, 2.5, 6), 0, "within tolerance")
		expect.eq(B.slotCircle(opp, opp, ref, 30, 2.5, 6), 0, "on the enemy's spot")
		expect.eq(B.slotCircle(at(0, 5), opp, Vector3.zero, 0, 2.5, 6), 0, "zero ref, slot 0")
	end)

	test("flankPush: nothing in front, away from one behind, harder when closer", function()
		local pos, target = Vector3.new(0, 2, 0), Vector3.new(0, 0, -5) -- facing -Z
		local function push(others)
			return B.flankPush(pos, target, others, 70, 9, 10)
		end
		expect.eq(push({}), Vector3.zero, "none")
		expect.eq(push({ Vector3.new(1, 0, -4), Vector3.new(-3, 0, -3) }), Vector3.zero, "in front")
		expect.eq(push({ Vector3.new(0, 0, 10) }), Vector3.zero, "out of range")
		local back = push({ Vector3.new(0, 0, 4) })
		expect.near(back.Z, -(1 - 4 / 9) * 10, "straight away, weighted by closeness")
		expect.near(back.X, 0, "no sideways")
		expect.eq(back.Y, 0, "flat")
		local closer = push({ Vector3.new(0, 0, 2) })
		expect.truthy(closer.Magnitude > back.Magnitude, "closer pushes harder")
		local side = push({ Vector3.new(4, 0, 0) })
		expect.truthy(side.X < 0, "away from a side one")
		expect.near(side.Magnitude, (1 - 4 / 9) * (B.FlankFloor + (1 - B.FlankFloor) * (90 - 70) / 110) * 10, "weighted by how far outside the arc")
		local edge = push({ Vector3.new(4, 0, 4 * math.tan(math.rad(-19))) }) -- 71 degrees off: just outside
		expect.truthy(edge.Magnitude >= (1 - 4 / 9) * B.FlankFloor * 10 * 0.9, "just outside the arc it still pushes (FlankFloor)")
		expect.truthy(side.Magnitude < back.Magnitude, "behind counts more than beside")
		local many = push({ Vector3.new(0, 0, 1), Vector3.new(0.5, 0, 1), Vector3.new(-0.5, 0, 1) })
		expect.near(many.Magnitude, 10, "capped at speed")
		expect.eq(B.flankPush(pos, pos, { Vector3.new(0, 0, 4) }, 70, 9, 10), Vector3.zero, "target on its spot")
		expect.eq(push({ pos }), Vector3.zero, "enemy on its spot")
	end)

	test("localOdds counts itself and allies against enemies in range", function()
		local pos = Vector3.zero
		expect.eq(B.localOdds(pos, {}, {}, 12), 1, "alone")
		local allies = { Vector3.new(5, 0, 0), Vector3.new(0, 30, 11), Vector3.new(20, 0, 0) }
		local enemies = { Vector3.new(-6, 0, 0), Vector3.new(0, 0, 8), Vector3.new(3, 0, 3), Vector3.new(0, 0, -13) }
		-- 1 + 2 allies - 3 enemies
		expect.eq(B.localOdds(pos, allies, enemies, 12), 0, "even")
		expect.eq(B.localOdds(pos, {}, enemies, 12), -2, "outnumbered")
		expect.eq(B.localOdds(pos, allies, {}, 12), 3, "numbers")
	end)

	test("retreatPush heads for the allies' middle", function()
		local pos = Vector3.new(0, 4, 0)
		expect.eq(B.retreatPush(pos, {}, 3), Vector3.zero, "no allies")
		local v = B.retreatPush(pos, { Vector3.new(10, 0, 2), Vector3.new(10, 0, -2) }, 3)
		expect.near(v.X, 3, "toward the middle at speed")
		expect.near(v.Z, 0, "middle")
		expect.eq(v.Y, 0, "flat")
		expect.eq(B.retreatPush(pos, { Vector3.new(1.5, 0, 0), Vector3.new(0.5, 9, 0) }, 3), Vector3.zero, "already there")
	end)

	test("spacingPush keeps teammates' room", function()
		local pos = Vector3.new(0, 1, 0)
		expect.eq(B.spacingPush(pos, {}, 4.5, 2), Vector3.zero, "none")
		expect.eq(B.spacingPush(pos, { Vector3.new(5, 0, 0) }, 4.5, 2), Vector3.zero, "far enough")
		local one = B.spacingPush(pos, { Vector3.new(0, 0, 3) }, 4.5, 2)
		expect.near(one.Z, -(1 - 3 / 4.5) * 2, "away, the harder the closer")
		expect.eq(one.Y, 0, "flat")
		local same = B.spacingPush(pos, { Vector3.new(0, 6, 0) }, 4.5, 2)
		expect.near(same.X, 2, "same spot pushes along +X")
		local both = B.spacingPush(pos, { Vector3.new(1, 0, 0), Vector3.new(-1, 0, 0) }, 4.5, 2)
		expect.near(both.Magnitude, 0, "squeezed evenly: balanced")
		local crowd = B.spacingPush(pos, { Vector3.new(0.5, 0, 0), Vector3.new(0.5, 0, 0.5), Vector3.new(0.5, 0, -0.5) }, 4.5, 2)
		expect.near(crowd.Magnitude, 2, "capped at speed")
		expect.truthy(crowd.X < 0, "away from the crowd")
	end)

	-- Smooth motion ----------------------------------------------------------------------

	-- Easing is frame-rate independent: ten small steps land where one big one does.
	test("accelerate is frame-rate independent", function()
		local target = Vector3.new(7, 0, 0)
		local one = B.accelerate(Vector3.zero, target, 0.1, 0.12)
		local ten = Vector3.zero
		for _ = 1, 10 do
			ten = B.accelerate(ten, target, 0.01, 0.12)
		end
		expect.near((one - ten).Magnitude, 0, "difference", 1e-6)
	end)

	-- Speed ramps up instead of stepping, and arrives within a fraction of a second.
	test("accelerate ramps toward the target speed", function()
		local target = Vector3.new(0, 0, -7)
		local v = B.accelerate(Vector3.zero, target, 1 / 60, B.MoveAccelTime)
		expect.truthy(v.Magnitude > 0 and v.Magnitude < 7 * 0.25, "first frame " .. v.Magnitude)
		for _ = 1, 60 do
			v = B.accelerate(v, target, 1 / 60, B.MoveAccelTime)
		end
		expect.near((v - target).Magnitude, 0, "after a second", 0.05)
	end)

	-- Speed ramps down too, and a stopping bot ends on an exact zero.
	test("accelerate decelerates to an exact zero", function()
		local v = Vector3.new(7, 0, 0)
		local first = B.accelerate(v, Vector3.zero, 1 / 60, B.MoveAccelTime)
		expect.truthy(first.Magnitude > 7 * 0.75, "no sudden stop " .. first.Magnitude)
		v = first
		for _ = 1, 120 do
			v = B.accelerate(v, Vector3.zero, 1 / 60, B.MoveAccelTime)
		end
		expect.truthy(v == Vector3.zero, "exact zero, got " .. tostring(v))
	end)

	-- The eased velocity is horizontal; no time constant means no easing.
	test("accelerate stays flat and tau 0 jumps to the target", function()
		local v = B.accelerate(Vector3.new(1, 5, 0), Vector3.new(3, -2, 1), 0.05, 0.12)
		expect.eq(v.Y, 0, "Y")
		local snap = B.accelerate(Vector3.zero, Vector3.new(3, 0, 1), 0.016, 0)
		expect.near((snap - Vector3.new(3, 0, 1)).Magnitude, 0, "tau 0")
		local hold = B.accelerate(Vector3.new(2, 0, 0), Vector3.new(5, 0, 0), 0, 0.12)
		expect.near(hold.X, 2, "dt 0 keeps the velocity")
	end)

	-- A Heartbeat hitch is not made up in one jump.
	test("stepDt caps a hitch at MaxStepDt", function()
		expect.near(B.stepDt(1 / 60), 1 / 60, "normal frame")
		expect.eq(B.stepDt(0.5), B.MaxStepDt, "hitch")
		expect.eq(B.stepDt(-1), 0, "negative")
		local p = B.stepPosition(Vector3.zero, Vector3.new(8, 0, 0), B.stepDt(0.5), center, 12, {}, 2.6)
		expect.truthy(p.Magnitude <= 8 * B.MaxStepDt + 1e-6, "moved " .. p.Magnitude)
	end)

	-- Turning is dt based: many small turns equal one big one.
	test("turnStep is frame-rate independent", function()
		local yaw = 0
		for _ = 1, 10 do
			yaw = B.turnStep(yaw, math.rad(120), 200, 0.01)
		end
		expect.near(yaw, B.turnStep(0, math.rad(120), 200, 0.1), "yaw", 1e-9)
	end)

	-- The reported velocity is the move made, flat, and exactly zero for none.
	test("flatVelocity reports the applied move", function()
		local v = B.flatVelocity(Vector3.new(0, 3, 0), Vector3.new(0.1, 3.4, -0.05), 0.02)
		expect.near((v - Vector3.new(5, 0, -2.5)).Magnitude, 0, "velocity", 1e-6)
		expect.eq(v.Y, 0, "Y")
		expect.truthy(B.flatVelocity(Vector3.one, Vector3.one, 1 / 60) == Vector3.zero, "no move")
		expect.truthy(B.flatVelocity(Vector3.zero, Vector3.new(1e-4, 0, 0), 1 / 60) == Vector3.zero, "crawl")
		expect.truthy(B.flatVelocity(Vector3.zero, Vector3.new(1, 0, 0), 0) == Vector3.zero, "dt 0")
	end)

	-- A step refused by the separation rule reports zero, not the steer.
	test("flatVelocity of a refused step is zero", function()
		local pos = Vector3.new(11.5, 0, 0)
		-- pinned between the arena edge and an obstacle: stepPosition refuses
		local obstacle = Vector3.new(12.5, 0, 0)
		local p = B.stepPosition(pos, Vector3.new(30, 0, 0), 0.1, center, 12, { obstacle }, 2.6)
		local v = B.flatVelocity(pos, p, 0.1)
		expect.truthy(p == pos, "refused")
		expect.truthy(v == Vector3.zero, "zero velocity")
	end)

	-- Update policy -----------------------------------------------------------------------

	local after = B.SendInterval + 1e-3
	-- A stop is written at once, even right after another update.
	test("shouldSend: a stop goes out at once", function()
		expect.truthy(B.shouldSend(Vector3.new(5, 0, 0), Vector3.zero, 0), "stop")
		expect.falsy(B.shouldSend(Vector3.zero, Vector3.zero, 10), "already stopped")
	end)

	-- Starting to move is written, but not faster than the rate limit.
	test("shouldSend: a start obeys the rate limit", function()
		expect.falsy(B.shouldSend(Vector3.zero, Vector3.new(1, 0, 0), 0.01), "too soon")
		expect.truthy(B.shouldSend(Vector3.zero, Vector3.new(0.2, 0, 0), after), "start")
	end)

	-- Small changes are not worth an update; real ones are, after the interval.
	test("shouldSend: only meaningful changes", function()
		local sent = Vector3.new(6, 0, 0)
		expect.falsy(B.shouldSend(sent, Vector3.new(6.3, 0, 0), 1), "small speed change")
		expect.truthy(B.shouldSend(sent, Vector3.new(7, 0, 0), after), "1 stud/s faster")
		expect.falsy(B.shouldSend(sent, Vector3.new(7, 0, 0), 0.02), "1 stud/s faster, too soon")
		local turned5 = CFrame.Angles(0, math.rad(5), 0):VectorToWorldSpace(sent)
		local turned15 = CFrame.Angles(0, math.rad(15), 0):VectorToWorldSpace(sent)
		expect.falsy(B.shouldSend(sent, turned5, 1), "5 degree turn")
		expect.truthy(B.shouldSend(sent, turned15, after), "15 degree turn")
	end)

	-- A simulated duel step loop writes at most ~15 updates a second and ends
	-- on an exact zero that matches the last motion.
	test("velocity updates stay under the rate limit in a simulated walk", function()
		local dt = 1 / 60
		local pos, vel, sent, sentAt, t = Vector3.zero, Vector3.zero, Vector3.zero, 0, 0
		local writes = 0
		local opp = Vector3.new(0, 0, -11)
		for frame = 1, 240 do
			t += dt
			local target = if frame <= 180
				then B.steer(ctx({ pos = pos, opp = opp, circle = 1.5 * math.sin(frame / 20) }))
				else Vector3.zero
			vel = B.accelerate(vel, target, dt, B.MoveAccelTime)
			local p = B.stepPosition(pos, vel, dt, center, 12, { opp }, 2.6)
			local moved = B.flatVelocity(pos, p, dt)
			expect.truthy(moved.Magnitude <= 7 + 1e-3, "speed " .. moved.Magnitude)
			pos = p
			if B.shouldSend(sent, moved, t - sentAt) then
				expect.truthy(moved == Vector3.zero or t - sentAt >= B.SendInterval, "rate")
				sent, sentAt = moved, t
				writes += 1
			end
		end
		expect.truthy(writes > 3, "some updates (" .. writes .. ")")
		expect.truthy(writes <= 4 * 15 + 2, "at most ~15 a second (" .. writes .. ")")
		expect.truthy(sent == Vector3.zero, "ends on zero, got " .. tostring(sent))
	end)

	-- Holding range against a moving opponent ------------------------------------------------
	-- A bot reads the opponent's footwork (trackVelocity) and steps with them
	-- (steer's follow term), so a player can neither walk out of its range
	-- nor walk it down any more easily than they could another player. A
	-- player walks Movement.WalkSpeed ahead, x Back backwards and x Strafe
	-- sideways; a bot walks WalkSpeed x moveScale x its intent's speed under
	-- the same rules (CombatRules.moveStep).

	local FRAME = 1 / 60
	local FLAT = Vector3.new(1, 0, 1)
	local M = P.Movement
	local WALK = M.WalkSpeed
	local function flatDist(a, b)
		return ((a - b) * FLAT).Magnitude
	end

	-- reads of a steady walk, one position a frame from t = 0 for `seconds`
	local function readWalk(hz, seconds, at)
		local dt = 1 / hz
		local seen, last = Vector3.zero, nil
		for k = 0, math.round(seconds * hz) do
			local pos = at(k * dt)
			seen = B.trackVelocity(seen, last, pos, dt, B.OppVelTime)
			last = pos
		end
		return seen, last
	end

	test("trackVelocity settles on a steady walk, flat", function()
		local walk = Vector3.new(WALK * M.Back, 0, -WALK * 0.3)
		local seen = readWalk(60, 1, function(t)
			return walk * t + Vector3.new(0, math.sin(t * 9), 0) -- bobbing up and down
		end)
		expect.near((seen - walk).Magnitude, 0, "read after 1 s", 0.05)
		expect.eq(seen.Y, 0, "Y")
		-- a moment after a step starts it is read only in part
		local early = readWalk(60, 0.1, function(t)
			return walk * t
		end)
		local share = early.Magnitude / walk.Magnitude
		expect.truthy(share > 0.25 and share < 0.75, string.format("share read after 0.1 s %.2f", share))
		return string.format("error after 1 s %.3f, share after 0.1 s %.2f", (seen - walk).Magnitude, share)
	end)

	test("trackVelocity: a teleport starts the read over; no last position reads zero", function()
		local walk = Vector3.new(0, 0, 12)
		local seen, last = readWalk(60, 1, function(t)
			return walk * t
		end)
		expect.truthy(seen.Magnitude > 11, "walking first")
		local jumped = B.trackVelocity(seen, last, last + Vector3.new(B.OppVelJump + 1, 0, 0), FRAME, B.OppVelTime)
		expect.truthy(jumped == Vector3.zero, "teleport reads zero, got " .. tostring(jumped))
		local fresh = B.trackVelocity(Vector3.new(5, 0, 5), nil, Vector3.new(3, 0, 3), FRAME, B.OppVelTime)
		expect.truthy(fresh == Vector3.zero, "nil last reads zero, got " .. tostring(fresh))
	end)

	-- A curving walk at strafe speed: the read at 0.5 s barely depends on the frame rate.
	test("trackVelocity is roughly frame-rate independent", function()
		local speed = WALK * M.Strafe
		local function at(t)
			return Vector3.new(3 * math.cos(speed / 3 * t), 0, 3 * math.sin(speed / 3 * t))
		end
		local a, b = readWalk(60, 0.5, at), readWalk(30, 0.5, at)
		local diff = (a - b).Magnitude
		expect.truthy(diff < 0.05 * speed, string.format("60 Hz vs 30 Hz differ by %.3f studs/s", diff))
		return string.format("60 Hz vs 30 Hz: %.3f studs/s apart", diff)
	end)

	-- At exactly its range the distance term is zero: what is left is the follow.
	test("steer follows an opponent backing off at range", function()
		local back = WALK * M.Back
		local v = B.steer(ctx({ opp = Vector3.new(0, 0, -4.5), speed = WALK, oppVel = Vector3.new(0, 0, -back) }))
		expect.truthy(v.Z < 0, "walks toward them")
		expect.near(-v.Z, back * B.FollowOut, "follow share of their step out", 1e-4)
		expect.near(v.X, 0, "straight at them", 1e-6)
	end)

	test("steer gives ground to an opponent walking in at range", function()
		local v = B.steer(ctx({ opp = Vector3.new(0, 0, -4.5), speed = WALK, oppVel = Vector3.new(0, 0, 10) }))
		expect.truthy(v.Z > 0, "backs off")
		expect.near(v.Z, 10 * B.FollowIn, "follow share of their step in", 1e-4)
		-- never faster than its own walk
		local fast = B.steer(ctx({ opp = Vector3.new(0, 0, -4.5), speed = 7, oppVel = Vector3.new(0, 0, WALK) }))
		expect.near(fast.Magnitude, 7, "capped at its speed", 1e-4)
	end)

	test("steer: an opponent walking sideways adds no radial walk", function()
		local side = Vector3.new(WALK * M.Strafe, 0, 0)
		local still = B.steer(ctx({ opp = Vector3.new(0, 0, -4.5), speed = WALK, oppVel = side }))
		expect.near(still.Magnitude, 0, "stands", 1e-6)
		local circling = B.steer(ctx({ opp = Vector3.new(0, 0, -4.5), speed = WALK, oppVel = side, circle = 1.5 }))
		expect.near(circling.Z, 0, "no radial part while circling", 1e-6)
		expect.near(circling.Magnitude, 1.5, "just the circling", 1e-4)
	end)

	-- A step that already mends the distance is not followed: the distance term alone answers.
	test("steer does not follow a step that already mends the distance", function()
		local gain = B.RangeGain
		-- inside range (1 stud), they back off: it only backs off itself, by the distance term
		local inside = B.steer(ctx({ opp = Vector3.new(0, 0, -3.5), speed = WALK, oppVel = Vector3.new(0, 0, -5) }))
		expect.near(inside.Z, (1 - B.RangeSlack) * gain, "inside: no follow", 1e-4)
		-- outside range (1.5 studs), they walk in: it only closes by the distance term
		local outside = B.steer(ctx({ opp = Vector3.new(0, 0, -6), speed = WALK, oppVel = Vector3.new(0, 0, 5) }))
		expect.near(-outside.Z, (1.5 - B.RangeSlack) * gain, "outside: no follow", 1e-4)
		-- the same steps the other way round are followed
		local chase = B.steer(ctx({ opp = Vector3.new(0, 0, -6), speed = WALK, oppVel = Vector3.new(0, 0, -5) }))
		expect.near(-chase.Z, math.min(WALK, (1.5 - B.RangeSlack) * gain + 5 * B.FollowOut), "outside, backing off: followed", 1e-4)
	end)

	-- ctx.follow (against a bot: FollowBot) replaces both shares.
	test("steer: ctx.follow overrides the follow shares both ways", function()
		local f = B.FollowBot
		expect.truthy(f > 0 and f < B.FollowIn, "a bot is followed less than a player")
		local out = B.steer(ctx({ opp = Vector3.new(0, 0, -4.5), speed = WALK, follow = f, oppVel = Vector3.new(0, 0, -8) }))
		expect.near(-out.Z, 8 * f, "out", 1e-4)
		local inn = B.steer(ctx({ opp = Vector3.new(0, 0, -4.5), speed = WALK, follow = f, oppVel = Vector3.new(0, 0, 8) }))
		expect.near(inn.Z, 8 * f, "in", 1e-4)
		local none = B.steer(ctx({ opp = Vector3.new(0, 0, -4.5), speed = WALK, follow = 0, oppVel = Vector3.new(0, 0, -8) }))
		expect.near(none.Magnitude, 0, "follow 0: distance only", 1e-6)
	end)

	-- ctx.followIn (FollowInSwing while the opponent swings) is the share of a
	-- step in that it matches; a step away is followed as before.
	test("steer: followIn caps giving ground, beats follow, leaves a step away alone", function()
		local f = B.FollowInSwing
		expect.truthy(f >= 0 and f < B.FollowBot and f < B.FollowIn, "gives less ground than otherwise")
		local at = Vector3.new(0, 0, -4.5)
		local inn = B.steer(ctx({ opp = at, speed = WALK, followIn = f, oppVel = Vector3.new(0, 0, 10) }))
		expect.near(inn.Z, 10 * f, "a step in: followIn", 1e-4)
		local over = B.steer(ctx({ opp = at, speed = WALK, follow = B.FollowBot, followIn = f, oppVel = Vector3.new(0, 0, 10) }))
		expect.near(over.Z, 10 * f, "followIn over follow", 1e-4)
		local out = B.steer(ctx({ opp = at, speed = WALK, followIn = f, oppVel = Vector3.new(0, 0, -8) }))
		expect.near(-out.Z, 8 * B.FollowOut, "a step away: FollowOut", 1e-4)
		local outBot = B.steer(ctx({ opp = at, speed = WALK, follow = B.FollowBot, followIn = f, oppVel = Vector3.new(0, 0, -8) }))
		expect.near(-outBot.Z, 8 * B.FollowBot, "a step away from a bot: follow", 1e-4)
	end)

	test("steer: the gate still drops a mending step with followIn set", function()
		local v = B.steer(ctx({ opp = Vector3.new(0, 0, -6), speed = WALK, followIn = B.FollowInSwing, oppVel = Vector3.new(0, 0, 5) }))
		expect.near(-v.Z, (1.5 - B.RangeSlack) * B.RangeGain, "outside, walking in: distance only", 1e-4)
		local w = B.steer(ctx({ opp = Vector3.new(0, 0, -3.5), speed = WALK, followIn = B.FollowInSwing, oppVel = Vector3.new(0, 0, -5) }))
		expect.near(w.Z, (1 - B.RangeSlack) * B.RangeGain, "inside, backing off: distance only", 1e-4)
	end)

	-- Closed loop: one bot step as BladesServer makes it ("their footwork, read
	-- a moment late"): read the opponent, steer, the movement rules facing the
	-- opponent (a bot always faces them), ease, step. speed = its full walk;
	-- pace = its intent's speed scale (slows only its walk back to range); the
	-- rules cap the walk (backpedal, strafe, attack phases) as a player's.
	local function newBot(pos, range, scale, circle, pace)
		return {
			pos = pos,
			vel = Vector3.zero,
			seen = Vector3.zero,
			last = nil,
			smooth = 1,
			s = R.new(0, P),
			range = range,
			speed = WALK * scale,
			pace = pace or 1,
			circle = circle or 0,
			follow = nil, -- FollowBot against a bot (BladesServer); nil against a player
			followIn = nil, -- FollowInSwing while the opponent swings
		}
	end
	local function botStep(bot, opp, t, dt, arena)
		bot.seen = B.trackVelocity(bot.seen, bot.last, opp, dt, B.OppVelTime)
		bot.last = opp
		local vel = B.steer({
			pos = bot.pos,
			opp = opp,
			center = arena.center,
			radius = arena.radius,
			range = bot.range,
			speed = bot.speed,
			pace = bot.pace,
			circle = bot.circle,
			follow = bot.follow,
			followIn = bot.followIn,
			oppVel = bot.seen,
		})
		local look = (opp - bot.pos) * FLAT
		local forward = if vel.Magnitude > 0.1 and look.Magnitude > 1e-3 then look.Unit:Dot(vel.Unit) else nil
		local mult, eased = R.moveStep(bot.smooth, bot.s, t, dt, P, forward, nil)
		bot.smooth = eased
		local cap = bot.speed * eased
		if vel.Magnitude > cap then
			vel = if cap > 1e-6 then vel.Unit * cap else Vector3.zero
		end
		local lunge = if eased > 1e-6 then mult / eased else 1
		bot.vel = B.accelerate(bot.vel, vel, dt, B.MoveAccelTime)
		local from = bot.pos
		bot.pos = B.stepPosition(from, bot.vel * lunge, dt, arena.center, arena.radius, { opp }, B.MinSeparation)
		local moved = B.flatVelocity(from, bot.pos, dt)
		if bot.pos == from then
			bot.vel = Vector3.zero -- a refused step starts again from rest
		end
		return moved
	end
	-- the one-on-one runs need room for a 2 s walk; the real arena is tested bot against bot
	local WIDE = { center = Vector3.zero, radius = 40 }
	-- the slowest a bot walks (its lowest moveScale at the slowest intent) and the fastest
	local lowScale, slowIntent = math.huge, 1
	for seed = 1, 200 do
		lowScale = math.min(lowScale, B.personality(seed).moveScale)
	end
	for _, I in B.Intents do
		slowIntent = math.min(slowIntent, I.speed)
	end
	local PACES = {
		{ name = "slowest", scale = lowScale, pace = slowIntent },
		{ name = "fastest", scale = 1, pace = 1 },
	}

	-- A bot is allowed a human reaction (about 0.3 s to read and get going):
	-- from 1 s on it is within range + 1, from 1.5 s on within range + 0.7.
	test("kite: a player backpedalling away cannot walk out of a bot's range", function()
		local notes, held = {}, true
		for _, pace in PACES do
			local range = 4.5
			local bot = newBot(Vector3.new(0, 0, 10), range, pace.scale, 0, pace.pace)
			local player = Vector3.new(0, 0, 10 - range)
			local away = Vector3.new(0, 0, -WALK * M.Back)
			local peak, after1, after15, final, outUntil = 0, 0, 0, 0, 0
			for frame = 1, 120 do
				local t = frame * FRAME
				player += away * FRAME
				botStep(bot, player, t, FRAME, WIDE)
				local d = flatDist(bot.pos, player)
				peak = math.max(peak, d)
				if t >= 1.0 - 1e-9 then
					after1 = math.max(after1, d)
				end
				if t >= 1.5 - 1e-9 then
					after15 = math.max(after15, d)
				end
				if d > range + 1.0 then
					outUntil = t
				end
				final = d
			end
			local note = string.format(
				"%s (%.1f studs/s, pace %.2f): peak %.2f, back within range + 1 at %.2f s, max %.2f from 1 s, max %.2f from 1.5 s, %.2f at 2 s",
				pace.name, bot.speed, pace.pace, peak, outUntil, after1, after15, final
			)
			table.insert(notes, note)
			held = held and after1 <= range + 1.0 and after15 <= range + 0.7
		end
		expect.truthy(held, table.concat(notes, "; "))
		return table.concat(notes, "; ")
	end)

	-- A player walks straight at a bot (range 4.5, an intent's full pace) at
	-- full walk for 1 s; they cannot walk through it. followIn as the server
	-- passes it (FollowInSwing while the player swings). Returns the bot's
	-- peak walk away, when it first walked away at `reach` or faster, and how
	-- far it gave ground.
	local function pushRun(scale, followIn, reach)
		local range = 4.5
		local bot = newBot(Vector3.new(0, 0, 10), range, scale)
		bot.followIn = followIn
		local player = Vector3.new(0, 0, 10 - range)
		local reachedAt, peak = nil, 0
		for frame = 1, 60 do
			local t = frame * FRAME
			player += Vector3.new(0, 0, WALK) * FRAME
			local gap = (player - bot.pos) * FLAT
			if gap.Magnitude < B.MinSeparation then
				player = bot.pos + gap.Unit * B.MinSeparation
			end
			local moved = botStep(bot, player, t, FRAME, WIDE)
			local away = moved:Dot(((bot.pos - player) * FLAT).Unit)
			peak = math.max(peak, away)
			if not reachedAt and away >= reach then
				reachedAt = t
			end
		end
		return peak, reachedAt, bot.pos.Z - 10
	end

	test("push: a bot backs off a player walking at it at its full backpedal speed", function()
		local notes, quick, capped = {}, true, true
		for _, scale in { lowScale, 1 } do
			local backpedal = WALK * scale * M.Back
			local peak, reachedAt = pushRun(scale, nil, 0.8 * backpedal)
			local note = string.format("moveScale %.2f: backpedal %.2f, peak %.2f, 80%% reached at %s s", scale, backpedal, peak, if reachedAt then string.format("%.3f", reachedAt) else "never")
			table.insert(notes, note)
			quick = quick and reachedAt ~= nil and reachedAt <= 0.4
			capped = capped and peak <= backpedal * 1.02
		end
		expect.truthy(quick, "80% of its backpedal within 0.4 s: " .. table.concat(notes, "; "))
		expect.truthy(capped, "no faster than a player backpedals: " .. table.concat(notes, "; "))
		return table.concat(notes, "; ")
	end)

	-- Walked at mid-swing, a bot holds its ground (to parry or chamber) and
	-- gives ground clearly less than to a plain walk, yet its distance term
	-- still backs it off: it is not rooted to the spot.
	test("push while swinging: a bot gives less ground but still backs off", function()
		local plain, _, plainGiven = pushRun(1, nil, math.huge)
		local swing, _, swingGiven = pushRun(1, B.FollowInSwing, math.huge)
		local note = string.format("peak walk away %.2f plain, %.2f under a swing; ground given in 1 s %.2f plain, %.2f under a swing", plain, swing, plainGiven, swingGiven)
		expect.truthy(swing <= plain * 0.8, "clearly less: " .. note)
		expect.truthy(swing >= 2 and swingGiven >= 1, "still backs off: " .. note)
		return note
	end)

	test("step and stop: a bot follows a 2 stud step back to its range and settles", function()
		local notes, settled = {}, true
		for _, pace in PACES do
			local range = 4.5
			local bot = newBot(Vector3.new(0, 0, 10), range, pace.scale, 0, pace.pace)
			local start = Vector3.new(0, 0, 10 - range)
			local player = start
			local stoppedAt, closest, lastOff = nil, math.huge, nil
			for frame = 1, 240 do
				local t = frame * FRAME
				if not stoppedAt then
					player -= Vector3.new(0, 0, WALK * M.Back) * FRAME
					if flatDist(player, start) >= 2 then
						player = start - Vector3.new(0, 0, 2)
						stoppedAt = t
					end
				end
				botStep(bot, player, t, FRAME, WIDE)
				local d = flatDist(bot.pos, player)
				if stoppedAt then
					closest = math.min(closest, d)
					if math.abs(d - range) > 0.3 then
						lastOff = t
					end
				end
			end
			local settle = if lastOff then lastOff + FRAME - stoppedAt else 0
			local overshoot = math.max(0, range - closest)
			local final = flatDist(bot.pos, player)
			local note = string.format("%s: settled %.3f s after the stop, overshoot %.3f, final %.2f", pace.name, settle, overshoot, final)
			table.insert(notes, note)
			settled = settled and settle <= 1.0 and overshoot < 0.5
		end
		expect.truthy(settled, table.concat(notes, "; "))
		return table.concat(notes, "; ")
	end)

	-- Against a player a bot holds its own range; against another bot both
	-- hold the mean, so neither keeps giving ground to the other.
	test("measure: own range against a player, the mean of both against a bot", function()
		expect.eq(B.measure(4.3), 4.3, "a player opponent")
		expect.near(B.measure(4.0, 4.9), 4.45, "a bot opponent")
		expect.eq(B.measure(4.0, 4.9), B.measure(4.9, 4.0), "both bots agree")
		expect.eq(B.measure(4.6, 4.6), 4.6, "same ranges")
	end)

	-- Two bots duelling in the real arena from their start spots, 60 frames a
	-- second. plan(i, t) gives bot i (1 = A, 2 = B) the range it wants and its
	-- pace; the range is eased as BladesServer eases rangeNow. Circling is
	-- small and changes side now and then. Returns a record a frame: the
	-- distance, each bot's walk toward / away from the other (circling is
	-- sideways), and how far each is from the centre.
	local function pairRun(seconds, plan)
		local arena = { center = Vector3.zero, radius = B.ArenaRadius }
		local _, sa, sb = B.startSpots(Vector3.new(0, 0, B.StartGap / 2), Vector3.new(0, 0, -B.StartGap / 2), B.StartGap)
		local a = newBot(sa, (plan(1, 0)), 0.97, 0.8)
		local b = newBot(sb, (plan(2, 0)), 0.95, 0.6)
		a.follow, b.follow = B.FollowBot, B.FollowBot -- each follows a bot
		local ease = 1 - math.exp(-FRAME / 0.22)
		local records = {}
		for frame = 1, math.round(seconds / FRAME) do
			local t = frame * FRAME
			if frame == 240 or frame == 400 then
				a.circle = -a.circle
			end
			if frame == 330 then
				b.circle = -b.circle
			end
			for i, bot in { a, b } do
				local want, pace = plan(i, t)
				bot.range += (want - bot.range) * ease
				bot.pace = pace
			end
			local ma = botStep(a, b.pos, t, FRAME, arena)
			local mb = botStep(b, a.pos, t, FRAME, arena)
			local dir = ((b.pos - a.pos) * FLAT).Unit
			table.insert(records, {
				t = t,
				d = flatDist(a.pos, b.pos),
				radial = math.max(math.abs(ma:Dot(dir)), math.abs(mb:Dot(dir))),
				fromA = flatDist(a.pos, arena.center),
				fromB = flatDist(b.pos, arena.center),
			})
		end
		return records, arena.radius
	end
	-- what the records from `from` seconds on say
	local function pairStats(records, from)
		local st = { dMin = math.huge, dMax = -math.huge, fast = 0, frames = 0, radialSum = 0, peakRadial = 0, edge = 0 }
		for _, r in records do
			st.edge = math.max(st.edge, r.fromA, r.fromB)
			if r.t >= from - 1e-9 then
				st.dMin, st.dMax = math.min(st.dMin, r.d), math.max(st.dMax, r.d)
				st.frames += 1
				st.radialSum += r.radial
				st.peakRadial = math.max(st.peakRadial, r.radial)
				if r.radial >= 1.5 then
					st.fast += 1
				end
			end
		end
		local last = records[#records]
		st.final, st.fromA, st.fromB = last.d, last.fromA, last.fromB
		st.note = string.format(
			"from %.1f s: distance %.2f..%.2f (final %.2f, swing %.2f), radial walk >= 1.5 in %d/%d frames (mean %.2f, peak %.2f); furthest from the centre %.2f, A ends %.2f, B %.2f",
			from, st.dMin, st.dMax, st.final, st.dMax - st.dMin, st.fast, st.frames, st.radialSum / math.max(st.frames, 1), st.peakRadial,
			st.edge, st.fromA, st.fromB
		)
		return st
	end

	-- Two bots with different ranges each hold the measure (their mean) and
	-- step with each other: neither runs away with the other, and the
	-- distance comes to rest.
	test("two bots holding the measure settle without a runaway", function()
		local m = B.measure(4.0, 4.9)
		local records, radius = pairRun(10, function()
			return m, 1
		end)
		local st = pairStats(records, 7)
		expect.truthy(st.edge <= radius + 1e-3, "both stay in the arena: " .. st.note)
		expect.truthy(st.final >= 4.0 - 0.2 and st.final <= 4.9 + 0.2 and st.dMin >= 4.0 - 0.2 and st.dMax <= 4.9 + 0.2, "distance between the ranges: " .. st.note)
		expect.truthy(st.dMax - st.dMin < 0.5, "distance at rest: " .. st.note)
		expect.truthy(st.fast <= st.frames * 0.1, "no sustained radial walking: " .. st.note)
		return st.note
	end)

	-- Their intents disagree for a while (one stalks, the other presses: a
	-- chase), then both go back to the measure: the chase stops within 1 s.
	test("two bots stop chasing once their intents agree again", function()
		local m = B.measure(4.0, 4.9)
		local Stalk, Press = B.Intents.Stalk, B.Intents.Press
		local from, to = 3, 4.5
		local records, radius = pairRun(10, function(i, t)
			if t >= from and t < to then
				if i == 1 then
					return m + Stalk.range, Stalk.speed
				end
				return m + Press.range, Press.speed
			end
			return m, 1
		end)
		local chase = 0
		for _, r in records do
			if r.t >= from and r.t < to then
				chase = math.max(chase, r.radial)
			end
		end
		local st = pairStats(records, to + 1.0)
		local note = string.format("chase peak radial walk %.2f; ", chase) .. st.note
		expect.truthy(st.edge <= radius + 1e-3, "both stay in the arena: " .. note)
		expect.truthy(st.fast == 0, "settled 1 s after the switch: " .. note)
		return note
	end)

	-- Defence --------------------------------------------------------------------------

	local function threat(over)
		local c = { t = 10, action = "Right", hitAt = 10.6, free = true, stamina = 100 }
		for k, v in over or {} do
			c[k] = v
		end
		return c
	end

	-- A parry is planned so its block window (from the input to parryUntil +
	-- LateTolerance) covers the expected hit.
	test("defend plans a parry whose window covers the hit", function()
		local t = traits({ chamberSkill = 0, parrySkill = 1, timingError = 0.1 })
		for _, roll in { 0, 0.5, 1 } do
			-- the last two numbers choose the guard: a correct read, the first that fits
			local plan = B.defend(threat(), t, scripted({ 0.99, 0, roll, roll, 0, 0 }), P)
			expect.truthy(plan, "plan")
			expect.eq(P.Actions[plan.input] and P.Actions[plan.input].kind, "Parry", "input is a parry")
			expect.truthy(R.parryStops(plan.input, threat().action, P), plan.input .. " stops the attack")
			expect.truthy(plan.input ~= "Parry", "a directional guard")
			local block = P.Actions.Parry.windup + P.Actions.Parry.release + P.Parry.LateTolerance
			expect.truthy(plan.at <= 10.6 and plan.at + block >= 10.6, "window covers the hit (at " .. plan.at .. ")")
		end
	end)

	-- chooseGuard: read >= GuardRead is a misread (a guard that does not stop
	-- the attack); below it, a guard that does. Checked for every attack.
	test("chooseGuard reads the attack with chance GuardRead, else misreads", function()
		local read = P.Dummy.GuardRead
		expect.truthy(typeof(read) == "number" and read > 0 and read <= 1, "GuardRead in (0, 1]")
		for action, cfg in P.Actions do
			if cfg.kind ~= "Parry" then
				for _, pick in { 0, 0.5, 0.999 } do
					local good = B.chooseGuard(action, scripted({ read - 0.01, pick }), P)
					expect.truthy(good ~= "Parry" and R.parryStops(good, action, P), action .. ": " .. good .. " should stop it")
					if read < 1 then
						local bad = B.chooseGuard(action, scripted({ read, pick }), P)
						expect.eq(P.Actions[bad] and P.Actions[bad].kind, "Parry", action .. " misread is still a parry")
						expect.falsy(R.parryStops(bad, action, P), action .. ": " .. bad .. " should not stop it")
					end
				end
			end
		end
	end)

	-- comboNext continues the named combo the chain's latest attacks open.
	-- Expected steps are read off the design: Cleaver = Right, Left, Overhead;
	-- Executioner = Stab, Right, Left, Overhead; Skewer = Overhead, Under, Stab.
	test("comboNext names the next step of the combo the chain is opening", function()
		local rng = scripted({ 0 })
		expect.eq(B.comboNext({ "Right", "Left" }, rng, P), "Overhead", "Cleaver's finisher")
		expect.eq(B.comboNext({ "Stab", "Right", "Left" }, rng, P), "Overhead", "Executioner's finisher")
		expect.eq(B.comboNext({ "Overhead", "Under" }, rng, P), "Stab", "Skewer's finisher")
		expect.eq(B.comboNext({ "Stab" }, rng, P), "Right", "Executioner's second")
		expect.eq(B.comboNext({}, rng, P), nil, "nothing thrown yet")
		expect.eq(B.comboNext({ "Right", "Left", "Overhead" }, rng, P), "Under", "a finished Cleaver can open Skewer")
		-- every step of every combo is reachable, and following it to the end matches
		for _, def in P.Combos.List do
			local chain = { def.sequence[1] }
			for i = 2, #def.sequence do
				local options = {}
				for _, pick in { 0, 0.34, 0.67, 0.999 } do
					options[B.comboNext(chain, scripted({ pick }), P) or ""] = true
				end
				expect.truthy(options[def.sequence[i]], def.name .. " step " .. i .. " is offered")
				table.insert(chain, def.sequence[i])
			end
			expect.eq(R.comboMatch(chain, P), def, def.name .. " completes")
		end
	end)

	-- Difficulty levels (Config.Dummy.Levels) ---------------------------------------------

	test("levels are well formed and each is harder than the one before", function()
		local L, order = P.Dummy.Levels, P.Dummy.LevelOrder
		expect.truthy(L[P.Dummy.ChallengeLevel], "ChallengeLevel names a level")
		expect.truthy(#order >= 3, "several levels")
		local prev, prevName
		for _, name in order do
			local lv = L[name]
			expect.truthy(lv, name .. " exists")
			expect.truthy(lv.Parry > 0 and lv.Parry < 1 and lv.GuardRead > 0 and lv.GuardRead < 1, name .. " is never perfect")
			if prev then
				local step = prevName .. " -> " .. name
				expect.truthy(lv.Reaction < prev.Reaction, step .. " reacts sooner")
				expect.truthy(lv.Timing < prev.Timing, step .. " times better")
				expect.truthy(lv.Tempo < prev.Tempo, step .. " attacks more often")
				expect.truthy(lv.Parry > prev.Parry, step .. " parries more")
				expect.truthy(lv.GuardRead > prev.GuardRead, step .. " reads guards better")
				expect.truthy(lv.Punish > prev.Punish, step .. " punishes more")
				expect.truthy(lv.Adapt >= prev.Adapt, step .. " adapts no less (1 is all of it)")
				expect.truthy(lv.Dodge > prev.Dodge, step .. " dodges more")
			end
			prev, prevName = lv, name
		end
	end)

	-- A level scales what the personality has (so bots of a level still
	-- differ) and sets the skills a plain personality lacks.
	test("skilled bends a personality by its level, within the level's limits", function()
		for seed = 1, 20 do
			local base = B.personality(seed)
			expect.eq(B.skilled(base, nil), base, "no level: the personality itself")
			for name, lv in P.Dummy.Levels do
				local t = B.skilled(base, lv)
				expect.near(t.reaction, base.reaction * lv.Reaction, name .. " reaction")
				expect.near(t.timingError, base.timingError * lv.Timing, name .. " timing")
				expect.near(t.tempo, base.tempo * lv.Tempo, name .. " tempo")
				expect.near(t.parrySkill, lv.Parry * math.max(lv.ParryFloor or 0, base.parrySkill / 0.85), name .. " parry share of the cap")
				expect.truthy(t.parrySkill <= lv.Parry + 1e-9, name .. " parry within the cap")
				expect.eq(t.guardRead, lv.GuardRead, name .. " guardRead")
				expect.eq(t.punish, lv.Punish, name .. " punish")
				expect.eq(t.adapt, lv.Adapt, name .. " adapt")
				expect.eq(t.dodge, lv.Dodge, name .. " dodge")
				expect.eq(t.riposte, lv.Riposte or base.riposte, name .. " riposte")
				expect.truthy(t.feint + t.morph + t.combo <= 0.95 + 1e-9, name .. " follow-ups sum below 1")
				expect.truthy(t.chamberSkill >= 0, name .. " chamber not negative")
				expect.eq(t.range, base.range, name .. " range untouched")
				expect.eq(t.favourite, base.favourite, name .. " favourite untouched")
				expect.eq(base.parryCap, nil, "base not touched")
				-- a round's mood (everything nudged up a fifth) stays within the level
				local mood = B.vary(t, scripted({ 1 }), 0.2)
				expect.truthy(mood.parrySkill <= lv.Parry + 1e-9, name .. " mood parry within the cap")
				-- a bad mood (everything down a fifth) never takes it below its floor
				local low = B.vary(t, scripted({ 0 }), 0.2)
				expect.truthy(low.parrySkill >= lv.Parry * (lv.ParryFloor or 0) - 1e-9, name .. " mood parry above the floor")
				expect.truthy(mood.chamberSkill >= 0, name .. " mood chamber not negative")
			end
		end
	end)

	-- With its own guardRead a bot reads better or worse than Dummy.GuardRead.
	test("chooseGuard takes a bot's own read chance", function()
		for action, cfg in P.Actions do
			if cfg.kind ~= "Parry" then
				local good = B.chooseGuard(action, scripted({ 0.5, 0 }), P, 0.6)
				expect.truthy(R.parryStops(good, action, P), action .. ": 0.5 < 0.6 reads it")
				local bad = B.chooseGuard(action, scripted({ 0.7, 0 }), P, 0.6)
				expect.falsy(R.parryStops(bad, action, P), action .. ": 0.7 >= 0.6 misreads it")
				expect.truthy(P.Dummy.GuardRead > 0.7, "which the default read would have got right")
			end
		end
	end)

	-- Learning: (landed + 1) / (thrown + 2), one half before anything is known.
	test("memory tracks throws and hits; landRate starts at one half", function()
		local m = {}
		expect.eq(B.landRate(m, "Stab"), 0.5, "unknown")
		for _ = 1, 4 do
			B.remember(m, "Stab", false)
			B.remember(m, "Right", false)
		end
		for _ = 1, 3 do
			B.remember(m, "Stab", true)
		end
		expect.eq(m.Stab.n, 4, "throws")
		expect.eq(m.Stab.hits, 3, "hits")
		expect.near(B.landRate(m, "Stab"), 4 / 6, "3 of 4 landed")
		expect.near(B.landRate(m, "Right"), 1 / 6, "0 of 4 landed")
	end)

	test("pickLearned favours what has been landing, as often as the bot adapts", function()
		local m = {}
		for _, action in { "Right", "Left", "Overhead", "Under", "Stab" } do
			for _ = 1, 6 do
				B.remember(m, action, false)
			end
		end
		for _ = 1, 5 do
			B.remember(m, "Stab", true)
		end
		-- first number: the adapt roll; then the noise for Right, Left, Overhead, Under, Stab
		expect.eq(B.pickLearned(traits({ adapt = 1 }), scripted({ 0, 0, 0, 0, 0, 0 }), m), "Stab", "the one that lands")
		expect.eq(B.pickLearned(traits({ adapt = 1 }), scripted({ 0, 1, 1, 1, 1, 0 }), m), "Stab", "even with the noise against it")
		expect.eq(B.pickLearned(traits({ adapt = 0.5 }), scripted({ 0.5 }), m), nil, "roll at the adapt chance: not this time")
		expect.eq(B.pickLearned(traits({ adapt = 0.5 }), scripted({ 0.49, 0 }), m), "Stab", "roll under it")
		expect.eq(B.pickLearned(traits({ adapt = 1 }), scripted({ 0 }), nil), nil, "nothing learned yet")
		local draws = 0
		local counting = { NextNumber = function()
			draws += 1
			return 0
		end, NextInteger = function(_, lo)
			return lo
		end }
		expect.eq(B.pickLearned(traits({}), counting, m), nil, "a bot that does not adapt")
		expect.eq(draws, 0, "and it rolls nothing, so plain bots choose exactly as before")
	end)

	test("chooseAttack throws the learned attack when the bot adapts", function()
		local m = {}
		for _ = 1, 6 do
			B.remember(m, "Under", false)
			B.remember(m, "Under", true)
			B.remember(m, "Stab", false)
		end
		local action, follow = B.chooseAttack(traits({ adapt = 1 }), scripted({ 0, 0, 0, 0, 0, 0, 0.99 }), false, 100, P, m)
		expect.eq(action, "Under", "the attack that has been landing")
		expect.eq(follow, nil, "0.99: no follow-up")
	end)

	-- Mind (intents, footwork, switch-ups, set-ups, reading the opponent) -------------------

	local function situation(over)
		local s = { stamina = 100, oppStamina = 100, event = nil }
		for k, v in over or {} do
			s[k] = v
		end
		return s
	end
	local INTENTS = { "Stalk", "Press", "Flank", "Bait", "Reset" }

	test("intents are well formed; levels think more as they get harder", function()
		for _, name in INTENTS do
			local I = B.Intents[name]
			expect.truthy(I, name .. " exists")
			expect.truthy(I.time[1] > 0.3 and I.time[2] >= I.time[1] and I.time[2] <= 3, name .. " lasts a moment, not for ever")
			expect.truthy(I.speed > 0 and I.speed <= 1, name .. " speed scale")
		end
		expect.truthy(B.Intents.Press.range < B.Intents.Stalk.range, "pressing stands closer than stalking")
		expect.truthy(B.Intents.Reset.range > B.Intents.Stalk.range, "a reset stands furthest")
		expect.truthy(B.Intents.Flank.circle > B.Intents.Stalk.circle, "a flank circles fastest")
		local prev
		for _, name in P.Dummy.LevelOrder do
			local m = P.Dummy.Levels[name].Mind
			expect.truthy(m >= 0 and m <= 1, name .. " Mind in 0..1")
			expect.truthy(not prev or m >= prev, name .. " thinks no less than the level before (1 is all of it)")
			prev = m
			expect.eq(B.skilled(B.personality(1), P.Dummy.Levels[name]).mind, m, name .. " mind on the traits")
		end
		expect.truthy(P.Dummy.Mind >= 0 and P.Dummy.Mind <= 1, "Dummy.Mind")
		expect.eq(B.newMind(nil).level, 0.5, "no level: one half")
		expect.eq(B.newMind(7).level, 1, "clamped")
	end)

	-- What just happened decides what the bot wants next.
	test("the situation bends what the bot wants to do next", function()
		local t = traits({ tempo = 0.8 })
		local function w(over, intent)
			local m = B.newMind(1)
			m.intent = intent or "Flank"
			return B.intentWeights(m, situation(over), t)
		end
		local calm = w()
		local hurt = w({ event = "hurt" })
		expect.truthy(hurt.Reset > hurt.Press and hurt.Reset > hurt.Stalk, "hurt: get out first")
		expect.truthy(hurt.Reset > calm.Reset * 5, "hurt: far more than when calm")
		local landed = w({ event = "landed" })
		expect.truthy(landed.Press > landed.Stalk and landed.Press > landed.Reset, "landed: keep going")
		local stuffed = w({ event = "stuffed" })
		expect.truthy(stuffed.Press < calm.Press and stuffed.Flank > calm.Flank and stuffed.Bait > calm.Bait, "parried: try another way in")
		local blocked = w({ event = "blocked" })
		expect.truthy(blocked.Press > calm.Press * 2, "parried theirs: go")
		local winded = w({ oppStamina = 20 })
		expect.truthy(winded.Press > calm.Press * 2, "they are winded: no rest for them")
		local tired = w({ stamina = 20 })
		expect.truthy(tired.Press < tired.Stalk and tired.Bait < calm.Bait, "tired: hang back")
		-- not the same intent twice running, unless it is working
		expect.near(w(nil, "Stalk").Stalk, calm.Stalk * 0.35, "repeat is damped")
		expect.near(w({ event = "landed" }, "Press").Press, landed.Press, "but not a press that just landed")
		-- a mind that plays the opponent baits more
		local dull = B.intentWeights(B.newMind(0), situation(), t)
		expect.truthy(calm.Bait > dull.Bait, "level raises baiting")
	end)

	test("nextIntent starts the chosen intent for a time within its bounds", function()
		for _, pick in { 0, 0.3, 0.6, 0.85, 0.999 } do
			for _, span in { 0, 1 } do
				local m = B.newMind(1, 50)
				m.intent = "Reset"
				local name = B.nextIntent(m, situation(), traits({}), scripted({ pick, span, 0.9 }), 50)
				local I = B.Intents[name]
				expect.truthy(I, "an intent: " .. tostring(name))
				expect.eq(m.intent, name, "set on the mind")
				expect.eq(m.since, 50, "since")
				expect.near(m.until_, 50 + (if span == 0 then I.time[1] else I.time[2]), name .. " duration")
				expect.eq(m.side, 1, "0.9: keeps its side")
			end
		end
		local m = B.newMind(1, 0)
		B.nextIntent(m, situation(), traits({}), scripted({ 0, 0, 0.1 }), 0)
		expect.eq(m.intent, "Stalk", "roll 0: the first intent")
		expect.eq(m.side, -1, "0.1: changes side")
		-- every intent can come up
		local seen = {}
		for i = 0, 199 do
			local mm = B.newMind(1, 0)
			seen[B.nextIntent(mm, situation(), traits({}), scripted({ i / 200, 0.5, 0.9 }), 0)] = true
		end
		for _, name in INTENTS do
			expect.truthy(seen[name], name .. " is reachable")
		end
	end)

	test("footwork: each intent has its distance; a bait steps in, then out", function()
		for _, name in INTENTS do
			local m = B.newMind(1, 10)
			m.intent, m.since, m.until_, m.side = name, 10, 12, -1
			local I = B.Intents[name]
			for i = 0, 40 do
				local t = 10 + i * 0.05
				local range, circle, speed = B.footwork(m, t)
				local want = I.range
				if name == "Bait" and (t - 10) / 2 < B.BaitIn then
					want = 0.1
				end
				expect.truthy(math.abs(range - want) <= 0.3 + 1e-9, name .. " distance within its sway at " .. t)
				expect.near(circle, -I.circle, name .. " circles its side")
				expect.eq(speed, I.speed, name .. " speed")
			end
			if name ~= "Bait" then
				-- the sway is smooth: no jump from one frame to the next
				for i = 0, 120 do
					local a = B.footwork(m, 10 + i / 60)
					local b = B.footwork(m, 10 + (i + 1) / 60)
					expect.truthy(math.abs(a - b) < 0.05, name .. " steps smoothly")
				end
			end
		end
		local m = B.newMind(1, 0)
		m.intent, m.since, m.until_ = "Bait", 0, 1
		local early, late = B.footwork(m, 0.2), B.footwork(m, 0.8)
		expect.truthy(early < 0.5 and late > 1.5, "in close early, out late")
	end)

	test("attackWindow: a press attacks from further out; a bait or reset throws nothing real", function()
		local function may(intent, dist)
			local m = B.newMind(1)
			m.intent = intent
			return (B.attackWindow(m, dist, 4.5))
		end
		expect.truthy(may("Press", 4.5 + 1.5), "press: from 1.5 outside its distance")
		expect.falsy(may("Press", 4.5 + 1.7), "press: not from 1.7")
		expect.truthy(may("Stalk", 4.5 + 0.5), "stalk: only when close")
		expect.falsy(may("Stalk", 4.5 + 0.8), "stalk: not from further")
		expect.falsy(may("Bait", 0), "bait")
		expect.falsy(may("Reset", 0), "reset")
		local m = B.newMind(1)
		m.intent = "Press"
		local _, pressGap = B.attackWindow(m, 0, 4.5)
		m.intent = "Stalk"
		local _, stalkGap = B.attackWindow(m, 0, 4.5)
		expect.truthy(pressGap < 1 and stalkGap > 1, "a press attacks sooner, a stalk later")
	end)

	-- Switch-ups. Formula from the contract: base share, x1.6 favourite,
	-- / (1 + 1.5 x stuffed x level), x (1 - 0.6 level) for a repeat and x0.2
	-- for a third, and x (1 + level) for the other side of one just parried.
	test("attackWeights: stops repeating itself and what keeps getting parried", function()
		local t = traits({ stab = 0.2, favourite = "Under" })
		local base = (1 - 0.2) / 4
		local m = B.newMind(1)
		local w = B.attackWeights(m, t, nil)
		expect.near(w.Stab, 0.2, "stab share")
		expect.near(w.Right, base, "a strike's share")
		expect.near(w.Under, base * 1.6, "favourite")
		B.noteAttack(m, "Right")
		expect.near(B.attackWeights(m, t, nil).Right, base * 0.4, "a repeat is less likely")
		B.noteAttack(m, "Right")
		expect.near(B.attackWeights(m, t, nil).Right, base * 0.2, "a third in a row hardly at all")
		expect.near(B.attackWeights(m, t, nil).Left, base, "the others are untouched")
		-- parried: avoid it, and favour the other side
		m = B.newMind(1)
		B.noteAttack(m, "Right")
		B.noteStuffed(m, "Right")
		w = B.attackWeights(m, t, nil)
		expect.near(w.Right, base / 2.5 * 0.4, "parried and a repeat")
		expect.near(w.Left, base * 2, "the other side is favoured")
		expect.near(w.Overhead, base, "the rest untouched")
		B.noteLanded(m, "Right")
		expect.near(m.stuffed.Right, 0.5, "landing it eases the grudge")
		-- a bot with no mind keeps its plain leanings
		local dull = B.newMind(0)
		B.noteAttack(dull, "Right")
		B.noteStuffed(dull, "Right")
		expect.near(B.attackWeights(dull, t, nil).Right, base, "level 0: unchanged")
		-- old grudges fade, and only the latest attacks are kept
		m = B.newMind(1)
		B.noteStuffed(m, "Left")
		for _ = 1, 6 do
			B.noteAttack(m, "Stab")
		end
		expect.near(m.stuffed.Left, 0.85 ^ 6, "decays with each attack thrown")
		expect.eq(#m.last, 4, "keeps the latest four")
		expect.eq(B.otherSide("Right", t), "Left", "other side of Right")
		expect.eq(B.otherSide("Overhead", t), "Under", "other side of Overhead")
		expect.eq(B.otherSide("Stab", t), "Under", "after a stab: the favourite")
	end)

	-- The set-up: show an attack twice, fake the third and come from the other side.
	test("planAttack runs a set-up: the same attack twice, then a feint with the other side to follow", function()
		local t = traits({ stab = 0, favourite = "Left", feint = 0.2, morph = 0.1, combo = 0.2 })
		local m = B.newMind(1)
		-- draws: direction roulette, then the roll (below 0.22 x level: a set-up)
		local first, follow1 = B.planAttack(m, t, scripted({ 0.01, 0.1 }), false, 100, P, nil)
		expect.eq(first, "Right", "roll 0.01: the first attack in order")
		expect.eq(follow1, nil, "shown plain")
		expect.eq(#m.script, 2, "two more steps planned")
		local second, follow2 = B.planAttack(m, t, scripted({ 0.99 }), false, 100, P, nil)
		expect.eq(second, "Right", "the same again")
		expect.eq(follow2, nil, "plain again")
		local third, follow3 = B.planAttack(m, t, scripted({ 0.5 }), false, 100, P, nil)
		expect.eq(third, "Right", "and a third time...")
		expect.truthy(follow3 and follow3.input == "Feint", "...faked")
		expect.eq(follow3.then_, "Left", "with the other side to follow")
		expect.truthy(follow3.frac >= 0.5 and follow3.frac <= 0.72, "pulled late enough to be believed")
		expect.eq(#m.script, 0, "set-up done")
		-- no set-up without the stamina for it, on a riposte, or without a mind
		m = B.newMind(1)
		B.planAttack(m, t, scripted({ 0.01, 0.1 }), false, 25, P, nil)
		expect.eq(#m.script, 0, "too tired to set anything up")
		m = B.newMind(1)
		local _, onRiposte = B.planAttack(m, t, scripted({ 0.01, 0.1 }), true, 100, P, nil)
		expect.eq(onRiposte, nil, "a riposte is thrown straight")
		expect.eq(#m.script, 0, "and starts nothing")
		m = B.newMind(0)
		B.planAttack(m, t, scripted({ 0.01, 0.1 }), false, 100, P, nil)
		expect.eq(#m.script, 0, "level 0 never sets up")
		-- a riposte does not consume a set-up in progress
		m = B.newMind(1)
		B.planAttack(m, t, scripted({ 0.01, 0.1 }), false, 100, P, nil)
		B.planAttack(m, t, scripted({ 0.5 }), true, 100, P, nil)
		expect.eq(#m.script, 2, "kept for later")
		-- a plain feint is sometimes followed at once from the other side
		m = B.newMind(1)
		local a, f = B.planAttack(m, t, scripted({ 0.01, 0.25, 0.5, 0.1 }), false, 100, P, nil)
		expect.truthy(f and f.input == "Feint", "roll just past the set-up band: a feint")
		expect.eq(f.then_, B.otherSide(a, t), "0.1 < 0.6: followed from the other side")
		m = B.newMind(1)
		_, f = B.planAttack(m, t, scripted({ 0.01, 0.25, 0.5, 0.9 }), false, 100, P, nil)
		expect.eq(f.then_, nil, "0.9: a feint and nothing more")
	end)

	-- Reading the opponent: (bites + 1) / (feints + 2), one half before any data,
	-- bends the feint rate from x0.5 to x2, by as much as the bot has a mind.
	test("feintRate follows how the opponent takes feints", function()
		local t = traits({ feint = 0.2 })
		local m = B.newMind(1)
		expect.near(B.feintRate(m, t), 0.2 * 1.25, "nothing known: bite rate one half")
		for _ = 1, 6 do
			B.noteFeint(m, false)
		end
		expect.near(B.feintRate(m, t), 0.2 * (0.5 + 1.5 * 1 / 8), "six feints, none bitten")
		for _ = 1, 6 do
			B.noteFeint(m, true)
		end
		expect.near(B.feintRate(m, t), 0.2 * (0.5 + 1.5 * 7 / 8), "all six bitten")
		expect.near(B.feintRate(B.newMind(0), t), 0.2, "no mind: its own rate")
		expect.truthy(B.feintRate(m, traits({ feint = 0.5 })) <= 0.6, "never most of its attacks")
		-- old habits are forgotten: counts halve past twelve
		m = B.newMind(1)
		for _ = 1, 13 do
			B.noteFeint(m, false)
		end
		expect.near(m.feints, 6.5, "halved")
	end)

	test("parryDelay: a baited bot guards later, up to a limit, and calms down", function()
		local m = B.newMind(1)
		expect.eq(B.parryDelay(m), 0, "never baited")
		B.noteBaited(m)
		expect.near(B.parryDelay(m), 0.04, "once")
		B.noteBaited(m)
		B.noteBaited(m)
		B.noteBaited(m)
		expect.near(B.parryDelay(m), 0.11, "capped")
		expect.eq(m.baited, 3, "the grudge is capped too")
		-- the latest guard still covers the blow: the window is longer than the lead plus the delay
		local window = P.Actions.Parry.windup + P.Actions.Parry.release + P.Parry.LateTolerance
		expect.truthy(B.parryLead(P) - 0.11 > 0 and B.parryLead(P) + 0.11 < window, "a late guard is still in time")
		B.noteParried(m)
		expect.near(m.baited, 2.5, "a good parry eases it")
		local half = B.newMind(0.5)
		B.noteBaited(half)
		expect.near(B.parryDelay(half), 0.02, "scaled by the mind")
	end)

	-- Swing manipulation: accels and drags -----------------------------------------------------

	test("levels manipulate more and read manipulation better as they get harder", function()
		local prev
		for _, name in P.Dummy.LevelOrder do
			local lv = P.Dummy.Levels[name]
			expect.truthy(lv.Manip >= 0 and lv.Manip < 1 and lv.ManipRead > 0 and lv.ManipRead < 1, name .. " in range, never certain")
			expect.truthy(not prev or (lv.Manip > prev.Manip and lv.ManipRead > prev.ManipRead), name .. " more than the level before")
			prev = lv
			local t = B.skilled(B.personality(1), lv)
			expect.eq(t.manip, lv.Manip, name .. " manip on the traits")
			expect.eq(t.manipRead, lv.ManipRead, name .. " manipRead on the traits")
		end
		expect.truthy(P.Dummy.ManipTurn.Yaw > 0 and P.Dummy.ManipTurn.Yaw <= 60, "yaw turn is a lean, not a pirouette")
		expect.truthy(P.Dummy.ManipTurn.Pitch > 0 and P.Dummy.ManipTurn.Pitch <= 45, "pitch turn")
		for seed = 1, 30 do
			local h = B.personality(seed).parryHabit
			expect.truthy(h >= 0 and h <= 0.4, "personalities guard early rather than late")
		end
		expect.eq(B.newMind(1, 0, 0.33).habit, 0.33, "a mind starts from its fighter's habit")
		expect.eq(B.newMind(1, 0, 9).habit, 1, "clamped")
	end)

	-- A bot that reads the swing centres its window (nothing escapes that); one
	-- that does not guards by habit. window = the rules' block window. An early
	-- guard goes up EarlyLead of it before the expected blow, so only the rest
	-- of it is left after: a drag longer than that lands. A late one goes up
	-- LateLead of it before: an accel that comes earlier than that beats it.
	-- (What a swing can really do against these is measured below, "unread
	-- guard".)
	test("an unread swing is parried by habit, early or late; a read one is centred", function()
		local window = P.Actions.Parry.windup + P.Actions.Parry.release + P.Parry.LateTolerance
		local centre = B.parryLead(P)
		expect.near(centre, window / 2, "centred lead")
		expect.truthy(B.EarlyLead > 0.5 and B.EarlyLead < 1, "an early guard is up before the blow, more than half its window")
		expect.truthy(B.LateLead > 0 and B.LateLead < 0.5, "a late guard is up before the blow too, but by less than half")
		local t = traits({ manipRead = 0.5 })
		local m = B.newMind(1, 0, 0)
		expect.near(B.parryLeadFor(m, t, scripted({ 0.49 }), P), centre, "roll under manipRead: reads it")
		expect.near(B.parryLeadFor(m, t, scripted({ 0.5 }), P), window * B.EarlyLead, "not read, early habit")
		m.habit = 1
		expect.near(B.parryLeadFor(m, t, scripted({ 0.5 }), P), window * B.LateLead, "not read, late habit")
		m.habit = 0.5
		expect.near(B.parryLeadFor(m, t, scripted({ 0.5 }), P), window * (B.EarlyLead + B.LateLead) / 2, "in between")
		-- without a level, Dummy.ManipRead decides
		local plain = traits({})
		expect.near(B.parryLeadFor(B.newMind(1, 0, 0), plain, scripted({ P.Dummy.ManipRead - 0.01 }), P), centre, "plain bot reads at Dummy.ManipRead")
		expect.near(B.parryLeadFor(B.newMind(1, 0, 0), plain, scripted({ P.Dummy.ManipRead }), P), window * B.EarlyLead, "else by habit")
		-- defend uses the lead it is given
		local plan = B.defend(threat({ lead = 0.3 }), traits({ chamberSkill = 0, parrySkill = 1, timingError = 0 }), scripted({ 0.99, 0, 0.5, 0.5, 0, 0 }), P)
		expect.near(plan.at, threat().hitAt - 0.3, "guard goes up the given lead before the blow")
	end)

	test("being dragged makes a bot guard later, being rushed sooner, by as much as it has a mind", function()
		local m = B.newMind(1, 0, 0.2)
		B.noteDragged(m)
		expect.near(m.habit, 0.5, "dragged: later")
		B.noteDragged(m)
		B.noteDragged(m)
		expect.eq(m.habit, 1, "capped at late")
		B.noteRushed(m)
		expect.near(m.habit, 0.7, "rushed: sooner")
		for _ = 1, 5 do
			B.noteRushed(m)
		end
		expect.eq(m.habit, 0, "capped at early")
		local dull = B.newMind(0, 0, 0.2)
		B.noteDragged(dull)
		expect.eq(dull.habit, 0.2, "no mind: no change")
		local half = B.newMind(0.5, 0, 0.2)
		B.noteDragged(half)
		expect.near(half.habit, 0.35, "half a mind: half the change")
	end)

	test("chooseManip: as often as the bot manipulates, never the same three times, never a thrust", function()
		local t = traits({ manip = 0.4 })
		local m = B.newMind(1)
		expect.eq(B.chooseManip(m, t, scripted({ 0.4 }), "Right", P), nil, "roll at the chance: a plain swing")
		expect.eq(B.chooseManip(m, t, scripted({ 0.39, 0.49 }), "Right", P), "Accel", "under it, first half: accel")
		expect.eq(B.chooseManip(m, t, scripted({ 0.39, 0.5 }), "Right", P), "Drag", "second half: drag")
		expect.eq(B.chooseManip(m, t, scripted({ 0, 0 }), "Stab", P), nil, "a thrust is never turned")
		expect.eq(B.chooseManip(m, t, scripted({ 0, 0 }), "Parry", P), nil, "nor a parry")
		m = B.newMind(1)
		expect.eq(B.chooseManip(m, t, scripted({ 0, 0 }), "Left", P), "Accel", "accel")
		expect.eq(B.chooseManip(m, t, scripted({ 0, 0 }), "Left", P), "Accel", "accel again")
		expect.eq(B.chooseManip(m, t, scripted({ 0, 0 }), "Left", P), "Drag", "the third is switched")
		expect.eq(#m.manips, 3, "remembered")
		expect.eq(B.chooseManip(B.newMind(1), traits({ manip = 0 }), scripted({ 0, 0 }), "Right", P), nil, "a bot that never does")
		local plain = B.chooseManip(B.newMind(1), traits({}), scripted({ P.Dummy.Manip - 0.01, 0 }), "Right", P)
		expect.eq(plain, "Accel", "without a level, Dummy.Manip decides")
	end)

	-- Swing geometry: when a blade really arrives ----------------------------------------------
	-- A blade's pose is fixed to its fighter's view (SwingMath, eye space), so
	-- when it reaches a target depends on how the fighter turns as it swings.
	-- The target is an R6 fighter at rest, standing level with the swinger,
	-- `d` studs root to root: boxes for its torso, head, arms and legs. The
	-- blade is the hitting line, base to tip and `edge` off the axis, as Sweep
	-- casts it, tried every millisecond of the release. The bots fight at 4.0
	-- to 4.9 studs plus the weapon's extra measure (BotBrain.extraMeasure, as
	-- BladesServer adds it).
	local BODY = { -- root frame: centre, half size
		{ Vector3.new(0, 0, 0), Vector3.new(1, 1, 0.5) }, -- torso
		{ Vector3.new(0, 1.5, 0), Vector3.new(1, 0.5, 0.5) }, -- head
		{ Vector3.new(-1.5, 0, 0), Vector3.new(0.5, 1, 0.5) }, -- arms
		{ Vector3.new(1.5, 0, 0), Vector3.new(0.5, 1, 0.5) },
		{ Vector3.new(-0.5, -2, 0), Vector3.new(0.5, 1, 0.5) }, -- legs
		{ Vector3.new(0.5, -2, 0), Vector3.new(0.5, 1, 0.5) },
	}
	local FIGHT = { 4.0, 4.45, 4.9 }
	local STRIKES = { "Right", "Left", "Overhead", "Under" }
	local function measureOf(weapon)
		return B.extraMeasure(W.geometry(weapon))
	end
	-- whether segment a..b crosses the box (slabs)
	local function crosses(a, b, centre, half)
		local t0, t1 = 0, 1
		local d = b - a
		for _, axis in { "X", "Y", "Z" } do
			local lo, hi = centre[axis] - half[axis], centre[axis] + half[axis]
			local o, v = a[axis], d[axis]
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
	-- whether the blade `t` seconds into `action` touches the target, the
	-- swinger's root at the origin turned `yaw` and looking `pitch` (radians)
	local function touches(action, t, weapon, g, d, yaw, pitch)
		local pose = SM.eyeFromRoot(CFrame.Angles(0, yaw, 0), pitch) * SM.poseAt(action, t, weapon)
		local a, b = pose * Vector3.new(0, g.edge, -g.base), pose * Vector3.new(0, g.edge, -g.tip)
		local root = Vector3.new(0, 0, -d)
		for _, box in BODY do
			if crosses(a, b, root + box[1], box[2]) then
				return true
			end
		end
		return false
	end
	-- seconds into the release of the first touch, turned yawAt(t) and
	-- pitchAt(t) (radians, t into the action); nil: it never touches
	local function contact(action, weapon, d, yawAt, pitchAt)
		local cfg = P.forWeapon(weapon).Actions[action]
		local g = W.geometry(weapon)
		for i = 0, math.floor(cfg.release * 1000) - 1 do
			local t = cfg.windup + i / 1000
			if touches(action, t, weapon, g, d, yawAt and yawAt(t) or 0, pitchAt and pitchAt(t) or 0) then
				return i / 1000
			end
		end
		return nil
	end
	-- The soonest and the latest first touch any turn can give, turning no
	-- more than `bound` degrees off the target and no faster than the turn
	-- cap: sideways for Right / Left, up or down for Overhead / Under. Every
	-- path on a 1-degree grid (a step is one degree at the cap); free to turn
	-- through the windup, where the blade hits nothing.
	local function bestTurns(action, weapon, d, bound)
		local PW = P.forWeapon(weapon)
		local cfg = PW.Actions[action]
		local cap = PW.TurnCap.Strike.Release
		local sideways = action == "Right" or action == "Left"
		local rate = if sideways then cap.X else cap.Y
		local g = W.geometry(weapon)
		local step = 1 / rate
		local reach = math.min(bound, math.floor(rate * cfg.windup))
		local open = {}
		for k = -bound, bound do
			open[k] = math.abs(k) <= reach
		end
		local soonest, latest
		for i = 0, math.floor(cfg.release / step) do
			local t = cfg.windup + i * step
			local nextOpen, touched = {}, false
			for k = -bound, bound do
				if open[k] or (i > 0 and (open[k - 1] or open[k + 1])) then
					local r = math.rad(k)
					if touches(action, t, weapon, g, d, if sideways then r else 0, if sideways then 0 else r) then
						touched = true
					else
						nextOpen[k] = true
					end
				end
			end
			if touched then
				soonest = soonest or i * step
				latest = i * step
			end
			open = nextOpen
		end
		return soonest, latest
	end
	-- A weapon's measure: the blade-length rule the personalities' ranges were
	-- tuned with (0.85 studs per stud of blade past 2.9415), capped so the far
	-- end of the range stays inside the weapon's reach. The three two-handed
	-- weapons keep the rule; the messer, short and held close in, is capped.
	test("extraMeasure: the blade-length rule, never past the weapon's reach", function()
		W.refresh()
		for _, weapon in P.WeaponOrder do
			local g = W.geometry(weapon)
			local byBlade = (g.tip - 2.9415) * 0.85
			local cap = g.reach - 4.9 - B.ReachSpare
			local m = B.extraMeasure(g)
			expect.truthy(m <= cap + 1e-9, weapon .. ": the far end of the range is inside its reach")
			expect.truthy(m <= byBlade + 1e-9, weapon .. ": never further than its blade gives")
			if weapon == "Messer" then
				expect.truthy(m < byBlade - 0.1, weapon .. ": capped, nearer than its blade alone gives")
			else
				expect.near(m, byBlade, weapon .. " keeps its tuned measure", 1e-9)
			end
		end
		expect.eq(B.FarRange, 4.9, "the far end of the personalities' range")
		local t = B.personality(12345)
		expect.truthy(t.range >= 4.0 and t.range <= B.FarRange, "a personality's range is within it")
	end)

	-- hitEta is where bots centre their guards: a plain strike's blade must
	-- really first touch a fighter at their fighting distance about then.
	test("hitEta: a plain strike's blade arrives when bots expect it, with every weapon", function()
		for _, weapon in P.WeaponOrder do
			local PW = P.forWeapon(weapon)
			for _, action in STRIKES do
				local eta = B.hitEta(action, 0, PW)
				for _, base in FIGHT do
					local what = string.format("%s %s at %.2f", weapon, action, base)
					local at = contact(action, weapon, base + measureOf(weapon))
					expect.truthy(at, what .. " reaches")
					expect.near(at, eta, what, 0.02)
				end
			end
		end
	end)

	-- manipRange: an accel or a drag steps in to NearRange (held RangeSlack
	-- nearer, plus the weapon's measure); a plain swing, a stab or a parry
	-- keeps its own range, and nothing steps out from a nearer one.
	test("manipRange: an accel or a drag steps in to NearRange, never out", function()
		for _, extra in { 0, 0.4 } do
			local hold = B.NearRange - B.RangeSlack + extra
			expect.eq(B.manipRange(nil, 4.6 + extra, extra), 4.6 + extra, "a plain swing keeps its range")
			expect.eq(B.manipRange("Feint", 4.6 + extra, extra), 4.6 + extra, "anything else too")
			expect.near(B.manipRange("Accel", 4.6 + extra, extra), hold, "an accel steps in")
			expect.near(B.manipRange("Drag", B.FarRange + extra, extra), hold, "a drag steps in")
			expect.eq(B.manipRange("Drag", B.NearRange - 0.5 + extra, extra), B.NearRange - 0.5 + extra, "never out from nearer")
		end
	end)

	-- The footwork as BladesServer moves a swinging bot (steer, the movement
	-- rules' phase speeds and lunge, the eased walk; 60 frames a second, the
	-- opponent standing): from the far end of the fighting range a bot's
	-- accel or drag is in near NearRange by the release and holds there
	-- through it, wherever its blade lands; a plain swing takes only its own
	-- 0.3-stud step. Measured: at most 3.83 at the release (the shorter the
	-- windup, the further out), 3.52 to 3.64 from 0.1 s in; a plain swing 4.8.
	test("footwork: a manipulating bot steps in to NearRange as it swings", function()
		-- base (root to root less the measure) every frame of the swing
		local function walked(action, weapon, kind, start)
			local PW = P.forWeapon(weapon)
			local M = PW.Movement or P.Movement
			local cfg = PW.Actions[action]
			local extra = measureOf(weapon)
			local s = R.new(0, PW)
			R.input(s, action, 0, 1, PW)
			local pos, opp = Vector3.new(0, 0, start + extra), Vector3.zero
			local vel, smooth = Vector3.zero, 1
			local frame = 1 / 60
			local bases = {}
			for k = 0, math.ceil((cfg.windup + cfg.release) / frame) do
				local t = k * frame
				local range = B.manipRange(kind, start - 0.3 + extra, extra) -- a plain swing's own step: 0.3
				local v = B.steer({ pos = pos, opp = opp, center = Vector3.zero, radius = 100, range = range, speed = M.WalkSpeed, circle = 0 })
				local forward = if v.Magnitude > 0.1 then (opp - pos).Unit:Dot(v.Unit) else nil
				local mult, eased = R.moveStep(smooth, s, t, frame, PW, forward, nil)
				smooth = eased
				local cap = M.WalkSpeed * eased
				if v.Magnitude > cap then
					v = if cap > 1e-6 then v.Unit * cap else Vector3.zero
				end
				vel = B.accelerate(vel, v, frame, B.MoveAccelTime)
				pos = B.stepPosition(pos, vel * (if eased > 1e-6 then mult / eased else 1), frame, Vector3.zero, 100, { opp }, B.MinSeparation)
				bases[k] = (opp - pos).Magnitude - extra
			end
			return function(t)
				return bases[math.min(math.floor(t / frame + 0.5), #bases)]
			end
		end
		for _, weapon in P.WeaponOrder do
			local PW = P.forWeapon(weapon)
			for _, action in STRIKES do
				local cfg = PW.Actions[action]
				local what = string.format("%s %s", weapon, action)
				local plainAt = walked(action, weapon, nil, B.FarRange)
				local touch = contact(action, weapon, plainAt(cfg.windup) + measureOf(weapon))
				expect.truthy(touch, what .. ": a plain swing lands")
				local plainBase = plainAt(cfg.windup + touch)
				expect.truthy(plainBase >= B.FarRange - 0.3 - 0.05, string.format("%s: a plain swing keeps its own step (%.2f)", what, plainBase))
				for _, kind in { "Accel", "Drag" } do
					local at = walked(action, weapon, kind, B.FarRange)
					expect.truthy(at(cfg.windup) <= B.NearRange + 0.25, string.format("%s %s: in by the release (%.2f)", what, kind, at(cfg.windup)))
					local lo, hi = math.huge, -math.huge
					for t = cfg.windup + 0.1, cfg.windup + cfg.release, 1 / 60 do
						lo, hi = math.min(lo, at(t)), math.max(hi, at(t))
					end
					expect.truthy(lo >= B.NearRange - 0.1 and hi <= B.NearRange + 0.1, string.format("%s %s: at NearRange through the release (%.2f to %.2f)", what, kind, lo, hi))
					-- and nearer than a plain swing would be wherever its blade lands
					expect.truthy(hi <= plainBase - 0.4, what .. " " .. kind .. ": nearer than a plain swing")
				end
			end
		end
	end)

	-- Reading a swing on its way ---------------------------------------------------------

	-- lungeReach is the half-sine pulse's extra distance, as the movement rules move it.
	test("lungeReach: the studs a release lunge adds", function()
		local L = P.Movement.Lunge
		for _, speed in { 6, 11.2, 16 } do
			local sum, frame = 0, 1 / 600
			for x = 0, L.Time, frame do
				sum += speed * (L.Scale - 1) * math.sin(math.pi * x / L.Time) * frame
			end
			expect.near(B.lungeReach(P, speed), sum, "speed " .. speed, 0.01)
		end
		expect.eq(B.lungeReach(P, 0), 0, "standing")
		expect.eq(B.lungeReach(P, -4), 0, "backing")
	end)

	test("readGoal, contactDistance and laggedRead", function()
		expect.near(B.readGoal(10, 200, 0.2), 50, "turning on")
		expect.eq(B.readGoal(70, 300, 0.3), B.ReadTurnMax, "no further than ReadTurnMax")
		expect.eq(B.readGoal(-70, -300, 0.3), -B.ReadTurnMax, "either way")
		expect.near(B.readGoal(10, 200, -1), 10, "nothing left")
		expect.near(B.contactDistance(6, 4, 0.5, 0.8), 6 - 2 - 0.8 - B.ContactSlack, "closing")
		expect.near(B.contactDistance(5, -4, 0.5, 0), 7 - B.ContactSlack, "parting")
		expect.eq(B.contactDistance(3, 12, 0.5, 1), B.MinSeparation, "never through them")
		local reads = { { at = 1.0, hit = 2 }, { at = 1.1, hit = 2.1 }, { at = 1.2, hit = 1.9 }, { at = 1.3, hit = nil } }
		expect.eq(B.laggedRead(reads, 1.25, 0.1).at, 1.1, "the newest old enough")
		expect.eq(#reads, 3, "older ones dropped")
		expect.eq(B.laggedRead(reads, 1.12, 0.5).at, 1.1, "none old enough: the oldest")
		expect.eq(B.laggedRead({}, 1, 0.1), nil, "none")
	end)

	test("evadeChance: its level's, bent by its agility, within 0 and 1", function()
		expect.near(B.evadeChance(traits({ evade = 0.4, agility = 1.25 }), P), 0.5, "agile")
		expect.near(B.evadeChance(traits({ evade = 0.4, agility = 0.75 }), P), 0.3, "heavy-footed")
		expect.eq(B.evadeChance(traits({ evade = 0.9, agility = 1.25 }), P), 1, "capped")
		local plain = traits({ agility = 1 })
		plain.evade = nil
		expect.near(B.evadeChance(plain, P), P.Dummy.Evade, "no level: Dummy.Evade")
		for _, name in P.Dummy.LevelOrder do
			local lv = P.Dummy.Levels[name]
			expect.truthy(lv.Evade and lv.Evade >= 0 and lv.Evade <= 1, name .. " has an Evade")
			expect.truthy(lv.Footwork and lv.Footwork >= 0 and lv.Footwork <= 1, name .. " has a Footwork")
		end
		local prev = nil
		for _, name in P.Dummy.LevelOrder do
			local lv = P.Dummy.Levels[name]
			if prev then
				expect.truthy(lv.Evade > prev.Evade and lv.Footwork > prev.Footwork, name .. " is lighter on its feet")
			end
			prev = lv
		end
		local s = B.skilled(B.personality(3), P.Dummy.Levels.Hard)
		expect.eq(s.evade, P.Dummy.Levels.Hard.Evade, "skilled carries Evade")
		expect.eq(s.footwork, P.Dummy.Levels.Hard.Footwork, "skilled carries Footwork")
		local a = B.personality(3).agility
		expect.truthy(a >= 0.75 and a <= 1.25, "a personality's agility")
	end)

	-- The step out as BladesServer makes it (steer at the evade range and
	-- pace, the movement rules' backpedal and phase speeds, the eased walk; 60
	-- frames a second) against a swing whose fighter walks in at a steady
	-- speed and lunges at the release. Whenever canEvade says the step makes
	-- it pass short, the blade must touch nowhere in the release (with
	-- every weapon, strike and stab); and from the edge of reach against a
	-- fighter standing or stepping in slowly, it does say so. Also as a
	-- player sees it: the bot where it stood ViewLag ago (canEvade's lag).
	test("evade: whenever canEvade says a back step makes it miss, the blade passes short", function()
		local frame = 1 / 60
		local said, sure = 0, 0
		local worst = math.huge
		for _, weapon in P.WeaponOrder do
			local PW = P.forWeapon(weapon)
			local M = PW.Movement
			local L = M.Lunge
			local g = W.geometry(weapon)
			for _, action in { "Right", "Left", "Overhead", "Under", "Stab" } do
				local cfg = PW.Actions[action]
				local ends = cfg.windup + cfg.release
				for _, lag in { 0, B.ViewLag } do
				for _, react in { 0.12, 0.3 } do
					for _, closing in { 0, 4, 8, 12.8 } do
						for start = g.reach - 0.5, g.reach + 2.5, 0.25 do
							-- the attacker's distance walked in by time t (its lunge rides on its step)
							local function walked(t)
								local d = closing * t
								local into = t - cfg.windup
								if into > 0 then
									local x = math.min(into, L.Time)
									d += closing * (L.Scale - 1) * L.Time / math.pi * (1 - math.cos(math.pi * x / L.Time))
								end
								return d
							end
							local dNow = start - walked(react)
							local ev = {
								lag = lag,
								dist = dNow,
								closing = closing,
								back = M.WalkSpeed * M.Back,
								left = ends - react,
								lunge = B.lungeReach(PW, closing),
								reach = g.reach,
								room = 100,
							}
							if dNow > B.MinSeparation and B.canEvade(ev) then
								said += 1
								-- the bot, at rest until it reacts, then stepping out
								local s = R.new(0, PW)
								local pos, vel, smooth = 0, 0, 1 -- its distance walked back
								local range = B.evadeRange(ev)
								local touched, closest = false, math.huge
								local past = {} -- its distance walked back, frame by frame
								local function shown(ts)
									local k0 = math.floor((ts - lag) / frame)
									return if k0 < 0 then 0 else (past[math.min(k0, #past)] or 0)
								end
								local k = 0
								local t = 0
								while t < ends do
									local dist = start - walked(t) + pos
									if t >= react then
										local opp = Vector3.zero
										local me = Vector3.new(0, 0, dist)
										local v = B.steer({ pos = me, opp = opp, center = Vector3.zero, radius = 1000, range = math.max(range, dist), speed = M.WalkSpeed, pace = B.EvadePace, circle = 0 })
										local forward = if v.Magnitude > 0.1 then -v.Unit.Z else nil
										local mult, eased = R.moveStep(smooth, s, t, frame, PW, forward, nil)
										smooth = eased
										local cap = M.WalkSpeed * eased
										if v.Magnitude > cap then
											v = v.Unit * cap
										end
										local nv = B.accelerate(Vector3.new(0, 0, vel), v, frame, B.MoveAccelTime)
										vel = nv.Z
										pos += vel * (if eased > 1e-6 then mult / eased else 1) * frame
									end
									past[k] = pos
									-- (four looks a frame: a blade sweeps half a stud or more in one)
									for sub = 0, 3 do
										local ts = t + sub * frame / 4
										if ts >= cfg.windup and ts < ends then
											local d = start - walked(ts) + (if lag > 0 then shown(ts) else pos)
											closest = math.min(closest, d)
											if touches(action, ts, weapon, g, d, 0, 0) then
												touched = true
											end
										end
									end
									k += 1
									t = k * frame
								end
								expect.falsy(touched, string.format("%s %s from %.2f, closing %g, seen at %.2f s: it said the step out makes it miss", weapon, action, start, closing, react))
								worst = math.min(worst, closest - g.reach)
								if closing <= 4 and start <= g.reach + 0.5 and react <= 0.12 then
									sure += 1
								end
							elseif lag == 0 and closing == 0 and react <= 0.12 and start >= g.reach - 0.25 and start <= g.reach + 0.5 then
								error(string.format("%s %s from %.2f standing: a step out should do it", weapon, action, start))
							end
						end
					end
				end
				end
			end
		end
		expect.truthy(said > 100, "it says so often enough to matter (" .. said .. ")")
		return string.format("%d step-outs checked, %d from the edge of reach; nearest in the release %.2f studs off reach (the blade already past)", said, sure, worst)
	end)

	-- Why guarding by habit loses to manipulation: an unread early guard is
	-- still up for a plain strike but closes before a good drag lands; an
	-- unread late guard is up in time for a plain strike but not for a good
	-- accel; a read (centred) guard covers the first touch of any turn. Good:
	-- up to 60 degrees off the opponent, at the turn cap; any: up to 90.
	-- Sideways strikes from the middle of the bots' range (a turn up or down
	-- hardly hurries an Overhead or Under). A plain strike keeps 0.04 s of the
	-- window either side, room for the bot's own timing error.
	test("unread guard: an early one loses to a good drag, a late one to a good accel, neither to a plain strike", function()
		local window = P.Actions.Parry.windup + P.Actions.Parry.release + P.Parry.LateTolerance
		for _, weapon in P.WeaponOrder do
			local PW = P.forWeapon(weapon)
			local d = 4.45 + measureOf(weapon)
			for _, action in { "Right", "Left" } do
				local what = weapon .. " " .. action
				local eta = B.hitEta(action, 0, PW)
				local earlyCloses = eta + window * (1 - B.EarlyLead)
				local lateOpens = eta - window * B.LateLead
				local plain = contact(action, weapon, d)
				expect.truthy(plain <= earlyCloses - 0.04, what .. ": an early guard is still up for a plain strike")
				expect.truthy(plain >= lateOpens + 0.04, what .. ": a late guard is up in time for a plain strike")
				local soonest, latest = bestTurns(action, weapon, d, 60)
				expect.truthy(latest >= earlyCloses + 0.02, string.format("%s: a good drag lands %.3f, after an early guard closes (%.3f)", what, latest, earlyCloses))
				expect.truthy(soonest <= lateOpens - 0.02, string.format("%s: a good accel lands %.3f, before a late guard is up (%.3f)", what, soonest, lateOpens))
				local anySoonest, anyLatest = bestTurns(action, weapon, d, 90)
				expect.truthy(anySoonest >= eta - window / 2 and anyLatest <= eta + window / 2, what .. ": a read guard covers any turn")
			end
		end
	end)

	-- A failed roll means no defence at all.
	test("defend sometimes does nothing", function()
		local t = traits({ chamberSkill = 0.1, parrySkill = 0.6 })
		local plan = B.defend(threat(), t, scripted({ 0.95, 0.95 }), P)
		expect.eq(plan, nil, "plan")
	end)

	-- A chamber answers with the same attack, started so that it begins after
	-- the incoming one and within Chamber.Window of the hit.
	test("defend chambers with the matching attack in the chamber window", function()
		local t = traits({ chamberSkill = 1, timingError = 0.05 })
		local plan = B.defend(threat({ action = "Overhead" }), t, scripted({ 0, 0.5, 0.5 }), P)
		expect.eq(plan.kind, "Chamber", "kind")
		expect.eq(plan.input, "Overhead", "same strike")
		expect.truthy(10.6 - plan.at <= P.Chamber.Window and plan.at <= 10.6, "begins within the window")
		-- the matching attack really chambers by the rules
		expect.truthy(R.chambers("Overhead", plan.input, P), "rules agree")
	end)

	-- No chamber while busy: a chamber needs a fresh attack.
	test("defend does not chamber while busy", function()
		local t = traits({ chamberSkill = 1, parrySkill = 1 })
		local plan = B.defend(threat({ free = false }), t, scripted({ 0, 0.5, 0.5 }), P)
		expect.eq(plan.kind, "Parry", "kind")
	end)

	-- A plan is never scheduled in the past.
	test("defend never plans before now", function()
		local t = traits({ chamberSkill = 0, parrySkill = 1 })
		local plan = B.defend(threat({ t = 10.55 }), t, scripted({ 0.99, 0, 0, 0 }), P)
		expect.truthy(plan.at >= 10.55, "at " .. plan.at)
	end)

	-- The lead centres the block window (press to parryUntil + LateTolerance)
	-- on the expected hit, so an early and a late error are forgiven alike.
	test("parryLead centres the block window on the hit", function()
		local block = P.Actions.Parry.windup + P.Actions.Parry.release + P.Parry.LateTolerance
		expect.near(B.parryLead(P), block / 2, "lead")
		local t = traits({ chamberSkill = 0, parrySkill = 1, timingError = 0.1 })
		local plan = B.defend(threat({ t = 9 }), t, scripted({ 0.99, 0, 0.5, 0.5 }), P)
		expect.near(plan.at, 10.6 - B.parryLead(P), "no error: pressed at hit - lead")
	end)

	-- A bot parry timed by defend really blocks by the rules, even at the
	-- widest timing error a personality can have, for a strike and a stab.
	test("a planned parry blocks the attack under the rules", function()
		for _, action in { "Right", "Stab" } do
			for _, roll in { 0, 0.5, 1 } do
				local cfg = P.Actions[action]
				local att = R.new(0, P)
				R.input(att, action, 0, 1, P)
				local hitAt = B.hitEta(action, cfg.windup, P)
				local t = traits({ chamberSkill = 0, parrySkill = 1, timingError = 0.14 })
				local plan = B.defend(threat({ t = 0.2, action = action, hitAt = hitAt }), t, scripted({ 0.99, 0, roll, roll }), P)
				local def = R.new(0, P)
				expect.eq(R.input(def, "Parry", plan.at, 1, P).kind, "Start", action .. " parry starts")
				local out = R.resolveHit(att, def, hitAt, true, P)
				expect.eq(out.kind, "Parried", string.format("%s roll %g (pressed %.3f before the hit)", action, roll, hitAt - plan.at))
			end
		end
	end)

	-- hitEta lands inside the incoming attack's release.
	test("hitEta is inside the release window", function()
		for action, cfg in P.Actions do
			if cfg.kind ~= "Parry" then
				local eta = B.hitEta(action, 5, P)
				expect.truthy(eta > 5 and eta < 5 + cfg.release, action)
			end
		end
	end)

	-- A plan answering an attack that has since changed (feint, morph) still
	-- goes ahead until the bot notices the change, then is dropped.
	test("keepPlan: baited until the change is noticed", function()
		expect.truthy(B.keepPlan("1:Right:0", "1:Right:0", 0, 0.2, 5), "same attack")
		expect.truthy(B.keepPlan("1:Right:0", nil, 5.0, 0.2, 5.1), "feinted, not noticed yet")
		expect.falsy(B.keepPlan("1:Right:0", nil, 5.0, 0.2, 5.25), "feint noticed")
		expect.falsy(B.keepPlan("1:Right:0", "1:Stab:0.1", 5.0, 0.2, 5.3), "morph noticed")
	end)

	-- Offence ---------------------------------------------------------------------------

	-- A riposte has no follow-up trick (the rules would refuse a feint or morph).
	test("chooseAttack: no tricks on a riposte", function()
		local t = traits({ feint = 1, morph = 0, combo = 0 })
		local action, follow = B.chooseAttack(t, scripted({ 0.9, 0.9, 0 }), true, 100, P)
		expect.truthy(P.Actions[action] and P.Actions[action].kind ~= "Parry", "an attack")
		expect.eq(follow, nil, "follow")
	end)

	-- Feints are planned inside the feint window (before windup - Feint.Cutoff).
	test("chooseAttack: a feint falls inside the feint window", function()
		local t = traits({ stab = 0, feint = 1, morph = 0, combo = 0 })
		local action, follow = B.chooseAttack(t, scripted({ 0.9, 0.9, 0, 1 }, { 1 }), false, 100, P)
		expect.eq(follow.input, "Feint", "follow")
		local cfg = P.Actions[action]
		expect.truthy(cfg.windup * follow.frac < cfg.windup - P.Feint.Cutoff, "inside the window")
		-- and the rules accept it there
		local s = R.new(0, P)
		R.input(s, action, 0, 1, P)
		expect.eq(R.classify(s, "Feint", cfg.windup * follow.frac, P), "Feint", "rules")
	end)

	-- A morph switches attack type, inside the morph window.
	test("chooseAttack: a morph switches kind inside the morph window", function()
		local t = traits({ stab = 0, feint = 0, morph = 1, combo = 0 })
		local action, follow = B.chooseAttack(t, scripted({ 0.9, 0.9, 0, 1 }, { 2 }), false, 100, P)
		expect.truthy(follow and follow.frac, "morph planned")
		expect.truthy(P.Actions[follow.input].kind ~= P.Actions[action].kind, "other kind")
		local s = R.new(0, P)
		R.input(s, action, 0, 1, P)
		expect.eq(R.classify(s, follow.input, P.Actions[action].windup * follow.frac, P), "Morph", "rules")
	end)

	-- Without the stamina for it, no feint is planned.
	test("chooseAttack: no feint without the stamina", function()
		local t = traits({ feint = 1, morph = 0, combo = 0 })
		local _, follow = B.chooseAttack(t, scripted({ 0.9, 0.9, 0 }), false, P.Stamina.MissCost.Strike + 5, P)
		expect.eq(follow, nil, "follow")
	end)

	-- A combo follow-up is an attack.
	test("chooseAttack: a combo chains an attack", function()
		local t = traits({ feint = 0, morph = 0, combo = 1 })
		local _, follow = B.chooseAttack(t, scripted({ 0.9, 0.9, 0.5, 0.9, 0.9 }), false, 100, P)
		expect.truthy(follow and follow.combo, "combo")
		expect.truthy(P.Actions[follow.input] and P.Actions[follow.input].kind ~= "Parry", "attack")
	end)

	-- Every attack the bot picks is a real attack, and stabs appear at about the stab share.
	test("chooseAttack picks real attacks with about the stab share", function()
		local t = traits({ stab = 0.3 })
		local rng = Random.new(7)
		local stabs = 0
		for _ = 1, 2000 do
			local action = B.chooseAttack(t, rng, false, 100, P)
			local cfg = P.Actions[action]
			expect.truthy(cfg and cfg.kind ~= "Parry", "attack " .. tostring(action))
			if action == "Stab" then
				stabs += 1
			end
		end
		expect.near(stabs / 2000, 0.3, "stab share", 0.04)
	end)

	-- The idle gap stays around the tempo.
	test("attackGap is within half to one and a half tempo", function()
		local t = traits({ tempo = 1 })
		expect.near(B.attackGap(t, scripted({ 0 })), 0.5, "min")
		expect.near(B.attackGap(t, scripted({ 1 })), 1.5, "max")
	end)

	-- Score text format of the contract.
	test("scoreText is 'A n : m B'", function()
		expect.eq(B.scoreText("Dummy2", 3, 1, "Dummy3"), "Dummy2 3 : 1 Dummy3")
	end)

	local report = table.concat(lines, "\n") .. string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests

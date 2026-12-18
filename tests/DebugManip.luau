--!nonstrict
-- Tests for the debug menu's drag / accel measure
-- (StarterPlayerScripts.DebugManip). Runs in Edit mode on a fresh clone:
--   local T = require(game.ServerStorage.BladesTests.DebugManip:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- The plain arrival and the timings come from BotBrain and Config, as the
-- debug menu takes them.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local m = StarterPlayer.StarterPlayerScripts:FindFirstChild("DebugManip")
	assert(m and m:IsA("ModuleScript"), "missing StarterPlayerScripts.DebugManip")
	local blades = ReplicatedStorage:WaitForChild("Blades")
	return require(m:Clone()), require(blades.Config), require(blades.BotBrain)
end

local expect = {}
function expect.eq(a, b, what)
	if a ~= b then
		error(string.format("%sexpected %s, got %s", what and (what .. ": ") or "", tostring(b), tostring(a)), 2)
	end
end
function expect.near(a, b, what, tol)
	tol = tol or 1e-6
	if typeof(a) ~= "number" or math.abs(a - b) > tol then
		error(string.format("%sexpected %s (+-%g), got %s", what and (what .. ": ") or "", tostring(b), tol, tostring(a)), 2)
	end
end
function expect.truthy(v, what)
	if not v then
		error(what or "expected a truthy value", 2)
	end
end
local function has(text, part, what)
	if type(text) ~= "string" or not string.find(text, part, 1, true) then
		error(string.format("%s: %q not in %q", what or "text", part, tostring(text)), 2)
	end
end

function Tests.run()
	local M, P, BotBrain = load()
	local passed, failed, lines = 0, 0, {}
	local function test(name, fn)
		local ok, err = pcall(fn)
		if ok then
			passed += 1
			table.insert(lines, "[ ok ] " .. name)
		else
			failed += 1
			table.insert(lines, "[FAIL] " .. name .. " | " .. tostring(err))
		end
	end

	local function plainAt(action)
		return BotBrain.hitEta(action, 0, P)
	end

	test("a swing that arrives where a plain one does is plain", function()
		local cfg = P.Actions.Right
		local m = M.measure("Right", plainAt("Right") / cfg.release, cfg.release, plainAt("Right"), nil)
		expect.eq(m.label, "plain", "label")
		expect.near(m.shift, 0, "shift")
		expect.near(m.plain, BotBrain.HitShare.Right, "the plain share is BotBrain's")
		local edge = M.measure("Right", (plainAt("Right") + M.Plain - 0.001) / cfg.release, cfg.release, plainAt("Right"), nil)
		expect.eq(edge.label, "plain", "just inside the band")
	end)

	test("earlier is an accel, later a drag, by the shift in seconds", function()
		local cfg = P.Actions.Overhead
		local at = plainAt("Overhead")
		local early = M.measure("Overhead", (at - 0.08) / cfg.release, cfg.release, at, nil)
		expect.eq(early.label, "ACCEL", "early")
		expect.near(early.shift, -0.08, "early shift")
		local late = M.measure("Overhead", (at + 0.12) / cfg.release, cfg.release, at, nil)
		expect.eq(late.label, "DRAG", "late")
		expect.near(late.shift, 0.12, "late shift")
	end)

	test("a thrust is early or late, never an accel or a drag", function()
		local cfg = P.Actions.Stab
		local at = plainAt("Stab")
		expect.eq(M.measure("Stab", (at - 0.06) / cfg.release, cfg.release, at, nil).label, "early", "early")
		expect.eq(M.measure("Stab", (at + 0.06) / cfg.release, cfg.release, at, nil).label, "late", "late")
		expect.eq(M.measure("Stab", at / cfg.release, cfg.release, at, nil).label, "plain", "plain")
	end)

	test("releaseShare runs from windup through recovery", function()
		local cfg = { windup = 0.5, release = 0.4, recovery = 0.6 }
		expect.near(M.releaseShare("Release", 0.25, cfg), 0.25, "in release")
		expect.near(M.releaseShare("Windup", 1, cfg), 0, "release about to open")
		expect.near(M.releaseShare("Windup", 0.8, cfg), -0.25, "0.1 s before it opens")
		expect.near(M.releaseShare("Recovery", 0, cfg), 1, "release just closed")
		expect.near(M.releaseShare("Recovery", 0.5, cfg), 1.75, "0.3 s after it closed")
		expect.eq(M.releaseShare("Idle", 0, cfg), nil, "idle")
		expect.eq(M.releaseShare("Release", nil, cfg), nil, "no progress")
	end)

	test("the turn is counted along the blade's travel", function()
		local t = M.new()
		local who = {}
		-- a Right strike's blade travels to the fighter's left (+yaw)
		t:sample(who, 1, "Right", 10, 0)
		t:sample(who, 1, "Right", 25, 0)
		expect.near(t:turn(who).now, 15, "turned with the blade")
		t:sample(who, 1, "Right", -20, 0)
		local turn = t:turn(who)
		expect.near(turn.now, -30, "now against it")
		expect.near(turn.peak, -30, "the furthest it got")
		t:sample(who, 1, "Right", 12, 0)
		turn = t:turn(who)
		expect.near(turn.now, 2, "came back through")
		expect.near(turn.peak, -30, "the peak is kept")
		-- a Left strike's travels the other way
		local other = {}
		t:sample(other, 1, "Left", 0, 0)
		t:sample(other, 1, "Left", 20, 0)
		expect.near(t:turn(other).now, -20, "left turn is against a Left strike")
	end)

	test("pitch carries an Overhead and an Under", function()
		local t = M.new()
		local a, b = {}, {}
		t:sample(a, 1, "Overhead", 0, 5)
		t:sample(a, 1, "Overhead", 30, -15) -- looks down 20: with the blade; the yaw does not count
		expect.near(t:turn(a).now, 20, "overhead")
		t:sample(b, 1, "Under", 0, 0)
		t:sample(b, 1, "Under", 0, -10)
		expect.near(t:turn(b).now, -10, "under")
	end)

	test("a heading through +-180 is one small turn", function()
		local t = M.new()
		local who = {}
		t:sample(who, 1, "Right", 175, 0)
		t:sample(who, 1, "Right", -175, 0)
		expect.near(t:turn(who).now, 10, "ten degrees left")
	end)

	test("a new swing starts from nothing; a thrust gives yaw and pitch", function()
		local t = M.new()
		local who = {}
		t:sample(who, 1, "Right", 0, 0)
		t:sample(who, 1, "Right", 40, 0)
		t:sample(who, 2, "Left", 40, 0)
		expect.near(t:turn(who).peak, 0, "the old swing's turn is gone")
		expect.eq(t:turn(who, 1), nil, "asked for the old swing")
		expect.eq(t:turn({}), nil, "an unknown fighter")
		t:sample(who, 3, "Stab", 0, 0)
		t:sample(who, 3, "Stab", 6, -4)
		local turn = t:turn(who, 3)
		expect.eq(turn.peak, nil, "no travel")
		expect.near(turn.yaw, 6, "yaw")
		expect.near(turn.pitch, -4, "pitch")
		t:forget(who)
		expect.eq(t:turn(who), nil, "forgotten")
	end)

	test("a parried swing is the one before its start was rewritten", function()
		local t = M.new()
		local who = {}
		-- swing 100.0 is sampled until 0.80 s, turning against the blade
		t:sample(who, 100.0, "Right", 0, 0, 10.00)
		t:sample(who, 100.0, "Right", -30, 0, 10.80)
		-- nothing rewritten yet: the swing itself
		expect.eq(t:contact(who, 10.81).id, 100.0, "the current swing")
		-- the parry rewrites its start; the next frame sees a "new" swing
		t:sample(who, 100.38, "Right", -30, 0, 10.82)
		local c = t:contact(who, 10.83)
		expect.eq(c.id, 100.0, "the swing before")
		expect.near(c.turn.peak, -30, "with its turn")
		-- a real new swing of the same action, long after: itself
		t:sample(who, 103.0, "Right", 0, 0, 13.00)
		t:sample(who, 103.0, "Right", 5, 0, 13.70)
		expect.eq(t:contact(who, 13.71).id, 103.0, "a later swing")
		-- another action straight after is never the old swing
		local other = {}
		t:sample(other, 1, "Right", 0, 0, 1.00)
		t:sample(other, 2, "Left", 0, 0, 1.02)
		expect.eq(t:contact(other, 1.03).id, 2, "another action")
		expect.eq(t:contact({}, 0), nil, "an unknown fighter")
	end)

	test("the log line says who, what, how much and the turn", function()
		local cfg = P.Actions.Right
		local at = plainAt("Right")
		local m = M.measure("Right", (at + 0.112) / cfg.release, cfg.release, at, { peak = -38.2, now = 4.4, yaw = 4.4, pitch = 0 })
		local text = M.text("Dummy2", m)
		has(text, "SWING     Dummy2 Right  DRAG +112 ms", "head")
		has(text, "plain 57%", "the plain share")
		has(text, "turn peak -38 now +4", "turn")
		local stab = M.measure("Stab", 0.3, P.Actions.Stab.release, plainAt("Stab"), { yaw = 6, pitch = -4 })
		has(M.text("You", stab), "turn yaw +6 pitch -4", "a thrust's turn")
		has(M.text("You", M.measure("Left", 0.2, 0.42, at, nil)), "ACCEL -", "no turn known")
	end)

	-- Where a plain blade first reaches the target, from how far apart the two
	-- stand: a thrust reaches a near target early in its release and a far one
	-- late; a strike's share stays near BotBrain's constant across the bots'
	-- fighting distance (4.0 to 4.9 studs plus the weapon's measure), as the
	-- "hitEta" test of tests/BotBrain.luau measures it (within 0.02 s).
	local Weapons = require(ReplicatedStorage.Blades.Weapons)
	local function measureOf(weapon)
		return BotBrain.extraMeasure(Weapons.geometry(weapon))
	end

	test("plainShare: a near thrust arrives sooner than a far one", function()
		for _, weapon in P.WeaponOrder do
			local m = measureOf(weapon)
			local near = M.plainShare("Stab", weapon, 3.5 + m)
			local mid = M.plainShare("Stab", weapon, 4.45 + m)
			local far = M.plainShare("Stab", weapon, 4.9 + m)
			expect.truthy(near and mid and far, weapon .. ": a thrust reaches across the bots' range")
			expect.truthy(near < mid and mid < far, string.format("%s: near %.3f < mid %.3f < far %.3f", weapon, near, mid, far))
			expect.truthy(near >= 0 and far <= 1, weapon .. ": inside the release")
		end
	end)

	test("plainShare: a strike's share stays near BotBrain's across the bots' range", function()
		for _, weapon in P.WeaponOrder do
			local PW = P.forWeapon(weapon)
			for _, action in { "Right", "Left", "Overhead", "Under" } do
				local tol = 0.02 / PW.Actions[action].release + 0.001
				for _, base in { 4.0, 4.45, 4.9 } do
					local share = M.plainShare(action, weapon, base + measureOf(weapon))
					expect.near(share, BotBrain.HitShare[action], string.format("%s %s at %.2f", weapon, action, base), tol)
				end
			end
		end
	end)

	test("plainShare: nothing to tell out of reach or for an unknown action", function()
		expect.eq(M.plainShare("Stab", nil, 40), nil, "far out of reach")
		expect.eq(M.plainShare("Right", nil, 40), nil, "a strike far out of reach")
		expect.eq(M.plainShare("Nothing", nil, 4), nil, "an unknown action")
		expect.eq(M.plainShare("Stab", nil, 0 / 0), nil, "no distance")
		-- a target standing well above or below is harder to reach
		local level = M.plainShare("Stab", nil, 4.4)
		expect.truthy(level, "level")
		expect.eq(M.plainShare("Stab", nil, 4.4, 12), nil, "high above: out of reach")
	end)

	test("the log line gives the distance-aware plain share", function()
		local cfg = P.Actions.Stab
		local near = M.plainShare("Stab", nil, 3.5)
		local far = M.plainShare("Stab", nil, 4.9)
		local share = (near + far) / 2
		local early = M.measure("Stab", share, cfg.release, far * cfg.release, nil)
		local late = M.measure("Stab", share, cfg.release, near * cfg.release, nil)
		expect.truthy(early.shift < 0 and late.shift > 0, "the same contact is early from far, late from near")
		has(M.text("You", early), string.format("plain %d%%", math.floor(far * 100 + 0.5)), "far share")
		has(M.text("You", late), string.format("plain %d%%", math.floor(near * 100 + 0.5)), "near share")
	end)

	test("planText: a drag's plan, every field", function()
		local text = M.planText("Dummy2", {
			kind = "Drag",
			action = "Right",
			turnYaw = 60,
			turnPitch = 25,
			peak = -58.4,
			atRelease = -41,
			backAt = 0.62,
			expected = 0.81,
			distStart = 3.94,
			distEnd = 4.26,
			goalYaw = -59.6,
			goalPitch = 14.8,
		})
		expect.eq(text, "BOTPLAN   Dummy2 Right  DRAG  turn<=60/25  goal yaw -60 pitch +15  peak -58  release -41  back at 62%  expected 81%  dist 3.9 -> 4.3", "line")
	end)

	test("planText: an accel's plan, no back field, pitch limit first for an overhead", function()
		local text = M.planText("Dummy1", {
			kind = "Accel",
			action = "Overhead",
			turnYaw = 60,
			turnPitch = 25,
			peak = 22,
			atRelease = 18,
			expected = 0.4,
			distStart = 4.5,
			distEnd = 4.1,
		})
		expect.eq(text, "BOTPLAN   Dummy1 Overhead  ACCEL  turn<=25/60  peak +22  release +18  expected 40%  dist 4.5 -> 4.1", "line")
		expect.eq(string.find(text, "back", 1, true), nil, "no back field on an accel")
		expect.eq(string.find(text, "goal", 1, true), nil, "no goal field on an accel")
	end)

	test("planText: the goal field only with both goal angles", function()
		local base = { kind = "Drag", action = "Under", turnYaw = 30, turnPitch = 50, peak = -20, atRelease = -12, backAt = 0.5, expected = 0.7 }
		local function with(fields)
			local r = table.clone(base)
			for k, v in fields do
				r[k] = v
			end
			return M.planText("Dummy2", r)
		end
		expect.eq(
			with({ goalYaw = 10.2, goalPitch = -44.7 }),
			"BOTPLAN   Dummy2 Under  DRAG  turn<=50/30  goal yaw +10 pitch -45  peak -20  release -12  back at 50%  expected 70%",
			"pitch limit first for an under, then the goal"
		)
		has(with({ goalYaw = 0, goalPitch = -0.2 }), "goal yaw +0 pitch +0", "a goal straight at the target")
		expect.eq(string.find(with({}), "goal", 1, true), nil, "no goal picked")
		expect.eq(string.find(with({ goalYaw = -60 }), "goal", 1, true), nil, "only a yaw")
		expect.eq(string.find(with({ goalPitch = 15 }), "goal", 1, true), nil, "only a pitch")
		local accel = M.planText("Dummy1", { kind = "Accel", action = "Left", turnYaw = 60, turnPitch = 25, peak = 30 })
		expect.eq(string.find(accel, "goal", 1, true), nil, "an accel has none")
		has(accel, "turn<=60/25  peak +30", "yaw limit first for a side strike")
	end)

	test("planText: garbage goal and turn fields never throw", function()
		local junk = { "a", 0 / 0, math.huge, -math.huge, 1e300, true, {} }
		for _, a in junk do
			for _, b in { "x", 0 / 0, 15, math.huge } do
				local r = { kind = "Drag", action = "Right", turnYaw = a, turnPitch = b, goalYaw = a, goalPitch = b, peak = a, atRelease = b }
				local ok, text = pcall(M.planText, "X", r)
				expect.truthy(ok, "threw on " .. tostring(a) .. " / " .. tostring(b) .. ": " .. tostring(text))
				expect.truthy(string.find(text, "^BOTPLAN   X Right  DRAG  turn<="), "a line comes out: " .. tostring(text))
			end
		end
		-- numbers that are no angle read "?"
		has(M.planText("X", { kind = "Drag", action = "Right", goalYaw = 0 / 0, goalPitch = math.huge }), "goal yaw ? pitch ?", "NaN / inf goal")
		has(M.planText("X", { kind = "Drag", action = "Right", turnYaw = 60, turnPitch = 0 / 0 }), "turn<=60/?", "NaN second limit")
		has(M.planText("X", { kind = "Drag", action = "Overhead", turnYaw = "a", turnPitch = 30 }), "turn<=30/?", "string second limit")
		expect.eq(string.find(M.planText("X", { kind = "Drag", action = "Right", goalYaw = "1", goalPitch = 2 }), "goal", 1, true), nil, "a string goal angle")
	end)

	test("planText: missing pieces read plainly", function()
		local never = M.planText("Dummy2", { kind = "Drag", action = "Left", turnYaw = 45, turnPitch = 20, peak = -12 })
		has(never, "turn<=45", "yaw limit for a side strike")
		has(never, "no release", "stopped in windup")
		has(never, "never back", "never swept back")
		has(never, "expected miss", "expected a miss")
		expect.eq(string.find(never, "dist", 1, true), nil, "no distance field without distances")
		local early = M.planText("Dummy2", { kind = "Drag", action = "Under", turnPitch = 20, peak = 15, atRelease = 10, backAt = -0.12, expected = 0.9, distStart = 4.2 })
		has(early, "back in windup -12%", "swept back before the release")
		has(early, "dist 4.2 -> ?", "one distance missing")
		local thrust = M.planText("Dummy3", { kind = "Accel", action = "Stab", turnYaw = 60, turnPitch = 25, peak = 0 })
		has(thrust, "turn yaw<=60 pitch<=25", "both limits for a thrust")
		-- whatever arrives over the remote, a line comes out
		expect.truthy(string.find(M.planText("X", nil), "^BOTPLAN   X "), "no record")
		expect.truthy(string.find(M.planText("X", { kind = 3, peak = "a", expected = 0 / 0 }), "^BOTPLAN"), "junk fields")
	end)

	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests

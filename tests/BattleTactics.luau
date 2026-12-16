--!nonstrict
-- Tests for ReplicatedStorage.Blades.BattleTactics (how a team of battle bots
-- fights together: the line, slots round an enemy, flanks, odds, room).
-- Runs in Edit mode; requires fresh clones of Config, BotBrain and
-- BattleTactics so an edited module is always the one tested.
--   local T = require(game.ServerStorage.BladesTests.BattleTactics:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- Unit cases check each function against its contract. The simulations move
-- fighters as points (no combat, no bodies, no randomness): every step of
-- 1/30 s builds a snapshot, advances the fronts, breaks bots out of their
-- line, plans, and walks each bot by a plain velocity (BotBrain.seek in line;
-- fighting: a steer-like pull to its range plus the planner's circle; plus
-- the planner's push), capped at the walk speed. Their PASS lines carry
-- what they measured.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_BattleTacticsTest"
	for _, name in { "Config", "BotBrain", "BattleTactics" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local ok, mods = pcall(function()
		return {
			P = require(holder.Config),
			B = require(holder.BotBrain),
			BT = require(holder.BattleTactics),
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
function expect.vnear(a, b, what, tol)
	tol = tol or 1e-4
	if typeof(a) ~= "Vector3" or (a - b).Magnitude > tol then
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

local FLAT = Vector3.new(1, 0, 1)
local DT = 1 / 30
local RANGE = 4.5 -- the sims' fighting distance before rangeAdd

local function flat(v: Vector3): Vector3
	return v * FLAT
end
local function fdist(a: Vector3, b: Vector3): number
	return ((a - b) * FLAT).Magnitude
end
-- unsigned angle in degrees between two flat directions
local function angleBetween(u: Vector3, v: Vector3): number
	u, v = flat(u), flat(v)
	if u.Magnitude < 1e-9 or v.Magnitude < 1e-9 then
		return 0
	end
	return math.deg(math.acos(math.clamp(u.Unit:Dot(v.Unit), -1, 1)))
end
local function percentile(list: { number }, p: number): number
	if #list == 0 then
		return 0 / 0
	end
	local s = table.clone(list)
	table.sort(s)
	return s[math.clamp(math.floor(p * (#s - 1) + 0.5) + 1, 1, #s)]
end
local function r2(x: number): string
	return string.format("%.2f", x)
end

function Tests.run()
	local mods = load()
	local P, B, BT = mods.P, mods.B, mods.BT
	local T = P.Battle.Tactics
	local SPACING = P.Battle.Spacing
	local WALK = P.Movement.WalkSpeed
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

	-- Field fixtures ------------------------------------------------------------------
	-- Red starts at z = +gap/2 facing -Z, Blue at z = -gap/2 facing +Z.
	local function makeLines(size: number, gap: number?)
		local h = (gap or P.Battle.Gap) / 2
		return {
			Red = { start = Vector3.new(0, 3, h), facing = Vector3.new(0, 0, -1), size = size },
			Blue = { start = Vector3.new(0, 3, -h), facing = Vector3.new(0, 0, 1), size = size },
		}
	end
	local function bot(key, team, pos, mode, target, slot)
		return { key = key, team = team, pos = pos, bot = true, mode = mode or "Engage", target = target, slot = slot or 1 }
	end
	local function player(key, team, pos)
		return { key = key, team = team, pos = pos, bot = false }
	end
	local function snapOf(fighters, size, fronts)
		return { fighters = fighters, lines = makeLines(size or 4), fronts = fronts or { Red = 0, Blue = 0 }, walk = WALK }
	end
	local function v(x, z)
		return Vector3.new(x, 3, z)
	end
	-- a spot `prog` studs ahead of a team's start line, `x` studs to the side
	local function at(team: string, x: number, prog: number): Vector3
		local L = makeLines(4)[team]
		return L.start + L.facing * prog + Vector3.new(x, 0, 0)
	end
	-- a point at `deg` round `c`, `r` away (0 = +Z, 90 = +X)
	local function around(c: Vector3, deg: number, r: number): Vector3
		local a = math.rad(deg)
		return c + Vector3.new(math.sin(a), 0, math.cos(a)) * r
	end

	-- invariants every Tac must keep
	local function checkTac(tac, f, what)
		expect.truthy(tac, what .. ": a Tac")
		expect.truthy(tac.mode == "Advance" or tac.mode == "Engage", what .. ": mode " .. fmt(tac.mode))
		expect.truthy(typeof(tac.push) == "Vector3", what .. ": push is a Vector3")
		expect.near(tac.push.Y, 0, what .. ": push is flat")
		expect.truthy(tac.push.Magnitude <= WALK + 1e-4, what .. ": push " .. r2(tac.push.Magnitude) .. " <= walk")
		expect.truthy(typeof(tac.rangeAdd) == "number" and tac.rangeAdd >= 0, what .. ": rangeAdd")
		expect.truthy(typeof(tac.hold) == "boolean", what .. ": hold")
		expect.truthy(typeof(tac.reserve) == "boolean", what .. ": reserve")
		expect.truthy(typeof(tac.odds) == "number", what .. ": odds")
		local g = tac.gapScale
		expect.truthy(g == 1 or g == T.PressGap or g == T.HoldGap, what .. ": gapScale " .. fmt(g))
		if tac.reserve then
			expect.truthy(tac.hold, what .. ": a reserve holds")
			expect.eq(tac.slotDeg, nil, what .. ": a reserve has no slot")
			expect.eq(tac.circle, nil, what .. ": a reserve does not circle")
		end
		if tac.circle ~= nil then
			expect.truthy(math.abs(tac.circle) <= T.SlotSpeed * WALK + 1e-4, what .. ": circle within SlotSpeed")
			expect.truthy(tac.slotDeg ~= nil, what .. ": circles only with a slot")
		end
		if tac.mode == "Advance" then
			expect.truthy(typeof(tac.goal) == "Vector3", what .. ": an Advance Tac has a goal")
			expect.truthy(tac.hold, what .. ": in line it holds")
		end
		if f then
			expect.eq(tac.mode, if f.mode == "Engage" then "Engage" else "Advance", what .. ": mode follows the fighter")
		end
	end

	-- progress ------------------------------------------------------------------------

	test("progress: studs ahead along the facing, flat, sideways ignored", function()
		local L = makeLines(4).Red
		expect.near(BT.progress(L, L.start), 0, "at start")
		expect.near(BT.progress(L, L.start + Vector3.new(0, 0, -7)), 7, "7 ahead")
		expect.near(BT.progress(L, L.start + Vector3.new(5, 9, -7)), 7, "sideways and height ignored")
		expect.near(BT.progress(L, L.start + Vector3.new(0, 0, 3)), -3, "behind is negative")
		local Bl = makeLines(4).Blue
		expect.near(BT.progress(Bl, Bl.start + Vector3.new(-2, 0, 4)), 4, "blue faces +Z")
	end)

	-- advance -------------------------------------------------------------------------

	test("advance: a line in step walks on at AdvanceSpeed x walk", function()
		local s = snapOf({
			bot("r1", "Red", at("Red", -2.5, 0), "Advance"),
			bot("r2", "Red", at("Red", 2.5, 0), "Advance"),
		})
		BT.advance(s, 0.1, T)
		expect.near(s.fronts.Red, T.AdvanceSpeed * WALK * 0.1, "front", 1e-4)
		return "front after 0.1 s: " .. r2(s.fronts.Red)
	end)

	test("advance: the front holds at its slowest + LineSlack", function()
		local s = snapOf({
			bot("r1", "Red", at("Red", -2.5, 0), "Advance"), -- progress 0
			bot("r2", "Red", at("Red", 2.5, 6), "Advance"), -- progress 6
		}, 4, { Red = 2.4, Blue = 0 })
		for _ = 1, 30 do
			BT.advance(s, DT, T)
		end
		expect.truthy(s.fronts.Red <= T.LineSlack + 1e-6, "front " .. r2(s.fronts.Red) .. " <= slowest + slack")
		expect.truthy(s.fronts.Red >= 2.4 - 1e-6, "never moves back")
		-- a front already past slowest + slack does not move back either
		local s2 = snapOf({ bot("r1", "Red", at("Red", 0, 0), "Advance") }, 4, { Red = 5, Blue = 0 })
		BT.advance(s2, 0.1, T)
		expect.near(s2.fronts.Red, 5, "never moves back")
		return "held front " .. r2(s.fronts.Red)
	end)

	test("advance: only Advance bots count; a team with none keeps its front", function()
		local s = snapOf({
			bot("r1", "Red", at("Red", 0, 0), "Advance"),
			bot("r2", "Red", at("Red", 3, -15), "Engage"), -- far behind, fighting: does not hold the line
			player("rp", "Red", at("Red", -3, -15)), -- nor does a player
			bot("b1", "Blue", at("Blue", 0, 0), "Engage"),
			player("bp", "Blue", at("Blue", 2, 0)),
		}, 4, { Red = 0, Blue = 3 })
		BT.advance(s, 0.1, T)
		expect.near(s.fronts.Red, T.AdvanceSpeed * WALK * 0.1, "red front", 1e-4)
		expect.near(s.fronts.Blue, 3, "blue front unchanged")
	end)

	-- lineGoal ------------------------------------------------------------------------

	test("lineGoal: its line spot, moved up by the front; slot clamped", function()
		local L = makeLines(4).Red
		local spots = B.lineSpots(L.start + L.facing * 6, L.facing, 4, SPACING)
		for i = 1, 4 do
			expect.vnear(BT.lineGoal(L, i, 6, SPACING), spots[i], "slot " .. i)
		end
		expect.vnear(BT.lineGoal(L, 0, 6, SPACING), spots[1], "slot 0 -> 1")
		expect.vnear(BT.lineGoal(L, 9, 6, SPACING), spots[4], "slot 9 -> 4")
		local g1, g2 = BT.lineGoal(L, 1, 6, SPACING), BT.lineGoal(L, 2, 6, SPACING)
		expect.near(fdist(g1, g2), SPACING, "neighbours spacing apart")
		expect.near(BT.progress(L, g1), 6, "on the front")
	end)

	-- engages -------------------------------------------------------------------------

	test("engages: an enemy within EngageRange breaks it out", function()
		local me = bot("r1", "Red", v(0, 0), "Advance")
		local s = snapOf({ me, bot("b1", "Blue", v(0, -(T.EngageRange - 0.1)), "Advance") })
		expect.truthy(BT.engages(me, s, T), "within range")
		s = snapOf({ me, bot("b1", "Blue", v(0, -(T.EngageRange + 0.5)), "Advance") })
		expect.falsy(BT.engages(me, s, T), "beyond range, nobody fighting")
		s = snapOf({ me, player("bp", "Blue", v(0, -(T.EngageRange - 1))) })
		expect.truthy(BT.engages(me, s, T), "an enemy player counts")
		s = snapOf({ me, bot("r2", "Red", v(0, -3), "Advance") })
		expect.falsy(BT.engages(me, s, T), "a teammate is no enemy")
	end)

	test("engages: an engaged teammate close and an enemy not far", function()
		local me = bot("r1", "Red", v(0, 0), "Advance")
		local far = T.EngageRange * 1.6
		local enemy = bot("b1", "Blue", v(0, -(far - 0.5)), "Advance")
		local function with(mate)
			return BT.engages(me, snapOf({ me, enemy, mate }), T)
		end
		expect.truthy(with(bot("r2", "Red", v(5, 0), "Engage")), "Engage mate within range")
		expect.falsy(with(bot("r2", "Red", v(T.EngageRange + 1, 0), "Engage")), "Engage mate too far")
		expect.falsy(with(bot("r2", "Red", v(5, 0), "Advance")), "Advance mate does not count")
		expect.truthy(with(player("rp", "Red", v(5, 0))), "a player mate counts as engaged")
		local farEnemy = bot("b1", "Blue", v(0, -(far + 0.5)), "Advance")
		expect.falsy(BT.engages(me, snapOf({ me, farEnemy, bot("r2", "Red", v(5, 0), "Engage") }), T), "enemy past EngageRange x 1.6")
	end)

	-- plan ----------------------------------------------------------------------------

	test("plan: a Tac for every bot, none for players", function()
		local s = snapOf({
			bot("r1", "Red", v(0, 0), "Engage", "b1"),
			player("rp", "Red", v(6, 0)),
			bot("b1", "Blue", v(0, -4.5), "Engage", "r1"),
			player("bp", "Blue", v(6, -4.5)),
			bot("b2", "Blue", v(-6, -15), "Advance", nil, 2),
		})
		local tacs = BT.plan(s, T, SPACING)
		local n = 0
		for _ in tacs do
			n += 1
		end
		expect.eq(n, 3, "Tacs")
		expect.eq(tacs.rp, nil, "red player")
		expect.eq(tacs.bp, nil, "blue player")
		for _, f in s.fighters do
			if f.bot then
				checkTac(tacs[f.key], f, f.key)
			end
		end
	end)

	test("plan: an Advance bot walks to its line goal, holds, no extras", function()
		local fronts = { Red = 4, Blue = 0 }
		local s = snapOf({
			bot("r1", "Red", at("Red", -7.5, 4), "Advance", "b1", 1),
			bot("r2", "Red", at("Red", -2.5, 4), "Advance", "b1", 2),
			bot("b1", "Blue", at("Blue", 0, 0), "Advance", "r1", 1),
		}, 4, fronts)
		local tacs = BT.plan(s, T, SPACING)
		local t = tacs.r2
		checkTac(t, s.fighters[2], "r2")
		expect.eq(t.mode, "Advance", "mode")
		expect.vnear(t.goal, BT.lineGoal(s.lines.Red, 2, 4, SPACING), "goal")
		expect.truthy(t.hold, "hold")
		expect.eq(t.gapScale, 1, "gapScale")
		expect.eq(t.rangeAdd, 0, "rangeAdd")
		expect.eq(t.circle, nil, "circle")
		expect.falsy(t.reserve, "reserve")
		expect.truthy(t.push.Magnitude < 1e-6, "no push with mates >= Spacing apart (" .. r2(t.push.Magnitude) .. ")")
	end)

	test("plan: teammates too close are pushed apart", function()
		local s = snapOf({
			bot("r1", "Red", v(0, 11), "Advance", nil, 1),
			bot("r2", "Red", v(2, 11), "Advance", nil, 2),
		})
		local tacs = BT.plan(s, T, SPACING)
		expect.truthy(tacs.r1.push.X < -0.1, "r1 pushed to -X (" .. r2(tacs.r1.push.X) .. ")")
		expect.truthy(tacs.r2.push.X > 0.1, "r2 pushed to +X (" .. r2(tacs.r2.push.X) .. ")")
		expect.truthy(tacs.r1.push.Magnitude <= T.SpacingPush * WALK + 1e-4, "within SpacingPush")
		return "push at 2 studs: " .. r2(tacs.r2.push.Magnitude) .. " studs/s"
	end)

	test("plan: a lone attacker has a slot, no circle, no hold; even odds", function()
		local s = snapOf({
			bot("r1", "Red", v(0, 0), "Engage", "b1"),
			bot("b1", "Blue", v(0, -4.5), "Engage", "r1"),
		})
		local t = BT.plan(s, T, SPACING).r1
		checkTac(t, s.fighters[1], "r1")
		expect.eq(t.mode, "Engage", "mode")
		expect.truthy(t.slotDeg ~= nil, "has a slot")
		expect.near(t.slotDeg, 0, "its slot is straight on", 1e-3)
		expect.eq(t.circle, nil, "alone: own drift")
		expect.falsy(t.hold, "hold")
		expect.falsy(t.reserve, "reserve")
		expect.eq(t.odds, 0, "odds 1v1")
		expect.eq(t.gapScale, 1, "gapScale")
		expect.eq(t.rangeAdd, 0, "rangeAdd")
	end)

	test("plan: two attackers get slots of opposite sign that circle them apart", function()
		local e = v(0, 0)
		local s = snapOf({
			bot("r1", "Red", around(e, -15, 4.5), "Engage", "b1"),
			bot("r2", "Red", around(e, 15, 4.5), "Engage", "b1"),
			bot("b1", "Blue", e, "Engage", "r1"),
		})
		local tacs = BT.plan(s, T, SPACING)
		local a, b = tacs.r1, tacs.r2
		checkTac(a, nil, "r1")
		checkTac(b, nil, "r2")
		expect.truthy(a.slotDeg and b.slotDeg, "both slotted")
		expect.truthy(a.slotDeg * b.slotDeg < 0, "opposite signs: " .. fmt(a.slotDeg) .. ", " .. fmt(b.slotDeg))
		expect.near(math.abs(a.slotDeg - b.slotDeg), T.SlotSpread, "SlotSpread apart", 1e-3)
		expect.truthy(a.circle and b.circle, "both circle")
		expect.truthy(a.circle ~= 0 and b.circle ~= 0, "both off their slots")
		-- one small step along steer's side direction opens the angle between them
		local function stepped(f, tac)
			local dir = flat(e - f.pos).Unit
			local side = Vector3.new(-dir.Z, 0, dir.X)
			return f.pos + side * tac.circle * 0.05
		end
		local before = angleBetween(s.fighters[1].pos - e, s.fighters[2].pos - e)
		local after = angleBetween(stepped(s.fighters[1], a) - e, stepped(s.fighters[2], b) - e)
		expect.truthy(after > before + 0.5, string.format("circling opens them: %.1f -> %.1f deg", before, after))
		return string.format("slots %.0f / %.0f, circle %.2f / %.2f", a.slotDeg, b.slotDeg, a.circle, b.circle)
	end)

	test("plan: only Engage bots share a target", function()
		local e = v(0, 0)
		local s = snapOf({
			bot("r1", "Red", around(e, 0, 4.5), "Engage", "b1"),
			bot("r2", "Red", around(e, 30, 6), "Advance", "b1", 2),
			bot("b1", "Blue", e, "Engage", "r1"),
		})
		local t = BT.plan(s, T, SPACING).r1
		expect.eq(t.circle, nil, "the Advance mate is not on it: alone, no circle")
		expect.near(t.slotDeg, 0, "its slot straight on", 1e-3)
	end)

	test("plan: a third attacker is the one reserve, the farthest, held back", function()
		local e = v(0, 0)
		local s = snapOf({
			bot("r1", "Red", around(e, -40, 4.5), "Engage", "b1"),
			bot("r2", "Red", around(e, 5, 7.0), "Engage", "b1"),
			bot("r3", "Red", around(e, 40, 4.6), "Engage", "b1"),
			bot("b1", "Blue", e, "Engage", "r1"),
		})
		local tacs = BT.plan(s, T, SPACING)
		local reserves = {}
		for _, k in { "r1", "r2", "r3" } do
			checkTac(tacs[k], nil, k)
			if tacs[k].reserve then
				table.insert(reserves, k)
			end
		end
		expect.eq(#reserves, 1, "reserves")
		expect.eq(reserves[1], "r2", "the farthest waits")
		local r = tacs.r2
		expect.truthy(r.hold, "reserve holds")
		expect.eq(r.slotDeg, nil, "no slot")
		expect.eq(r.circle, nil, "no circle")
		-- 3 v 1 here: it has the numbers, so ReserveGap is all it adds
		expect.near(r.rangeAdd, T.ReserveGap, "rangeAdd", 1e-6)
		for _, k in { "r1", "r3" } do
			expect.falsy(tacs[k].hold, k .. " attacks")
			expect.truthy(tacs[k].slotDeg ~= nil and tacs[k].circle ~= nil, k .. " slotted and circling")
			expect.eq(tacs[k].rangeAdd, 0, k .. " rangeAdd")
		end
	end)

	test("plan: outnumbered it holds back, stands off and falls back on its team", function()
		-- teammate 14 studs off to +X: outside OddsRadius, so 1 v 2 where it stands
		local s = snapOf({
			bot("r1", "Red", v(0, 0), "Engage", "b1"),
			player("rp", "Red", v(14, 0)),
			bot("b1", "Blue", v(0, -4.5), "Engage", "r1"),
			bot("b2", "Blue", v(2, -5), "Engage", "r1"),
		})
		local t = BT.plan(s, T, SPACING).r1
		checkTac(t, s.fighters[1], "r1")
		expect.truthy(t.odds < 0, "odds " .. fmt(t.odds))
		expect.eq(t.gapScale, T.HoldGap, "gapScale")
		expect.near(t.rangeAdd, T.OutnumberedRange, "rangeAdd", 1e-6)
		expect.truthy(t.push.X > 0.5 * T.RetreatPush * WALK, "push toward the mate (+X): " .. tostring(t.push))
		return string.format("odds %d, push %s", t.odds, tostring(t.push))
	end)

	test("plan: falling back does not crowd a teammate already within Spacing", function()
		-- b1 and b2 stand 3 studs apart, both outnumbered by the three in front
		local s = snapOf({
			bot("b1", "Blue", v(0, 0), "Engage", "r1"),
			bot("b2", "Blue", v(3, 0), "Engage", "r2"),
			bot("r1", "Red", v(0, -4.5), "Engage", "b1"),
			bot("r2", "Red", v(3, -4.5), "Engage", "b2"),
			bot("r3", "Red", v(-2, -5), "Engage", "b1"),
		})
		local t = BT.plan(s, T, SPACING).b1
		expect.truthy(t.odds < 0, "outnumbered (odds " .. fmt(t.odds) .. ")")
		-- toward b2 is +X: the net push must not close on a mate inside Spacing
		expect.truthy(t.push.X <= 1e-3, "push toward a mate 3 studs off: " .. tostring(t.push))
	end)

	test("plan: with the numbers it presses", function()
		local e = v(0, 0)
		local s = snapOf({
			bot("r1", "Red", around(e, -50, 4.5), "Engage", "b1"),
			bot("r2", "Red", around(e, 50, 4.5), "Engage", "b1"),
			bot("b1", "Blue", e, "Engage", "r1"),
		})
		local tacs = BT.plan(s, T, SPACING)
		for _, k in { "r1", "r2" } do
			expect.truthy(tacs[k].odds > 0, k .. " odds " .. fmt(tacs[k].odds))
			expect.eq(tacs[k].gapScale, T.PressGap, k .. " gapScale")
			expect.eq(tacs[k].rangeAdd, 0, k .. " rangeAdd")
		end
		local b = tacs.b1
		expect.truthy(b.odds < 0, "the lone enemy is outnumbered")
		expect.eq(b.gapScale, T.HoldGap, "its gapScale")
	end)

	test("plan: an enemy behind-left pushes it away; one in front does not", function()
		local me = v(0, 0)
		local target = v(0, -4.5)
		local behind = v(-3, 3) -- 135 degrees off the way to its target, 4.2 studs
		local s = snapOf({
			bot("r1", "Red", me, "Engage", "b1"),
			bot("b1", "Blue", target, "Engage", "r1"),
			bot("b2", "Blue", behind, "Engage", "r1"),
		})
		local t = BT.plan(s, T, SPACING).r1
		local away = flat(me - behind).Unit
		expect.truthy(t.push:Dot(away) > 0.5, "push away from the flanker: " .. tostring(t.push))
		-- the same enemy in front (within FrontArc of its target): no push at all
		local s2 = snapOf({
			bot("r1", "Red", me, "Engage", "b1"),
			bot("b1", "Blue", target, "Engage", "r1"),
			bot("b2", "Blue", v(2, -4), "Engage", "r1"),
		})
		local t2 = BT.plan(s2, T, SPACING).r1
		expect.truthy(t2.push.Magnitude < 1e-3, "no push for one in front: " .. tostring(t2.push))
		-- beyond FlankRadius, even right behind: no push
		local s3 = snapOf({
			bot("r1", "Red", me, "Engage", "b1"),
			bot("b1", "Blue", target, "Engage", "r1"),
			bot("b2", "Blue", v(0, T.FlankRadius + 1), "Engage", "r1"),
		})
		expect.truthy(BT.plan(s3, T, SPACING).r1.push.Magnitude < 1e-3, "no push beyond FlankRadius")
		return "flank push " .. r2(t.push.Magnitude) .. " studs/s"
	end)

	test("keepRoom: nothing toward a teammate beside it, the rest kept", function()
		local pos = Vector3.zero
		local mate = Vector3.new(3, 0, 0)
		local slid = BT.keepRoom(Vector3.new(10, 0, 4), pos, { mate })
		expect.near(slid.X, 0, "nothing toward the mate")
		expect.near(slid.Z, 4, "sideways kept")
		local away = BT.keepRoom(Vector3.new(-6, 0, 0), pos, { mate })
		expect.near(away.X, -6, "away from it untouched")
		local stuck = BT.keepRoom(Vector3.new(5, 0, 5), pos, { mate, Vector3.new(0, 0, 3) })
		expect.near(stuck.Magnitude, 0, "boxed in by two: no way through either")
		expect.near(BT.keepRoom(Vector3.new(2, 0, 0), pos, { pos }).X, 2, "a mate on its very spot gives no direction")
		local t = BT.plan(snapOf({
			bot("a", "Blue", v(0, 0), "Engage", nil),
			bot("b", "Blue", v(3, 0), "Engage", nil),
			bot("c", "Blue", v(20, 0), "Engage", nil),
		}), T, SPACING)
		expect.eq(#t.a.mates, 1, "one mate inside Spacing")
		return "slid " .. tostring(slid)
	end)

	test("plan: push is capped at walk in a crush", function()
		local fighters = { bot("r0", "Red", v(0, 0), "Engage", "b0") }
		for i = 1, 6 do
			table.insert(fighters, bot("r" .. i, "Red", around(v(0, 0), i * 60, 0.5), "Engage", "b0"))
		end
		table.insert(fighters, bot("b0", "Blue", v(0, -4.5), "Engage", "r0"))
		for i = 1, 10 do
			table.insert(fighters, bot("bx" .. i, "Blue", around(v(0, 0), 150 + i * 6, 1 + i * 0.3), "Engage", "r0"))
		end
		local s = snapOf(fighters)
		local tacs = BT.plan(s, T, SPACING)
		local most = 0
		for _, f in fighters do
			checkTac(tacs[f.key], f, f.key)
			most = math.max(most, tacs[f.key].push.Magnitude)
		end
		return "largest push " .. r2(most) .. " (walk " .. WALK .. ")"
	end)

	test("plan: a target not in the snapshot, or a teammate, gives no slot", function()
		local s = snapOf({
			bot("r1", "Red", v(0, 0), "Engage", "ghost"),
			bot("r2", "Red", v(5, 0), "Engage", "r1"),
			bot("b1", "Blue", v(0, -20), "Advance", "r1"),
		})
		local tacs = BT.plan(s, T, SPACING)
		for _, k in { "r1", "r2" } do
			checkTac(tacs[k], nil, k)
			expect.eq(tacs[k].slotDeg, nil, k .. " slotDeg")
			expect.eq(tacs[k].circle, nil, k .. " circle")
			expect.falsy(tacs[k].reserve, k .. " reserve")
		end
		local tn = BT.plan(snapOf({ bot("r1", "Red", v(0, 0), "Engage", nil), bot("b1", "Blue", v(0, -20)) }), T, SPACING).r1
		expect.eq(tn.slotDeg, nil, "no target: slotDeg")
		expect.falsy(tn.reserve, "no target: reserve")
	end)

	test("plan: invariants hold over 300 random fields", function()
		local rng = Random.new(20261216)
		local worst = 0
		for n = 1, 300 do
			local fighters = {}
			local keys = { Red = {}, Blue = {} }
			for _, team in { "Red", "Blue" } do
				for i = 1, rng:NextInteger(1, 6) do
					local key = team .. i
					table.insert(keys[team], key)
					local pos = v(rng:NextNumber(-12, 12), rng:NextNumber(-12, 12))
					if rng:NextNumber() < 0.15 then
						table.insert(fighters, player(key, team, pos))
					else
						local mode = if rng:NextNumber() < 0.25 then "Advance" else "Engage"
						table.insert(fighters, { key = key, team = team, pos = pos, bot = true, mode = mode, slot = i })
					end
				end
			end
			for _, f in fighters do
				if f.bot then
					local foes = keys[if f.team == "Red" then "Blue" else "Red"]
					f.target = foes[rng:NextInteger(1, #foes)]
				end
			end
			local s = snapOf(fighters, 6)
			local tacs = BT.plan(s, T, SPACING)
			local slotted = {}
			for _, f in fighters do
				local t = tacs[f.key]
				if not f.bot then
					expect.eq(t, nil, "field " .. n .. ": player " .. f.key)
					continue
				end
				checkTac(t, f, "field " .. n .. " " .. f.key)
				worst = math.max(worst, t.push.Magnitude)
				if t.slotDeg ~= nil then
					slotted[f.target] = (slotted[f.target] or 0) + 1
				end
			end
			for key, c in slotted do
				expect.truthy(c <= T.MaxPerTarget, "field " .. n .. ": " .. c .. " slotted on " .. key)
			end
		end
		return "largest push " .. r2(worst)
	end)

	-- Simulations ---------------------------------------------------------------------
	-- sim.fighters: Fighter records moved in place; players and `still` bots stay put.

	local function newSim(fighters, size, gap)
		return { fighters = fighters, lines = makeLines(size or 4, gap), fronts = { Red = 0, Blue = 0 }, t = 0, fixed = {} }
	end

	local function retarget(sim)
		for _, f in sim.fighters do
			if not f.bot or sim.fixed[f.key] then
				continue
			end
			local cands = {}
			for _, c in sim.fighters do
				if c.team ~= f.team then
					local attackers = 0
					for _, m in sim.fighters do
						if m ~= f and m.bot and m.team == f.team and m.mode == "Engage" and m.target == c.key then
							attackers += 1
						end
					end
					if attackers >= T.MaxPerTarget then
						attackers += T.ReservePenalty
					end
					table.insert(cands, { key = c.key, pos = c.pos, attackers = attackers, threat = false })
				end
			end
			f.target = B.pickTarget(f.pos, f.target, cands)
		end
	end

	-- one step: returns the snapshot and the Tacs it moved by
	local function step(sim, dt)
		retarget(sim)
		local snap = { fighters = sim.fighters, lines = sim.lines, fronts = sim.fronts, walk = WALK }
		BT.advance(snap, dt, T)
		for _, f in sim.fighters do
			if f.bot and f.mode == "Advance" and BT.engages(f, snap, T) then
				f.mode = "Engage"
			end
		end
		local tacs = BT.plan(snap, T, SPACING)
		local byKey = {}
		for _, f in sim.fighters do
			byKey[f.key] = f
		end
		local moves = {}
		for _, f in sim.fighters do
			local tac = tacs[f.key]
			if not f.bot or f.still or not tac then
				continue
			end
			local vel
			if tac.mode == "Advance" then
				vel = B.seek(f.pos, tac.goal, WALK) + tac.push
			else
				vel = tac.push
				local o = if f.target ~= nil then byKey[f.target] else nil
				if o then
					local to = flat(o.pos - f.pos)
					local d = to.Magnitude
					local dir = if d > 1e-3 then to / d else Vector3.new(0, 0, -1)
					local side = Vector3.new(-dir.Z, 0, dir.X)
					local gap = d - (RANGE + tac.rangeAdd)
					local off = math.sign(gap) * math.max(0, math.abs(gap) - B.RangeSlack)
					vel += dir * math.clamp(off * B.RangeGain, -WALK, WALK) + side * (tac.circle or 0)
				end
			end
			vel = BT.keepRoom(vel, f.pos, tac.mates or {}) -- as BladesServer's fightStep does
			if vel.Magnitude > WALK then
				vel = vel.Unit * WALK
			end
			moves[f] = vel * FLAT
		end
		for f, vel in moves do
			f.pos += vel * dt
		end
		sim.t += dt
		return snap, tacs
	end

	local function teamOf(sim, team)
		local list = {}
		for _, f in sim.fighters do
			if f.team == team and f.bot then
				table.insert(list, f)
			end
		end
		return list
	end
	local function minMateDist(sim)
		local m = math.huge
		for i, a in sim.fighters do
			for j = i + 1, #sim.fighters do
				local b = sim.fighters[j]
				if a.team == b.team then
					m = math.min(m, fdist(a.pos, b.pos))
				end
			end
		end
		return m
	end

	local function lineSim(size, blueSize)
		local fighters = {}
		local L = makeLines(size)
		L.Blue.size = blueSize or size
		for _, team in { "Red", "Blue" } do
			local line = L[team]
			local spots = B.lineSpots(line.start, line.facing, line.size, SPACING)
			for i, p in spots do
				table.insert(fighters, bot(team:sub(1, 1) .. i, team, p, "Advance", nil, i))
			end
		end
		local sim = newSim(fighters, size)
		sim.lines = L
		return sim
	end

	test("sim 4v4: the lines walk up together and meet in the middle", function()
		local sim = lineSim(4)
		local maxSpread, minNeighbour = { Red = 0, Blue = 0 }, math.huge
		local firstAt, mid, fronts
		for _ = 1, 30 * 6 do
			step(sim, DT)
			for _, team in { "Red", "Blue" } do
				local lo, hi = math.huge, -math.huge
				local advancing = {}
				for _, f in teamOf(sim, team) do
					if f.mode == "Advance" then
						local p = BT.progress(sim.lines[team], f.pos)
						lo, hi = math.min(lo, p), math.max(hi, p)
						table.insert(advancing, f)
					end
				end
				if #advancing > 1 then
					maxSpread[team] = math.max(maxSpread[team], hi - lo)
					for i, a in advancing do
						for j = i + 1, #advancing do
							minNeighbour = math.min(minNeighbour, fdist(a.pos, advancing[j].pos))
						end
					end
				end
			end
			if not firstAt then
				for _, f in sim.fighters do
					if f.mode == "Engage" then
						firstAt = sim.t
						local zr, zb = 0, 0
						for _, r in teamOf(sim, "Red") do
							zr += r.pos.Z / 4
						end
						for _, b in teamOf(sim, "Blue") do
							zb += b.pos.Z / 4
						end
						mid = (zr + zb) / 2
						fronts = { Red = sim.fronts.Red, Blue = sim.fronts.Blue }
						break
					end
				end
			end
		end
		local note = string.format(
			"spread Red %.2f Blue %.2f (<= %.1f), min neighbour %.2f, first engage at %.2f s, fronts %.2f / %.2f, meeting z %.2f",
			maxSpread.Red,
			maxSpread.Blue,
			T.LineSlack + 1.5,
			minNeighbour,
			firstAt or -1,
			fronts and fronts.Red or -1,
			fronts and fronts.Blue or -1,
			mid or 0 / 0
		)
		expect.truthy(firstAt ~= nil, "the lines met within 6 s: " .. note)
		expect.truthy(maxSpread.Red <= T.LineSlack + 1.5 and maxSpread.Blue <= T.LineSlack + 1.5, "spread: " .. note)
		expect.truthy(minNeighbour >= 3.5, "neighbours: " .. note)
		expect.truthy(math.abs(mid) <= 2, "meeting point: " .. note)
		expect.truthy(math.abs(fronts.Red - fronts.Blue) <= 1, "fronts even: " .. note)
		return note
	end)

	-- the lines march up and fight it out for 12 s (equal sides pair off 1 v 1;
	-- uneven ones put two on an enemy and leave reserves)
	local function melee(redSize, blueSize)
		local sim = lineSim(redSize, blueSize)
		local mins, overs, maxOn, reserveSteps, steps = {}, 0, 0, 0, 0
		local byTeam = { Red = {}, Blue = {} } -- each team's closest pair, per step
		local spreadAt = {} -- angle between two slotted attackers on one enemy, last 2 s
		for n = 1, 30 * 12 do
			local snap, tacs = step(sim, DT)
			local engaged = false
			for _, f in sim.fighters do
				if f.mode == "Engage" then
					engaged = true
				end
			end
			if not engaged then
				continue
			end
			steps += 1
			table.insert(mins, minMateDist(sim))
			for _, team in { "Red", "Blue" } do
				local list, m = teamOf(sim, team), math.huge
				for i, a in list do
					for j = i + 1, #list do
						m = math.min(m, fdist(a.pos, list[j].pos))
					end
				end
				table.insert(byTeam[team], m)
			end
			local on = {}
			for _, f in snap.fighters do
				local t = tacs[f.key]
				if t and t.slotDeg ~= nil and f.target ~= nil then
					on[f.target] = on[f.target] or {}
					table.insert(on[f.target], f)
				end
				if t and t.reserve then
					reserveSteps += 1
				end
			end
			for key, list in on do
				maxOn = math.max(maxOn, #list)
				if #list > T.MaxPerTarget then
					overs += 1
				end
				if #list == 2 and n > 30 * 10 then
					local e
					for _, f in sim.fighters do
						if f.key == key then
							e = f
						end
					end
					table.insert(spreadAt, angleBetween(list[1].pos - e.pos, list[2].pos - e.pos))
				end
			end
		end
		local p5, p50, lowest = percentile(mins, 0.05), percentile(mins, 0.5), percentile(mins, 0)
		local note = string.format(
			"%d melee steps: closest teammates p5 %.2f, median %.2f (Red %.2f, Blue %.2f), min %.2f; most slotted on one enemy %d; reserve-steps %d; 2-on-1 spread (last 2 s) median %s deg",
			steps,
			p5,
			p50,
			percentile(byTeam.Red, 0.5),
			percentile(byTeam.Blue, 0.5),
			lowest,
			maxOn,
			reserveSteps,
			if #spreadAt > 0 then string.format("%.0f", percentile(spreadAt, 0.5)) else "n/a"
		)
		expect.truthy(steps > 30 * 6, "melee ran: " .. note)
		expect.eq(overs, 0, "steps with an enemy over MaxPerTarget (" .. note .. ")")
		expect.truthy(p5 >= 3.5, "teammate room: " .. note)
		return note
	end
	test("sim 4v4 melee: teammates keep room, no enemy over MaxPerTarget", function()
		return melee(4, 4)
	end)
	test("sim 5v3 melee: teammates keep room, no enemy over MaxPerTarget", function()
		return melee(5, 3)
	end)

	test("sim 2 on 1: they spread round the enemy", function()
		local e = v(0, 0)
		local sim = newSim({
			bot("r1", "Red", v(-1, 8), "Engage", "bp"),
			bot("r2", "Red", v(1, 8), "Engage", "bp"),
			player("bp", "Blue", e),
		})
		local reachedAt
		local ang = 0
		for _ = 1, 30 * 4 do
			step(sim, DT)
			ang = angleBetween(sim.fighters[1].pos - e, sim.fighters[2].pos - e)
			if not reachedAt and ang >= 80 then
				reachedAt = sim.t
			end
		end
		local d1, d2 = fdist(sim.fighters[1].pos, e), fdist(sim.fighters[2].pos, e)
		local note = string.format("angle after 4 s %.0f deg (>= 80 at %s s), distances %.2f / %.2f", ang, if reachedAt then r2(reachedAt) else "never", d1, d2)
		expect.truthy(ang >= 80, note)
		return note
	end)

	test("sim 3 on 1: one reserve waits a ReserveGap further off", function()
		local e = v(0, 0)
		local sim = newSim({
			bot("r1", "Red", v(-2, 8), "Engage", "bp"),
			bot("r2", "Red", v(0, 9), "Engage", "bp"),
			bot("r3", "Red", v(2, 8), "Engage", "bp"),
			player("bp", "Blue", e),
		})
		local tacs
		local flips, lastReserve = 0, nil
		for _ = 1, 30 * 5 do
			_, tacs = step(sim, DT)
			local r
			for _, k in { "r1", "r2", "r3" } do
				if tacs[k].reserve then
					r = k
				end
			end
			if lastReserve and r ~= lastReserve then
				flips += 1
			end
			lastReserve = r
		end
		local reserves, rd, od = 0, 0, 0
		for _, f in sim.fighters do
			local t = tacs[f.key]
			if t then
				if t.reserve then
					reserves += 1
					rd = fdist(f.pos, e)
				else
					od = math.max(od, fdist(f.pos, e))
				end
			end
		end
		local note = string.format("reserve %s at %.2f, farthest attacker %.2f (gap %.2f, ReserveGap %g), reserve changed %d times", tostring(lastReserve), rd, od, rd - od, T.ReserveGap, flips)
		expect.eq(reserves, 1, "reserves (" .. note .. ")")
		expect.truthy(rd - od >= T.ReserveGap - 0.5, note)
		return note
	end)

	test("sim flank: it keeps both enemies in front (or out of reach)", function()
		local target, flanker = v(0, -6), v(-3, 3)
		local sim = newSim({
			bot("r1", "Red", v(0, 0), "Engage", "bt"),
			player("bt", "Blue", target),
			player("bf", "Blue", flanker),
		})
		sim.fixed.r1 = true -- keeps fighting the one ahead
		-- the push fades out toward the arc's edge and FlankRadius, so the
		-- last few degrees come slowly: measured at 2 s and 4 s, judged at 6 s
		local at2, at4, inAt = "", "", nil
		local a, d, me = 0, 0, nil
		for i = 1, 30 * 6 do
			step(sim, DT)
			me = sim.fighters[1].pos
			a, d = angleBetween(flanker - me, target - me), fdist(flanker, me)
			if not inAt and (a <= T.FrontArc + 15 or d >= T.FlankRadius) then
				inAt = sim.t
			end
			if i == 60 or i == 120 then
				local s = string.format("%.0f deg / %.2f", a, d)
				if i == 60 then
					at2 = s
				else
					at4 = s
				end
			end
		end
		local note = string.format(
			"flanker off its target / away: 2 s %s, 4 s %s, 6 s %.0f deg / %.2f (FrontArc %g, FlankRadius %g); in bounds at %s s; target %.2f away",
			at2,
			at4,
			a,
			d,
			T.FrontArc,
			T.FlankRadius,
			if inAt then r2(inAt) else "never",
			fdist(target, me)
		)
		expect.truthy(a <= T.FrontArc + 15 or d >= T.FlankRadius, note)
		return note
	end)

	test("sim outnumbered: a lone bot falls back toward its teammates", function()
		-- teammates 14 studs to +X (outside OddsRadius): 1 v 2 where it stands
		local mates = { v(14, -1), v(14, 2) }
		local sim = newSim({
			bot("r1", "Red", v(0, 0), "Engage", "b1"),
			player("rp1", "Red", mates[1]),
			player("rp2", "Red", mates[2]),
			player("b1", "Blue", v(0, -4.5)),
			player("b2", "Blue", v(2.5, -4)),
		})
		local c = (mates[1] + mates[2]) / 2
		local before = fdist(sim.fighters[1].pos, c)
		for _ = 1, 30 * 2 do
			step(sim, DT)
		end
		local after = fdist(sim.fighters[1].pos, c)
		local note = string.format("distance to its teammates %.2f -> %.2f", before, after)
		expect.truthy(after <= before - 1, note)
		return note
	end)

	test("sim outnumbered, teammates 10 studs off (inside OddsRadius): measured only", function()
		local mates = { v(10, -1), v(10, 2) }
		local sim = newSim({
			bot("r1", "Red", v(0, 0), "Engage", "b1"),
			player("rp1", "Red", mates[1]),
			player("rp2", "Red", mates[2]),
			player("b1", "Blue", v(0, -4.5)),
			player("b2", "Blue", v(2.5, -4)),
		})
		local c = (mates[1] + mates[2]) / 2
		local before = fdist(sim.fighters[1].pos, c)
		local _, tacs = step(sim, DT)
		local odds0 = tacs.r1.odds
		for _ = 1, 30 * 2 - 1 do
			step(sim, DT)
		end
		return string.format("odds at start %d; distance to its teammates %.2f -> %.2f", odds0, before, fdist(sim.fighters[1].pos, c))
	end)

	local report = table.concat(lines, "\n") .. string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests

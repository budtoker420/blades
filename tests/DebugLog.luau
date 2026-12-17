--!nonstrict
-- Tests for the debug menu's combat log: StarterPlayerScripts.DebugLog (the
-- capped line buffer and the text of each kind of line). Runs in Edit mode
-- on a fresh clone of the module:
--   local T = require(game.ServerStorage.BladesTests.DebugLog:Clone())
--   local res = T.run()   -- { passed, failed, report }

local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local m = StarterPlayer.StarterPlayerScripts:FindFirstChild("DebugLog")
	assert(m and m:IsA("ModuleScript"), "missing StarterPlayerScripts.DebugLog")
	return require(m:Clone())
end

local expect = {}
function expect.eq(a, b, what)
	if a ~= b then
		error(string.format("%sexpected %s, got %s", what and (what .. ": ") or "", tostring(b), tostring(a)), 2)
	end
end
function expect.truthy(v, what)
	if not v then
		error((what or "value") .. ": expected truthy, got " .. tostring(v), 2)
	end
end
local function has(text, part, what)
	if type(text) ~= "string" or not string.find(text, part, 1, true) then
		error(string.format("%s: %q not in %q", what or "text", part, tostring(text)), 2)
	end
end

function Tests.run()
	local L = load()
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

	test("push stamps seconds since start and keeps the newest cap lines", function()
		local log = L.new(3)
		log:start(100)
		local v0 = log.version
		for i = 1, 5 do
			log:push(100 + i, "line " .. i, i % 2 == 0)
		end
		expect.truthy(log.version > v0, "version moves")
		expect.eq(#log.entries, 3, "capped")
		expect.eq(log.entries[1].text, "line 3", "oldest kept")
		expect.eq(log.entries[3].text, "line 5", "newest last")
		expect.eq(log.entries[1].t, 3, "seconds since start")
		expect.truthy(log.entries[3].id > log.entries[1].id, "ids grow")
		expect.eq(L.stamp(log.entries[1]), "    3.00", "stamp")
	end)

	test("visible filters to mine only", function()
		local log = L.new()
		log:start(0)
		log:push(1, "a", true)
		log:push(2, "b", false)
		log:push(3, "c", true)
		expect.eq(#log:visible(false), 3, "all")
		local mine = log:visible(true)
		expect.eq(#mine, 2, "mine")
		expect.eq(mine[2].text, "c", "order kept")
	end)

	test("start empties the log", function()
		local log = L.new()
		log:start(0)
		log:push(1, "a", true)
		log:start(5)
		expect.eq(#log.entries, 0, "empty")
		expect.eq(log:push(6, "b", true).t, 1, "stamps from the new start")
	end)

	test("feedback lines: a hit between fighters, and a message to this player alone", function()
		local me = Instance.new("Model")
		me.Name = "Me"
		local foe = Instance.new("Model")
		foe.Name = "Dummy2"
		local text, mine = L.feedback(me, "Hit", me, foe, 40, Vector3.zero)
		has(text, "HIT", "kind")
		has(text, "Me > Dummy2", "who")
		has(text, "-40", "damage")
		expect.eq(mine, true, "my hit is mine")
		local text2, mine2 = L.feedback(me, "Parried", foe, Instance.new("Model"), 0, Vector3.zero, "chamber")
		has(text2, "chamber", "extra")
		expect.eq(mine2, false, "someone else's")
		local text3, mine3 = L.feedback(me, "Rejected", "out of range")
		has(text3, "REJECTED", "kind")
		has(text3, "out of range", "reason")
		expect.eq(mine3, true, "sent to me alone")
		me:Destroy()
		foe:Destroy()
	end)

	test("report lines carry the result, reason and timing", function()
		local me = Instance.new("Model")
		me.Name = "Me"
		local text, mine = L.report(me, { result = "Rejected", reason = "late", attacker = me, target = nil, partName = "Head", action = "Right", phase = "Recovery", elapsed = 1.2345 })
		has(text, "REJECTED", "result")
		has(text, "(late)", "reason")
		has(text, "Head", "part")
		has(text, "Right Recovery 1235 ms", "timing")
		expect.eq(mine, true, "mine")
		local _, notMine = L.report(me, { result = "Passed" })
		expect.eq(notMine, false, "no attacker")
		me:Destroy()
	end)

	test("swing: a line when an action starts and when its phase changes, not every frame", function()
		local log = L.new()
		log:start(0)
		local s = { seq = 4, action = "Right", elapsed = 0 }
		local first = log:swing(s, "Windup")
		has(first, "Right #4", "start")
		expect.eq(log:swing(s, "Windup"), nil, "same phase")
		has(log:swing(s, "Release"), "> Release", "phase change")
		expect.eq(log:swing(nil, "Idle"), nil, "swing over")
		has(log:swing({ seq = 5, action = "Stab" }, "Windup"), "Stab #5", "next swing")
	end)

	test("describe shortens values", function()
		local m = Instance.new("Model")
		m.Name = "Thing"
		expect.eq(L.describe(m, 3, 1.5, nil, "x"), "Thing 3 1.500 - x", "values")
		m:Destroy()
	end)

	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests

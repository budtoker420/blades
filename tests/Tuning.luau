--!nonstrict
-- Tests for ReplicatedStorage.Blades.Tuning and Config.rebuild. Runs in Edit
-- mode on fresh clones of the modules, so the game's own Config is untouched.
--   local T = require(game.ServerStorage.BladesTests.Tuning:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- Expected values come from Config as it loads and from the contract in
-- Tuning's header.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tests = {}

-- fresh modules each time: every test starts from Config as written
local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_TuningTest"
	for _, name in { "Config", "SwingMath", "Weapons", "Tuning" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local ok, mods = pcall(function()
		return { P = require(holder.Config), M = require(holder.SwingMath), W = require(holder.Weapons), T = require(holder.Tuning), holder = holder }
	end)
	if not ok then
		holder:Destroy()
		error(mods, 0)
	end
	return mods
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
		error((what or "value") .. ": expected truthy, got " .. tostring(v), 2)
	end
end
function expect.falsy(v, what)
	if v then
		error((what or "value") .. ": expected falsy, got " .. tostring(v), 2)
	end
end

function Tests.run()
	local passed, failed, lines = 0, 0, {}
	local function test(name, fn)
		local okLoad, mods = pcall(load)
		local ok, err = okLoad, mods
		if okLoad then
			ok, err = pcall(fn, mods.T, mods.P, mods)
			mods.holder:Destroy()
		end
		if ok then
			passed += 1
			table.insert(lines, "[ ok ] " .. name)
		else
			failed += 1
			table.insert(lines, "[FAIL] " .. name .. " | " .. tostring(err))
		end
	end

	local function has(list, path)
		for _, e in list do
			if e.path == path then
				return e
			end
		end
		return nil
	end

	test("scopes are Base then the weapons in order", function(T, P)
		local scopes = T.scopes()
		expect.eq(scopes[1], T.Base, "first")
		for i, name in P.WeaponOrder do
			expect.eq(scopes[i + 1], name, "weapon " .. i)
		end
		expect.eq(#scopes, #P.WeaponOrder + 1, "count")
	end)

	test("the base list holds numbers and booleans, not names or weapons", function(T, P)
		local list = T.list(T.Base)
		local e = has(list, "Stamina.RegenRate")
		expect.truthy(e, "Stamina.RegenRate")
		expect.eq(e.group, "Stamina", "group")
		expect.eq(e.name, "RegenRate", "name")
		expect.eq(e.kind, "number", "kind")
		expect.eq(has(list, "HitStop").group, "General", "a top-level value's group")
		expect.eq(has(list, "Parry.Directional").kind, "boolean", "a switch")
		expect.truthy(has(list, "Dummy.AttackInterval.1"), "an array's numbers")
		expect.truthy(has(list, "Actions.Stab.windup"), "an action's timing")
		expect.falsy(has(list, "Actions.Stab.kind"), "a name")
		expect.falsy(has(list, "DefaultWeapon"), "a name at the top")
		expect.falsy(has(list, "Actions.ParryLeft.windup"), "a guard follows Parry")
		expect.falsy(has(list, "ArmorPierce"), "the default weapon's lifted value")
		for _, entry in list do
			expect.falsy(string.sub(entry.path, 1, 8) == "Weapons.", "weapons are scopes: " .. entry.path)
			expect.eq(type(T.get(T.Base, entry.path)), entry.kind, entry.path)
		end
		for i = 2, #list do
			expect.truthy(list[i - 1].path < list[i].path, "sorted")
		end
	end)

	test("a weapon lists its own values and what it may take from Config", function(T, P)
		local list = T.list("Greatsword")
		expect.truthy(has(list, "Blade.Tip"), "its blade")
		expect.truthy(has(list, "Stance.Scale"), "its stance")
		expect.truthy(has(list, "Stance.Pos.1"), "its stance position")
		expect.truthy(has(list, "Actions.Right.windup"), "its own timing")
		expect.truthy(has(list, "Stamina.RegenRate"), "Config's, as a new exception")
		expect.falsy(has(list, "Dummy.ParryChance"), "the game's own")
		expect.falsy(has(list, "Battle.TeamSize"), "the game's own")
		local default = T.list(P.DefaultWeapon)
		expect.truthy(has(default, "Blade.Tip"), "the default weapon's blade")
		expect.falsy(has(default, "Stamina.RegenRate"), "the default weapon is Config: nothing to except")
	end)

	test("check refuses what is not there or of another kind", function(T, P)
		expect.truthy(T.check(T.Base, "Stamina.RegenRate", 12))
		expect.falsy(T.check(T.Base, "Stamina.RegenRate", "12"), "a string")
		expect.falsy(T.check(T.Base, "Stamina.RegenRate", true), "a boolean for a number")
		expect.falsy(T.check(T.Base, "Stamina.RegenRate", 0 / 0), "nan")
		expect.falsy(T.check(T.Base, "Stamina.RegenRate", math.huge), "infinity")
		expect.falsy(T.check(T.Base, "Stamina.Nope", 1), "unknown path")
		expect.falsy(T.check(T.Base, "Stamina", 1), "a table")
		expect.falsy(T.check(T.Base, "Actions.Stab.kind", 1), "a name")
		expect.falsy(T.check(T.Base, "Weapons.Greatsword.ArmorPierce", 1), "a weapon through Base")
		expect.falsy(T.check(T.Base, "forWeapon", 1), "a function")
		expect.falsy(T.check("Spoon", "Blade.Tip", 1), "unknown scope")
		expect.falsy(T.check(nil, "Blade.Tip", 1), "no scope")
		expect.falsy(T.check(T.Base, 5, 1), "no path")
		expect.falsy(T.check("Greatsword", "Dummy.ParryChance", 1), "the game's own through a weapon")
		expect.truthy(T.check("Greatsword", "Stamina.RegenRate", 5), "a new exception")
		expect.truthy(T.check(T.Base, "Parry.Directional", false), "a switch")
	end)

	test("set changes Config, and every weapon that inherits the value", function(T, P)
		local was = P.Stamina.RegenRate
		expect.eq(P.forWeapon("Greatsword").Stamina.RegenRate, was, "inherited before")
		expect.truthy(T.set(T.Base, "Stamina.RegenRate", was + 3))
		expect.eq(P.Stamina.RegenRate, was + 3, "Config")
		expect.eq(P.forWeapon("Greatsword").Stamina.RegenRate, was + 3, "a weapon with its own Stamina table")
		expect.eq(P.forWeapon("Messer").Stamina.RegenRate, was + 3, "another")
		expect.eq(T.get(T.Base, "Stamina.RegenRate"), was + 3, "get")
		expect.eq(T.get("Greatsword", "Stamina.RegenRate"), was + 3, "get through a weapon")
		expect.truthy(T.isSet(T.Base, "Stamina.RegenRate"), "isSet")
		expect.falsy(T.isSet("Greatsword", "Stamina.RegenRate"), "not the weapon's")
		expect.eq(T.count(), 1, "count")
		expect.eq(T.default(T.Base, "Stamina.RegenRate"), was, "default")
	end)

	test("a weapon's own value is kept when Config's changes", function(T, P)
		local own = P.forWeapon("Greatsword").Actions.Right.windup
		expect.truthy(own ~= P.Actions.Right.windup, "the greatsword has its own windup")
		T.set(T.Base, "Actions.Right.windup", 0.9)
		expect.eq(P.Actions.Right.windup, 0.9, "Config")
		expect.eq(P.forWeapon("Greatsword").Actions.Right.windup, own, "the greatsword's")
	end)

	test("a weapon takes an exception of its own, and gives it back", function(T, P)
		local base = P.Stamina.RegenRate
		expect.truthy(T.set("Greatsword", "Stamina.RegenRate", base + 5))
		expect.eq(P.forWeapon("Greatsword").Stamina.RegenRate, base + 5, "the greatsword")
		expect.eq(P.Stamina.RegenRate, base, "Config untouched")
		expect.eq(P.forWeapon("Messer").Stamina.RegenRate, base, "another weapon untouched")
		expect.truthy(T.isSet("Greatsword", "Stamina.RegenRate"), "isSet")
		expect.truthy(T.reset("Greatsword", "Stamina.RegenRate"))
		expect.eq(P.forWeapon("Greatsword").Stamina.RegenRate, base, "inherits again")
		expect.eq(P.Weapons.Greatsword.Stamina.RegenRate, nil, "the exception is gone from its table")
		-- with no table of that name in the weapon at all
		expect.eq(P.Weapons.Greatsword.Feint, nil, "the greatsword has no Feint table")
		expect.truthy(T.set("Greatsword", "Feint.Lockout", 0.5))
		expect.eq(P.forWeapon("Greatsword").Feint.Lockout, 0.5, "a new table")
		expect.eq(P.forWeapon("Greatsword").Feint.Cutoff, P.Feint.Cutoff, "its other values inherit")
		expect.eq(P.Feint.Lockout ~= 0.5, true, "Config untouched")
		T.reset("Greatsword", "Feint.Lockout")
		expect.eq(P.forWeapon("Greatsword").Feint.Lockout, P.Feint.Lockout, "inherits again")
	end)

	test("forWeapon keeps its table across a change", function(T, P)
		local G = P.forWeapon("Greatsword")
		T.set(T.Base, "HitStop", 0.2)
		expect.eq(P.forWeapon("Greatsword"), G, "the same table")
		expect.eq(G.HitStop, 0.2, "reads the new value")
		expect.eq(G.Weapon, "Greatsword", "still that weapon's")
		expect.eq(P.forWeapon(P.DefaultWeapon), P, "the default weapon is Config")
	end)

	test("the guards follow Parry", function(T, P)
		T.set(T.Base, "Actions.Parry.release", 0.4)
		for guard in P.Parry.Guards do
			expect.eq(P.Actions[guard].release, 0.4, guard)
			expect.eq(P.Actions[guard].kind, "Parry", guard .. " kind")
			expect.eq(P.forWeapon("Battleaxe").Actions[guard].release, 0.4, guard .. " of a weapon")
		end
	end)

	test("the default weapon's values are tuned through its scope", function(T, P)
		expect.truthy(T.set(P.DefaultWeapon, "ArmorPierce", 0.3))
		expect.eq(P.ArmorPierce, 0.3, "lifted onto Config")
		expect.eq(P.Weapons[P.DefaultWeapon].ArmorPierce, 0.3, "the weapon's table")
		expect.eq(P.forWeapon("Greatsword").ArmorPierce, 0.15, "another weapon's own")
		T.reset(P.DefaultWeapon, "ArmorPierce")
		expect.eq(P.ArmorPierce, 0, "back")
	end)

	test("setting a value to what was loaded is a reset", function(T, P)
		local was = P.Stamina.Max
		T.set(T.Base, "Stamina.Max", was + 50)
		expect.eq(T.count(), 1, "one change")
		T.set(T.Base, "Stamina.Max", was)
		expect.eq(T.count(), 0, "none")
		expect.falsy(T.isSet(T.Base, "Stamina.Max"), "isSet")
		expect.falsy(T.reset(T.Base, "Stamina.Max"), "nothing to reset")
	end)

	test("a refused set changes nothing", function(T, P)
		local was = P.Stamina.Max
		local ok, why = T.set(T.Base, "Stamina.Max", "lots")
		expect.falsy(ok, "refused")
		expect.eq(type(why), "string", "with a reason")
		expect.eq(P.Stamina.Max, was, "unchanged")
		expect.eq(T.count(), 0, "no change counted")
	end)

	test("array numbers are tuned by index", function(T, P)
		local lo, hi = P.Dummy.AttackInterval[1], P.Dummy.AttackInterval[2]
		expect.truthy(T.set(T.Base, "Dummy.AttackInterval.1", 0.5))
		expect.eq(P.Dummy.AttackInterval[1], 0.5, "first")
		expect.eq(P.Dummy.AttackInterval[2], hi, "second untouched")
		T.reset(T.Base, "Dummy.AttackInterval.1")
		expect.eq(P.Dummy.AttackInterval[1], lo, "back")
	end)

	test("apply makes the changes exactly the given ones", function(T, P)
		local regen, max = P.Stamina.RegenRate, P.Stamina.Max
		T.set(T.Base, "Stamina.RegenRate", 20)
		T.set(T.Base, "HitStop", 0.5)
		local n = T.apply({ [T.Base] = { ["Stamina.Max"] = 150, ["Stamina.Nope"] = 1 }, Greatsword = { ["Blade.Tip"] = 5 }, Spoon = { x = 1 } })
		expect.eq(n, 2, "the two valid ones")
		expect.eq(P.Stamina.RegenRate, regen, "the old change is undone")
		expect.eq(P.HitStop, 0.07, "and the other")
		expect.eq(P.Stamina.Max, 150, "the new one is in")
		expect.eq(P.Weapons.Greatsword.Blade.Tip, 5, "the weapon's too")
		expect.eq(T.resetAll(), 0, "resetAll")
		expect.eq(P.Stamina.Max, max, "back")
		expect.near(P.Weapons.Greatsword.Blade.Tip, 4.6609, "back")
	end)

	test("encode and decode carry the changes", function(T, P)
		expect.eq(T.encode(), nil, "nothing to carry")
		T.set(T.Base, "Stamina.RegenRate", 12.5)
		T.set(T.Base, "Parry.Directional", false)
		T.set("Messer", "Actions.Stab.damage", 30)
		local text = T.encode()
		expect.eq(type(text), "string", "a string")
		local data = T.decode(text)
		expect.eq(data[T.Base]["Stamina.RegenRate"], 12.5, "number")
		expect.eq(data[T.Base]["Parry.Directional"], false, "false survives")
		expect.eq(data.Messer["Actions.Stab.damage"], 30, "weapon scope")
		expect.eq(T.decode(nil), nil, "nil")
		expect.eq(T.decode("{not json"), nil, "rubbish")
		-- another machine following: from nothing to the same state
		T.resetAll()
		expect.eq(P.Parry.Directional, true, "reset")
		expect.eq(T.apply(data), 3, "applied")
		expect.eq(P.Parry.Directional, false, "the switch")
		expect.eq(P.forWeapon("Messer").Actions.Stab.damage, 30, "the weapon")
	end)

	test("export writes the changes as Config lines", function(T, P)
		expect.eq(T.export(), "", "nothing changed")
		T.set(T.Base, "Stamina.RegenRate", 12)
		T.set(T.Base, "Dummy.AttackInterval.2", 5)
		T.set("Greatsword", "Feint.Lockout", 0.5)
		local text = T.export()
		expect.truthy(string.find(text, "Config.Stamina.RegenRate = 12 -- was 9", 1, true), text)
		expect.truthy(string.find(text, "Config.Dummy.AttackInterval[2] = 5 -- was 3.6", 1, true), text)
		expect.truthy(string.find(text, "Config.Weapons.Greatsword.Feint.Lockout = 0.5 -- was 0.35 (Config's own)", 1, true), text)
	end)

	test("listeners hear every change, until stopped", function(T, P)
		local heard = 0
		local stop = T.onChange(function()
			heard += 1
		end)
		T.set(T.Base, "HitStop", 0.1)
		T.reset(T.Base, "HitStop")
		expect.eq(heard, 2, "two changes")
		T.set(T.Base, "HitStop", "x")
		expect.eq(heard, 2, "a refusal is not a change")
		stop()
		T.set(T.Base, "HitStop", 0.1)
		expect.eq(heard, 2, "stopped")
	end)

	test("timings and reach follow a change", function(T, P, mods)
		local M, W = mods.M, mods.W
		local before = M.duration("Right", "Greatsword")
		T.set("Greatsword", "Actions.Right.recovery", 1.5)
		local g = P.Weapons.Greatsword.Actions.Right
		expect.near(M.duration("Right", "Greatsword"), g.windup + g.release + 1.5, "duration")
		expect.truthy(M.duration("Right", "Greatsword") ~= before, "changed")
		local _, phase = M.poseAt("Right", g.windup + g.release + 1.2, "Greatsword")
		expect.eq(phase, "Recovery", "the longer recovery is still running")
		local reach = W.geometry("Greatsword").reach
		T.set("Greatsword", "Stance.Scale", 1.5)
		expect.truthy(W.geometry("Greatsword").reach > reach, "a wider swing reaches further")
	end)

	test("step and round", function(T)
		expect.near(T.step(0.42), 0.01, "0.42")
		expect.near(T.step(9), 0.1, "9")
		expect.near(T.step(40), 1, "40")
		expect.near(T.step(190), 10, "190")
		expect.near(T.step(1), 0.1, "1")
		expect.near(T.step(-0.42), 0.01, "negative")
		expect.near(T.step(0), 0.05, "zero")
		expect.eq(T.round(0.1 + 0.2), 0.3, "round")
	end)

	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests

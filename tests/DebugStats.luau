--!nonstrict
-- Tests for the debug menu's Stats tab: StarterPlayerScripts.DebugStats.
-- Runs in Edit mode on fresh clones of Config, SwingMath, Weapons and the
-- module:
--   local T = require(game.ServerStorage.BladesTests.DebugStats:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- Expected values come from Config (through Weapons.params, as the game reads
-- them), never from reading a result back.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_DebugStatsTest"
	for _, name in { "Config", "SwingMath", "Weapons" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local stats = StarterPlayer.StarterPlayerScripts:FindFirstChild("DebugStats")
	assert(stats and stats:IsA("ModuleScript"), "missing StarterPlayerScripts.DebugStats")
	stats:Clone().Parent = holder
	local ok, mods = pcall(function()
		return { P = require(holder.Config), W = require(holder.Weapons), S = require(holder.DebugStats) }
	end)
	holder:Destroy()
	if not ok then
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

local function msOf(s: number): number
	return math.floor(s * 1000 + 0.5)
end

function Tests.run()
	local mods = load()
	local P, W, S = mods.P, mods.W, mods.S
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

	test("one row per weapon, in Config.WeaponOrder", function()
		local rows = S.rows(P, W)
		expect.eq(#rows, #P.WeaponOrder, "count")
		for i, name in P.WeaponOrder do
			expect.eq(rows[i].weapon, name, "row " .. i)
		end
	end)

	test("attack timings and damage are each weapon's own, in ms", function()
		for _, row in S.rows(P, W) do
			local params = W.params(row.weapon)
			expect.eq(#row.attacks, #S.ATTACKS, row.weapon .. " attack count")
			for i, a in row.attacks do
				local cfg = params.Actions[S.ATTACKS[i]]
				local what = row.weapon .. " " .. a.name
				expect.eq(a.name, S.ATTACKS[i], what .. " order")
				expect.eq(a.windup, msOf(cfg.windup), what .. " windup")
				expect.eq(a.release, msOf(cfg.release), what .. " release")
				expect.eq(a.recovery, msOf(cfg.recovery), what .. " recovery")
				expect.eq(a.total, msOf(cfg.windup) + msOf(cfg.release) + msOf(cfg.recovery), what .. " total")
				expect.eq(a.damage, cfg.damage, what .. " damage")
			end
		end
	end)

	test("reach, pierce, parry, combo and stamina per weapon", function()
		for _, row in S.rows(P, W) do
			local params = W.params(row.weapon)
			local what = row.weapon
			expect.near(row.reach, W.geometry(row.weapon).reach, what .. " reach")
			expect.eq(row.pierce, params.ArmorPierce or 0, what .. " pierce")
			local parry = params.Actions.Parry
			expect.eq(row.parry.release, msOf(parry.release), what .. " parry release")
			expect.eq(row.parry.recovery, msOf(parry.recovery), what .. " parry recovery")
			expect.eq(row.parry.block, msOf(parry.windup + parry.release), what .. " block window")
			expect.eq(row.combo.Strike, msOf(params.Combo.Time.Strike), what .. " combo strike")
			expect.eq(row.combo.Stab, msOf(params.Combo.Time.Stab), what .. " combo stab")
			expect.eq(row.stamina.attack.Strike, params.Stamina.AttackCost.Strike, what .. " attack cost")
			expect.eq(row.stamina.miss.Stab, params.Stamina.MissCost.Stab, what .. " miss cost")
			expect.eq(row.stamina.drain.Strike, params.Stamina.Drain.Strike, what .. " drain")
			expect.eq(row.stamina.negation, params.Stamina.ParryNegation, what .. " negation")
		end
	end)

	test("a weapon's overrides show, not the defaults", function()
		-- Greatsword overrides its strike windup, Messer its parry negation
		local byName = {}
		for _, row in S.rows(P, W) do
			byName[row.weapon] = row
		end
		local great = byName.Greatsword
		if great then
			expect.eq(great.attacks[1].windup, msOf(P.Weapons.Greatsword.Actions.Right.windup), "Greatsword Right windup")
		end
		local messer = byName.Messer
		if messer then
			expect.eq(messer.stamina.negation, P.Weapons.Messer.Stamina.ParryNegation, "Messer negation")
		end
	end)

	test("rows are read live: a Config change shows on the next call", function()
		local before = S.rows(P, W)[1].attacks[1].windup
		local cfg = W.params(P.DefaultWeapon).Actions.Right
		local was = cfg.windup
		cfg.windup = was + 0.123
		local after = S.rows(P, W)[1].attacks[1].windup
		cfg.windup = was
		expect.eq(P.WeaponOrder[1], P.DefaultWeapon, "the first row is the default weapon")
		expect.eq(after, before + 123, "windup after the change")
	end)

	test("lines: a block per weapon, every attack listed", function()
		local text = table.concat(S.lines(S.rows(P, W)), "\n")
		for _, name in P.WeaponOrder do
			expect.truthy(string.find(text, string.upper(name), 1, true), name .. " heading")
		end
		for _, a in S.ATTACKS do
			expect.truthy(string.find(text, a, 1, true), a .. " row")
		end
		expect.truthy(string.find(text, "Parry", 1, true), "parry row")
		for _, l in S.lines(S.rows(P, W)) do
			expect.truthy(#l <= 44, "line fits the panel: " .. l)
		end
	end)

	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests

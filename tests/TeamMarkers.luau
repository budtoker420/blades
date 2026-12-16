--!nonstrict
-- Unit tests for the team battle's head markers (StarterPlayerScripts.TeamMarkers,
-- TeamMarkers.style): who gets a marker, in which colour, how big, and which
-- ones show through walls.
-- Runs in Edit mode; requires a fresh clone so the edited module is the one tested.
--   local T = require(game.ServerStorage.BladesTests.TeamMarkers:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- The contract: allies are drawn on top, enemies (a little smaller) and
-- everyone seen from outside the battle are not; a fighter that is down or
-- dead, or has no known team, gets no marker. How it looks needs a playtest.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local config = src:FindFirstChild("Config")
	assert(config and config:IsA("ModuleScript"), "missing ReplicatedStorage.Blades.Config")
	local markers = StarterPlayer.StarterPlayerScripts:FindFirstChild("TeamMarkers")
	assert(markers and markers:IsA("ModuleScript"), "missing StarterPlayerScripts.TeamMarkers")
	local holder = Instance.new("Folder")
	holder.Name = "_TeamMarkersTest"
	markers:Clone().Parent = holder
	config:Clone().Parent = holder
	local ok, mods = pcall(function()
		local P = require(holder.Config)
		local TM = require(holder.TeamMarkers)
		TM.use(P)
		return { P = P, TM = TM }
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

function Tests.run()
	local mods = load()
	local P, TM = mods.P, mods.TM
	local lines, passed, failed = {}, 0, 0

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

	local TEAMS = P.Battle.Teams
	local COLORS = P.Battle.Colors

	test("the battle has two coloured teams", function()
		expect.eq(#TEAMS, 2, "teams")
		for _, team in TEAMS do
			expect.eq(typeof(COLORS[team]), "Color3", team)
		end
	end)

	-- Your own side shows through walls and the crowd, at full size.
	test("allies are on top, in their colour", function()
		for _, team in TEAMS do
			local s = TM.style(team, team, false)
			expect.truthy(s.visible, team .. " visible")
			expect.truthy(s.onTop, team .. " on top")
			expect.truthy(s.ally, team .. " ally")
			expect.eq(s.color, COLORS[team], team .. " colour")
			expect.eq(s.size, TM.Tuning.AllySize, team .. " size")
		end
	end)

	-- The other side is hidden behind walls and drawn a little smaller.
	test("enemies are not on top, smaller, in their own colour", function()
		local s = TM.style(TEAMS[1], TEAMS[2], false)
		expect.truthy(s.visible, "visible")
		expect.falsy(s.onTop, "on top")
		expect.falsy(s.ally, "ally")
		expect.eq(s.color, COLORS[TEAMS[2]], "colour")
		expect.truthy(s.size < TM.Tuning.AllySize, "smaller than an ally")
		expect.truthy(s.size > 0, "has a size")
	end)

	-- Only a shared team draws on top: every pair of teams.
	test("on top exactly when the teams match", function()
		for _, mine in TEAMS do
			for _, theirs in TEAMS do
				local s = TM.style(mine, theirs, false)
				expect.eq(s.onTop, mine == theirs, mine .. " sees " .. theirs)
				expect.eq(s.color, COLORS[theirs], mine .. " sees " .. theirs .. " colour")
			end
		end
	end)

	-- Watching the battle from outside: every fighter's plain team marker.
	test("outside the battle every fighter gets its plain marker", function()
		for _, team in TEAMS do
			local s = TM.style(nil, team, false)
			expect.truthy(s.visible, team .. " visible")
			expect.falsy(s.onTop, team .. " on top")
			expect.falsy(s.ally, team .. " ally")
			expect.eq(s.color, COLORS[team], team .. " colour")
			expect.eq(s.size, TM.Tuning.PlainSize, team .. " size")
		end
		-- a team the battle does not know counts as not being in it
		local s = TM.style("Green", TEAMS[1], false)
		expect.falsy(s.onTop, "unknown own team")
		expect.eq(s.size, TM.Tuning.PlainSize, "unknown own team size")
	end)

	-- Down (ragdolled) or dead: no marker, for any viewer.
	test("a fighter that is down has no marker", function()
		for _, team in TEAMS do
			expect.falsy(TM.style(team, team, true).visible, "ally down")
			expect.falsy(TM.style(nil, team, true).visible, "outsider sees down")
		end
		expect.falsy(TM.style(TEAMS[1], TEAMS[2], true).visible, "enemy down")
	end)

	-- Dummies and duel bots outside the battle carry no team: no marker.
	test("no team or an unknown team gets no marker", function()
		expect.falsy(TM.style(nil, nil, false).visible, "nobody")
		expect.falsy(TM.style(TEAMS[1], nil, false).visible, "in the battle, they are not")
		expect.falsy(TM.style(TEAMS[1], "Green", false).visible, "unknown team")
		expect.falsy(TM.style(nil, "", false).visible, "empty team")
	end)

	local report = table.concat(lines, "\n") .. string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests

--!nonstrict
-- Tests for ServerScriptService.BladesLoadout (the menu's requests). Runs in
-- Edit mode on a cloned dummy in a temporary folder; nothing is left behind.
--   local T = require(game.ServerStorage.BladesTests.Loadout:Clone())
--   local res = T.run()   -- { passed, failed, report }

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Tests = {}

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
function expect.falsy(v, what)
	if v then
		error((what or "value") .. ": expected falsy, got " .. tostring(v), 2)
	end
end

function Tests.run()
	-- fresh copies, so an edited module is the one tested (require caches)
	local copy = ServerScriptService.BladesLoadout:Clone()
	copy.Name = "_BladesLoadoutTest"
	copy.Parent = ServerScriptService
	local loaded, L = pcall(require, copy)
	copy:Destroy()
	if not loaded then
		error(L, 0)
	end
	local P = require(ReplicatedStorage.Blades.Config:Clone())
	local passed, failed, lines = 0, 0, {}

	local folder = Instance.new("Folder")
	folder.Name = "_LoadoutTest"
	folder.Parent = workspace
	local source = workspace.TrainingGround.Dummies:FindFirstChildWhichIsA("Model")
	local function dummy(name)
		local d = source:Clone()
		d.Name = name
		d:SetAttribute("Armor", nil)
		d:SetAttribute("Weapon", nil)
		local old = d:FindFirstChild("Armor")
		if old then
			old:Destroy()
		end
		d.Parent = folder
		return d
	end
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

	local ok, err = pcall(function()
		test("options are clamped to their Config ranges; anything else is dropped", function()
			local O = P.Options
			expect.truthy(O.FieldOfView.Max == 130, "field of view tops out at 130")
			expect.truthy(O.FieldOfView.Min < O.FieldOfView.Default and O.FieldOfView.Default < O.FieldOfView.Max, "FoV default inside its range")
			expect.eq(O.DirectionSensitivity.Default, 1, "direction sensitivity defaults to 1")
			local c = L.clampSettings({ DirectionSensitivity = 99, FieldOfView = 200, Cheat = 5 }, P)
			expect.eq(c.DirectionSensitivity, O.DirectionSensitivity.Max, "sensitivity capped")
			expect.eq(c.FieldOfView, 130, "FoV capped at 130")
			expect.eq(c.Cheat, nil, "unknown option dropped")
			c = L.clampSettings({ DirectionSensitivity = -1, FieldOfView = 1 }, P)
			expect.eq(c.DirectionSensitivity, O.DirectionSensitivity.Min, "sensitivity floor")
			expect.eq(c.FieldOfView, O.FieldOfView.Min, "FoV floor")
			c = L.clampSettings({ DirectionSensitivity = 1.5, FieldOfView = 95 }, P)
			expect.eq(c.DirectionSensitivity, 1.5, "in range: kept")
			expect.eq(c.FieldOfView, 95, "in range: kept")
			c = L.clampSettings({ DirectionSensitivity = "fast", FieldOfView = 0 / 0 }, P)
			expect.eq(next(c), nil, "a string and a NaN are dropped")
			expect.eq(next(L.clampSettings(nil, P)), nil, "nil")
			expect.eq(next(L.clampSettings("x", P)), nil, "not a table")
		end)

		test("a request may change the actor's own character or a training dummy, nothing else", function()
			local me, d = dummy("Me"), dummy("Dummy")
			me:SetAttribute("IsDummy", nil)
			CollectionService:AddTag(d, "Combatant")
			expect.eq(L.target(me, nil, P), me, "nil: one's own")
			expect.eq(L.target(me, me, P), me, "one's own")
			expect.eq(L.target(me, d, P), d, "a dummy")
			expect.eq(L.target(nil, nil, P), nil, "no character, nothing to change")
			local other = dummy("Other")
			other:SetAttribute("IsDummy", nil)
			CollectionService:AddTag(other, "Combatant")
			expect.eq(L.target(me, other, P), nil, "another fighter who is no dummy")
			expect.eq(L.target(me, workspace.Terrain, P), nil, "not a model")
			expect.eq(L.target(me, "Dummy", P), nil, "not an instance")
			local untagged = dummy("Untagged")
			CollectionService:RemoveTag(untagged, "Combatant")
			expect.eq(L.target(me, untagged, P), nil, "a dummy that is no combatant")
			local closed = table.clone(P)
			closed.Loadout = { Dummies = false }
			expect.eq(L.target(me, d, closed), nil, "dummies are off limits when Config says so")
			expect.eq(L.target(me, me, closed), me, "but one's own never is")
		end)

		test("weapon requests set the attribute, remember one's own, and refuse unknown names", function()
			local me, d = dummy("Me2"), dummy("Dummy2")
			CollectionService:AddTag(d, "Combatant")
			local keep = Instance.new("Folder")
			expect.truthy(L.apply(me, keep, "Weapon", nil, "Greatsword", P), "own weapon applied")
			expect.eq(me:GetAttribute("Weapon"), "Greatsword", "on the character")
			expect.eq(keep:GetAttribute("Weapon"), "Greatsword", "remembered for the respawn")
			expect.truthy(L.apply(me, keep, "Weapon", d, "Battleaxe", P), "dummy weapon applied")
			expect.eq(d:GetAttribute("Weapon"), "Battleaxe", "on the dummy")
			expect.eq(keep:GetAttribute("Weapon"), "Greatsword", "a dummy's choice is not remembered as one's own")
			expect.eq(me:GetAttribute("Weapon"), "Greatsword", "nor put on oneself")
			expect.falsy(L.apply(me, keep, "Weapon", nil, "Spoon", P), "unknown weapon refused")
			expect.falsy(L.apply(me, keep, "Weapon", nil, 7, P), "not a name")
			expect.eq(me:GetAttribute("Weapon"), "Greatsword", "unchanged after a refusal")
			expect.falsy(L.apply(me, keep, "Hat", nil, "Greatsword", P), "unknown request")
			expect.falsy(L.apply(nil, keep, "Weapon", nil, "Greatsword", P), "no character")
			keep:Destroy()
		end)

		test("armour requests dress and undress, remember one's own, and refuse unknown sets", function()
			local me, d = dummy("Me3"), dummy("Dummy3")
			CollectionService:AddTag(d, "Combatant")
			local keep = Instance.new("Folder")
			expect.truthy(L.apply(me, keep, "Armor", nil, "Plate", P), "own armour applied")
			expect.eq(me:GetAttribute("Armor"), "Plate", "on the character")
			expect.eq(keep:GetAttribute("Armor"), "Plate", "remembered")
			expect.truthy(L.apply(me, keep, "Armor", d, "Leather", P), "dummy armour applied")
			expect.eq(d:GetAttribute("Armor"), "Leather", "on the dummy")
			expect.eq(keep:GetAttribute("Armor"), "Plate", "own choice untouched")
			expect.falsy(L.apply(me, keep, "Armor", nil, "Mithril", P), "unknown set refused")
			expect.eq(me:GetAttribute("Armor"), "Plate", "unchanged after a refusal")
			expect.truthy(L.apply(me, keep, "Armor", nil, "", P), "none")
			expect.truthy(me:GetAttribute("Armor") == nil or me:GetAttribute("Armor") == "", "armour off")
			expect.eq(keep:GetAttribute("Armor"), "", "and remembered as off")
			expect.eq(me:FindFirstChild("Armor"), nil, "no pieces left on")
			keep:Destroy()
		end)

		test("every Config.Armor set, Hunter too, can be asked for, for oneself and for a dummy", function()
			local me, d = dummy("Me4"), dummy("Dummy4")
			CollectionService:AddTag(d, "Combatant")
			local keep = Instance.new("Folder")
			expect.truthy(P.Armor.Hunter, "Config.Armor has Hunter")
			for _, set in P.ArmorOrder do
				expect.truthy(L.apply(me, keep, "Armor", nil, set, P), set .. " applied")
				expect.eq(me:GetAttribute("Armor"), set, set .. " on the character")
				expect.eq(keep:GetAttribute("Armor"), set, set .. " remembered")
				expect.truthy(L.apply(me, keep, "Armor", d, set, P), set .. " on a dummy")
				expect.eq(d:GetAttribute("Armor"), set, set .. " on the dummy")
			end
			-- Hunter is its own set, not an alias the server rewrites to Leather
			expect.truthy(L.apply(me, keep, "Armor", nil, "Hunter", P), "Hunter again")
			expect.eq(me:GetAttribute("Armor"), "Hunter", "worn as Hunter")
			local pieces = me:FindFirstChild("Armor")
			expect.eq(pieces and pieces:GetAttribute("Set"), "Hunter", "pieces folder says Hunter")
			keep:Destroy()
		end)

		test("in a team battle a player wears the team's armour; their own choice waits for afterwards", function()
			local B = P.Battle
			expect.truthy(B and B.Armor, "Config.Battle.Armor")
			for _, team in B.Teams do
				local set = B.Armor[team]
				expect.truthy(set and P.Armor[set], team .. " wears a known set")
				expect.eq(L.teamArmor(team, P), set, team .. "'s set")
				expect.eq(L.wornArmor("Plate", team, P), set, team .. " wins over one's own choice")
				expect.eq(L.wornArmor(nil, team, P), set, team .. " over none")
			end
			expect.eq(L.teamArmor(nil, P), nil, "no team")
			expect.eq(L.teamArmor("Green", P), nil, "unknown team")
			expect.eq(L.wornArmor("Plate", nil, P), "Plate", "out of a battle: one's own")
			expect.eq(L.wornArmor("Plate", "Green", P), "Plate", "an unknown team changes nothing")
			expect.eq(L.wornArmor("", nil, P), nil, "chosen none")
			expect.eq(L.wornArmor("Mithril", nil, P), nil, "unknown set")
			-- asking for armour mid-battle is remembered, not worn
			local me, d = dummy("Me5"), dummy("Dummy5")
			CollectionService:AddTag(d, "Combatant")
			local keep = Instance.new("Folder")
			keep:SetAttribute("BattleTeam", B.Teams[1])
			expect.truthy(L.apply(me, keep, "Armor", nil, "Plate", P), "own armour asked for in a battle")
			expect.eq(me:GetAttribute("Armor"), nil, "not put on")
			expect.eq(keep:GetAttribute("Armor"), "Plate", "but remembered")
			expect.truthy(L.apply(me, keep, "Armor", nil, "", P), "none asked for in a battle")
			expect.eq(keep:GetAttribute("Armor"), "", "remembered as none")
			expect.falsy(L.apply(me, keep, "Armor", nil, "Mithril", P), "an unknown set is still refused")
			expect.truthy(L.apply(me, keep, "Armor", d, "Plate", P), "a dummy is dressed as before")
			expect.eq(d:GetAttribute("Armor"), "Plate", "on the dummy")
			keep:Destroy()
		end)
	end)

	folder:Destroy()
	if not ok then
		failed += 1
		table.insert(lines, "[FAIL] suite error | " .. tostring(err))
	end
	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests

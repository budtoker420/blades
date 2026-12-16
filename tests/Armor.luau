--!nonstrict
-- Tests for ServerScriptService.BladesArmor (equip / unequip / sync) and how
-- armour behaves with hit detection and BladesDismember.
-- Runs in Edit mode; requires fresh clones of BladesArmor, BladesDismember
-- and Sweep so an edited module is always the one tested:
--   local T = require(game.ServerStorage.BladesTests.Armor:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- It works on a copy of a training dummy and on placeholder armour sets in a
-- temporary workspace folder (_ArmorTest), never on
-- ReplicatedStorage.Blades.Armor, and removes everything it made (also the
-- BladesGore folder its BladesDismember clone creates).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Tests = {}

local LIMBS = { "Head", "Torso", "Left Arm", "Right Arm", "Left Leg", "Right Leg" }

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
function expect.cf(a: CFrame, b: CFrame, what, tol)
	tol = tol or 1e-3
	local d = a:ToObjectSpace(b)
	local _, angle = d:ToAxisAngle()
	if d.Position.Magnitude > tol or math.abs(angle) > tol then
		error(string.format("%sCFrames differ by %.4f studs, %.4f rad", what and (what .. ": ") or "", d.Position.Magnitude, angle), 2)
	end
end

local function load()
	local holder = Instance.new("Folder")
	holder.Name = "_ArmorTestModules"
	for _, name in { "BladesArmor", "BladesDismember" } do
		local m = ServerScriptService:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ServerScriptService." .. name)
		m:Clone().Parent = holder
	end
	local sweep = ReplicatedStorage.Blades:FindFirstChild("Sweep")
	assert(sweep and sweep:IsA("ModuleScript"), "missing ReplicatedStorage.Blades.Sweep")
	sweep:Clone().Parent = holder
	local ok, mods = pcall(function()
		return {
			Armor = require(holder.BladesArmor),
			Dismember = require(holder.BladesDismember),
			Sweep = require(holder.Sweep),
			Config = require(ReplicatedStorage.Blades.Config),
		}
	end)
	if not ok then
		holder:Destroy()
		error(mods, 0)
	end
	return mods, holder
end

local function part(name: string, size: Vector3, cf: CFrame, parent: Instance): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.CFrame = cf
	p.Anchored = true
	p.CanCollide = true -- equip must switch these off
	p.CanQuery = true
	p.CanTouch = true
	p.Transparency = 0.2
	p.Parent = parent
	return p
end

-- Placeholder sets, authored at the origin (a piece's pivot = its limb's CFrame):
-- Plate covers every limb (Torso is a two-part Model with an offset part),
-- Leather only the head and torso; one stray child has a non-limb name.
-- Hunter (Leather's stats, its own looks) the head and both arms.
local function makeAssets(parent: Instance): Folder
	local root = Instance.new("Folder")
	root.Name = "Assets"
	local plate = Instance.new("Folder")
	plate.Name = "Plate"
	plate.Parent = root
	for _, limb in LIMBS do
		if limb == "Torso" then
			local m = Instance.new("Model")
			m.Name = "Torso"
			part("Breastplate", Vector3.new(2.3, 2.2, 1.3), CFrame.new(0, 0, -0.1), m)
			part("Pauldron", Vector3.new(0.8, 0.4, 1.3), CFrame.new(1.2, 1.1, 0), m)
			m.WorldPivot = CFrame.identity
			m.Parent = plate
		else
			-- larger than the limb: a shell a ray from outside meets first
			local size = if limb == "Head" then Vector3.new(2.6, 1.6, 1.6) else Vector3.new(1.3, 2.1, 1.3)
			part(limb, size, CFrame.identity, plate)
		end
	end
	local leather = Instance.new("Folder")
	leather.Name = "Leather"
	leather.Parent = root
	part("Head", Vector3.new(2.5, 1.5, 1.5), CFrame.identity, leather)
	part("Torso", Vector3.new(2.2, 2.1, 1.2), CFrame.identity, leather)
	part("Cape", Vector3.new(2, 3, 0.2), CFrame.identity, leather)
	local hunter = Instance.new("Folder")
	hunter.Name = "Hunter"
	hunter.Parent = root
	part("Head", Vector3.new(2.4, 1.4, 1.4), CFrame.identity, hunter)
	part("Left Arm", Vector3.new(1.2, 2.05, 1.2), CFrame.identity, hunter)
	part("Right Arm", Vector3.new(1.2, 2.05, 1.2), CFrame.identity, hunter)
	root.Parent = parent
	return root
end

local function armourParts(rig: Model): { BasePart }
	local list = {}
	local folder = rig:FindFirstChild("Armor")
	if folder then
		for _, d in folder:GetDescendants() do
			if d:IsA("BasePart") then
				table.insert(list, d)
			end
		end
	end
	return list
end

local function piecesOn(rig: Model, limb: string): { BasePart }
	local list = {}
	for _, p in armourParts(rig) do
		if p:GetAttribute("ArmorLimb") == limb then
			table.insert(list, p)
		end
	end
	return list
end

function Tests.run()
	local goreBefore = {}
	for _, c in workspace:GetChildren() do
		if c.Name == "BladesGore" then
			goreBefore[c] = true
		end
	end
	local mods, holder = load()
	local Armor, Dismember, Sweep, Config = mods.Armor, mods.Dismember, mods.Sweep, mods.Config
	local lines, passed, failed = {}, 0, 0

	local sandbox = Instance.new("Folder")
	sandbox.Name = "_ArmorTest"
	sandbox.Parent = workspace
	Armor.Assets = makeAssets(sandbox)

	local source = workspace:FindFirstChild("TrainingGround")
		and workspace.TrainingGround:FindFirstChild("Dummies")
		and workspace.TrainingGround.Dummies:FindFirstChildWhichIsA("Model")
	local spot = 0
	local function freshRig(): Model
		assert(source, "no dummy under workspace.TrainingGround.Dummies to copy")
		local rig = source:Clone()
		rig.Name = "ArmorTestRig"
		for name in rig:GetAttributes() do
			rig:SetAttribute(name, nil)
		end
		local old = rig:FindFirstChild("Armor")
		if old then
			old:Destroy()
		end
		spot += 1
		rig:PivotTo(CFrame.new(5000 + spot * 20, 500, 5000) * CFrame.Angles(0, math.rad(30 * spot), 0))
		rig.Parent = sandbox
		return rig
	end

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

	-- Equip -------------------------------------------------------------------------------------

	-- The attribute names the set; pieces go in the character's Armor folder.
	test("equip sets the Armor attribute and fills the Armor folder", function()
		local rig = freshRig()
		expect.eq(Armor.equip(rig, "Plate"), true, "equip returns true")
		expect.eq(rig:GetAttribute("Armor"), "Plate", "attribute")
		expect.eq(Armor.worn(rig), "Plate", "worn")
		local folder = rig:FindFirstChild("Armor")
		expect.truthy(folder and folder:IsA("Folder"), "Armor folder")
		expect.eq(folder:GetAttribute("Set"), "Plate", "folder Set")
		for _, limb in LIMBS do
			expect.truthy(#piecesOn(rig, limb) > 0, "a piece on " .. limb)
		end
		expect.eq(#piecesOn(rig, "Torso"), 2, "both torso parts")
	end)

	-- Each piece sits at its limb with the authored offset and is welded to it.
	test("pieces are placed at their limb and welded to it", function()
		local rig = freshRig()
		Armor.equip(rig, "Plate")
		for _, limb in LIMBS do
			local l = rig[limb]
			for _, p in piecesOn(rig, limb) do
				local want = l.CFrame * (if p.Name == "Pauldron" then CFrame.new(1.2, 1.1, 0) elseif p.Name == "Breastplate" then CFrame.new(0, 0, -0.1) else CFrame.identity)
				expect.cf(p.CFrame, want, limb .. " " .. p.Name)
				local weld = p:FindFirstChildWhichIsA("WeldConstraint")
				expect.truthy(weld, limb .. " weld")
				expect.eq(weld.Part0, l, limb .. " weld Part0")
				expect.eq(weld.Part1, p, limb .. " weld Part1")
			end
		end
	end)

	-- Armour never takes part in physics or queries, and adds no mass.
	test("pieces are massless, unanchored, no collide / query / touch", function()
		local rig = freshRig()
		Armor.equip(rig, "Plate")
		local parts = armourParts(rig)
		expect.truthy(#parts >= 7, "parts")
		for _, p in parts do
			expect.eq(p.Massless, true, p.Name .. " Massless")
			expect.eq(p.Anchored, false, p.Name .. " Anchored")
			expect.eq(p.CanCollide, false, p.Name .. " CanCollide")
			expect.eq(p.CanQuery, false, p.Name .. " CanQuery")
			expect.eq(p.CanTouch, false, p.Name .. " CanTouch")
		end
	end)

	-- A set that skips limbs, or has a stray child, still equips what it has.
	test("a set with missing or stray pieces equips what it has", function()
		local rig = freshRig()
		expect.eq(Armor.equip(rig, "Leather"), true)
		expect.eq(#piecesOn(rig, "Head"), 1, "head")
		expect.eq(#piecesOn(rig, "Torso"), 1, "torso")
		expect.eq(#piecesOn(rig, "Left Arm"), 0, "no arm piece")
		expect.eq(#armourParts(rig), 2, "the stray Cape is skipped")
	end)

	-- Hunter is a set of its own: Leather's numbers, its own pieces.
	test("Hunter equips its own pieces, and swaps with Leather", function()
		expect.truthy(Config.Armor.Hunter, "Config.Armor has Hunter")
		local rig = freshRig()
		expect.eq(Armor.equip(rig, "Hunter"), true, "equip returns true")
		expect.eq(rig:GetAttribute("Armor"), "Hunter", "attribute")
		expect.eq(Armor.worn(rig), "Hunter", "worn")
		expect.eq(rig.Armor:GetAttribute("Set"), "Hunter", "folder Set")
		expect.eq(#piecesOn(rig, "Head"), 1, "hood")
		expect.eq(#piecesOn(rig, "Left Arm"), 1, "left bracer")
		expect.eq(#piecesOn(rig, "Right Arm"), 1, "right bracer")
		expect.eq(#piecesOn(rig, "Torso"), 0, "no torso piece")
		Armor.equip(rig, "Leather")
		expect.eq(rig.Armor:GetAttribute("Set"), "Leather", "Leather replaces Hunter")
		expect.eq(#piecesOn(rig, "Left Arm"), 0, "Hunter's bracers gone")
		expect.eq(#armourParts(rig), 2, "leather pieces only")
		Armor.equip(rig, "Hunter")
		expect.eq(rig.Armor:GetAttribute("Set"), "Hunter", "and back")
		expect.eq(#armourParts(rig), 3, "hunter pieces only")
	end)

	-- With no assets at all the armour still counts: attribute set, nothing drawn
	-- (Hunter's meshes may not be in the place yet).
	test("missing asset set: attribute set, no pieces, no error", function()
		local saved = Armor.Assets
		Armor.Assets = Instance.new("Folder") -- holds no sets
		local ok, err = pcall(function()
			for _, set in { "Plate", "Hunter" } do
				local rig = freshRig()
				expect.eq(Armor.equip(rig, set), true, set)
				expect.eq(rig:GetAttribute("Armor"), set, set .. " attribute")
				expect.eq(#armourParts(rig), 0, set .. ": nothing drawn")
			end
		end)
		Armor.Assets = saved
		if not ok then
			error(err, 0)
		end
	end)

	-- An unknown set changes nothing.
	test("equip of an unknown set returns false and changes nothing", function()
		local rig = freshRig()
		Armor.equip(rig, "Leather")
		expect.eq(Armor.equip(rig, "Mithril"), false)
		expect.eq(rig:GetAttribute("Armor"), "Leather", "attribute kept")
		expect.eq(#armourParts(rig), 2, "pieces kept")
	end)

	-- Re-equipping the same set keeps the pieces; another set replaces them.
	test("same set is a no-op, another set replaces the pieces", function()
		local rig = freshRig()
		Armor.equip(rig, "Plate")
		local folder = rig:FindFirstChild("Armor")
		Armor.equip(rig, "Plate")
		expect.eq(rig:FindFirstChild("Armor"), folder, "same folder")
		Armor.equip(rig, "Leather")
		local folders = 0
		for _, c in rig:GetChildren() do
			if c.Name == "Armor" then
				folders += 1
			end
		end
		expect.eq(folders, 1, "one Armor folder")
		expect.eq(rig.Armor:GetAttribute("Set"), "Leather", "set")
		expect.eq(#armourParts(rig), 2, "leather pieces only")
	end)

	-- Unequip clears the attribute and the pieces.
	test("unequip removes the attribute and every piece", function()
		local rig = freshRig()
		Armor.equip(rig, "Plate")
		Armor.unequip(rig)
		expect.eq(rig:GetAttribute("Armor"), nil, "attribute")
		expect.eq(rig:FindFirstChild("Armor"), nil, "folder")
		expect.eq(Armor.worn(rig), nil, "worn")
	end)

	-- sync follows an attribute written directly (a dummy set up in Studio).
	test("sync dresses a rig from its Armor attribute", function()
		local rig = freshRig()
		rig:SetAttribute("Armor", "Leather")
		Armor.sync(rig)
		expect.eq(#armourParts(rig), 2, "dressed")
		rig:SetAttribute("Armor", "Nonsense")
		Armor.sync(rig)
		expect.eq(#armourParts(rig), 0, "unknown set: undressed")
	end)

	-- Hit detection ------------------------------------------------------------------------------

	-- A blade ray through an armoured head reports the Head itself, so the zone holds.
	test("blade rays pass armour and hit the limb (zone unchanged)", function()
		local rig = freshRig()
		Armor.equip(rig, "Plate")
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Include
		params.FilterDescendantsInstances = { rig }
		for _, limb in { "Head", "Torso", "Right Arm", "Left Leg" } do
			local l = rig[limb]
			local from = l.Position + l.CFrame.LookVector * 6
			local hit = workspace:Raycast(from, l.Position - from, params)
			expect.truthy(hit, limb .. " ray hit something")
			-- the root part overlaps the torso; the server counts it as the torso
			local want = if limb == "Torso" and hit.Instance.Name == "HumanoidRootPart" then hit.Instance else l
			expect.eq(hit.Instance, want, limb .. " ray hit the limb")
			expect.eq(Sweep.findCombatant(hit.Instance), rig, limb .. " combatant")
		end
	end)

	-- Dismemberment ------------------------------------------------------------------------------

	-- A severed head flies off with its helmet; the rig's helmet hides with the head.
	test("severing a limb throws its armour with it and hides it on the rig", function()
		local rig = freshRig()
		Armor.equip(rig, "Plate")
		local helmet = piecesOn(rig, "Head")[1]
		local shownT = helmet.Transparency
		expect.eq(Dismember.sever(rig, "Head", "Strike", nil, Config), "Head", "severed")
		local loose
		for _, c in Dismember.folder():GetChildren() do
			if c.Name == "Severed Head" and c:GetAttribute("Zone") == "Head" then
				loose = c
			end
		end
		expect.truthy(loose, "loose head")
		local carried = 0
		for _, d in loose:GetChildren() do
			if d:IsA("BasePart") and d:GetAttribute("ArmorLimb") == "Head" then
				carried += 1
				expect.cf(d.CFrame, helmet.CFrame, "loose helmet where it was")
				expect.eq(d.CanQuery, false, "loose helmet CanQuery")
				expect.eq(d.CanCollide, false, "loose helmet CanCollide")
			end
		end
		expect.eq(carried, 1, "helmet on the loose head")
		expect.eq(helmet.Transparency, 1, "rig helmet hidden")
		for _, p in piecesOn(rig, "Torso") do
			expect.eq(p.Transparency, shownT, "torso armour untouched")
		end
		loose:Destroy()
	end)

	-- A dummy regrows the limb with its armour.
	test("restore shows the limb's armour again", function()
		local rig = freshRig()
		Armor.equip(rig, "Plate")
		local greave = piecesOn(rig, "Left Leg")[1]
		local shownT = greave.Transparency
		Dismember.sever(rig, "Left Leg", "Strike", nil, Config)
		expect.eq(greave.Transparency, 1, "hidden")
		Dismember.restore(rig)
		expect.eq(greave.Transparency, shownT, "shown again")
		expect.eq(greave.CanQuery, false, "still not queryable")
		expect.eq(greave:GetAttribute("ShownTransparency"), nil, "no leftover attribute")
	end)

	-- Armour put on while a limb is off stays hidden until the limb comes back.
	test("armour equipped on a severed limb is hidden until restore", function()
		local rig = freshRig()
		Dismember.sever(rig, "Right Arm", "Strike", nil, Config)
		Armor.equip(rig, "Plate")
		local vambrace = piecesOn(rig, "Right Arm")[1]
		expect.eq(vambrace.Transparency, 1, "hidden while the arm is off")
		expect.truthy(piecesOn(rig, "Left Arm")[1].Transparency < 1, "other arm shown")
		Dismember.restore(rig)
		expect.truthy(vambrace.Transparency < 1, "shown after restore")
	end)

	sandbox:Destroy()
	holder:Destroy()
	for _, c in workspace:GetChildren() do
		if c.Name == "BladesGore" then
			if not goreBefore[c] then
				c:Destroy() -- made by the BladesDismember clone
			end
		end
	end

	local report = table.concat(lines, "\n") .. string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests

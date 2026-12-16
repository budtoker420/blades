--!nonstrict
-- Tests for ServerScriptService.BladesRagdoll (down / up / hold / isDown) and
-- how it agrees with BladesDismember, BladesArmor and BladesWeaponDrop (the
-- weapon falls out of the hands on down and is gone on up).
-- Runs in Edit mode; requires fresh clones of BladesRagdoll, BladesDismember,
-- BladesArmor and BladesWeaponDrop so an edited module is always the one tested:
--   local T = require(game.ServerStorage.BladesTests.Ragdoll:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- It works on copies of a training dummy in a temporary workspace folder
-- (_RagdollTest) and on placeholder armour, and removes everything it made
-- (also every BladesGore folder: its BladesDismember clone takes over one
-- already there).
-- Physics does not step in Edit mode: the fall itself is not measured here
-- (nor how a dropped weapon lands and lies: only where it starts, what it is
-- made of and how it is thrown). A "fall" is faked by moving the loose parts
-- by hand before standing up.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Tests = {}

local LIMBS = { "Head", "Torso", "Left Arm", "Right Arm", "Left Leg", "Right Leg" }
local JOINTS = { "RootJoint", "Neck", "Left Shoulder", "Right Shoulder", "Left Hip", "Right Hip" }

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
	holder.Name = "_RagdollTestModules"
	for _, name in { "BladesRagdoll", "BladesDismember", "BladesArmor", "BladesWeaponDrop" } do
		local m = ServerScriptService:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ServerScriptService." .. name)
		m:Clone().Parent = holder
	end
	ReplicatedStorage.Blades.Config:Clone().Parent = holder -- fresh: an edited Config is the one tested
	local ok, mods = pcall(function()
		return {
			Ragdoll = require(holder.BladesRagdoll),
			Dismember = require(holder.BladesDismember),
			Armor = require(holder.BladesArmor),
			WeaponDrop = require(holder.BladesWeaponDrop),
			Config = require(holder.Config),
		}
	end)
	if not ok then
		holder:Destroy()
		error(mods, 0)
	end
	return mods, holder
end

-- A placeholder plate set: one shell per limb, pivot at the limb.
local function makeAssets(parent: Instance): Folder
	local root = Instance.new("Folder")
	root.Name = "Assets"
	local plate = Instance.new("Folder")
	plate.Name = "Plate"
	plate.Parent = root
	for _, limb in LIMBS do
		local p = Instance.new("Part")
		p.Name = limb
		p.Size = if limb == "Torso" then Vector3.new(2.2, 2.1, 1.2) elseif limb == "Head" then Vector3.new(1.3, 1.3, 1.3) else Vector3.new(1.2, 2.1, 1.2)
		p.CFrame = CFrame.identity
		p.Anchored = true
		p.Transparency = 0.1
		p.Parent = plate
	end
	root.Parent = parent
	return root
end

local function ragdollBits(rig: Model): { Instance }
	local list = {}
	for _, d in rig:GetDescendants() do
		if d.Name:sub(1, 7) == "Ragdoll" then
			table.insert(list, d)
		end
	end
	return list
end

local function countClass(rig: Model, class: string): number
	local n = 0
	for _, d in rig:GetDescendants() do
		if d:IsA(class) then
			n += 1
		end
	end
	return n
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

-- Everything about the rig that up() must give back exactly.
local function snapshot(rig: Model)
	local s = { motors = {}, parts = {}, armour = {} }
	for _, d in rig:GetDescendants() do
		if d:IsA("Motor6D") then
			s.motors[d] = { C0 = d.C0, C1 = d.C1, Enabled = d.Enabled, Part0 = d.Part0, Part1 = d.Part1 }
		end
	end
	for _, c in rig:GetChildren() do
		if c:IsA("BasePart") then
			s.parts[c] = { CFrame = c.CFrame, Anchored = c.Anchored, CanCollide = c.CanCollide, Transparency = c.Transparency, CanQuery = c.CanQuery }
		end
	end
	for _, p in armourParts(rig) do
		local limb = rig:FindFirstChild(p:GetAttribute("ArmorLimb"))
		s.armour[p] = { offset = limb.CFrame:ToObjectSpace(p.CFrame), Transparency = p.Transparency }
	end
	return s
end

-- What a fall would do: everything moved and twisted out of its pose.
local function fakeFall(rig: Model)
	local torso = rig.Torso
	torso.CFrame = torso.CFrame * CFrame.new(2.5, -2, 1) * CFrame.Angles(math.rad(80), 0, math.rad(20))
	for i, name in { "Head", "Left Arm", "Right Arm", "Left Leg", "Right Leg" } do
		local p = rig:FindFirstChild(name)
		if p then
			p.CFrame = p.CFrame * CFrame.new(i * 0.3, -1.5, 0.5) * CFrame.Angles(math.rad(25 * i), math.rad(-10 * i), 0)
		end
	end
end

function Tests.run()
	local mods, holder = load()
	local Ragdoll, Dismember, Armor, Config = mods.Ragdoll, mods.Dismember, mods.Armor, mods.Config
	local lines, passed, failed = {}, 0, 0

	local sandbox = Instance.new("Folder")
	sandbox.Name = "_RagdollTest"
	sandbox.Parent = workspace
	Armor.Assets = makeAssets(sandbox)

	local source = workspace:FindFirstChild("TrainingGround")
		and workspace.TrainingGround:FindFirstChild("Dummies")
		and workspace.TrainingGround.Dummies:FindFirstChildWhichIsA("Model")
	local spot = 0
	local function freshRig(): Model
		assert(source, "no dummy under workspace.TrainingGround.Dummies to copy")
		local rig = source:Clone()
		rig.Name = "RagdollTestRig"
		for name in rig:GetAttributes() do
			rig:SetAttribute(name, nil)
		end
		local old = rig:FindFirstChild("Armor")
		if old then
			old:Destroy()
		end
		spot += 1
		rig:PivotTo(CFrame.new(6000 + spot * 20, 500, 6000) * CFrame.Angles(0, math.rad(30 * spot), 0))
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

	-- Down ----------------------------------------------------------------------------------------

	-- Every joint goes loose: the Motor6Ds are kept but disabled.
	test("down disables all six Motor6Ds and keeps them", function()
		local rig = freshRig()
		expect.eq(Ragdoll.down(rig, nil, Config), true, "down returns true")
		local seen = 0
		for _, d in rig:GetDescendants() do
			if d:IsA("Motor6D") and table.find(JOINTS, d.Name) then
				seen += 1
				expect.eq(d.Enabled, false, d.Name .. " Enabled")
				expect.truthy(d.Part0 and d.Part1, d.Name .. " parts kept")
			end
		end
		expect.eq(seen, 6, "six motors still there")
	end)

	-- Five ball sockets (neck, shoulders, hips) and a rigid root weld.
	test("down puts a constraint at all six joints", function()
		local rig = freshRig()
		Ragdoll.down(rig, nil, Config)
		local sockets = {}
		for _, d in rig:GetDescendants() do
			if d:IsA("BallSocketConstraint") then
				local p1 = d.Attachment1 and d.Attachment1.Parent
				sockets[p1 and p1.Name or "?"] = d
				expect.eq(d.Attachment0.Parent, rig.Torso, "socket Part0 side is the torso")
				expect.eq(d.LimitsEnabled, true, "cone limited")
				expect.eq(d.TwistLimitsEnabled, true, "twist limited")
				-- the two attachments meet: same world point and axes at the rest pose
				expect.cf(d.Attachment0.WorldCFrame, d.Attachment1.WorldCFrame, "socket on " .. (p1 and p1.Name or "?"))
			end
		end
		for _, limb in { "Head", "Left Arm", "Right Arm", "Left Leg", "Right Leg" } do
			expect.truthy(sockets[limb], "ball socket for " .. limb)
		end
		local weld = rig.HumanoidRootPart:FindFirstChild("RagdollRootWeld")
		expect.truthy(weld and weld:IsA("Weld"), "root weld")
		expect.eq(weld.Part0, rig.HumanoidRootPart, "root weld Part0")
		expect.eq(weld.Part1, rig.Torso, "root weld Part1")
		expect.cf(weld.Part0.CFrame * weld.C0, weld.Part1.CFrame * weld.C1, "root weld holds the torso where it is")
	end)

	-- Everything falls: no body part stays anchored; the root stops colliding.
	test("down unanchors the body and sets up collision", function()
		local rig = freshRig()
		expect.eq(rig.HumanoidRootPart.Anchored, true, "dummy root starts anchored")
		Ragdoll.down(rig, Vector3.new(0, 0, 0), Config)
		for _, c in rig:GetChildren() do
			if c:IsA("BasePart") then
				expect.eq(c.Anchored, false, c.Name .. " Anchored")
			end
		end
		expect.eq(rig.HumanoidRootPart.CanCollide, false, "root CanCollide")
		for _, limb in { "Left Arm", "Right Arm", "Left Leg", "Right Leg" } do
			local c = rig[limb]:FindFirstChild("RagdollCollider")
			expect.truthy(c and c:IsA("BasePart"), limb .. " collider")
			expect.eq(c.CanCollide, true, limb .. " collider collides")
			expect.eq(c.Transparency, 1, limb .. " collider invisible")
			expect.eq(c.Massless, true, limb .. " collider massless")
			expect.eq(c.CanTouch, false, limb .. " collider CanTouch")
			local w = c:FindFirstChildWhichIsA("WeldConstraint")
			expect.truthy(w and w.Part0 == rig[limb] and w.Part1 == c, limb .. " collider welded")
		end
		expect.truthy(countClass(rig, "NoCollisionConstraint") >= 6, "neighbours do not collide")
	end)

	-- The worn armour stays welded to its limb through the fall.
	test("down keeps the armour welds", function()
		local rig = freshRig()
		Armor.equip(rig, "Plate")
		local before = #armourParts(rig)
		expect.eq(before, 6, "six pieces")
		Ragdoll.down(rig, nil, Config)
		for _, p in armourParts(rig) do
			local w = p:FindFirstChildWhichIsA("WeldConstraint")
			expect.truthy(w and w.Enabled, p.Name .. " weld")
			expect.eq(w.Part0, rig:FindFirstChild(p:GetAttribute("ArmorLimb")), p.Name .. " weld Part0")
			expect.eq(p.Anchored, false, p.Name .. " Anchored")
			expect.eq(p.CanCollide, false, p.Name .. " CanCollide")
		end
	end)

	-- Flag and Humanoid: Down set, alive, neck check off.
	test("down sets Down and keeps a living Humanoid alive", function()
		local rig = freshRig()
		local hum = rig:FindFirstChildOfClass("Humanoid")
		expect.falsy(Ragdoll.isDown(rig), "not down before")
		Ragdoll.down(rig, nil, Config)
		expect.eq(rig:GetAttribute("Down"), true, "Down attribute")
		expect.truthy(Ragdoll.isDown(rig), "isDown")
		expect.truthy(hum.Health > 0, "alive")
		expect.truthy(hum.Health < 0.5, "health reads as 0")
		expect.eq(hum.RequiresNeck, false, "RequiresNeck off while down")
	end)

	-- Pushed away from the blow (velocities set; physics does not run here).
	test("down pushes the body away from the blow", function()
		local rig = freshRig()
		local torso = rig.Torso
		local from = torso.Position + torso.CFrame.LookVector * 4
		Ragdoll.down(rig, from, Config)
		local v = torso.AssemblyLinearVelocity
		local away = (torso.Position - from) * Vector3.new(1, 0, 1)
		expect.truthy((v * Vector3.new(1, 0, 1)):Dot(away.Unit) > Config.Ragdoll.Push * 0.9, "pushed away")
		local spin = torso.AssemblyAngularVelocity
		expect.truthy(spin.Magnitude > 0, "tipped over")
		-- the top of the body moves away from the blow
		expect.truthy(spin:Cross(Vector3.yAxis):Dot(away.Unit) > 0, "tips away")
	end)

	-- Up ------------------------------------------------------------------------------------------

	-- After a fall, up() gives back every joint, pose, anchor and collision.
	test("up restores joints, pose, anchoring and collision exactly", function()
		local rig = freshRig()
		local before = snapshot(rig)
		local stand = rig.HumanoidRootPart.CFrame
		Ragdoll.down(rig, Vector3.new(0, 0, 0), Config)
		fakeFall(rig)
		expect.eq(Ragdoll.up(rig), true, "up returns true")
		for m, was in before.motors do
			expect.cf(m.C0, was.C0, m.Name .. " C0")
			expect.cf(m.C1, was.C1, m.Name .. " C1")
			expect.eq(m.Enabled, was.Enabled, m.Name .. " Enabled")
			expect.eq(m.Part0, was.Part0, m.Name .. " Part0")
			expect.eq(m.Part1, was.Part1, m.Name .. " Part1")
		end
		expect.cf(rig.HumanoidRootPart.CFrame, stand, "root back at the stand spot")
		for p, was in before.parts do
			expect.cf(p.CFrame, was.CFrame, p.Name .. " posed")
			expect.eq(p.Anchored, was.Anchored, p.Name .. " Anchored")
			expect.eq(p.CanCollide, was.CanCollide, p.Name .. " CanCollide")
		end
		expect.eq(#ragdollBits(rig), 0, "no ragdoll instances left")
		expect.eq(countClass(rig, "BallSocketConstraint"), 0, "no sockets")
		expect.eq(countClass(rig, "NoCollisionConstraint"), 0, "no no-collide constraints")
	end)

	-- Flag cleared, full health, neck check back.
	test("up clears Down and heals", function()
		local rig = freshRig()
		local hum = rig:FindFirstChildOfClass("Humanoid")
		Ragdoll.down(rig, nil, Config)
		Ragdoll.up(rig)
		expect.eq(rig:GetAttribute("Down"), nil, "Down attribute")
		expect.falsy(Ragdoll.isDown(rig), "isDown")
		expect.eq(hum.Health, hum.MaxHealth, "full health")
		expect.eq(hum.RequiresNeck, true, "RequiresNeck back")
	end)

	-- up(at) stands it somewhere else, still in its pose.
	test("up at a given CFrame stands the rig there", function()
		local rig = freshRig()
		local before = snapshot(rig)
		local root0 = rig.HumanoidRootPart.CFrame
		local at = root0 * CFrame.new(10, 0, -4) * CFrame.Angles(0, 1.1, 0)
		Ragdoll.down(rig, nil, Config)
		fakeFall(rig)
		Ragdoll.up(rig, at)
		expect.cf(rig.HumanoidRootPart.CFrame, at, "root at the given CFrame")
		for p, was in before.parts do
			expect.cf(root0:ToObjectSpace(was.CFrame), at:ToObjectSpace(p.CFrame), p.Name .. " in pose")
		end
	end)

	-- Dismember + armour: a severed, downed dummy stands up whole and dressed.
	test("sever + down + up: every limb and armour piece back and visible", function()
		local rig = freshRig()
		Armor.equip(rig, "Plate")
		local before = snapshot(rig)
		Dismember.sever(rig, "Right Arm", "Strike", nil, Config)
		Dismember.sever(rig, "Head", "Strike", nil, Config)
		expect.eq(rig.Head.Transparency, 1, "head hidden")
		Ragdoll.down(rig, Vector3.new(0, 0, 0), Config)
		expect.eq(rig["Right Arm"]:FindFirstChild("RagdollCollider"), nil, "no collider on a severed arm")
		expect.eq(rig.Head.CanCollide, false, "a severed head does not collide")
		fakeFall(rig)
		Ragdoll.up(rig)
		for p, was in before.parts do
			expect.eq(p.Transparency, was.Transparency, p.Name .. " Transparency")
			expect.eq(p.CanQuery, was.CanQuery, p.Name .. " CanQuery")
			expect.eq(p.CanCollide, was.CanCollide, p.Name .. " CanCollide")
			expect.eq(p:GetAttribute("Severed"), nil, p.Name .. " Severed")
			expect.cf(p.CFrame, was.CFrame, p.Name .. " posed")
		end
		expect.eq(#armourParts(rig), 6, "all pieces")
		for p, was in before.armour do
			expect.eq(p.Transparency, was.Transparency, p.Name .. " armour shown")
			local limb = rig:FindFirstChild(p:GetAttribute("ArmorLimb"))
			expect.cf(limb.CFrame:ToObjectSpace(p.CFrame), was.offset, p.Name .. " armour on its limb")
		end
		local stumps = 0
		for _, d in rig:GetDescendants() do
			if d.Name == "BloodStump" then
				stumps += 1
			end
		end
		expect.eq(stumps, 0, "no wounds left")
	end)

	-- Safety ----------------------------------------------------------------------------------------

	-- A second down changes nothing; a second up and an up without down too.
	test("down twice, up twice and up without down are safe", function()
		local rig = freshRig()
		expect.eq(Ragdoll.up(rig), false, "up without down")
		expect.eq(rig.HumanoidRootPart.Anchored, true, "untouched by a stray up")
		Ragdoll.down(rig, nil, Config)
		local made = #ragdollBits(rig)
		expect.eq(Ragdoll.down(rig, nil, Config), false, "second down")
		expect.eq(#ragdollBits(rig), made, "no second set of joints")
		expect.eq(Ragdoll.up(rig), true, "first up")
		expect.eq(Ragdoll.up(rig), false, "second up")
		expect.eq(#ragdollBits(rig), 0, "clean")
		-- and it can go down again
		expect.eq(Ragdoll.down(rig, nil, Config), true, "down again")
		expect.eq(#ragdollBits(rig), made, "same joints again")
		Ragdoll.up(rig)
	end)

	-- A rig with a limb missing entirely and no armour still works.
	test("a rig missing a limb and wearing nothing goes down and up", function()
		local rig = freshRig()
		rig["Left Leg"]:Destroy()
		local before = snapshot(rig)
		expect.eq(Ragdoll.down(rig, nil, Config), true, "down")
		expect.eq(countClass(rig, "BallSocketConstraint"), 4, "sockets for the limbs there")
		fakeFall(rig)
		expect.eq(Ragdoll.up(rig), true, "up")
		for p, was in before.parts do
			expect.cf(p.CFrame, was.CFrame, p.Name .. " posed")
			expect.eq(p.Anchored, was.Anchored, p.Name .. " Anchored")
		end
		for m, was in before.motors do
			expect.eq(m.Enabled, was.Enabled, m.Name .. " Enabled")
		end
	end)

	-- A dead Humanoid (a player) goes down and stays dead.
	test("a dead rig goes down and stays dead", function()
		local rig = freshRig()
		local hum = rig:FindFirstChildOfClass("Humanoid")
		hum.Health = 0
		expect.eq(Ragdoll.down(rig, nil, Config), true, "down")
		expect.eq(hum.Health, 0, "still dead")
		expect.eq(rig:GetAttribute("Down"), true, "Down")
	end)

	-- Not a rig: nothing happens.
	test("a model with no torso is not knocked down", function()
		local m = Instance.new("Model")
		m.Parent = sandbox
		expect.eq(Ragdoll.down(m, nil, Config), false, "down")
		expect.eq(m:GetAttribute("Down"), nil, "no flag")
	end)

	-- Timing ----------------------------------------------------------------------------------------

	-- upAfter stands it up by itself; hold() keeps it down.
	test("upAfter stands it up by itself, hold keeps it down", function()
		local a, b = freshRig(), freshRig()
		Ragdoll.down(a, nil, Config, 0.05)
		Ragdoll.down(b, nil, Config, 0.05)
		Ragdoll.hold(b)
		task.wait(0.3)
		expect.falsy(Ragdoll.isDown(a), "a stood up")
		expect.eq(a.HumanoidRootPart.Anchored, true, "a anchored again")
		expect.truthy(Ragdoll.isDown(b), "b held down")
		Ragdoll.up(b)
		expect.falsy(Ragdoll.isDown(b), "b up when told")
	end)

	-- A stale timer from an earlier down never stands up a later one.
	test("an old timer does not stand up a later down", function()
		local rig = freshRig()
		Ragdoll.down(rig, nil, Config, 0.1)
		Ragdoll.up(rig) -- e.g. a duel round reset
		Ragdoll.down(rig, nil, Config) -- down again, no timer
		task.wait(0.3)
		expect.truthy(Ragdoll.isDown(rig), "still down")
		Ragdoll.up(rig)
	end)

	-- Dropped weapon (BladesWeaponDrop) ----------------------------------------------------------

	local WeaponDrop = mods.WeaponDrop
	local Weapons = require(ReplicatedStorage.Blades.Weapons)
	local ThirdPerson = require(ReplicatedStorage.Blades.ThirdPerson)
	local SwingMath = require(ReplicatedStorage.Blades.SwingMath)
	local CollectionService = game:GetService("CollectionService")
	-- every weapon in Config.WeaponOrder, as far as the shared modules
	-- BladesWeaponDrop requires (ReplicatedStorage.Blades.Weapons, used here
	-- too) know it: in a Studio session that required them before a weapon was
	-- added, they keep the old Config until the session's scripts are reloaded
	local WEAPONS = {}
	for _, w in Config.WeaponOrder do
		if Weapons.resolve(w) == w then
			table.insert(WEAPONS, w)
		else
			table.insert(lines, string.format("[INFO] %s left out of the dropped-weapon tests: the shared Weapons module in this session predates it (reload Studio's scripts to cover it)", w))
		end
	end
	local FLAT = Vector3.new(1, 0, 1)
	-- studs / radians: the drop starts on the held pose (as exactly as CFrames
	-- hold it: the test rigs stand ~8500 studs out, where a float step is ~0.0005)
	local POSE_TOL = 5e-3

	-- every part of every weapon asset, to show they are never changed
	local function assetSnapshot()
		local s = {}
		for _, w in WEAPONS do
			local a = Weapons.asset(w)
			s[a] = { #a:GetDescendants(), a:GetPivot() }
			for _, d in a:GetDescendants() do
				if d:IsA("BasePart") then
					s[d] = { d.CFrame, d.Anchored, d.Massless, d.CanCollide, d.CanQuery, d.CanTouch, d.CustomPhysicalProperties, #d:GetChildren() }
				end
			end
		end
		return s
	end
	local assetsBefore = assetSnapshot()

	local function dropsFor(rig)
		local list = {}
		for _, d in CollectionService:GetTagged(WeaponDrop.Tag) do
			local o = d:FindFirstChild("Owner")
			if o and o.Value == rig then
				table.insert(list, d)
			end
		end
		return list
	end
	local function onlyDrop(rig)
		local list = dropsFor(rig)
		expect.eq(#list, 1, "dropped weapons for the rig")
		return list[1]
	end
	-- the model's own parts (the colliders the drop adds left out), by name
	local function visibleParts(m)
		local map, n = {}, 0
		for _, d in m:GetDescendants() do
			if d:IsA("BasePart") and d.Name ~= "DropCollider" then
				map[d.Name] = d
				n += 1
			end
		end
		return map, n
	end
	-- a fighter mid-swing: `into` seconds into `action`, looking `pitch`
	local function holding(rig, weapon, action, into, pitch)
		rig:SetAttribute("Weapon", weapon)
		rig:SetAttribute("BladeAction", action or "Right")
		rig:SetAttribute("BladeStart", workspace:GetServerTimeNow() - (into or 0.15))
		rig:SetAttribute("LookPitch", pitch or -0.2)
	end
	-- where clients draw the weapon (ThirdPerson, stateless) at the drop's time
	local function heldAt(root: CFrame, drop, weapon, action, start, pitch, speed)
		local at = drop:GetAttribute("DroppedAt")
		local t = if action ~= "" then at - start else 0
		local sol = ThirdPerson.solveAction(action, t, pitch, speed or 0, nil, nil, nil, weapon)
		return root * sol.sword, sol, t
	end
	local function heldOf(rig, root: CFrame, drop, speed)
		return heldAt(root, drop, Weapons.of(rig), rig:GetAttribute("BladeAction"), rig:GetAttribute("BladeStart"), rig:GetAttribute("LookPitch"), speed)
	end
	local function near(a, b, tol, what)
		if math.abs(a - b) > tol then
			error(string.format("%s: expected %.4f, got %.4f", what, b, a), 2)
		end
	end

	-- One copy of the weapon held, at the held pose, for every weapon.
	test("down drops one copy of the held weapon where it was held (every weapon)", function()
		local worst = 0
		for _, w in WEAPONS do
			local rig = freshRig()
			holding(rig, w)
			local root = rig.HumanoidRootPart.CFrame
			expect.eq(#dropsFor(rig), 0, w .. " none before")
			Ragdoll.down(rig, nil, Config)
			local d = onlyDrop(rig)
			expect.eq(d.Name, "Dropped" .. w, w .. " name")
			expect.eq(d:GetAttribute("DroppedWeapon"), w, w .. " DroppedWeapon")
			expect.eq(WeaponDrop.of(rig), d, w .. " WeaponDrop.of")
			-- a copy of that asset: the same parts, the same shape
			local asset = Weapons.asset(w)
			local mine, n = visibleParts(d)
			local theirs, m = visibleParts(asset)
			expect.eq(n, m, w .. " part count")
			for name, p in theirs do
				local q = mine[name]
				expect.truthy(q and q.ClassName == p.ClassName, w .. " has " .. name)
				expect.cf(d:GetPivot():ToObjectSpace(q.CFrame), asset:GetPivot():ToObjectSpace(p.CFrame), w .. " " .. name .. " in place", POSE_TOL)
			end
			local pose, _, t = heldOf(rig, root, d)
			expect.cf(d:GetPivot(), pose, w .. " at the held pose", POSE_TOL)
			-- how far that is from the sweep's pose (the slide that lets both hands hold it)
			local sweep = SwingMath.eyeFromRoot(root, -0.2) * SwingMath.poseAt("Right", t, w)
			worst = math.max(worst, (d:GetPivot().Position - sweep.Position).Magnitude)
		end
		table.insert(lines, string.format("[INFO] drop grip vs sweep pose, Right 0.15 s in, pitch -0.2: up to %.3f studs", worst))
	end)

	-- Mass and collision on the copy only; it never collides with its own body.
	test("the dropped copy has mass, box colliders and no collision with its fighter", function()
		for _, w in WEAPONS do
			local rig = freshRig()
			holding(rig, w)
			Ragdoll.down(rig, nil, Config)
			local d = onlyDrop(rig)
			expect.eq(d.Parent, Dismember.folder(), w .. " lies in the gore folder")
			expect.truthy(CollectionService:HasTag(d, "DroppedWeapon"), w .. " tagged")
			local parts = visibleParts(d)
			local rootPart = nil
			local body = { rig.Torso, rig.Head }
			for _, limb in { "Left Arm", "Right Arm", "Left Leg", "Right Leg" } do
				table.insert(body, rig[limb]:FindFirstChild("RagdollCollider"))
			end
			for name, p in parts do
				expect.eq(p.Anchored, false, w .. " " .. name .. " Anchored")
				expect.eq(p.Massless, false, w .. " " .. name .. " Massless")
				expect.eq(p.CanCollide, false, w .. " " .. name .. " CanCollide")
				expect.eq(p.CanQuery, false, w .. " " .. name .. " CanQuery")
				expect.eq(p.CanTouch, false, w .. " " .. name .. " CanTouch")
				rootPart = rootPart or p.AssemblyRootPart
				expect.eq(p.AssemblyRootPart, rootPart, w .. " " .. name .. " one assembly")
				local c = p:FindFirstChild("DropCollider")
				expect.truthy(c and c:IsA("Part"), w .. " " .. name .. " collider")
				expect.eq(c.CanCollide, true, w .. " collider CanCollide")
				expect.eq(c.CanTouch, false, w .. " collider CanTouch")
				expect.eq(c.Massless, true, w .. " collider Massless")
				expect.eq(c.Anchored, false, w .. " collider Anchored")
				expect.eq(c.Transparency, 1, w .. " collider invisible")
				expect.truthy(math.min(c.Size.X, c.Size.Y, c.Size.Z) >= WeaponDrop.MinThick - 1e-4, w .. " collider thick enough")
				expect.truthy(c.Size.X >= p.Size.X - 1e-4 and c.Size.Y >= p.Size.Y - 1e-4 and c.Size.Z >= p.Size.Z - 1e-4, w .. " collider covers the part")
				expect.cf(c.CFrame, p.CFrame, w .. " collider on its part")
				local weld = c:FindFirstChildWhichIsA("WeldConstraint")
				expect.truthy(weld and weld.Part0 == p and weld.Part1 == c, w .. " collider welded")
				local props = c.CustomPhysicalProperties
				expect.truthy(props and props.Elasticity <= 0.05 and props.Friction >= 0.8, w .. " no bounce, high friction")
				local against = {}
				for _, nc in c:GetChildren() do
					if nc:IsA("NoCollisionConstraint") then
						against[nc.Part1] = true
					end
				end
				for _, b in body do
					expect.truthy(b and against[b], w .. " no collision with " .. (b and b.Name or "?"))
				end
			end
			expect.truthy(rootPart.AssemblyMass > 0.01, w .. " has mass")
			table.insert(lines, string.format("[INFO] %s dropped mass %.3f", w, rootPart.AssemblyMass))
		end
	end)

	-- A little of the blow's push and a tumble; no blow, it just falls and turns.
	test("the dropped weapon takes a little of the push and a tumble", function()
		local R = Config.Ragdoll
		local rig = freshRig()
		holding(rig, "Longsword")
		local root = rig.HumanoidRootPart.CFrame
		local from = root.Position + root.LookVector * 4
		Ragdoll.down(rig, from, Config)
		local d = onlyDrop(rig)
		local v = d.PrimaryPart.AssemblyLinearVelocity
		local away = ((d:GetPivot().Position - from) * FLAT).Unit
		near((v * FLAT):Dot(away), R.WeaponPush, 1e-3, "push away from the blow")
		near(((v * FLAT) - away * (v * FLAT):Dot(away)).Magnitude, 0, 1e-3, "no sideways push")
		near(v.Y, R.WeaponLift, 1e-3, "lift")
		near(d.PrimaryPart.AssemblyAngularVelocity.Magnitude, R.WeaponSpin, 1e-3, "tumble")
		local still = freshRig()
		holding(still, "Battleaxe")
		Ragdoll.down(still, nil, Config)
		local e = onlyDrop(still)
		near(e.PrimaryPart.AssemblyLinearVelocity.Magnitude, 0, 1e-3, "no blow: no push")
		near(e.PrimaryPart.AssemblyAngularVelocity.Magnitude, R.WeaponSpin, 1e-3, "no blow: still a tumble")
	end)

	-- Standing up: the weapon is back in the hands and none is left lying.
	test("up, upAfter and up at a spot take the dropped weapon away", function()
		local a, b, c = freshRig(), freshRig(), freshRig()
		for _, rig in { a, b, c } do
			holding(rig, "Greatsword")
		end
		Ragdoll.down(a, nil, Config)
		Ragdoll.down(b, nil, Config, 0.05)
		Ragdoll.down(c, nil, Config)
		Ragdoll.hold(c) -- a duel's loser, until the round resets it
		expect.eq(#dropsFor(a) + #dropsFor(b) + #dropsFor(c), 3, "one each while down")
		Ragdoll.up(a)
		expect.eq(#dropsFor(a), 0, "up")
		expect.eq(WeaponDrop.of(a), nil, "WeaponDrop.of after up")
		task.wait(0.3)
		expect.falsy(Ragdoll.isDown(b), "b stood up by itself")
		expect.eq(#dropsFor(b), 0, "upAfter")
		expect.eq(#dropsFor(c), 1, "held down: still lying")
		Ragdoll.up(c, c.HumanoidRootPart.CFrame * CFrame.new(8, 0, 0)) -- the round reset's spot
		expect.eq(#dropsFor(c), 0, "up at a spot")
	end)

	-- The Weapon attribute changes while down: what fell stays what fell.
	test("a weapon change while down leaves the dropped one, and none after up", function()
		local rig = freshRig()
		holding(rig, "Longsword")
		Ragdoll.down(rig, nil, Config)
		local d = onlyDrop(rig)
		rig:SetAttribute("Weapon", "Battleaxe")
		expect.eq(onlyDrop(rig), d, "the same drop")
		expect.eq(d:GetAttribute("DroppedWeapon"), "Longsword", "still the sword that fell")
		Ragdoll.up(rig)
		expect.eq(#dropsFor(rig), 0, "none after up")
		Ragdoll.down(rig, nil, Config)
		expect.eq(onlyDrop(rig):GetAttribute("DroppedWeapon"), "Battleaxe", "the next fall drops the new one")
		Ragdoll.up(rig)
		expect.eq(#dropsFor(rig), 0, "clean")
	end)

	-- Never two for one fighter, none after up, none from a stray up.
	test("down twice, up twice and up without down leave one drop, then none", function()
		local rig = freshRig()
		holding(rig, "Battleaxe")
		expect.eq(Ragdoll.up(rig), false, "up without down")
		expect.eq(#dropsFor(rig), 0, "nothing from a stray up")
		Ragdoll.down(rig, nil, Config)
		local d = onlyDrop(rig)
		expect.eq(Ragdoll.down(rig, nil, Config), false, "second down")
		expect.eq(onlyDrop(rig), d, "still the one drop")
		WeaponDrop.drop(rig, nil, Config) -- dropping again replaces it
		expect.eq(#dropsFor(rig), 1, "a second drop() replaces the first")
		expect.eq(Ragdoll.up(rig), true, "first up")
		expect.eq(Ragdoll.up(rig), false, "second up")
		expect.eq(#dropsFor(rig), 0, "none")
	end)

	-- A dead fighter's weapon lies for WeaponLifetime; a living dummy's until up.
	test("a dead fighter's weapon goes after its lifetime, a downed dummy's stays", function()
		local C = table.clone(Config)
		C.Ragdoll = table.clone(Config.Ragdoll)
		C.Ragdoll.WeaponLifetime = 0.1
		local dead, alive = freshRig(), freshRig()
		holding(dead, "Longsword")
		holding(alive, "Longsword")
		dead:FindFirstChildOfClass("Humanoid").Health = 0
		Ragdoll.down(dead, nil, C)
		Ragdoll.down(alive, nil, C)
		expect.eq(#dropsFor(dead), 1, "dead: dropped")
		expect.eq(#dropsFor(alive), 1, "alive: dropped")
		task.wait(0.35)
		expect.eq(#dropsFor(dead), 0, "dead: gone after its lifetime")
		expect.eq(#dropsFor(alive), 1, "alive: lies until up")
		Ragdoll.up(alive)
		expect.eq(#dropsFor(alive), 0, "alive: gone on up")
		expect.truthy((Config.Ragdoll.WeaponLifetime or 0) > 0, "Config.Ragdoll.WeaponLifetime set")
	end)

	-- A respawn or a player leaving removes the body: its weapon goes too.
	test("a fighter removed or destroyed takes its dropped weapon with it", function()
		local a, b = freshRig(), freshRig()
		holding(a, "Greatsword")
		holding(b, "Battleaxe")
		a:FindFirstChildOfClass("Humanoid").Health = 0
		Ragdoll.down(a, nil, Config)
		Ragdoll.down(b, nil, Config)
		expect.eq(#dropsFor(a) + #dropsFor(b), 2, "both dropped")
		a.Parent = nil
		b:Destroy()
		task.wait()
		expect.eq(#dropsFor(a), 0, "unparented")
		expect.eq(#dropsFor(b), 0, "destroyed")
		a:Destroy()
	end)

	-- The killing cut takes the weapon arm: the weapon comes away with it.
	test("the weapon arm severed: the arm is where it held the weapon, which goes with it", function()
		local rig = freshRig()
		holding(rig, "Greatsword")
		local root = rig.HumanoidRootPart.CFrame
		local from = root.Position + root.LookVector * 4
		Dismember.sever(rig, "Right Arm", "Strike", from, Config)
		local piece = Dismember.piece(rig, "Right Arm")
		expect.truthy(piece, "severed piece")
		Ragdoll.down(rig, from, Config)
		local d = onlyDrop(rig)
		local pose, sol = heldOf(rig, root, d)
		expect.cf(d:GetPivot(), pose, "weapon at the held pose", POSE_TOL)
		expect.cf(piece.CFrame, root * sol.arms[1], "the arm where it was drawn", POSE_TOL)
		local hand = piece.CFrame * Vector3.new(0, -0.8, 0)
		local grip = d:GetPivot() * Vector3.new(0, 0, ThirdPerson.Grip[1])
		local gap = (hand - grip).Magnitude
		expect.truthy(gap < 0.35, string.format("hand on the grip (%.3f studs)", gap))
		table.insert(lines, string.format("[INFO] severed right hand to the dropped grip: %.3f studs", gap))
		near((d.PrimaryPart.AssemblyLinearVelocity - piece.AssemblyLinearVelocity).Magnitude, 0, 1e-3, "thrown with the arm")
		local against = false
		for _, nc in d:GetDescendants() do
			if nc:IsA("NoCollisionConstraint") and nc.Part1 == piece then
				against = true
			end
		end
		expect.truthy(against, "no collision with the arm it comes away with")
		Ragdoll.up(rig)
		expect.eq(#dropsFor(rig), 0, "none after up")
		expect.eq(Dismember.piece(rig, "Right Arm"), nil, "the piece is forgotten when the arm is back")
	end)

	-- The off hand severed: that arm is placed where it held the grip; the weapon falls as usual.
	test("the off arm severed: placed where it held the grip, the weapon pushed as usual", function()
		local rig = freshRig()
		holding(rig, "Longsword")
		local root = rig.HumanoidRootPart.CFrame
		local from = root.Position + root.LookVector * 4
		Dismember.sever(rig, "Left Arm", "Strike", from, Config)
		local piece = Dismember.piece(rig, "Left Arm")
		Ragdoll.down(rig, from, Config)
		local d = onlyDrop(rig)
		local _, sol = heldOf(rig, root, d)
		expect.cf(piece.CFrame, root * sol.arms[2], "left arm where it was drawn", POSE_TOL)
		local v = d.PrimaryPart.AssemblyLinearVelocity
		near(v.Y, Config.Ragdoll.WeaponLift, 1e-3, "the weapon's own throw")
		Ragdoll.up(rig)
	end)

	-- A blow noted before it changed the swing: the drop starts from the drawn pose.
	test("a fresh note keeps the pose drawn before the blow, a stale one is ignored", function()
		local rig = freshRig()
		holding(rig, "Longsword", "Overhead", 0.2, 0.1)
		local root = rig.HumanoidRootPart.CFrame
		local start = rig:GetAttribute("BladeStart")
		WeaponDrop.note(rig)
		-- the blow cancels the swing (a flinch, a downed dummy's reset)
		rig:SetAttribute("BladeAction", "")
		rig:SetAttribute("BladeStart", workspace:GetServerTimeNow())
		Ragdoll.down(rig, nil, Config)
		local d = onlyDrop(rig)
		expect.cf(d:GetPivot(), (heldAt(root, d, "Longsword", "Overhead", start, 0.1)), "the noted swing", POSE_TOL)
		local idle = heldAt(root, d, "Longsword", "", 0, 0.1)
		expect.truthy((d:GetPivot().Position - idle.Position).Magnitude > 0.1, "not the guard it was reset to")
		local old = freshRig()
		holding(old, "Longsword", "Overhead", 0.2, 0.1)
		local oldRoot = old.HumanoidRootPart.CFrame
		WeaponDrop.note(old)
		task.wait(0.15)
		old:SetAttribute("BladeAction", "")
		Ragdoll.down(old, nil, Config)
		local e = onlyDrop(old)
		expect.cf(e:GetPivot(), (heldAt(oldRoot, e, "Longsword", "", 0, 0.1)), "stale note ignored", POSE_TOL)
	end)

	-- A dummy's held pose is solved at its MoveVelocity speed, as clients draw it.
	test("a dummy's weapon drops from the pose drawn at its walking speed", function()
		local rig = freshRig()
		holding(rig, "Battleaxe", "Left", 0.1, 0)
		rig:SetAttribute("IsDummy", true)
		rig:SetAttribute("MoveVelocity", Vector3.new(3, 0, 4))
		local root = rig.HumanoidRootPart.CFrame
		Ragdoll.down(rig, nil, Config)
		local d = onlyDrop(rig)
		expect.cf(d:GetPivot(), (heldOf(rig, root, d, 5)), "at speed 5", POSE_TOL)
	end)

	-- No root, nothing to place it from: the body still goes down.
	test("a rig without a root part goes down and drops nothing", function()
		local rig = freshRig()
		holding(rig, "Longsword")
		rig.HumanoidRootPart:Destroy()
		expect.eq(Ragdoll.down(rig, nil, Config), true, "down")
		expect.eq(#dropsFor(rig), 0, "nothing dropped")
		expect.eq(Ragdoll.up(rig), true, "up")
	end)

	sandbox:Destroy()
	holder:Destroy()
	for _, c in workspace:GetChildren() do
		if c.Name == "BladesGore" then
			c:Destroy() -- Edit mode only: none of it is a live game's
		end
	end

	-- Stale copies saved into the place: the first Folder is taken over, the rest go.
	local goreHolder = Instance.new("Folder")
	goreHolder.Name = "_RagdollTestGore"
	test("the gore folder takes over a stale one, removes the others and is never saved", function()
		local planted = {}
		for i, class in { "Model", "Folder", "Folder" } do
			local f = Instance.new(class)
			f.Name = "BladesGore"
			f.Archivable = true
			f.Parent = workspace
			planted[i] = f
		end
		local keep = Instance.new("BoolValue")
		keep.Name = "Stale"
		keep.Parent = planted[2]
		local m = ServerScriptService.BladesDismember:Clone()
		m.Parent = goreHolder
		local D = require(m) -- takes it over at load
		local named = {}
		for _, c in workspace:GetChildren() do
			if c.Name == "BladesGore" then
				table.insert(named, c)
			end
		end
		expect.eq(#named, 1, "BladesGore folders in workspace")
		expect.eq(named[1], planted[2], "the first planted Folder")
		expect.eq(planted[1].Parent, nil, "the non-Folder removed")
		expect.eq(planted[3].Parent, nil, "the second Folder removed")
		expect.eq(keep.Parent, planted[2], "its contents kept")
		expect.eq(planted[2].Archivable, false, "Archivable")
		expect.eq(D.folder(), planted[2], "folder() again")
		expect.eq(D.folder(), planted[2], "folder() a third time")
		-- gone: a new one, also never saved
		planted[2]:Destroy()
		local made = D.folder()
		expect.truthy(made ~= planted[2] and made.Parent == workspace, "a new folder in workspace")
		expect.truthy(made:IsA("Folder"), "a Folder")
		expect.eq(made.Archivable, false, "new one's Archivable")
	end)
	goreHolder:Destroy()
	for _, c in workspace:GetChildren() do
		if c.Name == "BladesGore" then
			c:Destroy()
		end
	end

	-- After the suite: no dropped weapon anywhere, the weapon assets untouched.
	test("nothing left behind and the weapon assets unchanged", function()
		task.wait()
		expect.eq(#CollectionService:GetTagged(WeaponDrop.Tag), 0, "dropped weapons left")
		local after = assetSnapshot()
		for inst, was in assetsBefore do
			local now = after[inst]
			expect.truthy(now, inst:GetFullName() .. " still there")
			for i, v in was do
				expect.eq(now[i], v, inst:GetFullName() .. " field " .. i)
			end
		end
	end)

	local report = table.concat(lines, "\n") .. string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests

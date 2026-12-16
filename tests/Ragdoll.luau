--!nonstrict
-- Tests for ServerScriptService.BladesRagdoll (down / up / hold / isDown) and
-- how it agrees with BladesDismember and BladesArmor.
-- Runs in Edit mode; requires fresh clones of BladesRagdoll, BladesDismember
-- and BladesArmor so an edited module is always the one tested:
--   local T = require(game.ServerStorage.BladesTests.Ragdoll:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- It works on copies of a training dummy in a temporary workspace folder
-- (_RagdollTest) and on placeholder armour, and removes everything it made
-- (also the BladesGore folder its BladesDismember clone creates).
-- Physics does not step in Edit mode: the fall itself is not measured here.
-- A "fall" is faked by moving the loose parts by hand before standing up.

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
	for _, name in { "BladesRagdoll", "BladesDismember", "BladesArmor" } do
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
	local goreBefore = {}
	for _, c in workspace:GetChildren() do
		if c.Name == "BladesGore" then
			goreBefore[c] = true
		end
	end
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

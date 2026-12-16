--!nonstrict
-- Tests for ReplicatedStorage.Blades.Weapons and the per-weapon parts of
-- SwingMath and Sweep. Runs in Edit mode on fresh clones of the modules.
--   local T = require(game.ServerStorage.BladesTests.Weapons:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- Expected values come from Config.Weapons and the contract in Weapons'
-- header, never from reading a result back.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_WeaponsTest"
	for _, name in { "Config", "SwingMath", "Weapons", "Sweep" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local ok, mods = pcall(function()
		return { P = require(holder.Config), M = require(holder.SwingMath), W = require(holder.Weapons), S = require(holder.Sweep) }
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

function Tests.run()
	local mods = load()
	local P, M, W, S = mods.P, mods.M, mods.W, mods.S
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

	local ATTACKS = { "Right", "Left", "Overhead", "Under", "Stab" }

	test("resolve and of fall back to the default weapon", function()
		expect.eq(W.resolve("Greatsword"), "Greatsword", "known")
		expect.eq(W.resolve("Spoon"), P.DefaultWeapon, "unknown")
		expect.eq(W.resolve(nil), P.DefaultWeapon, "nil")
		expect.eq(W.resolve(42), P.DefaultWeapon, "not a string")
		local model = Instance.new("Model")
		expect.eq(W.of(model), P.DefaultWeapon, "no attribute")
		model:SetAttribute(W.Attribute, "Battleaxe")
		expect.eq(W.of(model), "Battleaxe", "attribute")
		expect.eq(W.params(model), P.forWeapon("Battleaxe"), "params of a model")
		model:SetAttribute(W.Attribute, "Spoon")
		expect.eq(W.of(model), P.DefaultWeapon, "unknown attribute")
		expect.eq(W.params("Greatsword"), P.forWeapon("Greatsword"), "params of a name")
		expect.eq(W.params(nil), P, "params of nil")
		expect.eq(W.of(nil), P.DefaultWeapon, "no model")
		model:Destroy()
	end)

	-- Without its own model a weapon hits where Config says; with one, where
	-- the model's attributes say.
	test("geometry comes from the weapon's model when it is there, else from Config", function()
		local assets = ReplicatedStorage:FindFirstChild("Assets")
		for _, name in P.WeaponOrder do
			local def = P.Weapons[name]
			local own = assets and assets:FindFirstChild(def.Asset)
			W.refresh()
			local g = W.geometry(name)
			if own then
				expect.near(g.base, own:GetAttribute("BladeBase"), name .. " base from the model", 1e-4)
				expect.near(g.tip, own:GetAttribute("BladeTip"), name .. " tip from the model", 1e-4)
				expect.near(g.edge, own:GetAttribute("EdgeOffset") or 0, name .. " edge from the model", 1e-4)
			else
				expect.near(g.base, def.Blade.Base, name .. " base from Config")
				expect.near(g.tip, def.Blade.Tip, name .. " tip from Config")
				expect.near(g.edge, def.Blade.Edge, name .. " edge from Config")
				local standIn, isOwn = W.asset(name)
				expect.eq(isOwn, false, name .. " has no model of its own")
				expect.eq(standIn, assets and assets:FindFirstChild(P.Weapons[P.DefaultWeapon].Asset), name .. " borrows the default model")
			end
			expect.eq(g.span, def.Blade.Span, name .. " outline from Config")
			expect.eq(g.tipSpan, def.Blade.TipSpan, name .. " outline at the tip from Config")
			expect.near(g.threat, g.base + (g.tip - g.base) * 0.6, name .. " threat point")
			expect.near(g.reach, M.maxReach(math.sqrt(g.tip ^ 2 + g.edge ^ 2), name), name .. " reach")
			expect.truthy(g.reach > g.tip, name .. " reach is beyond the blade")
		end
		-- a model that arrives is picked up after refresh
		local missing
		for _, name in P.WeaponOrder do
			if not (assets and assets:FindFirstChild(P.Weapons[name].Asset)) then
				missing = name
				break
			end
		end
		if missing and assets then
			local standIn = Instance.new("Model")
			standIn.Name = P.Weapons[missing].Asset
			standIn:SetAttribute("BladeBase", 1.25)
			standIn:SetAttribute("BladeTip", 3.75)
			standIn:SetAttribute("EdgeOffset", 0.5)
			standIn.Parent = assets
			local ok, err = pcall(function()
				W.refresh()
				local g = W.geometry(missing)
				expect.near(g.base, 1.25, "stand-in base")
				expect.near(g.tip, 3.75, "stand-in tip")
				expect.near(g.edge, 0.5, "stand-in edge")
				expect.eq(select(2, W.asset(missing)), true, "own model")
			end)
			standIn:Destroy()
			W.refresh()
			if not ok then
				error(err, 0)
			end
		end
	end)

	-- Every weapon swings the same arcs, in its own time.
	test("a weapon's swing lasts its own timings and follows the same path", function()
		for _, name in P.WeaponOrder do
			local A = P.forWeapon(name).Actions
			for _, action in ATTACKS do
				local cfg = A[action]
				local total = cfg.windup + cfg.release + cfg.recovery
				expect.near(M.duration(action, name), total, name .. " " .. action .. " duration")
				local _, phase = M.poseAt(action, cfg.windup * 0.5, name)
				expect.eq(phase, "Windup", name .. " " .. action .. " mid-windup")
				_, phase = M.poseAt(action, cfg.windup + cfg.release * 0.5, name)
				expect.eq(phase, "Release", name .. " " .. action .. " mid-release")
				_, phase = M.poseAt(action, total + 0.01, name)
				expect.eq(phase, "Idle", name .. " " .. action .. " after the end")
				-- the pose at the end of the windup is a timed key: the longsword's,
				-- carried to this weapon's stance (rest + Scale x the offset from rest)
				local base = P.Actions[action]
				local here = M.poseAt(action, cfg.windup, name)
				local there = M.poseAt(action, base.windup, nil)
				local stance = P.forWeapon(name).Stance
				local scale = if stance then stance.Scale else 1
				local want = M.idleOf(name).Position + (there.Position - M.Idle.Position) * scale
				expect.truthy((here.Position - want).Magnitude < 0.03, name .. " " .. action .. " windup ends at the stance's version of the longsword's")
				expect.truthy(here.LookVector:Dot(there.LookVector) > 0.999, name .. " " .. action .. " and points the same way")
			end
		end
		expect.near(M.duration("Right"), M.duration("Right", P.DefaultWeapon), "no weapon = the default")
		expect.eq(M.duration("NoSuchAction", "Greatsword"), 0, "unknown action")
	end)

	test("the feint recovery uses the weapon's windup", function()
		for _, name in P.WeaponOrder do
			local cfg = P.forWeapon(name).Actions.Right
			local cut = cfg.windup * 0.6
			local at0 = M.feintPose("Right", cut, 0, name)
			local swing = M.poseAt("Right", cut, name)
			expect.truthy((at0.Position - swing.Position).Magnitude < 1e-3, name .. " starts at its own cancel pose")
			local done, back = M.feintPose("Right", cut, M.feintRecoverTime(), name)
			expect.eq(back, 1, name .. " finished")
			expect.truthy((done.Position - M.idleOf(name).Position).Magnitude < 1e-6, name .. " ends at its own rest")
		end
	end)

	-- Stances (Config.Weapons[...].Stance): each weapon rests where it says.
	test("each weapon rests in its own stance; the default weapon's is SwingMath.Idle", function()
		expect.eq(M.idleOf(nil), M.Idle, "no weapon")
		expect.eq(M.idleOf(P.DefaultWeapon), M.Idle, "default weapon")
		for _, name in P.WeaponOrder do
			local stance = P.Weapons[name].Stance
			local idle = M.idleOf(name)
			if stance then
				local pos = Vector3.new(stance.Pos[1], stance.Pos[2], stance.Pos[3])
				local dir = Vector3.new(stance.Dir[1], stance.Dir[2], stance.Dir[3]).Unit
				expect.truthy((idle.Position - pos).Magnitude < 1e-6, name .. " rests at its Pos")
				expect.truthy(idle.LookVector:Dot(dir) > 0.99999, name .. " points along its Dir")
				expect.truthy(stance.Scale >= 1 and stance.Scale <= 1.25, name .. " Scale is modest")
				expect.truthy(pos.Z < -0.9 and pos.Y < -0.6, name .. " is held low and ahead of the eye")
			else
				expect.eq(idle, M.Idle, name .. " has the default stance")
			end
			-- outside a swing, and before and after it, the weapon is at its rest
			local pose, phase = M.poseAt("Right", -0.1, name)
			expect.eq(phase, "Idle", name .. " before")
			expect.eq(pose, idle, name .. " idle pose")
			local first = M.poseAt("Right", 0, name)
			expect.truthy((first.Position - idle.Position).Magnitude < 0.01, name .. " swing starts from rest")
			local total = M.duration("Right", name)
			local last = M.poseAt("Right", total - 1e-4, name)
			expect.truthy((last.Position - idle.Position).Magnitude < 0.02, name .. " swing ends at rest")
		end
		-- the axe is carried more upright than the swords, further to the right
		local axe, gs = M.idleOf("Battleaxe"), M.idleOf("Greatsword")
		expect.truthy(axe.LookVector.Y > gs.LookVector.Y, "axe more upright")
		expect.truthy(axe.Position.X > gs.Position.X, "axe further right")
		-- a wider swing reaches further
		expect.truthy(M.maxReach(1, "Battleaxe") > M.maxReach(1, nil), "wider arcs reach further")
	end)

	-- The sweep's sample points: along the weapon from base to tip, shifted
	-- off the axis by the edge offset.
	test("the sweep samples the edge: along the weapon, off its axis by the edge offset", function()
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Include
		params.FilterDescendantsInstances = {}
		local cf = CFrame.new(10, 500, -20) * CFrame.Angles(0.3, -1.1, 0.7)
		for _, geom in { { 0.35, 2.94, 0 }, { 2.35, 3.05, 0.48 } } do
			local sweep = S.new(params, geom[1], geom[2], 5, geom[3])
			sweep:step(cf, {})
			local pts = sweep.prev
			expect.eq(#pts, 5, "five samples")
			for i, p in pts do
				local along = geom[1] + (geom[2] - geom[1]) * (i - 1) / 4
				local want = cf.Position + cf.LookVector * along + cf.UpVector * geom[3]
				expect.truthy((p - want).Magnitude < 1e-4, "sample " .. i .. " of edge " .. geom[3])
			end
		end
		local plain = S.new(params, 1, 2, 3)
		expect.eq(plain.edge, 0, "no edge given: on the axis")
	end)

	-- One hand or two (Config.Weapons[...].Hands): where the hands hold a
	-- weapon, studs from its pivot toward the tip (SwingMath.grip).
	test("SwingMath.grip: two points on a two-handed weapon, the right hand alone at Arms.OneHand on a one-handed one", function()
		local A = M.Arms
		local oneHanded = 0
		for _, name in P.WeaponOrder do
			local right, left = M.grip(name)
			if P.forWeapon(name).Hands == 1 then
				oneHanded += 1
				expect.eq(right, A.OneHand, name .. " right hand")
				expect.eq(left, nil, name .. " left hand free")
			else
				expect.eq(right, A.RightHand, name .. " right hand")
				expect.eq(left, A.LeftHand, name .. " left hand")
			end
		end
		expect.eq(P.forWeapon("Messer").Hands, 1, "the messer is one-handed")
		expect.truthy(oneHanded >= 1, "Config.WeaponOrder has a one-handed weapon")
		local r, l = M.grip(nil)
		expect.truthy(r == A.RightHand and l == A.LeftHand, "no weapon: the default's two hands")
		expect.truthy(A.LeftHand < A.RightHand, "the left hand below the right on a two-handed grip")
	end)

	-- the poses of a weapon to check its first-person arms in: its rest, and
	-- every attack from start to finish in 1/60 s steps (one list per attack)
	local function runs(name: string): { { CFrame } }
		local out = { { M.idleOf(name) } }
		for _, action in ATTACKS do
			local total = M.duration(action, name)
			local run = {}
			for i = 0, math.ceil(total * 60) do
				table.insert(run, (M.poseAt(action, math.min(i / 60, total), name)))
			end
			table.insert(out, run)
		end
		return out
	end
	-- distance from p to the segment a..b
	local function toSegment(p: Vector3, a: Vector3, b: Vector3): number
		local ab = b - a
		local t = math.clamp((p - a):Dot(ab) / ab:Dot(ab), 0, 1)
		return (p - (a + ab * t)).Magnitude
	end

	-- A one-handed weapon in first person: the right fist on the pivot, the
	-- left the free hand SwingMath.offHand gives, clear of the weapon, to the
	-- left of the sword hand, in front of the eye, and never jumping.
	test("first-person rig, one-handed: right fist on the grip, the free left fist clear of the weapon and never jumping", function()
		local A = M.Arms
		for _, name in P.WeaponOrder do
			if P.forWeapon(name).Hands ~= 1 then
				continue
			end
			local g = W.geometry(name)
			local nearGrip, nearBlade, mostRight, mostBack, jump = math.huge, math.huge, -math.huge, -math.huge, 0
			local fails = {}
			local function fail(s)
				if #fails < 4 then
					table.insert(fails, s)
				end
			end
			for r, run in runs(name) do
				local action = if r == 1 then "rest" else ATTACKS[r - 1]
				local last
				for i, pose in run do
					local at = string.format("%s %s t=%.3f", name, action, (i - 1) / 60)
					local rig = M.viewmodelRig(pose, nil, nil, name)
					local look = pose.LookVector
					local grip = pose.Position + look * A.OneHand
					expect.truthy(rig.rightHand and (rig.rightHand - grip).Magnitude < 1e-5, at .. ": right fist at Arms.OneHand on the pose line")
					expect.truthy(rig.leftHand and (rig.leftHand - M.offHand(pose, name).Position).Magnitude < 1e-5, at .. ": left fist is SwingMath.offHand")
					local lh = rig.leftHand
					local dGrip = (lh - grip).Magnitude
					local dBlade = toSegment(lh, pose.Position, pose.Position + look * g.tip)
					nearGrip, nearBlade = math.min(nearGrip, dGrip), math.min(nearBlade, dBlade)
					mostRight, mostBack = math.max(mostRight, lh.X - rig.rightHand.X), math.max(mostBack, lh.Z)
					if dGrip < 0.45 then
						fail(string.format("%s: left fist %.3f from the grip", at, dGrip))
					end
					if dBlade < 0.45 then
						fail(string.format("%s: left fist %.3f from the blade line", at, dBlade))
					end
					if lh.X >= rig.rightHand.X then
						fail(string.format("%s: left fist %.3f right of the right fist", at, lh.X - rig.rightHand.X))
					end
					if lh.Z >= -0.3 then
						fail(string.format("%s: left fist at Z %.3f, not in front of the eye", at, lh.Z))
					end
					if last and (lh - last).Magnitude > 0.25 then
						fail(string.format("%s: left fist jumps %.3f in 1/60 s", at, (lh - last).Magnitude))
					end
					jump = if last then math.max(jump, (lh - last).Magnitude) else jump
					last = lh
				end
			end
			table.insert(lines, string.format("[INFO] %s first-person free hand: nearest the grip %.3f, the blade line %.3f; most right of the sword hand %+.3f; furthest back Z %.3f; biggest 1/60 s step %.3f",
				name, nearGrip, nearBlade, mostRight, mostBack, jump))
			expect.truthy(#fails == 0, table.concat(fails, "; "))
		end
	end)

	-- A two-handed weapon's first-person rig is what it always was: both fists
	-- on the pose line at Arms.RightHand / Arms.LeftHand, the arms the default's.
	test("first-person rig, two-handed: both fists on the grip, the arms as without a weapon given", function()
		local A = M.Arms
		for _, name in P.WeaponOrder do
			if P.forWeapon(name).Hands == 1 then
				continue
			end
			for _, run in runs(name) do
				for i = 1, #run, 6 do
					local pose = run[i]
					local rig = M.viewmodelRig(pose, nil, nil, name)
					local look = pose.LookVector
					expect.truthy((rig.rightHand - (pose.Position + look * A.RightHand)).Magnitude < 1e-5, name .. " right fist on the grip")
					expect.truthy((rig.leftHand - (pose.Position + look * A.LeftHand)).Magnitude < 1e-5, name .. " left fist on the grip")
					local plain = M.viewmodelRig(pose)
					for _, key in { "rightFore", "leftFore", "rightUpper", "leftUpper" } do
						expect.truthy((rig[key].Position - plain[key].Position).Magnitude < 1e-5 and rig[key].LookVector:Dot(plain[key].LookVector) > 0.99999, name .. " " .. key .. " unchanged")
					end
				end
			end
		end
	end)

	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests

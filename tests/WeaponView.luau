--!nonstrict
-- Tests for the client's weapon drawing: StarterPlayerScripts.WeaponView
-- (which weapon a fighter carries, the drawn copy of its model, the blade
-- trail, the grip, the weapon menus, the first-person pose) and the
-- per-weapon timing of ThirdPerson.solveAction. Runs in Edit mode on fresh
-- clones of the modules:
--   local T = require(game.ServerStorage.BladesTests.WeaponView:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- The contract: every fighter is drawn with its own weapon, in its own
-- timing, from its own rest pose (SwingMath.idleOf), in both views; the trail
-- runs where the weapon hits; both hands hold its grip. How it looks needs
-- a playtest.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_WeaponViewTest"
	for _, name in { "Config", "SwingMath", "Weapons", "ThirdPerson" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local view = StarterPlayer.StarterPlayerScripts:FindFirstChild("WeaponView")
	assert(view and view:IsA("ModuleScript"), "missing StarterPlayerScripts.WeaponView")
	view:Clone().Parent = holder
	local ok, mods = pcall(function()
		local m = {
			P = require(holder.Config),
			M = require(holder.SwingMath),
			W = require(holder.Weapons),
			TP = require(holder.ThirdPerson),
			V = require(holder.WeaponView),
		}
		m.V.use(m.P, m.W, m.M)
		return m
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
function expect.truthy(v, what)
	if not v then
		error((what or "value") .. ": expected truthy, got " .. fmt(v), 2)
	end
end
function expect.vec(a, b, what, tol)
	tol = tol or 1e-4
	if typeof(a) ~= "Vector3" or (a - b).Magnitude > tol then
		error(string.format("%sexpected %s, got %s", what and (what .. ": ") or "", tostring(b), tostring(a)), 2)
	end
end

-- the turn between two orientations, radians
local function angleBetween(a: CFrame, b: CFrame): number
	local _, angle = (a.Rotation:Inverse() * b.Rotation):ToAxisAngle()
	if angle ~= angle then
		return 0
	end
	return math.min(angle, 2 * math.pi - angle)
end
-- (CFrames are single precision: a chain of them drifts ~5e-4 rad)
local TURN_TOL = 2e-3
local function sameTurn(a: CFrame, b: CFrame, what: string, tol: number?)
	local ang = angleBetween(a, b)
	if ang > (tol or TURN_TOL) then
		error(string.format("%s: orientations differ by %.5f rad", what, ang), 2)
	end
end

local ATTACKS = { "Right", "Left", "Overhead", "Under", "Stab" }
-- Drawn (third person) vs sweep: most the blade may stand off the pose the
-- rules use, studs, measured at the tip. The only difference is the slide
-- that keeps the rigid R6 arms on the grip where the chest cannot lean or
-- turn far enough for them (hands overhead, or far out when looking up or
-- down); it is checked looking within LEVEL radians of level, where duels
-- are fought, and only reported beyond.
local LEVEL = 0.15
local SWING_TOL = 0.4 -- any point of an attack, looking within LEVEL of level
local REST_TOL = 0.02 -- at rest, looking within 2 * LEVEL of level

function Tests.run()
	local mods = load()
	local P, M, W, TP, V = mods.P, mods.M, mods.W, mods.TP, mods.V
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
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local notes = {}

	test("a fighter's weapon, parameters and hit geometry follow its Weapon attribute", function()
		local model = Instance.new("Model")
		local f = V.fighter(model)
		expect.eq(f.name, P.DefaultWeapon, "no attribute: the default")
		expect.eq(f.P, P, "the default's parameters are Config itself")
		for _, name in P.WeaponOrder do
			model:SetAttribute(W.Attribute, name)
			f = V.fighter(model)
			expect.eq(f.name, name, name)
			expect.eq(f.P, P.forWeapon(name), name .. " parameters")
			local g = W.geometry(name)
			expect.near(f.geom.base, g.base, name .. " base")
			expect.near(f.geom.tip, g.tip, name .. " tip")
			expect.near(f.geom.edge, g.edge, name .. " edge")
		end
		model:SetAttribute(W.Attribute, "Spoon")
		expect.eq(V.fighter(model).name, P.DefaultWeapon, "unknown weapon: the default")
		expect.eq(V.fighter(nil).name, P.DefaultWeapon, "no character: the default")
		expect.eq(V.fighter("Battleaxe").name, "Battleaxe", "by name")
		model:Destroy()
	end)

	test("the trail runs along a sword's blade and along an axe's edge", function()
		-- a sword: on the axis, from 35% of the way up the blade to the tip
		local a0, a1 = V.trailPoints({ base = 0.4, tip = 3, edge = 0 })
		expect.vec(a0, Vector3.new(0, 0, -(0.4 + 2.6 * 0.35)), "sword trail start")
		expect.vec(a1, Vector3.new(0, 0, -3), "sword trail end")
		-- an axe: the whole edge, off the haft along UpVector (+Y in pivot space)
		a0, a1 = V.trailPoints({ base = 2.2, tip = 2.96, edge = 0.48 })
		expect.vec(a0, Vector3.new(0, 0.48, -2.2), "axe trail start")
		expect.vec(a1, Vector3.new(0, 0.48, -2.96), "axe trail end")
		-- every weapon's trail lies on the part that hits
		for _, name in P.WeaponOrder do
			local g = W.geometry(name)
			for _, p in { V.trailPoints(g) } do
				local along = -p.Z
				expect.truthy(along >= g.base - 1e-6 and along <= g.tip + 1e-6, name .. " trail along the hitting part")
				expect.near(p.Y, g.edge, name .. " trail on the edge")
				expect.near(p.X, 0, name .. " trail in the blade's plane")
			end
		end
	end)

	test("a drawn weapon is an inert copy of the weapon's model", function()
		for _, name in P.WeaponOrder do
			local asset, own = W.asset(name)
			local copy, isOwn = V.clone(name)
			expect.eq(isOwn, own, name .. " own model flag")
			expect.eq(copy.Name, name, name .. " named for the weapon")
			expect.truthy(copy ~= asset, name .. " a copy, not the asset")
			local parts = 0
			for _, d in copy:GetDescendants() do
				if d:IsA("BasePart") then
					parts += 1
					expect.truthy(d.Anchored and not d.CanCollide and not d.CanQuery and not d.CanTouch, name .. " " .. d.Name .. " inert")
				end
			end
			expect.truthy(parts > 0, name .. " has parts")
			expect.truthy(V.trailHost(copy) ~= nil, name .. " has a part for the trail")
			if asset then
				local unchanged = true
				for _, d in asset:GetDescendants() do
					if d:IsA("BasePart") and d.Anchored then
						unchanged = false
					end
				end
				expect.truthy(unchanged, name .. " asset itself left alone")
			end
			if not own then
				table.insert(notes, name .. ": not imported, drawn with the " .. P.DefaultWeapon .. " model")
			end
			copy:Destroy()
		end
	end)

	test("both hands hold the grip of every weapon, in both views", function()
		-- gripSpan itself, on a grip whose span is known
		local m = Instance.new("Model")
		local grip = Instance.new("Part")
		grip.Size = Vector3.new(0.1, 1, 0.1) -- 1 stud along Y
		grip.CFrame = CFrame.new(5, 5, 5)
		grip.Parent = m
		m.PrimaryPart = grip
		-- pivot 0.3 studs down the grip, LookVector along the part's +Y
		grip.PivotOffset = CFrame.fromMatrix(Vector3.new(0, -0.3, 0), Vector3.new(0, 0, -1), Vector3.new(1, 0, 0))
		local lo, hi = V.gripSpan(m)
		expect.near(lo, -0.2, "grip low end", 1e-4)
		expect.near(hi, 0.8, "grip high end", 1e-4)
		m:Destroy()
		-- the hands: first person (SwingMath.Arms, along LookVector) and third
		-- person (ThirdPerson.Grip, sword-space Z: along is -Z)
		local hands = { M.Arms.RightHand, M.Arms.LeftHand, -TP.Grip[1], -TP.Grip[2] }
		for _, name in P.WeaponOrder do
			local copy, own = V.clone(name)
			local a, b = V.gripSpan(copy)
			copy:Destroy()
			expect.truthy(a and b, name .. " has a grip part")
			for i, h in hands do
				expect.truthy(h >= a and h <= b, string.format("%s hand %d at %.2f on the grip [%.2f, %.2f]%s", name, i, h, a, b, if own then "" else " (stand-in)"))
			end
		end
	end)

	test("weapon menus list Config.WeaponOrder", function()
		local list = V.choices()
		expect.eq(#list, #P.WeaponOrder, "one entry per weapon")
		for i, name in P.WeaponOrder do
			expect.eq(list[i], name, "entry " .. i)
		end
		-- names not in Config.Weapons are left out; weapons missing from the
		-- order follow, by name
		V.use({
			WeaponOrder = { "Greatsword", "Spoon", "Longsword", "Greatsword" },
			Weapons = { Longsword = {}, Greatsword = {}, Zweihander = {}, Axe = {} },
		}, W, M)
		local ok, err = pcall(function()
			local l = V.choices()
			expect.eq(table.concat(l, ","), "Greatsword,Longsword,Axe,Zweihander", "filtered and completed")
		end)
		V.use(P, W, M)
		if not ok then
			error(err, 0)
		end
	end)

	test("a fighter at rest is drawn at its weapon's rest pose in both views", function()
		for _, name in P.WeaponOrder do
			local rest = M.idleOf(name)
			-- first person: no swing, no feint
			local pose, phase = V.viewPose(name, nil, nil, 0)
			expect.vec(pose.Position, rest.Position, name .. " first-person rest position", 1e-6)
			sameTurn(pose, rest, name .. " first-person rest")
			expect.eq(phase, "Idle", name .. " phase")
			-- third person: the rest pose seen from the eye, only slid (by
			-- `shift`) where the rigid arms cannot reach it
			local sol = TP.solveAction("", 0, 0, 0, nil, nil, nil, name)
			sameTurn(sol.sword, rest, name .. " third-person rest")
			local want = CFrame.new(0, P.EyeHeight, 0) * rest
			expect.vec(sol.sword.Position - sol.shift, want.Position, name .. " third-person rest position, less the slide", 1e-3)
			expect.truthy(sol.shift.Magnitude <= REST_TOL, string.format("%s rest slide %.3f <= %g studs", name, sol.shift.Magnitude, REST_TOL))
			-- an action that has ended rests there too
			local after = TP.solveAction("Right", M.duration("Right", name) + 0.05, 0, 0, nil, nil, nil, name)
			sameTurn(after.sword, rest, name .. " third-person rest after a swing")
		end
		-- the weapons do not all share one rest pose
		local differs = false
		for _, name in P.WeaponOrder do
			if angleBetween(M.idleOf(name), M.Idle) > 0.01 or (M.idleOf(name).Position - M.Idle.Position).Magnitude > 0.01 then
				differs = true
			end
		end
		expect.truthy(differs, "some weapon rests apart from the default")
	end)

	test("first person draws the swing, then a feint's pull-back, then the weapon's rest", function()
		for _, name in P.WeaponOrder do
			local cfg = P.forWeapon(name).Actions.Right
			local t = cfg.windup * 0.5
			local pose, phase, progress, feinting = V.viewPose(name, { action = "Right", elapsed = t }, nil, 0)
			sameTurn(pose, M.poseAt("Right", t, name), name .. " swing")
			expect.eq(phase, "Windup", name .. " swing phase")
			expect.near(progress, 0.5, name .. " swing progress", 1e-6)
			expect.eq(feinting, false, name .. " not a feint")
			local feint = { action = "Right", cut = cfg.windup * 0.8, at = 10 }
			pose, phase, _, feinting = V.viewPose(name, nil, feint, 10.1)
			sameTurn(pose, (M.feintPose("Right", feint.cut, 0.1, name)), name .. " pull-back")
			expect.eq(feinting, true, name .. " feint drawn")
			pose, _, _, feinting = V.viewPose(name, nil, feint, 10 + M.feintRecoverTime() + 0.01)
			sameTurn(pose, M.idleOf(name), name .. " home after the feint")
			expect.eq(feinting, false, name .. " feint over")
		end
	end)

	test("third-person swings follow their own weapon's timing", function()
		local differs = false
		for _, name in P.WeaponOrder do
			local A = P.forWeapon(name).Actions
			for _, action in ATTACKS do
				local cfg = A[action]
				for _, t in { cfg.windup * 0.3, cfg.windup * 0.95, cfg.windup + cfg.release * 0.5, cfg.windup + cfg.release + cfg.recovery * 0.5 } do
					local sol = TP.solveAction(action, t, 0.1, 0, nil, nil, nil, name)
					local eye = CFrame.Angles(0.1, 0, 0)
					sameTurn(sol.sword, eye * M.poseAt(action, t, name), string.format("%s %s at %.3f", name, action, t))
					local default = TP.solveAction(action, t, 0.1, 0, nil, nil, nil, nil)
					if angleBetween(sol.sword, default.sword) > 1e-3 then
						differs = true
					end
				end
			end
		end
		expect.truthy(differs, "a weapon with other timings is drawn differently from the default")
	end)

	-- What is drawn in third person is where the sweep (and the debug hitbox)
	-- puts the blade: the same orientation always, the same place up to the
	-- slide that keeps the hands on the grip (see SWING_TOL / REST_TOL).
	test("the drawn weapon coincides with the sweep's pose through every attack", function()
		local worst = {}
		for _, name in P.WeaponOrder do
			local g = W.geometry(name)
			local A = P.forWeapon(name).Actions
			for _, pitch in { -0.6, -0.3, -0.15, 0, 0.15, 0.3, 0.6 } do
				local level = math.abs(pitch) <= LEVEL + 1e-6
				local eye = CFrame.new(0, P.EyeHeight, 0) * CFrame.Angles(pitch, 0, 0)
				local band = if level then "level" else string.format("pitch %+.2f", pitch)
				for _, action in ATTACKS do
					local cfg = A[action]
					local total = cfg.windup + cfg.release + cfg.recovery
					for i = 0, 60 do
						local t = total * i / 60
						local pose, phase = M.poseAt(action, t, name)
						local sweep = eye * pose
						local sol = TP.solveAction(action, t, pitch, 0, nil, nil, nil, name)
						local what = string.format("%s %s t=%.3f pitch %.2f", name, action, t, pitch)
						sameTurn(sol.sword, sweep, what)
						local off = (sol.sword.Position - sweep.Position).Magnitude
						local tipOff = (sol.sword * Vector3.new(0, g.edge, -g.tip) - sweep * Vector3.new(0, g.edge, -g.tip)).Magnitude
						expect.near(off, sol.shift.Magnitude, what .. " only the slide", 1e-3)
						local key = band .. (if phase == "Release" then " release" else " swing")
						worst[key] = math.max(worst[key] or 0, tipOff)
						if level then
							expect.truthy(tipOff <= SWING_TOL, string.format("%s (%s): blade %.3f studs off <= %g", what, phase, tipOff, SWING_TOL))
						end
					end
				end
				-- at rest
				local sol = TP.solveAction("", 0, pitch, 0, nil, nil, nil, name)
				local restOff = (sol.sword.Position - (eye * M.idleOf(name)).Position).Magnitude
				worst[band .. " rest"] = math.max(worst[band .. " rest"] or 0, restOff)
				if math.abs(pitch) <= 2 * LEVEL + 1e-6 then
					expect.truthy(restOff <= REST_TOL, string.format("%s at rest, pitch %.2f: %.3f studs off <= %g", name, pitch, restOff, REST_TOL))
				end
			end
		end
		local keys = {}
		for k in worst do
			table.insert(keys, k)
		end
		table.sort(keys)
		local parts = {}
		for _, k in keys do
			table.insert(parts, string.format("%s %.2f", k, worst[k]))
		end
		table.insert(notes, "drawn vs sweep, worst studs: " .. table.concat(parts, ", "))
	end)

	test("a third-person feint pulls back in its weapon's timing", function()
		for _, name in P.WeaponOrder do
			local cfg = P.forWeapon(name).Actions.Right
			-- cut late in this weapon's windup (later than the default's windup
			-- for a slower weapon): the pull-back starts from this weapon's pose
			local cut = cfg.windup * 0.97
			for _, since in { 0, 0.05, 0.15 } do
				local sol = TP.solveAction("", 0, 0, 0, nil, nil, { action = "Right", cut = cut, since = since }, name)
				sameTurn(sol.sword, (M.feintPose("Right", cut, since, name)), string.format("%s feint at %.2f", name, since))
			end
			local done = TP.solveAction("", 0, 0, 0, nil, nil, { action = "Right", cut = cut, since = M.feintRecoverTime() + 0.01 }, name)
			sameTurn(done.sword, M.idleOf(name), name .. " feint ends at the weapon's rest")
		end
	end)

	local report = table.concat(lines, "\n")
	if #notes > 0 then
		report ..= "\nnotes: " .. table.concat(notes, "; ")
	end
	report ..= string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests

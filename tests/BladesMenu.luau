--!nonstrict
-- Tests for the in-game menu and the player's options:
-- StarterPlayerScripts.BladesMenu (the menu) and StarterPlayerScripts.PlayerOptions
-- (option ranges, slider maths, direction sensitivity, the viewmodel at any
-- field of view, the cursor rule). Runs in Edit mode on fresh clones:
--   local T = require(game.ServerStorage.BladesTests.BladesMenu:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- Builds the menu (and the HUD beside it) under a temporary ScreenGui in
-- StarterGui (_MenuTest) at viewports from a phone to 4K and reads
-- AbsolutePosition / AbsoluteSize; drives clicks, attribute changes, keys
-- and the clock through the menu's own functions and update(dt). Fighters are
-- stand-in models in a temporary folder. Removes everything it made. How it
-- looks and feels needs a playtest.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local holder = Instance.new("Folder")
	holder.Name = "_MenuTestModules"
	local src = ReplicatedStorage:WaitForChild("Blades")
	for _, name in { "Config", "SwingMath", "Weapons" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local sps = StarterPlayer:WaitForChild("StarterPlayerScripts")
	for _, name in { "PlayerOptions", "BladesMenu", "BladesHud" } do
		local m = sps:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing StarterPlayerScripts." .. name)
		m:Clone().Parent = holder
	end
	local ok, mods = pcall(function()
		return {
			P = require(holder.Config),
			M = require(holder.SwingMath),
			W = require(holder.Weapons),
			O = require(holder.PlayerOptions),
			Menu = require(holder.BladesMenu),
			Hud = require(holder.BladesHud),
		}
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
function expect.falsy(v, what)
	if v then
		error((what or "value") .. ": expected falsy, got " .. fmt(v), 2)
	end
end

local function rect(o: GuiObject)
	local p, s = o.AbsolutePosition, o.AbsoluteSize
	return { x0 = p.X, y0 = p.Y, x1 = p.X + s.X, y1 = p.Y + s.Y, name = o.Name }
end
local function union(list)
	local r = { x0 = math.huge, y0 = math.huge, x1 = -math.huge, y1 = -math.huge, name = "" }
	for _, o in list do
		r.x0, r.y0 = math.min(r.x0, o.x0), math.min(r.y0, o.y0)
		r.x1, r.y1 = math.max(r.x1, o.x1), math.max(r.y1, o.y1)
		r.name ..= o.name .. "+"
	end
	return r
end
local function overlaps(a, b): boolean
	return a.x0 < b.x1 - 0.5 and b.x0 < a.x1 - 0.5 and a.y0 < b.y1 - 0.5 and b.y0 < a.y1 - 0.5
end
local function inside(a, area): boolean
	return a.x0 >= area.x0 - 0.5 and a.y0 >= area.y0 - 0.5 and a.x1 <= area.x1 + 0.5 and a.y1 <= area.y1 + 0.5
end
local function rs(r)
	return string.format("%s[%d,%d..%d,%d]", r.name, r.x0, r.y0, r.x1, r.y1)
end

-- The pick rule as it was before direction sensitivity existed (BladesClient,
-- strikeFromMouse / guardFromMouse): the contract at sensitivity 1.
local function oldStrike(d: Vector2): string
	if d.Magnitude < 4 then
		return "Right"
	end
	if math.abs(d.X) >= math.abs(d.Y) then
		return d.X < 0 and "Right" or "Left"
	end
	return d.Y > 0 and "Overhead" or "Under"
end
local function oldGuard(d: Vector2, directional: boolean, default: string): string
	if not directional then
		return "Parry"
	end
	if d.Magnitude < 4 then
		return default
	end
	if math.abs(d.X) >= math.abs(d.Y) then
		return d.X < 0 and "ParryLeft" or "ParryRight"
	end
	return d.Y < 0 and "ParryHigh" or "ParryLow"
end

-- A point's place on screen for a vertical field of view: (x, y) over
-- -z tan(fov / 2), in half screen heights.
local function project(p: Vector3, fov: number): Vector2
	local t = math.tan(math.rad(fov) / 2)
	return Vector2.new(p.X, p.Y) / (-p.Z * t)
end

function Tests.run()
	local mods = load()
	local P, M, W, O, Menu, Hud = mods.P, mods.M, mods.W, mods.O, mods.Menu, mods.Hud
	local passed, failed, lines, notes = 0, 0, {}, {}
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

	local screen = Instance.new("ScreenGui")
	screen.Name = "_MenuTest"
	screen.IgnoreGuiInset = true
	screen.Parent = StarterGui
	local world = Instance.new("Folder")
	world.Name = "_MenuTestWorld"
	world.Parent = workspace
	local inputs = Instance.new("Folder")
	inputs.Name = "_MenuTestInputs"
	inputs.Parent = screen
	local combat = ReplicatedStorage:FindFirstChild("Inputs") and ReplicatedStorage.Inputs:FindFirstChild("CombatContext")

	-- stand-in fighters: ours, and four dummies
	local function fighterModel(name: string, dummy: boolean): Model
		local m = Instance.new("Model")
		m.Name = name
		local hum = Instance.new("Humanoid")
		hum.Parent = m
		if dummy then
			m:SetAttribute("IsDummy", true)
		end
		m.Parent = world
		return m
	end
	local me = fighterModel("Me", false)
	local dummies = {}
	for i = 1, 4 do
		dummies[i] = fighterModel("Dummy" .. i, true)
	end
	local function fighters()
		local list = { { key = "You", label = "You", model = me, own = true } }
		for _, d in dummies do
			table.insert(list, { key = d, label = d.Name, model = d, own = false })
		end
		return list
	end

	local function viewport(size: Vector2, insets: { number }?)
		local root = Instance.new("Frame")
		root.Size = UDim2.fromOffset(size.X, size.Y)
		root.BackgroundTransparency = 1
		root.Parent = screen
		local i = insets or { 0, 0, 0, 0 }
		local safe = Instance.new("Frame")
		safe.Position = UDim2.fromOffset(i[1], i[2])
		safe.Size = UDim2.new(1, -(i[1] + i[3]), 1, -(i[2] + i[4]))
		safe.BackgroundTransparency = 1
		safe.Parent = root
		return root, safe
	end

	-- a menu with recorders for everything it sends
	local function newMenu(parent, hud, extra)
		local rec = { sent = {}, saved = {}, applied = {}, touch = {}, opened = {}, battle = {} }
		local deps = {
			parent = parent,
			config = P,
			weapons = W,
			options = O,
			fighters = fighters,
			contextParent = inputs,
			combatContext = combat,
			avoid = hud and function()
				return { hud.vitals, hud.status, hud.noticeLabel, hud.weaponLabel }
			end,
			onOptions = function(values)
				table.insert(rec.applied, values)
			end,
			onOpen = function(open)
				table.insert(rec.opened, open)
			end,
			touchControls = function(enabled)
				table.insert(rec.touch, enabled)
				return true
			end,
		}
		for k, v in extra or {} do
			deps[k] = v
		end
		local menu = Menu.new(deps)
		menu:setLoadoutSender(function(kind, target, value)
			table.insert(rec.sent, { kind = kind, target = target, value = value })
		end)
		menu:setSettingsSaver(function(values)
			table.insert(rec.saved, table.clone(values))
		end)
		menu:setBattleSender(function(kind, value)
			table.insert(rec.battle, { kind = kind, value = value })
		end)
		return menu, rec
	end

	-- Options ------------------------------------------------------------------------------

	test("option ranges come from Config.Options, fall back when missing, and the view stops at 130", function()
		local R = O.ranges(P)
		for _, name in O.Names do
			local c = P.Options and P.Options[name]
			expect.truthy(c, "Config.Options." .. name)
			expect.eq(R[name].Min, c.Min, name .. " Min")
			expect.eq(R[name].Max, c.Max, name .. " Max")
			expect.eq(R[name].Default, c.Default, name .. " Default")
		end
		expect.eq(R.FieldOfView.Max, 130, "FoV max")
		local none = O.ranges({})
		expect.eq(none.DirectionSensitivity.Default, 1, "fallback sensitivity")
		expect.eq(none.FieldOfView.Max, 130, "fallback FoV max")
		local wild = O.ranges({ Options = { FieldOfView = { Min = 50, Max = 200, Default = 170 }, DirectionSensitivity = { Min = 3, Max = 1 } } })
		expect.eq(wild.FieldOfView.Max, 130, "never past 130")
		expect.eq(wild.FieldOfView.Default, 130, "default clamped into the range")
		expect.truthy(wild.DirectionSensitivity.Min < wild.DirectionSensitivity.Max, "a backwards range falls back")
		table.insert(notes, string.format("ranges: sensitivity %.2f..%.2f default %.2f; FoV %d..%d default %d", R.DirectionSensitivity.Min, R.DirectionSensitivity.Max, R.DirectionSensitivity.Default, R.FieldOfView.Min, R.FieldOfView.Max, R.FieldOfView.Default))
	end)

	test("slider maths: value <-> position, clamping, steps, nudges, read-outs", function()
		local R = O.ranges(P)
		for _, name in O.Names do
			local r = R[name]
			expect.eq(O.fromFraction(0, r), r.Min, name .. " left end")
			expect.eq(O.fromFraction(1, r), r.Max, name .. " right end")
			expect.eq(O.fromFraction(-3, r), r.Min, name .. " left of the track")
			expect.eq(O.fromFraction(7, r), r.Max, name .. " right of the track")
			expect.near(O.fraction(r.Min, r), 0, name .. " Min at 0")
			expect.near(O.fraction(r.Max, r), 1, name .. " Max at 1")
			-- every step survives the round trip through the track
			local v, n = r.Min, 0
			while v < r.Max and n < 1000 do
				expect.near(O.fromFraction(O.fraction(v, r), r), v, `{name} {v} round trip`, 1e-6)
				v = O.nudge(v, r, 1)
				n += 1
			end
			expect.eq(v, r.Max, name .. " stepping up ends at Max")
			expect.eq(O.nudge(r.Max, r, 5), r.Max, name .. " no further")
			expect.eq(O.nudge(r.Min, r, -5), r.Min, name .. " no lower")
			expect.eq(O.clamp(0 / 0, r), r.Default, name .. " NaN: the default")
			expect.eq(O.clamp("x", r), r.Default, name .. " not a number: the default")
			expect.eq(O.clamp(r.Default, r), r.Default, name .. " default kept")
		end
		local fov = R.FieldOfView
		expect.eq(O.clamp(500, fov), 130, "FoV 500 -> 130")
		expect.eq(O.clamp(91.4, fov), 91, "FoV snaps to whole degrees")
		expect.eq(O.clamp(1.0234, R.DirectionSensitivity), 1, "sensitivity snaps to its step")
		expect.eq(O.text("FieldOfView", 95), "95\u{00B0}", "degrees")
		expect.eq(O.text("DirectionSensitivity", 1.5), "1.50\u{00D7}", "times")
	end)

	-- Direction sensitivity ------------------------------------------------------------------

	local SAMPLES = {}
	for _, x in { -30, -9, -4.01, -4, -3.99, -2.9, -1, 0, 0.5, 2.83, 3, 4, 6, 25 } do
		for _, y in { -30, -9, -4, -2.83, -1, 0, 1, 2.82, 4, 7, 40 } do
			table.insert(SAMPLES, Vector2.new(x, y))
		end
	end

	test("direction sensitivity 1 picks exactly what the old rule picked", function()
		for _, d in SAMPLES do
			expect.eq(O.strike(d, 1), oldStrike(d), `strike at {d}`)
			for _, default in { "ParryLeft", "ParryHigh" } do
				expect.eq(O.guard(d, 1, true, default), oldGuard(d, true, default), `guard at {d}`)
			end
			expect.eq(O.guard(d, 1, false, "ParryLeft"), "Parry", "not directional")
			expect.eq(O.strike(d, nil), oldStrike(d), `strike with no setting at {d}`)
		end
		table.insert(notes, #SAMPLES .. " sample movements, strike and guard, same picks at 1")
	end)

	test("sensitivity 2 picks a side with half the movement, 0.5 needs twice as much", function()
		local dirs = {
			{ Vector2.new(-1, 0), "Right", "ParryLeft" },
			{ Vector2.new(1, 0), "Left", "ParryRight" },
			{ Vector2.new(0, 1), "Overhead", "ParryLow" },
			{ Vector2.new(0, -1), "Under", "ParryHigh" },
		}
		local default = "ParryLeft"
		for _, case in { { 1, 4 }, { 2, 2 }, { 0.5, 8 }, { 3, 4 / 3 }, { 0.25, 16 } } do
			local s, need = case[1], case[2]
			for _, dir in dirs do
				local u, strike, guard = dir[1], dir[2], dir[3]
				expect.eq(O.strike(u * need * 1.001, s), strike, `sensitivity {s}: {need} picks {strike}`)
				expect.eq(O.guard(u * need * 1.001, s, true, default), guard, `sensitivity {s}: {need} guards {guard}`)
				expect.eq(O.strike(u * need * 0.99, s), "Right", `sensitivity {s}: just under {need} is still the default strike`)
				expect.eq(O.guard(u * need * 0.99, s, true, default), default, `sensitivity {s}: just under {need} is still the default guard`)
			end
		end
		-- the side picked never depends on the sensitivity, only whether one is
		for _, d in SAMPLES do
			for _, s in { 0.25, 0.5, 2, 3 } do
				local st = O.strike(d, s)
				expect.truthy(st == "Right" or st == oldStrike(d * 100), `same side at {d} x{s}`)
			end
		end
	end)

	test("the right stick stays usable at both ends of the sensitivity range", function()
		local scale = 20
		local action = combat and combat:FindFirstChild("SwingDirection")
		for _, b in if action then action:GetChildren() else {} do
			if b:IsA("InputBinding") and b.KeyCode == Enum.KeyCode.Thumbstick2 then
				scale = b.Scale
			end
		end
		local R = O.ranges(P).DirectionSensitivity
		local dt = 1 / 60
		-- full deflection: one frame is enough at the lowest sensitivity
		expect.eq(O.strike(O.accumulate(Vector2.zero, Vector2.new(-scale, 0), dt), R.Min), "Right", "one frame left")
		expect.eq(O.strike(O.accumulate(Vector2.zero, Vector2.new(scale, 0), dt), R.Min), "Left", "one frame right")
		-- held: the sum settles at scale / (1 - e^(-dt / memory))
		local sum = Vector2.zero
		for _ = 1, 120 do
			sum = O.accumulate(sum, Vector2.new(scale, 0), dt)
		end
		local steady = sum.X
		local minDeflect = O.DeadZone / R.Min / steady
		local maxDeflect = O.DeadZone / R.Max / steady
		expect.truthy(minDeflect < 0.2, string.format("at %.2f a held %.0f%% push picks (< 20%%)", R.Min, minDeflect * 100))
		table.insert(notes, string.format("stick (Scale %g) held at 60 fps sums to %.0f: picks from %.1f%% deflection at %.2f, %.1f%% at %.2f, %.1f%% at 1; one full-deflection frame (%g) picks at every setting from %.2f", scale, steady, minDeflect * 100, R.Min, maxDeflect * 100, R.Max, O.DeadZone / steady * 100, scale, O.DeadZone / scale))
	end)

	-- Field of view: the viewmodel and the sweep --------------------------------------------

	test("the viewmodel keeps its size and place on screen from 60 to 130 degrees", function()
		local ref = O.ViewmodelFov
		expect.near(O.depthScale(ref), 1, "no change at the reference")
		local worstAxis, worstHand, worstSeam, seamsSeen, unscaled, edge = 0, 0, 0, 0, {}, {}
		local UP, LOOK = Vector3.new(0, 1, 0), Vector3.new(0, 0, -1)
		for _, fov in { 60, 70, 80, 85, 100, 130 } do
			local k = O.depthScale(fov)
			for _, name in P.WeaponOrder do
				local g = W.geometry(name)
				local A = P.forWeapon(name).Actions
				local poses = { M.idleOf(name) }
				for _, action in { "Right", "Overhead", "Stab", "ParryHigh" } do
					local cfg = A[action]
					for _, f in { 0.3, 1, 1.5 } do
						table.insert(poses, (M.poseAt(action, cfg.windup * f, name)))
					end
				end
				for _, pose in poses do
					-- the weapon: grip and tip exact; the blade's edges (0.12 studs
					-- off its axis) only near, as the model is scaled evenly
					local at, scale = O.squash(pose, k, LOOK)
					for _, along in { 0, g.tip } do
						local want = project(pose * Vector3.new(0, 0, -along), ref)
						local got = project(at * Vector3.new(0, 0, -along * scale), fov)
						worstAxis = math.max(worstAxis, (want - got).Magnitude)
					end
					for _, along in { g.base, (g.base + g.tip) / 2, g.tip } do
						for _, side in { -0.12, 0.12 } do
							local lp = Vector3.new(side, 0, -along)
							local p = pose * lp
							local seen = project(p, ref)
							if p.Z < -0.3 and math.abs(seen.X) <= 16 / 9 and math.abs(seen.Y) <= 1 then
								local e = (project(at * (lp * scale), fov) - seen).Magnitude
								edge[fov] = edge[fov] or { worst = 0, sum = 0, n = 0, raw = 0 }
								edge[fov].worst = math.max(edge[fov].worst, e)
								edge[fov].sum += e
								edge[fov].raw += (project(p, fov) - seen).Magnitude -- drawn as it is, uncompensated
								edge[fov].n += 1
							end
						end
					end
					-- the arms (the weapon's own rig, as the client draws it: a
					-- one-handed weapon's left arm is free): both ends of every
					-- piece, and each fist where the rig has it
					local rig = M.viewmodelRig(pose, nil, 0, name)
					for _, piece in { { rig.rightFore, rig.foreLength }, { rig.leftFore, rig.foreLength }, { rig.rightUpper, rig.rightUpperLength }, { rig.leftUpper, rig.leftUpperLength } } do
						local cf, len = piece[1], piece[2]
						local sq, s = O.squash(cf, k, UP)
						for _, e in { -0.5, 0.5 } do
							local p = cf * Vector3.new(0, e * len, 0)
							if p.Z < -0.3 then -- in front of the eye (behind it is never seen)
								local want = project(p, ref)
								local got = project(sq * Vector3.new(0, e * len * s, 0), fov)
								worstAxis = math.max(worstAxis, (want - got).Magnitude)
							end
						end
					end
					-- the arms as drawn (PlayerOptions.squashArms, through a sway):
					-- each fist exactly where the rig has it (on the grip, or a
					-- one-handed weapon's free hand), each elbow still joined
					local sway = CFrame.new(0.02, -0.03, 0.01) * CFrame.Angles(0.02, -0.03, 0.01)
					local arms = O.squashArms(rig, sway, pose, k, M.Arms.RightHand, M.Arms.LeftHand)
					local function onScreen(p: Vector3): boolean
						local q = project(p, ref)
						return p.Z < -0.3 and math.abs(q.X) <= 16 / 9 and math.abs(q.Y) <= 1 -- a 16:9 screen
					end
					local right, left = M.grip(name)
					for _, side in { { "right", right }, { "left", left } } do
						local n, along = side[1], side[2]
						local fore, upper = sway * rig[n .. "Fore"], sway * rig[n .. "Upper"]
						local drawnFore, drawnUpper = arms[n .. "Fore"], arms[n .. "Upper"]
						local s = drawnFore.length / rig.foreLength
						local us = drawnUpper.length / rig[n .. "UpperLength"]
						-- on the grip: `along` the pose; the free hand: SwingMath.offHand
						local hand = sway * (if along then pose * Vector3.new(0, 0, -along) else M.offHand(pose, name).Position)
						local l0 = fore:PointToObjectSpace(hand)
						local drawn = drawnFore.cf * Vector3.new(l0.X, l0.Y * s, l0.Z)
						if onScreen(hand) then
							worstHand = math.max(worstHand, (project(hand, ref) - project(drawn, fov)).Magnitude)
						end
						local top, finish = Vector3.new(0, rig.foreLength / 2, 0), Vector3.new(0, rig[n .. "UpperLength"] / 2, 0)
						local seamRef = fore * top - upper * finish
						local seamNow = drawnFore.cf * (top * s) - drawnUpper.cf * (finish * us)
						expect.truthy((seamNow - seamRef).Magnitude < 1e-4, `{n} elbow still joined at {fov}`)
						if onScreen(fore * top) then
							local moved = (project(fore * top, ref) - project(upper * finish, ref)) - (project(drawnFore.cf * (top * s), fov) - project(drawnUpper.cf * (finish * us), fov))
							worstSeam = math.max(worstSeam, moved.Magnitude)
							seamsSeen += 1
						end
						if math.abs(k - 1) < 1e-9 then
							expect.truthy((drawnFore.cf.Position - fore.Position).Magnitude < 1e-5 and math.abs(s - 1) < 1e-6, "no change at the reference")
						end
					end
				end
			end
			-- uncompensated, the idle grip would sit this much nearer the centre
			local idle = M.idleOf(P.DefaultWeapon).Position
			unscaled[fov] = project(idle, fov).Magnitude / project(idle, ref).Magnitude
		end
		expect.truthy(worstAxis < 1e-3, string.format("ends of the blade and arms land on the same pixel (worst %.2g screen heights)", worstAxis))
		expect.truthy(worstHand < 1e-3, string.format("the fist stays on the grip (worst %.4f screen heights)", worstHand))
		for _, fov in { 60, 70, 100, 130 } do
			local e = edge[fov]
			expect.truthy(e and e.sum < 0.25 * e.raw, string.format("blade edges at %d: %.4f off on average, a quarter or less of the %.4f uncompensated", fov, e and e.sum / e.n or -1, e and e.raw / e.n or -1))
			table.insert(notes, string.format("blade edges at %d: mean %.4f, worst %.3f half screen heights off (uncompensated mean %.4f; %d points on screen)", fov, e.sum / e.n, e.worst, e.raw / e.n, e.n))
		end
		table.insert(notes, string.format("viewmodel at 60..130: axis ends off by %.1g, fist off the grip by %.1g, elbow seam moves by up to %.3f over %d elbows on screen (half screen heights); without it the weapon would be drawn at x%.2f (60), x%.2f (70), x%.2f (100), x%.2f (130) its size", worstAxis, worstHand, worstSeam, seamsSeen, unscaled[60], unscaled[70], unscaled[100], unscaled[130]))
		-- the weapon model scales about its grip (Model:ScaleTo), as squash needs
		for _, name in P.WeaponOrder do
			local asset = W.asset(name)
			if asset then
				local copy = asset:Clone()
				copy:PivotTo(CFrame.identity)
				local function reach(model)
					local most = 0
					for _, d in model:GetDescendants() do
						if d:IsA("BasePart") then
							local h = d.Size / 2
							for _, sx in { -1, 1 } do
								for _, sy in { -1, 1 } do
									for _, sz in { -1, 1 } do
										most = math.max(most, -(d.CFrame * Vector3.new(h.X * sx, h.Y * sy, h.Z * sz)).Z)
									end
								end
							end
						end
					end
					return most
				end
				local before = reach(copy)
				copy:ScaleTo(copy:GetScale() * 0.4)
				copy:PivotTo(CFrame.identity)
				expect.near(reach(copy), before * 0.4, name .. " shrinks evenly toward its grip", 0.02)
				copy:Destroy()
			end
		end
	end)

	-- squashArms takes each fist from the rig (rig.rightHand / rig.leftHand):
	-- for a two-handed weapon that is the grip along the pose, the same as a
	-- rig without them; a one-handed weapon's free left fist is drawn where it
	-- is, not on the pose line.
	test("squashArms: each fist where the rig has it, a one-handed weapon's free hand too", function()
		local sway = CFrame.new(0.02, -0.03, 0.01) * CFrame.Angles(0.02, -0.03, 0.01)
		local A = M.Arms
		local function same(a, b)
			for key, piece in a do
				local other = b[key]
				if not other or (piece.cf.Position - other.cf.Position).Magnitude > 1e-5 or math.abs(piece.length - other.length) > 1e-6 or piece.cf.LookVector:Dot(other.cf.LookVector) < 0.99999 then
					return false
				end
			end
			return true
		end
		local oneHanded = 0
		for _, name in P.WeaponOrder do
			for _, pose in { M.idleOf(name), (M.poseAt("Right", P.forWeapon(name).Actions.Right.windup, name)), (M.poseAt("Stab", P.forWeapon(name).Actions.Stab.windup * 1.5, name)) } do
				for _, fov in { 60, O.ViewmodelFov, 100, 130 } do
					local k = O.depthScale(fov)
					local rig = M.viewmodelRig(pose, nil, 0, name)
					local bare = table.clone(rig)
					bare.rightHand, bare.leftHand = nil, nil
					local drawn = O.squashArms(rig, sway, pose, k, A.RightHand, A.LeftHand)
					local alongPose = O.squashArms(bare, sway, pose, k, A.RightHand, A.LeftHand)
					local _, left = M.grip(name)
					if left then
						expect.truthy(same(drawn, alongPose), `{name} at {fov}: two hands on the grip, as along the pose`)
					else
						oneHanded += 1
						if math.abs(k - 1) < 1e-9 then
							-- at the reference fov nothing is squashed: the forearm is the rig's own
							expect.truthy((drawn.leftFore.cf.Position - (sway * rig.leftFore).Position).Magnitude < 1e-5, `{name}: left forearm unchanged at the reference`)
						else
							expect.truthy((drawn.leftFore.cf.Position - alongPose.leftFore.cf.Position).Magnitude > 1e-3, `{name} at {fov}: the free left fist is not put on the pose line`)
						end
					end
				end
			end
		end
		expect.truthy(oneHanded > 0, "a one-handed weapon was checked")
	end)

	test("the hit sweep's pose is the same at 60, 80 and 130 degrees", function()
		local cam = workspace.CurrentCamera
		local was = cam.FieldOfView
		local ok, err = pcall(function()
			local seen = {}
			for _, fov in { 60, 80, 130 } do
				cam.FieldOfView = fov
				local eye = cam.CFrame
				local list = {}
				for _, name in P.WeaponOrder do
					local A = P.forWeapon(name).Actions
					for _, action in { "Right", "Left", "Overhead", "Under", "Stab" } do
						local cfg = A[action]
						for i = 0, 8 do
							local t = cfg.windup + cfg.release * i / 8
							table.insert(list, eye * (M.poseAt(action, t, name)))
						end
					end
				end
				seen[fov] = list
			end
			for i, cf in seen[80] do
				for _, fov in { 60, 130 } do
					local other = seen[fov][i]
					expect.truthy((other.Position - cf.Position).Magnitude < 1e-6 and (other.LookVector - cf.LookVector).Magnitude < 1e-6, `sweep pose {i} at {fov}`)
				end
			end
			table.insert(notes, #seen[80] .. " sweep poses identical at 60 / 80 / 130")
		end)
		cam.FieldOfView = was
		if not ok then
			error(err, 0)
		end
		-- and the client sweeps from the camera and the authored pose only: the
		-- squash is applied to what is drawn, after the sweep
		local client = StarterPlayer.StarterPlayerScripts:FindFirstChild("BladesClient")
		if client then
			local src = client.Source
			local sweepAt = string.find(src, "sweep:step(e * p, results)", 1, true)
			local poseLine = string.find(src, "local p = SwingMath.poseAt(swing.action, t, myWeapon)", 1, true)
			local squashAt = string.find(src, "PlayerOptions.squash(", 1, true)
			expect.truthy(sweepAt and poseLine, "the sweep steps with eye * authored pose")
			expect.truthy(squashAt and squashAt > sweepAt, "the squash comes after the sweep, for drawing")
		end
	end)

	-- Cursor ------------------------------------------------------------------------------------

	test("the cursor shows exactly when something needs a pointer, on mouse only", function()
		local KBM, PAD, TOUCH = Enum.PreferredInput.KeyboardAndMouse, Enum.PreferredInput.Gamepad, Enum.PreferredInput.Touch
		local LOCK, FREE, HOLD = Enum.MouseBehavior.LockCenter, Enum.MouseBehavior.Default, Enum.MouseBehavior.LockCurrentPosition
		local function want(pref, menu, core, mb)
			return O.cursorWanted({ preferred = pref, menuOpen = menu, coreMenuOpen = core, mouseBehavior = mb })
		end
		expect.falsy(want(KBM, false, false, LOCK), "in play: hidden (the compass is the crosshair)")
		expect.truthy(want(KBM, true, false, LOCK), "our menu (before the frame frees the mouse)")
		expect.truthy(want(KBM, true, false, FREE), "our menu")
		expect.truthy(want(KBM, false, true, LOCK), "Roblox's menu")
		expect.truthy(want(KBM, false, false, FREE), "the debug panel / anything that frees the mouse")
		expect.falsy(want(KBM, false, false, HOLD), "spectator right-drag holds the cursor still")
		for _, pref in { PAD, TOUCH } do
			for _, menu in { false, true } do
				for _, mb in { LOCK, FREE } do
					expect.falsy(want(pref, menu, true, mb), `{pref.Name}: never a cursor`)
				end
			end
		end
		-- sequences, frame by frame: what the camera leaves, what the menu adds
		local function frame(menuOpen, cameraLocks, core)
			local mb = if cameraLocks then LOCK else FREE
			if menuOpen then
				mb = FREE -- BladesClient, after the camera
			end
			return want(KBM, menuOpen, core, mb)
		end
		local seq = {
			{ "play", false, true, false, false },
			{ "menu open", true, true, false, true },
			{ "die with it open", true, true, false, true },
			{ "respawn, camera not locked yet", true, false, false, true },
			{ "close by key", false, true, false, false },
			{ "dead, menu closed", false, true, false, false },
			{ "respawn before the camera locks", false, false, false, true },
			{ "camera locks", false, true, false, false },
			{ "Esc menu", false, true, true, true },
			{ "Esc closed", false, true, false, false },
		}
		for _, s in seq do
			expect.eq(frame(s[2], s[3], s[4]), s[5], s[1])
		end
	end)

	-- The menu -------------------------------------------------------------------------------

	test("the palette is the HUD's", function()
		for k, c in Hud.Colours do
			expect.truthy(Menu.Colours[k] == c, "colour " .. k)
		end
	end)

	test("the menu keys clash with no game or Roblox binding", function()
		local reserved = {
			Enum.KeyCode.Escape,
			Enum.KeyCode.Tab,
			Enum.KeyCode.Slash,
			Enum.KeyCode.Backquote,
			Enum.KeyCode.BackSlash,
			Enum.KeyCode.Backspace,
			Enum.KeyCode.F9,
			Enum.KeyCode.F11,
			Enum.KeyCode.F12,
			Enum.KeyCode.ButtonStart,
			Enum.KeyCode.ButtonSelect,
			Enum.KeyCode.W,
			Enum.KeyCode.A,
			Enum.KeyCode.S,
			Enum.KeyCode.D,
			Enum.KeyCode.Space,
			Enum.KeyCode.LeftShift,
			Enum.KeyCode.ButtonA,
		}
		for i = 0, 9 do
			table.insert(reserved, (Enum.KeyCode :: any)[({ "Zero", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine" })[i + 1]])
		end
		local bound = {}
		local folder = ReplicatedStorage:FindFirstChild("Inputs")
		for _, ctx in if folder then folder:GetChildren() else {} do
			if ctx:IsA("InputContext") and ctx.Name ~= "BladesMenuContext" and ctx.Name ~= "BladesMenuSink" then
				for _, a in ctx:GetChildren() do
					for _, b in a:GetChildren() do
						if b:IsA("InputBinding") then
							bound[b.KeyCode] = ctx.Name .. "." .. a.Name
						end
					end
				end
			end
		end
		expect.truthy(bound[Enum.KeyCode.MouseLeftButton], "the game's bindings were read")
		for _, key in Menu.ToggleKeys do
			expect.falsy(bound[key], key.Name .. " is free (" .. tostring(bound[key]) .. ")")
			expect.falsy(table.find(reserved, key), key.Name .. " is not Roblox's")
		end
		expect.truthy(table.find(Menu.ToggleKeys, Enum.KeyCode.M), "M opens it")
	end)

	test("open: combat input is sunk and the mouse is freed; closed: all of it lifted", function()
		local root, safe = viewport(Vector2.new(1920, 1080))
		local menu, rec = newMenu(safe)
		local ok, err = pcall(function()
			expect.truthy(menu.sink.Sink, "the sink sinks")
			if combat then
				expect.truthy(menu.sink.Priority > combat.Priority, "above the combat context")
			end
			local sunk = {}
			for _, a in menu.sink:GetChildren() do
				for _, b in a:GetChildren() do
					sunk[b.KeyCode] = a.Type
				end
			end
			local checked = 0
			for _, a in if combat then combat:GetChildren() else {} do
				if a:IsA("InputAction") and a.Name ~= "DebugMenu" then
					for _, b in a:GetChildren() do
						if b:IsA("InputBinding") and b.KeyCode ~= Enum.KeyCode.Unknown then
							expect.eq(sunk[b.KeyCode], a.Type, `{a.Name} {b.KeyCode.Name} sunk as {a.Type.Name}`)
							checked += 1
						end
					end
				end
			end
			expect.truthy(checked >= 10, "every combat binding checked (" .. checked .. ")")
			for _, key in Menu.KeepKeys do
				expect.falsy(sunk[key], key.Name .. " still opens the debug panel")
			end
			expect.falsy(menu.sink.Enabled, "closed: nothing sunk")
			expect.falsy(menu.modal.Visible, "closed: the mouse stays locked")
			expect.falsy(menu:blocksCombat(), "closed: combat flows")
			menu:toggle()
			expect.truthy(menu.open, "open")
			expect.truthy(menu.sink.Enabled, "open: sunk")
			expect.truthy(menu.modal.Visible and menu.modal.Modal, "open: a visible Modal button frees the mouse")
			expect.truthy(menu:blocksCombat(), "open: combat blocked")
			expect.falsy(menu.cornerButton.Visible, "the corner button makes way")
			expect.eq(rec.opened[#rec.opened], true, "told")
			menu:toggle()
			expect.falsy(menu.sink.Enabled or menu.modal.Visible or menu:blocksCombat(), "closed again: all lifted")
			expect.truthy(menu.cornerButton.Visible, "corner button back")
			expect.eq(rec.opened[#rec.opened], false, "told")
			-- the menu's own keys
			local keys = {}
			for _, b in menu.toggleAction:GetChildren() do
				keys[b.KeyCode] = true
			end
			expect.truthy(keys[Enum.KeyCode.M] and keys[Enum.KeyCode.ButtonY], "M and Y toggle")
			expect.truthy(menu.context.Priority > menu.sink.Priority and not menu.context.Sink, "its keys come before the sink")
			-- touch: the thumbstick and jump button are put away while it is open
			menu:setInputMode("Touch")
			menu:setOpen(true)
			expect.eq(rec.touch[#rec.touch], false, "touch controls hidden")
			menu:setOpen(false)
			expect.eq(rec.touch[#rec.touch], true, "and back")
			menu:setInputMode("KeyboardAndMouse")
			menu:setOpen(true)
			expect.eq(#rec.touch, 2, "not touched on a keyboard")
			menu:setOpen(false)
		end)
		menu:destroy()
		root:Destroy()
		if not ok then
			error(err, 0)
		end
	end)

	test("every weapon and armour has a card, and the numbers come from Config", function()
		local root, safe = viewport(Vector2.new(1920, 1080))
		local menu = newMenu(safe)
		local ok, err = pcall(function()
			local names = Menu.weaponNames(P)
			expect.eq(#menu.weaponCards, #P.WeaponOrder, "one card per Config.WeaponOrder entry")
			local rows = Menu.weaponRows(P, W)
			for i, name in P.WeaponOrder do
				local c = menu.weaponCards[i]
				expect.eq(names[i], name, "order")
				expect.eq(c.title.Text, name, "card " .. i)
				local st = Menu.weaponStats(P, W, name)
				local A = P.forWeapon(name).Actions
				expect.near(st.reach, W.geometry(name).reach, name .. " reach from Weapons.geometry")
				expect.near(st.windup, (A.Right.windup + A.Left.windup + A.Overhead.windup + A.Under.windup) / 4, name .. " windup", 1e-9)
				expect.eq(st.thrust, A.Stab.damage, name .. " thrust")
				expect.eq(st.pierce, P.forWeapon(name).ArmorPierce or 0, name .. " pierce")
				for j, row in rows[name] do
					expect.eq(c.rows[j].value.Text, row.text, name .. " " .. row.label)
					expect.truthy(row.fill > 0 and row.fill <= 1 + 1e-9 or (row.label == "Pierce" and row.fill == 0), name .. " " .. row.label .. " bar in range")
				end
				table.insert(notes, name .. ": " .. table.concat((function()
					local t = {}
					for _, row in rows[name] do
						table.insert(t, row.label .. " " .. row.text)
					end
					return t
				end)(), ", "))
			end
			local def = rows[P.DefaultWeapon]
			for _, row in def do
				expect.eq(row.compare, 0, "the default is the yardstick: " .. row.label)
			end
			local cards = Menu.armorCards(P)
			local count = 0
			for _ in P.Armor do
				count += 1
			end
			expect.eq(#menu.armorCards, count + 1, "None plus every Config.Armor set")
			expect.eq(cards[1].set, "", "None first")
			for i, a in cards do
				expect.eq(menu.armorCards[i].title.Text, a.name, "armour card " .. i)
				if a.set ~= "" then
					local def2 = P.Armor[a.set]
					expect.eq(a.rows[1].text, string.format("-%d%%", math.floor((1 - def2.Damage.Strike) * 100 + 0.5)), a.set .. " cuts")
					expect.eq(a.rows[2].text, string.format("-%d%%", math.floor((1 - def2.Damage.Stab) * 100 + 0.5)), a.set .. " thrusts")
				end
				table.insert(notes, a.name .. ": " .. a.rows[1].text .. " cuts, " .. a.rows[2].text .. " thrusts, speed " .. a.rows[3].text)
			end
			if P.Armor.Leather and P.Armor.Hunter and P.Armor.Plate then
				expect.eq(cards[2].set, "Leather", "lighter first")
				expect.eq(cards[3].set, "Hunter", "Hunter beside Leather (Config.ArmorOrder)")
				expect.eq(cards[4].set, "Plate", "plate last")
				expect.eq(menu.armorCards[3].title.Text, "Hunter", "labelled Hunter")
				for j, row in cards[2].rows do
					expect.eq(cards[3].rows[j].text, row.text, "Hunter's " .. row.label .. " is Leather's")
					expect.near(cards[3].rows[j].fill, row.fill, "Hunter's " .. row.label .. " bar")
				end
			end
			-- protection first, then Config.ArmorOrder, then the name
			local twins = Menu.armorCards({
				Armor = { B = { Damage = { Strike = 0.9, Stab = 0.9 } }, A = { Damage = { Strike = 0.9, Stab = 0.9 } }, C = { Damage = { Strike = 0.9, Stab = 0.9 } }, Z = { Damage = { Strike = 0.5, Stab = 0.5 } } },
				ArmorOrder = { "Z", "C", "B" },
			})
			local got = {}
			for _, a in twins do
				table.insert(got, a.name)
			end
			expect.eq(table.concat(got, ","), "None,C,B,A,Z", "tie order")
		end)
		menu:destroy()
		root:Destroy()
		if not ok then
			error(err, 0)
		end
	end)

	test("the marked card follows the attribute; a request is pending, then confirmed or given up", function()
		local root, safe = viewport(Vector2.new(1920, 1080))
		local menu, rec = newMenu(safe)
		local d2 = dummies[2]
		local ok, err = pcall(function()
			menu:setOpen(true)
			local function card(kind, value)
				for _, c in (if kind == "Weapon" then menu.weaponCards else menu.armorCards) do
					if c.value == value then
						return c
					end
				end
				error("no card " .. value)
			end
			local function step(n, dt)
				for _ = 1, n or 1 do
					menu:update(dt or 0.05)
				end
			end
			-- you, first: nothing set means the default weapon and no armour
			expect.eq(menu.selectedKey, "You", "you first")
			step()
			expect.truthy(card("Weapon", P.DefaultWeapon).marked, "default weapon marked")
			expect.truthy(card("Armor", "").marked, "no armour marked")
			-- a dummy, with what it carries
			d2:SetAttribute("Weapon", "Greatsword")
			d2:SetAttribute("Armor", "Leather")
			menu:selectFighter(d2)
			step()
			expect.truthy(card("Weapon", "Greatsword").marked and not card("Weapon", P.DefaultWeapon).marked, "the dummy's weapon")
			expect.truthy(card("Armor", "Leather").marked, "the dummy's armour")
			expect.truthy(string.find(menu.summary.Text, "Dummy2 carries the Greatsword and wears Leather", 1, true), "summary: " .. menu.summary.Text)
			-- Hunter is a set of its own: marked alone, though it protects like Leather
			d2:SetAttribute("Armor", "Hunter")
			step()
			expect.truthy(card("Armor", "Hunter").marked and not card("Armor", "Leather").marked, "the dummy's Hunter armour")
			expect.truthy(string.find(menu.summary.Text, "wears Hunter", 1, true), "summary: " .. menu.summary.Text)
			-- ask for the battleaxe: sent once, pending, not marked
			menu:choose("Weapon", "Battleaxe")
			expect.eq(#rec.sent, 1, "one request")
			expect.eq(rec.sent[1].kind, "Weapon")
			expect.eq(rec.sent[1].target, d2, "for the dummy")
			expect.eq(rec.sent[1].value, "Battleaxe")
			step()
			local axe = card("Weapon", "Battleaxe")
			expect.truthy(axe.waiting and not axe.marked, "pending, not marked")
			expect.eq(axe.tag.Text, "ASKING", "says so")
			expect.truthy(card("Weapon", "Greatsword").marked, "the old one stays marked until the server says")
			-- the server answers: the attribute changes
			d2:SetAttribute("Weapon", "Battleaxe")
			step()
			expect.truthy(axe.marked and not axe.waiting, "marked once the attribute says so")
			expect.eq(axe.tag.Text, "CARRIED")
			expect.eq(#menu.pending, 0, "nothing pending")
			-- a request nobody answers gives up within PendingTimeout
			step(6) -- past the send gap
			menu:choose("Weapon", "Longsword")
			expect.eq(#rec.sent, 2, "sent")
			step(10, 0.1) -- 1.0 s
			expect.truthy(card("Weapon", "Longsword").waiting, "still waiting at 1.0 s")
			step(7, 0.1) -- 1.7 s
			expect.falsy(card("Weapon", "Longsword").waiting, "given up by 1.7 s")
			expect.truthy(axe.marked, "the mark is where the attribute is")
			expect.truthy(string.find(menu.status.Text, "no change", 1, true), "and the player is told: " .. menu.status.Text)
			-- two clicks in a row: the second waits for the server's cooldown
			step(6)
			local before = #rec.sent
			menu:choose("Armor", "Plate")
			menu:choose("Weapon", "Greatsword")
			expect.eq(#rec.sent, before + 1, "one at once")
			step(1, 0.1)
			expect.eq(#rec.sent, before + 1, "not before the gap")
			step(2, 0.1)
			expect.eq(#rec.sent, before + 2, "then the other")
			expect.eq(rec.sent[#rec.sent].value, "Greatsword")
			-- the worn card asks nothing; armour "" is none
			step(20, 0.1)
			local n = #rec.sent
			menu:choose("Weapon", "Battleaxe")
			expect.eq(#rec.sent, n, "already carried: nothing sent")
			d2:SetAttribute("Armor", "")
			step()
			expect.truthy(card("Armor", "").marked, "Armor \"\" is none")
			d2:SetAttribute("Armor", nil)
			step()
			expect.truthy(card("Armor", "").marked, "no attribute is none")
			-- one's own: sent with no target
			menu:selectFighter("You")
			step(6)
			menu:choose("Armor", "Plate")
			expect.eq(rec.sent[#rec.sent].target, nil, "own: target nil")
			me:SetAttribute("Armor", "Plate")
			step()
			expect.truthy(card("Armor", "Plate").marked, "own armour marked")
			-- no loadout service: the menu still opens and says so
			menu:setLoadoutSender(nil)
			local m = #rec.sent
			menu:choose("Weapon", "Greatsword")
			expect.eq(#rec.sent, m, "nothing sent without the remote")
			expect.truthy(string.find(menu.status.Text, "server", 1, true), "told: " .. menu.status.Text)
		end)
		menu:destroy()
		root:Destroy()
		me:SetAttribute("Armor", nil)
		d2:SetAttribute("Weapon", nil)
		d2:SetAttribute("Armor", nil)
		if not ok then
			error(err, 0)
		end
	end)

	test("options apply live, save at most once a second and on close, and adopt stored values", function()
		local root, safe = viewport(Vector2.new(1920, 1080))
		local menu, rec = newMenu(safe)
		local ok, err = pcall(function()
			local R = O.ranges(P)
			expect.eq(menu:value("FieldOfView"), R.FieldOfView.Default, "starts at the default")
			-- a stored value arrives before the player touches anything: taken
			menu:adopt("FieldOfView", 95)
			expect.eq(menu:value("FieldOfView"), 95, "stored value adopted")
			expect.eq(rec.applied[#rec.applied].FieldOfView, 95, "and applied")
			expect.eq(#rec.saved, 0, "adopting is not a change to save")
			menu:setOpen(true)
			menu:setTab("Options")
			-- drag for half a second: applied every time, saved once
			for i = 1, 30 do
				menu:setOption("FieldOfView", 95 + i)
				menu:update(1 / 60)
			end
			expect.eq(menu:value("FieldOfView"), 125, "followed the drag")
			expect.eq(rec.applied[#rec.applied].FieldOfView, 125, "applied live")
			expect.eq(#rec.saved, 1, "one save in the first half second")
			for _ = 1, 40 do
				menu:update(1 / 60)
			end
			expect.eq(#rec.saved, 2, "the next a second later")
			expect.eq(rec.saved[2].FieldOfView, 125, "with the latest value")
			menu:setOption("FieldOfView", 500)
			expect.eq(menu:value("FieldOfView"), 130, "no more than 130")
			menu:setOption("DirectionSensitivity", 0)
			expect.eq(menu:value("DirectionSensitivity"), R.DirectionSensitivity.Min, "no less than the minimum")
			menu:setOpen(false)
			expect.eq(#rec.saved, 3, "saved on close")
			expect.eq(rec.saved[3].FieldOfView, 130)
			expect.eq(rec.saved[3].DirectionSensitivity, R.DirectionSensitivity.Min)
			-- once changed this session, a stored value no longer overrides it
			menu:adopt("FieldOfView", 75)
			expect.eq(menu:value("FieldOfView"), 130, "the player's own change wins")
			-- reset
			menu:setOpen(true)
			menu:resetOption("FieldOfView")
			expect.eq(menu:value("FieldOfView"), R.FieldOfView.Default, "reset to the default")
			menu:resetOption("DirectionSensitivity")
			expect.eq(menu:value("DirectionSensitivity"), R.DirectionSensitivity.Default, "reset")
			menu:setOpen(false)
			expect.eq(rec.saved[#rec.saved].FieldOfView, R.FieldOfView.Default, "reset saved on close")
			-- nothing changed: nothing saved
			local n = #rec.saved
			menu:setOpen(true)
			menu:setOpen(false)
			expect.eq(#rec.saved, n, "open and close alone saves nothing")
		end)
		menu:destroy()
		root:Destroy()
		if not ok then
			error(err, 0)
		end
	end)

	test("sliders work by mouse drag, arrow keys on the focused one, and the gamepad", function()
		local root, safe = viewport(Vector2.new(1920, 1080))
		local menu = newMenu(safe)
		local ok, err = pcall(function()
			local R = O.ranges(P)
			menu:setOpen(true)
			menu:setTab("Options")
			task.wait()
			local s = menu.sliders.FieldOfView
			local rail = s.rail
			local x0, w = rail.AbsolutePosition.X, rail.AbsoluteSize.X
			expect.truthy(w > 100, "a track to drag on")
			-- the knob sits where the value is
			local function knobAt()
				task.wait()
				return (s.knob.AbsolutePosition.X + s.knob.AbsoluteSize.X / 2 - x0) / w
			end
			menu:dragTo("FieldOfView", x0 + w * 0.5)
			expect.eq(menu:value("FieldOfView"), O.fromFraction(0.5, R.FieldOfView), "half way")
			expect.near(knobAt(), O.fraction(menu:value("FieldOfView"), R.FieldOfView), "knob at the value", 0.01)
			menu:dragTo("FieldOfView", x0 + w + 300)
			expect.eq(menu:value("FieldOfView"), R.FieldOfView.Max, "past the end: Max")
			menu:dragTo("FieldOfView", x0 - 300)
			expect.eq(menu:value("FieldOfView"), R.FieldOfView.Min, "before the start: Min")
			expect.eq(s.readout.Text, O.text("FieldOfView", R.FieldOfView.Min), "read-out")
			-- a drag in progress follows the mouse
			menu.focus = "FieldOfView"
			menu.drag = { name = "FieldOfView" }
			menu:_inputChanged({ UserInputType = Enum.UserInputType.MouseMovement, KeyCode = Enum.KeyCode.Unknown, Position = Vector3.new(x0 + w, 0, 0) })
			expect.eq(menu:value("FieldOfView"), R.FieldOfView.Max, "dragged to the end")
			menu:_inputEnded({ UserInputType = Enum.UserInputType.MouseButton1, KeyCode = Enum.KeyCode.Unknown })
			expect.eq(menu.drag, nil, "released")
			-- arrow keys move the focused slider a step; held, they repeat
			menu.focus = "DirectionSensitivity"
			menu:setOption("DirectionSensitivity", 1)
			local step = R.DirectionSensitivity.Step
			menu:_inputBegan({ KeyCode = Enum.KeyCode.Right, UserInputType = Enum.UserInputType.Keyboard })
			expect.near(menu:value("DirectionSensitivity"), 1 + step, "one step up", 1e-9)
			menu:update(0.3) -- inside the repeat delay
			expect.near(menu:value("DirectionSensitivity"), 1 + step, "no repeat yet", 1e-9)
			menu:update(0.15) -- 0.45 s: two repeats (at 0.35 and 0.42)
			expect.near(menu:value("DirectionSensitivity"), 1 + 3 * step, "repeating", 1e-9)
			menu:_inputEnded({ KeyCode = Enum.KeyCode.Right, UserInputType = Enum.UserInputType.Keyboard })
			menu:update(0.5)
			expect.near(menu:value("DirectionSensitivity"), 1 + 3 * step, "stops on release", 1e-9)
			menu:_inputBegan({ KeyCode = Enum.KeyCode.Left, UserInputType = Enum.UserInputType.Keyboard })
			menu:_inputEnded({ KeyCode = Enum.KeyCode.Left, UserInputType = Enum.UserInputType.Keyboard })
			expect.near(menu:value("DirectionSensitivity"), 1 + 2 * step, "one step down", 1e-9)
			-- the gamepad: d-pad and stick on the selected slider
			menu:_inputBegan({ KeyCode = Enum.KeyCode.DPadLeft, UserInputType = Enum.UserInputType.Gamepad1 })
			menu:_inputEnded({ KeyCode = Enum.KeyCode.DPadLeft, UserInputType = Enum.UserInputType.Gamepad1 })
			expect.near(menu:value("DirectionSensitivity"), 1 + step, "d-pad left", 1e-9)
			menu:_inputChanged({ KeyCode = Enum.KeyCode.Thumbstick1, UserInputType = Enum.UserInputType.Gamepad1, Position = Vector3.new(0.9, 0, 0) })
			expect.near(menu:value("DirectionSensitivity"), 1 + 2 * step, "stick right", 1e-9)
			menu:_inputChanged({ KeyCode = Enum.KeyCode.Thumbstick1, UserInputType = Enum.UserInputType.Gamepad1, Position = Vector3.new(0.95, 0, 0) })
			expect.near(menu:value("DirectionSensitivity"), 1 + 2 * step, "held: no extra step", 1e-9)
			menu:_inputChanged({ KeyCode = Enum.KeyCode.Thumbstick1, UserInputType = Enum.UserInputType.Gamepad1, Position = Vector3.new(0, 0, 0) })
			expect.eq(menu.hold, nil, "stick back to centre")
			expect.truthy(s.track.NextSelectionLeft == s.track and s.track.NextSelectionRight == s.track, "left / right stay on the slider")
			expect.truthy(s.track.Selectable and s.reset.Selectable, "both selectable with a gamepad")
			-- keys do nothing on the loadout tab or with the menu shut
			menu:setTab("Loadout")
			local v = menu:value("DirectionSensitivity")
			menu:_inputBegan({ KeyCode = Enum.KeyCode.Right, UserInputType = Enum.UserInputType.Keyboard })
			menu:_inputEnded({ KeyCode = Enum.KeyCode.Right, UserInputType = Enum.UserInputType.Keyboard })
			expect.eq(menu:value("DirectionSensitivity"), v, "not on the loadout tab")
			-- closing mid-drag lets go of everything
			menu:setTab("Options")
			menu.drag = { name = "FieldOfView" }
			menu:_inputBegan({ KeyCode = Enum.KeyCode.Right, UserInputType = Enum.UserInputType.Keyboard })
			menu:setOpen(false)
			expect.eq(menu.drag, nil, "drag dropped on close")
			expect.eq(menu.hold, nil, "held key dropped on close")
			expect.eq(menu.focus, nil, "focus dropped on close")
			local after = menu:value("FieldOfView")
			menu:_inputChanged({ UserInputType = Enum.UserInputType.MouseMovement, KeyCode = Enum.KeyCode.Unknown, Position = Vector3.new(x0, 0, 0) })
			menu:update(1)
			expect.eq(menu:value("FieldOfView"), after, "a closed menu ignores the mouse")
		end)
		menu:destroy()
		root:Destroy()
		if not ok then
			error(err, 0)
		end
	end)

	-- Battle ----------------------------------------------------------------------------------

	test("battle: the size stepper keeps to Config.Battle's range and follows the server until touched", function()
		local B = P.Battle
		expect.truthy(B and B.Teams and B.Colors, "Config.Battle")
		local bc = Menu.battleConfig(P)
		expect.eq(bc.min, B.MinTeamSize, "min")
		expect.eq(bc.max, B.MaxTeamSize, "max")
		expect.eq(bc.default, B.TeamSize, "default")
		local none = Menu.battleConfig({})
		expect.truthy(#none.teams == 2 and none.min <= none.default and none.default <= none.max, "fallbacks without Config.Battle")
		local root, safe = viewport(Vector2.new(1920, 1080))
		local menu = newMenu(safe)
		local ok, err = pcall(function()
			menu:setOpen(true)
			menu:setTab("Battle")
			expect.truthy(menu.pages.Battle.Visible and not menu.pages.Loadout.Visible, "the Battle page shows")
			expect.eq(menu.battleSize, B.TeamSize, "starts at the default")
			expect.eq(menu.sizeValue.Text, tostring(B.TeamSize), "read-out")
			-- the server's size is taken while the player has not picked one
			menu:setBattleState({ running = false, size = 6, scores = {} })
			expect.eq(menu.battleSize, 6, "follows BattleSize")
			menu:setBattleState({ running = false, size = 99, scores = {} })
			expect.eq(menu.battleSize, B.MaxTeamSize, "clamped")
			for _ = 1, 20 do
				menu:stepBattleSize(-1)
			end
			expect.eq(menu.battleSize, B.MinTeamSize, "no lower than the minimum")
			expect.falsy(menu.sizeDown.enabled, "minus greyed at the minimum")
			expect.truthy(menu.sizeUp.enabled, "plus still on")
			for _ = 1, 20 do
				menu:stepBattleSize(1)
			end
			expect.eq(menu.battleSize, B.MaxTeamSize, "no higher than the maximum")
			expect.falsy(menu.sizeUp.enabled, "plus greyed at the maximum")
			menu:stepBattleSize(-2)
			menu:setBattleState({ running = false, size = 3, scores = {} })
			expect.eq(menu.battleSize, B.MaxTeamSize - 2, "once picked, the player's size stays")
			expect.eq(menu.sizeValue.Text, tostring(B.MaxTeamSize - 2), "read-out follows")
		end)
		menu:destroy()
		root:Destroy()
		if not ok then
			error(err, 0)
		end
	end)

	test("battle: start, stop, join and leave are sent once each, refused when they could do nothing", function()
		local root, safe = viewport(Vector2.new(1920, 1080))
		local menu, rec = newMenu(safe)
		local ok, err = pcall(function()
			local B = P.Battle
			local gap = (B.Cooldown or 1) + 0.15
			menu:setOpen(true)
			menu:setTab("Battle")
			local function wait()
				menu:update(gap)
			end
			-- nothing running: Stop, Join and Leave do nothing, Start goes
			menu:setBattleState({ running = false, scores = {} })
			expect.truthy(string.find(menu.battleLine.Text, "No battle", 1, true), "says no battle: " .. menu.battleLine.Text)
			expect.truthy(menu.startButton.enabled and not menu.stopButton.enabled, "start on, stop off")
			for _, j in menu.joinButtons do
				expect.falsy(j.enabled, "join off with no battle")
			end
			expect.falsy(menu.leaveButton.enabled, "leave off")
			expect.falsy(menu:battleRequest("Stop"), "stop refused")
			expect.falsy(menu:battleRequest("Join", "Red"), "join refused")
			expect.truthy(string.find(menu.status.Text, "Start a battle first", 1, true), "told: " .. menu.status.Text)
			expect.falsy(menu:battleRequest("Leave"), "leave refused")
			expect.eq(#rec.battle, 0, "nothing sent")
			menu.battleSizeTouched = true
			menu.battleSize = 5
			expect.truthy(menu:battleRequest("Start", menu.battleSize), "start sent")
			expect.eq(#rec.battle, 1)
			expect.eq(rec.battle[1].kind, "Start")
			expect.eq(rec.battle[1].value, 5, "with the size")
			-- too soon after: refused, and the player is told
			menu:setBattleState({ running = true, size = 5, scores = { Red = 0, Blue = 0 } })
			expect.falsy(menu:battleRequest("Join", "Blue"), "too soon")
			expect.truthy(string.find(menu.status.Text, "One moment", 1, true), "told: " .. menu.status.Text)
			wait()
			-- running: Start off, Stop and Join on
			expect.falsy(menu.startButton.enabled, "start off while running")
			expect.truthy(menu.stopButton.enabled, "stop on")
			expect.falsy(menu:battleRequest("Start", 5), "start refused while running")
			expect.truthy(string.find(menu.battleLine.Text, "Red 0 : 0 Blue", 1, true), "score line: " .. menu.battleLine.Text)
			expect.truthy(string.find(menu.battleLine.Text, "watching", 1, true), "not in it: " .. menu.battleLine.Text)
			expect.truthy(menu:battleRequest("Join", "Blue"), "join sent")
			expect.eq(rec.battle[#rec.battle].kind, "Join")
			expect.eq(rec.battle[#rec.battle].value, "Blue")
			-- the server puts us on Blue: marked, and Join Blue asks nothing more
			menu:setBattleState({ running = true, size = 5, scores = { Red = 3, Blue = 7 }, team = "Blue" })
			wait()
			expect.truthy(string.find(menu.battleLine.Text, "Red 3 : 7 Blue", 1, true), "scores: " .. menu.battleLine.Text)
			expect.truthy(string.find(menu.battleLine.Text, "You fight for Blue", 1, true), "our side: " .. menu.battleLine.Text)
			local blue, red
			for _, j in menu.joinButtons do
				if j.team == "Blue" then
					blue = j
				elseif j.team == "Red" then
					red = j
				end
			end
			expect.truthy(blue and red, "a button per team")
			expect.truthy(string.find(blue.button.Text, "you", 1, true), "our side marked: " .. blue.button.Text)
			expect.truthy(red.enabled, "the other side can still be joined")
			expect.truthy(menu.leaveButton.enabled, "leave on")
			local n = #rec.battle
			expect.falsy(menu:battleRequest("Join", "Blue"), "already on Blue")
			expect.eq(#rec.battle, n, "nothing sent")
			expect.truthy(menu:battleRequest("Leave"), "leave sent")
			expect.eq(rec.battle[#rec.battle].kind, "Leave")
			wait()
			menu:setBattleState({ running = true, size = 5, scores = { Red = 3, Blue = 7 } })
			expect.truthy(menu:battleRequest("Stop"), "stop sent")
			expect.eq(rec.battle[#rec.battle].kind, "Stop")
			expect.eq(rec.battle[#rec.battle].value, nil, "no value")
			-- the team colours are on the join buttons
			menu:setBattleState({ running = true, scores = {} })
			for _, j in menu.joinButtons do
				local c = B.Colors[j.team]
				local want = c:Lerp(Menu.Colours.parchment, 0.3)
				local got = j.stroke.Color
				expect.truthy(math.abs(got.R - want.R) + math.abs(got.G - want.G) + math.abs(got.B - want.B) < 0.03, j.team .. " in its colour")
			end
			-- nil state: nothing running
			menu:setBattleState(nil)
			expect.falsy(menu.battle.running, "nil: not running")
			-- no battle remote: the tab says the server is unavailable, sends nothing
			menu:setBattleSender(nil)
			wait()
			menu:update(5)
			expect.truthy(string.find(menu.status.Text, "unavailable", 1, true), "told: " .. menu.status.Text)
			expect.falsy(menu.startButton.enabled, "start greyed without the server")
			local m = #rec.battle
			expect.falsy(menu:battleRequest("Start", 4), "refused")
			expect.eq(#rec.battle, m, "nothing sent without the remote")
			table.insert(notes, "battle line: " .. Menu.battleText(P, { running = true, size = 4, scores = { Red = 12, Blue = 9 }, team = "Red" }))
		end)
		menu:destroy()
		root:Destroy()
		if not ok then
			error(err, 0)
		end
	end)

	-- Layout ----------------------------------------------------------------------------------

	local SIZES = {
		{ "phone 667x375", Vector2.new(667, 375), { 0, 36, 0, 0 } },
		{ "phone 844x390", Vector2.new(844, 390), { 47, 36, 47, 21 } },
		{ "720p", Vector2.new(1280, 720), { 0, 36, 0, 0 } },
		{ "1080p", Vector2.new(1920, 1080), { 0, 36, 0, 0 } },
		{ "4K", Vector2.new(3840, 2160), { 0, 36, 0, 0 } },
	}
	for _, mode in { "KeyboardAndMouse", "Touch", "Gamepad" } do
		for _, sz in SIZES do
			test(`layout {sz[1]} {mode}: on screen, apart, readable, clear of the HUD`, function()
				local root, safe = viewport(sz[2], sz[3])
				local hud = Hud.new({ full = root, safe = safe })
				local menu = newMenu(safe, hud)
				local ok, err = pcall(function()
					hud:setInputMode(mode)
					hud:notice("hit rejected: too far")
					hud:setBattle({ running = true, teams = P.Battle.Teams, colors = P.Battle.Colors, scores = { Red = 12, Blue = 9 }, team = "Red" })
					hud:update({ alive = true, health = 40, maxHealth = 100, stamina = 0, staminaMax = 100, disarmedLeft = 1.2, weapon = "Greatsword" }, 0.05)
					menu:setInputMode(mode)
					menu:setOpen(true)
					task.wait()
					task.wait()
					menu:layout()
					task.wait()
					local area = rect(safe)
					local s = menu.scale
					local panel = rect(menu.panel)
					local bars = union({ rect(hud.vitals), rect(hud.status), rect(hud.noticeLabel), rect(hud.weaponLabel) })
					expect.truthy(inside(panel, area), "panel in the safe area " .. rs(panel) .. " in " .. rs(area))
					expect.falsy(overlaps(panel, bars), "panel clear of the bars " .. rs(panel) .. " " .. rs(bars))
					expect.truthy(menu.panel.AbsoluteSize.Y >= 0.5 * (sz[2].Y - sz[3][2] - sz[3][4]) - 90 * s, "the panel uses the room there is")
					-- a battle on, and us in it: the longest the battle line gets
					menu:setBattleState({ running = true, size = P.Battle.MaxTeamSize, scores = { Red = 123, Blue = 99 }, team = "Blue" })
					for _, tab in { "Loadout", "Options", "Battle" } do
						menu:setTab(tab)
						task.wait()
						local pageRect = rect(menu.pages[tab])
						expect.truthy(inside(pageRect, panel), tab .. " page inside the panel")
						-- what is on the page sits inside its width and apart
						local items = {}
						if tab == "Loadout" then
							for _, b in menu.fighterButtons do
								table.insert(items, rect(b))
							end
							for _, c in menu.weaponCards do
								table.insert(items, rect(c.button))
							end
							for _, c in menu.armorCards do
								table.insert(items, rect(c.button))
							end
							table.insert(items, rect(menu.summary))
							for _, h in { menu.fighterHeading, menu.weaponHeading, menu.armorHeading } do
								local r = rect(h)
								r.x1 = r.x0 + h.TextBounds.X
								table.insert(items, r)
							end
							local nr = rect(menu.weaponNote)
							nr.x0 = nr.x1 - menu.weaponNote.TextBounds.X
							table.insert(items, nr)
							expect.eq(#menu.fighterButtons, 1 + #dummies, "you and every dummy")
							expect.eq(menu.fighterButtons[1].Text, "You", "you first")
							for i, d in dummies do
								expect.eq(menu.fighterButtons[i + 1].Text, d.Name, "dummy " .. i)
							end
							-- the stats inside each card, apart
							for _, c in menu.weaponCards do
								for _, row in c.rows do
									local lr, br, vr = rect(row.label), rect(row.bar), rect(row.value)
									expect.falsy(overlaps(lr, br) or overlaps(br, vr), c.title.Text .. " stat row apart")
									expect.truthy(br.x1 - br.x0 >= 30 * s, c.title.Text .. " bar long enough to read")
								end
								local tr, tg = rect(c.title), rect(c.tag)
								expect.falsy(overlaps(tr, tg), c.title.Text .. " title clear of its tag")
							end
						elseif tab == "Battle" then
							for _, h in { menu.battleHeading, menu.sizeHeading, menu.joinHeading } do
								local r = rect(h)
								r.x1 = r.x0 + h.TextBounds.X
								table.insert(items, r)
							end
							for _, o in { menu.battleLine, menu.sizeValue, menu.sizeNote, menu.battleNote } do
								table.insert(items, rect(o))
							end
							local buttons = { menu.sizeDown, menu.sizeUp, menu.startButton, menu.stopButton, menu.leaveButton }
							for _, j in menu.joinButtons do
								table.insert(buttons, j)
							end
							expect.eq(#menu.joinButtons, #P.Battle.Teams, "a join button per team")
							for _, b in buttons do
								table.insert(items, rect(b.button))
								expect.truthy(b.button.AbsoluteSize.Y >= 25, b.button.Name .. " big enough to press")
							end
						else
							for _, name in O.Names do
								local sl = menu.sliders[name]
								table.insert(items, rect(sl.row))
								expect.falsy(overlaps(rect(sl.track), rect(sl.reset)), name .. " track clear of reset")
								expect.falsy(overlaps(rect(sl.title), rect(sl.readout)), name .. " title clear of read-out")
								expect.truthy(sl.track.AbsoluteSize.X >= 120 * math.min(s, 1), name .. " track long enough to drag")
								expect.truthy(sl.track.AbsoluteSize.Y >= 22, name .. " track tall enough to grab")
							end
						end
						local lane = { x0 = pageRect.x0, y0 = -math.huge, x1 = pageRect.x1 - 6 * s + 0.5, y1 = math.huge }
						for i, a in items do
							expect.truthy(a.x0 >= lane.x0 - 0.5 and a.x1 <= lane.x1 + 0.5, `{tab} {a.name} within the page width {rs(a)} {rs(pageRect)}`)
							for j = i + 1, #items do
								expect.falsy(overlaps(a, items[j]), `{tab} {rs(a)} vs {rs(items[j])}`)
							end
						end
						-- every text fits and is big enough to read: this page's, and
						-- what is outside the pages
						local function onPage(d: Instance): boolean
							if d:IsDescendantOf(menu.pages[tab]) then
								return true
							end
							for _, pg in menu.pages do
								if d:IsDescendantOf(pg) then
									return false
								end
							end
							return true
						end
						for _, d in menu.panel:GetDescendants() do
							if (d:IsA("TextLabel") or d:IsA("TextButton")) and d.Text ~= "" and d.Visible and onPage(d) then
								expect.truthy(d.TextFits, `{d:GetFullName()} text fits ("{d.Text}" in {d.AbsoluteSize})`)
								expect.truthy(d.TextSize * s >= 11, `{d.Name} text {d.TextSize * s} px >= 11`)
							end
						end
					end
					-- the corner button (closed menu): on screen, clear of the bars,
					-- the HUD's hint and, on touch, the thumbstick and jump button
					menu:setOpen(false)
					task.wait()
					local cb = rect(menu.cornerButton)
					expect.truthy(inside(cb, area), "menu button in the safe area " .. rs(cb))
					expect.falsy(overlaps(cb, bars), "menu button clear of the bars")
					expect.falsy(overlaps(cb, rect(hud.helpHint)), "menu button clear of the controls hint")
					expect.falsy(overlaps(cb, rect(hud.battleBoard)), "menu button clear of the battle scoreboard " .. rs(cb) .. " " .. rs(rect(hud.battleBoard)))
					expect.truthy(menu.cornerButton.TextFits, "menu button text fits")
					if mode == "Touch" then
						local h, w = sz[2].Y, sz[2].X
						local stick = { x0 = 0, y0 = h * 0.55, x1 = w * 0.4, y1 = h, name = "thumbstick" }
						local jump = { x0 = w - 200, y0 = h - 200, x1 = w, y1 = h, name = "jump" }
						expect.falsy(overlaps(cb, stick) or overlaps(cb, jump), "menu button clear of the touch controls")
						expect.truthy(cb.x1 - cb.x0 >= 44 * 0.75 and cb.y1 - cb.y0 >= 19, "big enough to tap")
					end
					table.insert(notes, string.format("%s %s: scale %.2f panel %s bars %s", sz[1], mode, s, rs(panel), rs(bars)))
				end)
				menu:destroy()
				hud:destroy()
				root:Destroy()
				if not ok then
					error(err, 0)
				end
			end)
		end
	end

	test("destroy removes everything", function()
		local root, safe = viewport(Vector2.new(800, 600))
		local menu = newMenu(safe)
		menu:setOpen(true)
		menu:destroy()
		expect.eq(#safe:GetChildren(), 0, "safe root emptied")
		expect.eq(#inputs:GetChildren(), 0, "input contexts gone")
		root:Destroy()
	end)

	screen:Destroy()
	world:Destroy()

	local report = table.concat(lines, "\n")
	if #notes > 0 then
		report ..= "\nnotes:\n  " .. table.concat(notes, "\n  ")
	end
	report ..= string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests

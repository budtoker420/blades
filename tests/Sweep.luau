--!nonstrict
-- Tests for ReplicatedStorage.Blades.Sweep: the blade's outline (Span /
-- TipSpan) is swept as well as its edge line, so a thrust that is drawn
-- touching a limb hits it. Runs in Edit mode on fresh clones of the modules:
--   local T = require(game.ServerStorage.BladesTests.Sweep:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- Targets are anchored parts in a temporary workspace folder (_SweepTest),
-- high above the map, removed at the end. The real-pose cases measure the
-- drawn blade off the weapon models in ReplicatedStorage.Assets (a weapon
-- whose model is not installed: off its Config outline).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_SweepTestModules"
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

local HIGH = CFrame.new(0, 700, 0) -- far above anything in the place

-- the edge-line-only step as Sweep did it before outlines, for comparison
local function oldStep(st, sw: CFrame, out, params)
	local n = st.samples
	local cur = table.create(n)
	for i = 1, n do
		local along = st.base + (st.tip - st.base) * ((i - 1) / (n - 1))
		cur[i] = sw * Vector3.new(0, st.edge, -along)
	end
	local line = workspace:Raycast(cur[1], cur[n] - cur[1], params)
	if line then
		table.insert(out, line)
	end
	local back = workspace:Raycast(cur[n], cur[1] - cur[n], params)
	if back then
		table.insert(out, back)
	end
	if st.prev then
		for i = 1, n do
			local d = cur[i] - st.prev[i]
			if d.Magnitude > 1e-4 then
				local hit = workspace:Raycast(st.prev[i], d, params) or workspace:Raycast(cur[i], -d, params)
				if hit then
					table.insert(out, hit)
				end
			end
		end
	end
	st.prev = cur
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
	local function note(s)
		table.insert(lines, "       " .. s)
	end

	local folder = Instance.new("Folder")
	folder.Name = "_SweepTest"
	folder.Parent = workspace

	local function arm(cf: CFrame, size: Vector3?): Part
		local p = Instance.new("Part")
		p.Name = "Left Arm"
		p.Size = size or Vector3.new(1, 2, 1)
		p.CFrame = cf
		p.Anchored = true
		p.CanCollide = false
		p.CanQuery = true
		p.Parent = folder
		return p
	end
	local function paramsFor(part: Instance): RaycastParams
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Include
		params.FilterDescendantsInstances = { part }
		return params
	end
	local function hits(results, part)
		for _, r in results do
			if r.Instance == part then
				return true
			end
		end
		return false
	end

	-- A straight thrust: the sword points along -Z from `from` and is pushed
	-- `depth` studs along its own length in 1/240 s steps of a 0.26 s release
	-- (`drift` per stud along Right: strafing while thrusting).
	local function thrust(sweep, from: CFrame, depth: number, drift: number?): { RaycastResult }
		local out = {}
		sweep:reset()
		local n = 63
		for i = 0, n do
			local u = depth * i / n
			sweep:step(from * CFrame.new((drift or 0) * u, 0, -u), out)
		end
		return out
	end

	-- the arm's near face this far from the edge line along UpVector, the arm
	-- reaching on away from the blade, around `along` on the thrust's end pose
	local function armBeside(endCf: CFrame, gap: number, along: number): Part
		return arm(endCf * CFrame.new(0, gap + 0.5 * math.sign(gap), -along), Vector3.new(2, 1, 1))
	end

	-- 1. the mechanism, on a blade given a wide outline
	test("a thrust whose edge line passes beside an arm hits it when the blade's outline overlaps it", function()
		local from = HIGH * CFrame.new(0, 0, 3)
		local depth = 2
		local endCf = from * CFrame.new(0, 0, -depth)
		for _, gap in { 0.1, 0.15, 0.2, -0.15 } do
			local a = armBeside(endCf, gap, 2.4)
			local params = paramsFor(a)
			local wide = S.new(params, 0.4, 3.6, 7, 0, { -0.3, 0.3 })
			expect.truthy(hits(thrust(wide, from, depth), a), "outline +-0.3, arm " .. gap .. " beside")
			expect.truthy(hits(thrust(wide, from, depth, 0.4), a), "and while strafing, arm " .. gap .. " beside")
			local bare = S.new(params, 0.4, 3.6, 7, 0)
			expect.falsy(hits(thrust(bare, from, depth), a), "edge line alone, arm " .. gap .. " beside")
			a:Destroy()
		end
	end)

	test("a thrust passing clearly outside the outline does not hit", function()
		local from = HIGH * CFrame.new(0, 0, 3)
		local endCf = from * CFrame.new(0, 0, -2)
		for _, gap in { 0.36, 0.5, -0.4 } do
			local a = armBeside(endCf, gap, 2.4)
			local wide = S.new(paramsFor(a), 0.4, 3.6, 7, 0, { -0.3, 0.3 })
			expect.falsy(hits(thrust(wide, from, 2), a), "outline +-0.3, arm " .. gap .. " beside")
			expect.falsy(hits(thrust(wide, from, 2, 0.05), a), "and while strafing a little, arm " .. gap .. " beside")
			a:Destroy()
		end
		-- the taper: wide at the base, narrow at the tip
		local a = armBeside(endCf, 0.2, 3.2) -- reaches along 2.7 .. 3.7, past the tip
		local tapered = S.new(paramsFor(a), 0.4, 3.6, 7, 0, { -0.3, 0.3 }, { -0.05, 0.05 })
		local reached = 0.3 + (0.05 - 0.3) * (2.7 - 0.4) / 3.2
		expect.truthy(reached < 0.2, "outline is narrower than the gap where the arm begins")
		expect.falsy(hits(thrust(tapered, from, 2), a), "tapered outline beside the arm near its tip")
		local untapered = S.new(paramsFor(a), 0.4, 3.6, 7, 0, { -0.3, 0.3 })
		expect.truthy(hits(thrust(untapered, from, 2), a), "the same outline untapered reaches it")
		a:Destroy()
	end)

	test("outline lines: sides of the span, spread so none is more than MaxGap apart", function()
		expect.eq(#S.outline(0, nil), 0, "no span")
		local l = S.outline(0, { -0.15, 0.15 }, { -0.07, 0.07 })
		expect.eq(#l, 2, "sword: two sides")
		expect.truthy(math.abs(l[1][1] + 0.15) < 1e-9 and math.abs(l[1][2] + 0.07) < 1e-9, "lo side")
		expect.truthy(math.abs(l[2][1] - 0.15) < 1e-9 and math.abs(l[2][2] - 0.07) < 1e-9, "hi side")
		local axe = S.outline(0.6, { -0.15, 0.65 }, { -0.1, 0.65 })
		expect.eq(#axe, 3, "axe: haft side, a line between, and past the edge")
		table.sort(axe, function(x, y)
			return x[1] < y[1]
		end)
		local ups = { -0.15, 0.6, 0.65 }
		for _, x in axe do
			table.insert(ups, x[1])
		end
		table.sort(ups)
		for i = 2, #ups do
			expect.truthy(ups[i] - ups[i - 1] <= S.MaxGap + 1e-9, "gap " .. ups[i - 1] .. " .. " .. ups[i])
		end
		expect.eq(#S.outline(0.6, { 0.6, 0.6 }), 0, "a span that is just the edge adds nothing")
	end)

	-- 2. no outline: exactly the old sweep
	test("without an outline the sweep reports exactly what it did before; with one, that comes first", function()
		local target = arm(HIGH * CFrame.new(0.3, 0.2, -2.5) * CFrame.Angles(0.4, 0.3, 0.2))
		local params = paramsFor(target)
		local rng = Random.new(7)
		local cases, withHits = 0, 0
		for _ = 1, 40 do
			local plain = S.new(params, 0.4, 3.6, 7, nil)
			local wide = S.new(params, 0.4, 3.6, 7, 0, { -0.15, 0.15 }, { -0.07, 0.07 })
			expect.eq(#plain.lines, 0, "no outline lines")
			local ref = { samples = 7, base = 0.4, tip = 3.6, edge = 0, prev = nil }
			local yaw0, yaw1 = rng:NextNumber(-1.5, 1.5), rng:NextNumber(-1.5, 1.5)
			local pitch, roll = rng:NextNumber(-0.6, 0.6), rng:NextNumber(-1.5, 1.5)
			local slide = rng:NextNumber(-1, 1)
			for k = 0, 12 do
				local u = k / 12
				local cf = HIGH * CFrame.new(slide * u, 0, 0) * CFrame.Angles(pitch, yaw0 + (yaw1 - yaw0) * u, roll)
				local a, b, c = {}, {}, {}
				oldStep(ref, cf, a, params)
				plain:step(cf, b)
				wide:step(cf, c)
				expect.eq(#b, #a, "same number of results")
				for i, r in a do
					expect.eq(b[i].Instance, r.Instance, "same part")
					expect.truthy((b[i].Position - r.Position).Magnitude < 1e-6, "same point")
					expect.truthy((c[i].Position - r.Position).Magnitude < 1e-6, "outline's results come after the edge line's")
				end
				expect.truthy(#c >= #a, "an outline only adds")
				cases += 1
				withHits += if #a > 0 then 1 else 0
			end
		end
		expect.truthy(withHits > 10, "the comparison saw hits (" .. withHits .. " of " .. cases .. " steps)")
		target:Destroy()
	end)

	-- 3. real stabs against an arm at the edge of the drawn blade
	-- The drawn blade's side at `along`, from its own model; a weapon whose
	-- model is not installed yet is drawn with the default weapon's (Weapons.asset)
	-- but hits with its Config outline, which its model is built to match, so
	-- its side comes from that outline (Span at the base to TipSpan at the tip).
	local function drawnAt(name: string, cf: CFrame, along: number, side: number): (number?, boolean)
		local model, own = W.asset(name)
		if model and not own then
			local g = W.geometry(name)
			local k = math.clamp((along - g.base) / (g.tip - g.base), 0, 1)
			local i = if side > 0 then 2 else 1
			return g.span[i] + (g.tipSpan[i] - g.span[i]) * k, false
		end
		if not model then
			return nil, false
		end
		local copy = model:Clone()
		copy:PivotTo(cf)
		local parts = {}
		for _, d in copy:GetDescendants() do
			if d:IsA("BasePart") then
				d.CanQuery = true
				table.insert(parts, d)
			end
		end
		copy.Parent = folder
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Include
		params.FilterDescendantsInstances = parts
		local g = W.geometry(name)
		-- from well outside on `side`, back toward the axis
		local from = cf * Vector3.new(0, g.edge + side * 2, -along)
		local r = workspace:Raycast(from, cf.UpVector * (-side * 4), params)
		copy:Destroy()
		return r and cf:PointToObjectSpace(r.Position).Y, true
	end

	-- the stab's release, stepped as the client steps it
	local function stab(name: string, sweep, eye: CFrame): { RaycastResult }
		local cfg = P.forWeapon(name).Actions.Stab
		local r0, r1 = cfg.windup, cfg.windup + cfg.release
		local n = math.ceil((r1 - r0) * P.SubstepHz)
		local out = {}
		sweep:reset()
		for i = 0, n do
			sweep:step(eye * M.poseAt("Stab", r0 + (r1 - r0 - 1e-6) * i / n, name), out)
		end
		return out
	end

	-- swords and the messer: the arm beside the cutting edge (+Up); the axe:
	-- beside its haft (-Up)
	local SIDE = { Longsword = 1, Greatsword = 1, Battleaxe = -1, Messer = 1 }
	local ALONG = { Longsword = 0.75, Greatsword = 0.75, Battleaxe = 0.25, Messer = 0.75 } -- of the way base to tip

	test("a real stab registers on an arm at the edge of the drawn blade, for every weapon", function()
		W.refresh()
		for _, name in P.WeaponOrder do
			expect.truthy(SIDE[name] and ALONG[name], name .. " has a row in SIDE and ALONG")
			local g = W.geometry(name)
			expect.truthy(g.span ~= nil, name .. " has an outline")
			local eye = HIGH
			local cfg = P.forWeapon(name).Actions.Stab
			local endCf = eye * M.poseAt("Stab", cfg.windup + cfg.release - 1e-6, name)
			local side = SIDE[name]
			local along = g.base + (g.tip - g.base) * ALONG[name]
			local drawn, own = drawnAt(name, endCf, along, side)
			expect.truthy(drawn ~= nil, name .. " drawn blade measured")
			if not own then
				note(name .. ": its model is not installed, its side is its Config outline's")
			end
			-- the arm's face 0.02 inside the drawn blade's side
			local face = drawn - side * 0.02
			local a = arm(endCf * CFrame.new(0, face + side * 0.5, -along), Vector3.new(2, 1, 1))
			local params = paramsFor(a)
			local new = S.new(params, g.base, g.tip, P.BladeSamples, g.edge, g.span, g.tipSpan)
			local old = S.new(params, g.base, g.tip, P.BladeSamples, g.edge)
			local newHit, oldHit = hits(stab(name, new, eye), a), hits(stab(name, old, eye), a)
			note(string.format("%s: drawn side %.3f from the axis at %.2f along; arm face %.3f from the edge line: before %s, after %s",
				name, drawn, along, math.abs(face - g.edge), if oldHit then "hit" else "miss", if newHit then "hit" else "miss"))
			expect.truthy(newHit, name .. " stab hits the arm the drawn blade touches")
			a:Destroy()
		end
	end)

	-- The furthest an arm's face can stand from the edge line, either side, and
	-- still be hit by a real stab. A stab's path is not quite straight, so the
	-- edge line alone already reaches some way to one side (before); the
	-- outline should add about the drawn blade's own width to that, no more.
	test("a real stab's reach to the side grows by the drawn blade's width (at most 0.1 more)", function()
		for _, name in P.WeaponOrder do
			local g = W.geometry(name)
			local eye = HIGH
			local cfg = P.forWeapon(name).Actions.Stab
			local endCf = eye * M.poseAt("Stab", cfg.windup + cfg.release - 1e-6, name)
			expect.truthy(ALONG[name], name .. " has a row in ALONG")
			local along = g.base + (g.tip - g.base) * ALONG[name]
			for _, side in { 1, -1 } do
				local drawn, own = drawnAt(name, endCf, along, side)
				expect.truthy(drawn ~= nil, name .. " drawn blade measured")
				if not own then
					note(name .. ": its model is not installed, its side is its Config outline's")
				end
				local function furthest(withOutline: boolean): number
					local lo, hi = 0, 1.5 -- gap from the edge line
					for _ = 1, 14 do
						local mid = (lo + hi) / 2
						local a = arm(endCf * CFrame.new(0, g.edge + side * (mid + 0.5), -along), Vector3.new(2, 1, 1))
						local sw = if withOutline
							then S.new(paramsFor(a), g.base, g.tip, P.BladeSamples, g.edge, g.span, g.tipSpan)
							else S.new(paramsFor(a), g.base, g.tip, P.BladeSamples, g.edge)
						local hit = hits(stab(name, sw, eye), a)
						a:Destroy()
						if hit then
							lo = mid
						else
							hi = mid
						end
					end
					return lo
				end
				local before, after = furthest(false), furthest(true)
				local drawnGap = math.max(0, side * (drawn - g.edge))
				local what = string.format("%s %s", name, if side > 0 then "+Up" else "-Up")
				note(string.format("%s, %.2f along: drawn blade %.3f from the edge line; a stab hits an arm up to %.3f away before, %.3f after",
					what, along, drawnGap, before, after))
				expect.truthy(after >= drawnGap - 0.03, what .. " reaches the drawn blade")
				expect.truthy(after >= before, what .. " never less than before")
				expect.truthy(after <= before + drawnGap + 0.1, what .. " not much past the drawn blade's path")
			end
		end
	end)

	folder:Destroy()
	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests

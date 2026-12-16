--!nonstrict
-- Tests for StarterPlayerScripts.BladesHud (the fight HUD).
-- Runs in Edit mode; requires a fresh clone of BladesHud so an edited module
-- is always the one tested:
--   local T = require(game.ServerStorage.BladesTests.BladesHud:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- Builds the HUD under a temporary ScreenGui in StarterGui (_HudTest), inside
-- fixed-size frames that stand in for viewports from a phone in landscape to
-- 4K, and reads AbsolutePosition / AbsoluteSize: nothing off screen, nothing
-- overlapping, text that fits. Then drives every state and event through
-- update(state, dt) and checks the properties that should change. Removes
-- everything it made. How it looks and feels needs a playtest.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local m = StarterPlayer:WaitForChild("StarterPlayerScripts"):FindFirstChild("BladesHud")
	assert(m and m:IsA("ModuleScript"), "missing StarterPlayerScripts.BladesHud")
	local holder = Instance.new("Folder")
	holder.Name = "_HudTestModule"
	m:Clone().Parent = holder
	local ok, mod = pcall(require, holder.BladesHud)
	holder:Destroy()
	if not ok then
		error(mod, 0)
	end
	return mod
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
local function sameColour(a: Color3, b: Color3, tol: number?): boolean
	tol = tol or 0.02
	return math.abs(a.R - b.R) <= tol and math.abs(a.G - b.G) <= tol and math.abs(a.B - b.B) <= tol
end
function expect.colour(a, b, what)
	if not sameColour(a, b) then
		error(string.format("%sexpected colour %s, got %s", what and (what .. ": ") or "", tostring(b), tostring(a)), 2)
	end
end

-- WCAG contrast ratio of two colours
local function luminance(c: Color3): number
	local function ch(x)
		return if x <= 0.03928 then x / 12.92 else ((x + 0.055) / 1.055) ^ 2.4
	end
	return 0.2126 * ch(c.R) + 0.7152 * ch(c.G) + 0.0722 * ch(c.B)
end
local function contrast(a: Color3, b: Color3): number
	local la, lb = luminance(a), luminance(b)
	return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05)
end

local function rect(o: GuiObject)
	local p, s = o.AbsolutePosition, o.AbsoluteSize
	return { x0 = p.X, y0 = p.Y, x1 = p.X + s.X, y1 = p.Y + s.Y, name = o.Name }
end
-- the words of a centred label, not its box
local function textRect(o: TextLabel)
	local p, s, b = o.AbsolutePosition, o.AbsoluteSize, o.TextBounds
	local cx = p.X + s.X / 2
	return { x0 = cx - b.X / 2, y0 = p.Y, x1 = cx + b.X / 2, y1 = p.Y + s.Y, name = o.Name }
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
	return a.x0 < b.x1 and b.x0 < a.x1 and a.y0 < b.y1 and b.y0 < a.y1
end
local function inside(a, area): boolean
	return a.x0 >= area.x0 - 0.5 and a.y0 >= area.y0 - 0.5 and a.x1 <= area.x1 + 0.5 and a.y1 <= area.y1 + 0.5
end
local function rs(r)
	return string.format("%s[%d,%d..%d,%d]", r.name, r.x0, r.y0, r.x1, r.y1)
end

local BASE = {
	alive = true,
	health = 100,
	maxHealth = 100,
	stamina = 100,
	staminaMax = 100,
	regenIn = 0,
	regenDelay = 1.3,
	disarmedLeft = 0,
	disarmTime = 1.5,
	parryReady = true,
	directional = true,
	guard = "ParryLeft",
	strike = "Right",
	riposteLeft = 0,
	riposteWindow = 0.6,
	weapon = "Greatsword",
}
-- a battle in progress, as BladesClient hands it over (the widest scores)
local BATTLE = {
	running = true,
	teams = { "Red", "Blue" },
	colors = { Red = Color3.fromRGB(205, 62, 55), Blue = Color3.fromRGB(58, 112, 214) },
	scores = { Red = 188, Blue = 999 },
	team = "Blue",
}

local function state(over)
	local s = table.clone(BASE)
	for k, v in over or {} do
		s[k] = v
	end
	return s
end

local function combosFromConfig()
	local list = {}
	local ok, Config = pcall(function()
		return require(ReplicatedStorage.Blades.Config:Clone())
	end)
	if ok and Config.Combos then
		for _, def in Config.Combos.List do
			table.insert(list, { name = def.name, sequence = def.sequence })
		end
	end
	return list
end

function Tests.run()
	local H = load()
	local C = H.Colours
	local lines, passed, failed = {}, 0, 0
	local notes = {}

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

	local screen = Instance.new("ScreenGui")
	screen.Name = "_HudTest"
	screen.IgnoreGuiInset = true
	screen.Parent = StarterGui
	local combos = combosFromConfig()

	-- A viewport: a frame of the given size, with a safe area inset by
	-- `insets` (left, top, right, bottom) as a phone's notch and top bar do.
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

	-- Pure helpers ----------------------------------------------------------------

	test("scale follows the viewport within limits", function()
		expect.near(H.scaleFor(Vector2.new(1920, 1080)), 1, "1080p")
		expect.near(H.scaleFor(Vector2.new(3840, 2160)), 2, "4K")
		expect.near(H.scaleFor(Vector2.new(844, 390)), H.MinScale, "phone floors at MinScale")
		expect.near(H.scaleFor(Vector2.new(1280, 720)), H.MinScale, "720p floors at MinScale")
		expect.near(H.scaleFor(Vector2.new(20000, 10000)), H.MaxScale, "ceiling")
		expect.near(H.scaleFor(Vector2.new(1200, 1080)), 0.8, "narrow screen goes by width")
	end)

	test("chevron arms trail behind the tip, symmetric about the direction", function()
		for _, d in { Vector2.new(1, 0), Vector2.new(-1, 0), Vector2.new(0, 1), Vector2.new(0, -1) } do
			local arms = H.chevronArms(d, 13, 6)
			expect.eq(#arms, 2, "two arms")
			for _, a in arms do
				local along = a.pos:Dot(d)
				expect.truthy(along < 13 and along > 7, `arm sits behind the tip along {d}`)
			end
			local p = Vector2.new(-d.Y, d.X)
			expect.near(arms[1].pos:Dot(p), -arms[2].pos:Dot(p), `mirror across {d}`, 1e-6)
		end
	end)

	test("hurt edge weight leans to the attacker's side", function()
		expect.near(H.edgeWeight(0, 0), 1, "attacker ahead: top edge full")
		expect.near(H.edgeWeight(0, math.pi), 0.25, "attacker ahead: bottom edge least")
		expect.near(H.edgeWeight(math.pi / 2, math.pi / 2), 1, "attacker right: right edge full")
		expect.truthy(H.edgeWeight(math.pi / 2, -math.pi / 2) < H.edgeWeight(math.pi / 2, math.pi / 2), "left < right")
		expect.near(H.edgeWeight(nil, 0), H.edgeWeight(nil, math.pi), "unknown direction: even")
	end)

	test("guard sides and strike travel cover the game's names", function()
		for _, g in { "ParryLeft", "ParryRight", "ParryHigh", "ParryLow" } do
			expect.truthy(H.SideOf[g], g)
		end
		-- a strike travels the way the mouse moved, the same way as the guard it picks
		expect.eq(H.Travel.Right.X, -1, "Right strike cuts to the left")
		expect.eq(H.Travel.Left.X, 1, "Left strike cuts to the right")
		expect.eq(H.Travel.Overhead.Y, 1, "Overhead cuts down")
		expect.eq(H.Travel.Under.Y, -1, "Under cuts up")
	end)

	test("combo sequences read short", function()
		expect.eq(H.sequenceText({ "Stab", "Right", "Left", "Overhead" }), "Stab > Right > Left > Over")
		expect.eq(H.sequenceText({ "Under", "Mystery" }), "Under > Mystery", "unknown names pass through")
	end)

	test("the weapon carried is named over the bars, and only while alive", function()
		expect.eq(H.weaponText("Battleaxe"), "Battleaxe", "a name")
		expect.eq(H.weaponText(nil), "", "none")
		expect.eq(H.weaponText(42 :: any), "", "not a name")
		local root, safe = viewport(Vector2.new(1920, 1080))
		local hud = H.new({ full = root, safe = safe })
		local ok, err = pcall(function()
			local wl = hud.weaponLabel
			hud:update(state({ weapon = "Battleaxe" }), 0.016)
			expect.truthy(wl.Visible, "shown")
			expect.eq(wl.Text, "Battleaxe", "text")
			expect.truthy(wl:IsDescendantOf(hud.vitals), "with the bars")
			hud:update(state({ weapon = "Longsword" }), 0.016)
			expect.eq(wl.Text, "Longsword", "follows a change of weapon")
			hud:update(state({ weapon = "Longsword", alive = false, health = 0 }), 0.016)
			expect.truthy(not wl.Visible, "hidden when dead")
			hud:update(state({ weapon = false }), 0.016) -- (nil would keep BASE's)
			expect.truthy(not wl.Visible, "hidden with no weapon")
		end)
		hud:destroy()
		root:Destroy()
		if not ok then
			error(err, 0)
		end
	end)

	test("palette contrast on the iron backing", function()
		local iron = C.iron
		local checks = {
			{ "parchment", 7 },
			{ "parchmentDim", 7 },
			{ "brass", 4.5 },
			{ "danger", 3 },
			{ "ash", 3 },
			{ "chip", 7 },
		}
		for _, c in checks do
			local ratio = contrast(C[c[1]], iron)
			table.insert(notes, string.format("contrast %s/iron %.1f", c[1], ratio))
			expect.truthy(ratio >= c[2], string.format("%s on iron %.2f >= %g", c[1], ratio, c[2]))
		end
		-- the chip must stand out from the health fill it trails
		expect.truthy(contrast(C.chip, C.health) >= 3, "chip against health fill")
		-- danger red against the brass it replaces on the stamina bar
		expect.truthy(not sameColour(C.danger, C.brass, 0.1), "danger differs from brass")
	end)

	-- Layout at many sizes ----------------------------------------------------------

	local SIZES = {
		{ "phone 844x390", Vector2.new(844, 390), { 47, 36, 47, 21 } },
		{ "phone 667x375", Vector2.new(667, 375), { 0, 36, 0, 0 } },
		{ "720p", Vector2.new(1280, 720), { 0, 36, 0, 0 } },
		{ "1080p", Vector2.new(1920, 1080), { 0, 36, 0, 0 } },
		{ "ultrawide", Vector2.new(2560, 1080), { 0, 36, 0, 0 } },
		{ "4K", Vector2.new(3840, 2160), { 0, 36, 0, 0 } },
	}
	for _, mode in { "KeyboardAndMouse", "Touch" } do
		for _, sz in SIZES do
			test(`layout {sz[1]} {mode}: on screen, apart, readable`, function()
				local root, safe = viewport(sz[2], sz[3])
				local hud = H.new({ full = root, safe = safe })
				local ok, err = pcall(function()
					hud:setCombos(combos)
					hud:setInputMode(mode)
					-- everything that can be on screen at once
					hud:killed(80, "Training Dummy")
					hud:finisher("Executioner")
					hud:hurt(0, 30, 100)
					hud:notice("hit rejected: too far")
					hud:setBattle(BATTLE)
					hud:update(state({ disarmedLeft = 1.2, health = 40, stamina = 0 }), 0.05)
					task.wait()
					task.wait()
					hud:update(state({ disarmedLeft = 1.2, health = 40, stamina = 0 }), 0.01) -- rules follow TextBounds
					task.wait()
					local full = rect(root)
					local area = rect(safe)
					local s = hud.scale
					local compass = union({
						rect(hud.compass),
						textRect(hud.callout),
						textRect(hud.banner),
						rect(hud.damage),
						rect(hud.hurtPointer),
						rect(hud.rules[1]),
						rect(hud.rules[2]),
						rect(hud.bannerRules[1]),
						rect(hud.bannerRules[2]),
					})
					local vitals = union({ rect(hud.vitals), rect(hud.status), rect(hud.noticeLabel), rect(hud.weaponLabel) })
					-- the weapon's name (right-aligned) clear of the words above the bars
					local wl = hud.weaponLabel
					expect.truthy(wl.Visible and wl.Text == "Greatsword", "weapon named")
					local wr = rect(wl)
					local words = { x0 = wr.x1 - wl.TextBounds.X, y0 = wr.y0, x1 = wr.x1, y1 = wr.y1, name = "WeaponText" }
					for _, o in { hud.status, hud.noticeLabel } do
						if o.Visible and o.Text ~= "" then
							expect.falsy(overlaps(words, textRect(o)), "weapon name vs " .. o.Name .. " " .. rs(words) .. " " .. rs(textRect(o)))
						end
					end
					local help, hint = rect(hud.help), rect(hud.helpHint)
					expect.truthy(inside(compass, full), "compass cluster on screen " .. rs(compass))
					expect.truthy(inside(vitals, area), "vitals in the safe area " .. rs(vitals) .. " in " .. rs(area))
					expect.truthy(inside(help, area), "controls panel in the safe area " .. rs(help) .. " in " .. rs(area))
					expect.truthy(inside(hint, area), "hint in the safe area " .. rs(hint))
					expect.falsy(overlaps(compass, vitals), "compass vs vitals " .. rs(compass) .. " " .. rs(vitals))
					if mode ~= "Touch" then
						-- (on touch the panel is a sheet opened by a tap, over the view)
						expect.falsy(overlaps(compass, help), "compass vs panel " .. rs(compass) .. " " .. rs(help))
					end
					expect.falsy(overlaps(compass, hint), "compass vs hint " .. rs(compass) .. " " .. rs(hint))
					expect.falsy(overlaps(vitals, help), "vitals vs panel " .. rs(vitals) .. " " .. rs(help))
					expect.falsy(overlaps(vitals, hint), "vitals vs hint " .. rs(vitals) .. " " .. rs(hint))
					-- the battle scoreboard: top centre (touch: top left, under the
					-- menu button), clear of everything
					expect.truthy(hud.battleBoard.Visible, "scoreboard shown")
					local board = rect(hud.battleBoard)
					expect.truthy(inside(board, area), "scoreboard in the safe area " .. rs(board) .. " in " .. rs(area))
					if mode == "Touch" then
						expect.truthy(board.x1 < (area.x0 + area.x1) / 2, "scoreboard on the left " .. rs(board))
						local button = { x0 = area.x0, y0 = area.y0, x1 = area.x0 + (16 + 96) * s, y1 = area.y0 + (16 + 26) * s + 1, name = "MenuButton" }
						expect.falsy(overlaps(board, button), "scoreboard under the menu button " .. rs(board))
					else
						expect.truthy(math.abs((board.x0 + board.x1) / 2 - (area.x0 + area.x1) / 2) <= 1, "scoreboard centred " .. rs(board))
					end
					expect.truthy(board.y1 < (area.y0 + area.y1) / 2, "scoreboard at the top " .. rs(board))
					for _, other in { compass, vitals, help, hint } do
						expect.falsy(overlaps(board, other), "scoreboard vs " .. rs(other) .. " " .. rs(board))
					end
					for _, side in hud.battleSides do
						local n, y, sc = textRect(side.name), rect(side.you), rect(side.score)
						expect.falsy(overlaps(rect(side.name), sc) or overlaps(y, sc) or overlaps(rect(side.name), y), "scoreboard " .. side.frame.Name .. " words apart")
						expect.truthy(n.x1 - n.x0 > 0, "team named")
					end
					expect.truthy(14 * s >= 10, "scoreboard text >= 10 px")
					if mode == "Touch" then
						-- thumbstick (bottom-left) and jump button (bottom-right) zones
						local h, w = sz[2].Y, sz[2].X
						local stick = { x0 = 0, y0 = h * 0.55, x1 = w * 0.4, y1 = h, name = "thumbstick" }
						local jump = { x0 = w - 200, y0 = h - 200, x1 = w, y1 = h, name = "jump" }
						-- (the panel opens over them only when tapped open)
						for _, r in { vitals, hint, board } do
							expect.falsy(overlaps(r, stick), rs(r) .. " under the thumbstick")
							expect.falsy(overlaps(r, jump), rs(r) .. " under the jump button")
						end
					end
					-- the kill and finisher rules sit just outside their words
					for _, pair in { { hud.callout, hud.rules }, { hud.banner, hud.bannerRules } } do
						local words, left, right = textRect(pair[1]), rect(pair[2][1]), rect(pair[2][2])
						local gapL, gapR = words.x0 - left.x1, right.x0 - words.x1
						expect.truthy(gapL >= 0 and gapL <= 20 * s, `{pair[1].Name} left rule gap {gapL}`)
						expect.truthy(gapR >= 0 and gapR <= 20 * s, `{pair[1].Name} right rule gap {gapR}`)
					end
					-- sizes that stay readable
					expect.truthy(hud.healthBack.AbsoluteSize.Y >= 11, "health bar tall enough")
					expect.truthy(hud.staminaBack.AbsoluteSize.Y >= 6, "stamina bar tall enough")
					expect.truthy(hud.dot.AbsoluteSize.X >= 3, "dot visible")
					expect.truthy(14 * s >= 10, "smallest text >= 10 px")
					-- every text fits its box
					for _, d in root:GetDescendants() do
						if (d:IsA("TextLabel") or d:IsA("TextButton")) and d.Text ~= "" and d.Visible then
							expect.truthy(d.TextFits, `{d:GetFullName()} text fits ("{d.Text}" in {d.AbsoluteSize})`)
						end
					end
					table.insert(
						notes,
						string.format(
							"%s %s scale %.2f: crosshair %s vitals %s panel %s",
							sz[1],
							mode,
							s,
							rs(compass),
							rs(vitals),
							rs(help)
						)
					)
				end)
				hud:destroy()
				root:Destroy()
				if not ok then
					error(err, 0)
				end
			end)
		end
	end

	-- States and events ----------------------------------------------------------------

	local root, safe = viewport(Vector2.new(1920, 1080))
	local hud = H.new({ full = root, safe = safe })
	hud:setCombos(combos)
	local function step(over, dt)
		hud:update(state(over), dt or 0.016)
	end
	local function bar(side)
		return hud.brackets[side].parts.Bar
	end

	test("full stamina: brass, no delay strip", function()
		step({ stamina = 100 })
		expect.near(hud.staminaFill.Size.X.Scale, 1, "full")
		expect.colour(hud.staminaFill.BackgroundColor3, C.brass, "brass")
		expect.falsy(hud.delayFill.Visible, "no delay strip")
	end)

	test("regen delay: dim fill, strip runs down", function()
		step({ stamina = 50, regenIn = 0.65 })
		expect.near(hud.staminaFill.Size.X.Scale, 0.5, "half")
		expect.colour(hud.staminaFill.BackgroundColor3, C.brassDim, "dim while waiting")
		expect.truthy(hud.delayFill.Visible, "strip shown")
		expect.near(hud.delayFill.Size.X.Scale, 0.5, "half the delay left")
		step({ stamina = 55, regenIn = 0 })
		expect.colour(hud.staminaFill.BackgroundColor3, C.brass, "refilling: brass")
		expect.falsy(hud.delayFill.Visible, "strip gone")
	end)

	test("low and empty stamina", function()
		step({ stamina = 10, regenIn = 0 })
		expect.colour(hud.staminaFill.BackgroundColor3, C.danger, "low: danger")
		expect.colour(hud.staminaTrim.Color, C.danger, "low: trim")
		step({ stamina = 0, regenIn = 1 })
		expect.falsy(hud.staminaFill.Visible, "empty")
	end)

	test("disarmed: ash bar, cross on the crosshair, countdown", function()
		step({ stamina = 0, disarmedLeft = 1.0 })
		expect.colour(hud.staminaFill.BackgroundColor3, C.ash, "ash")
		expect.truthy(hud.status.Visible, "status shown")
		expect.eq(hud.status.Text, "DISARMED  1.0", "countdown")
		expect.truthy(hud.disarmX[1].Visible and hud.disarmX[2].Visible, "cross")
		expect.falsy(hud.dot.Visible, "dot hidden under the cross")
		expect.colour(hud.delayFill.BackgroundColor3, C.danger, "strip red")
		expect.near(hud.delayFill.Size.X.Scale, 1 / 1.5, "strip = disarm left", 1e-3)
		for side in hud.brackets do
			expect.colour(bar(side).BackgroundColor3, C.ash, side .. " ash")
		end
		expect.falsy(hud.chevron[1].Visible, "no strike chevron")
		step({ disarmedLeft = 0 })
		expect.falsy(hud.status.Visible, "status gone")
		expect.truthy(hud.dot.Visible, "dot back")
	end)

	test("each guard lights when the mouse picks it", function()
		for _, g in { "ParryLeft", "ParryRight", "ParryHigh", "ParryLow" } do
			step({ guard = g })
			for side in hud.brackets do
				local b = bar(side)
				if side == H.SideOf[g] then
					expect.near(b.BackgroundTransparency, 0.05, g .. " lit")
					expect.colour(b.BackgroundColor3, C.parchment, g .. " parchment")
					expect.eq(math.max(b.Size.X.Offset, b.Size.Y.Offset), 17, g .. " longer")
				else
					expect.near(b.BackgroundTransparency, 0.8, `{side} dim while {g}`)
				end
			end
		end
	end)

	test("parry not available: red dot and red selected guard", function()
		step({ parryReady = false, guard = "ParryHigh" })
		expect.colour(hud.dot.BackgroundColor3, C.danger, "dot")
		expect.colour(bar("High").BackgroundColor3, C.danger, "selected guard")
		expect.colour(bar("Low").BackgroundColor3, C.danger, "others tinted")
		step({ parryReady = true, guard = "ParryHigh" })
		expect.colour(hud.dot.BackgroundColor3, C.parchment, "dot back")
	end)

	test("held guard: thick and solid; bright while the block window is open", function()
		step({ heldGuard = "ParryRight", blocking = true, parryReady = false, guard = "ParryLeft" })
		local b = bar("Right")
		expect.near(b.BackgroundTransparency, 0, "solid")
		expect.eq(b.Size.X.Offset, 4, "thick")
		expect.eq(b.Size.Y.Offset, 22, "long")
		expect.colour(b.BackgroundColor3, C.parchment, "block window: parchment")
		expect.near(bar("Left").BackgroundTransparency, 0.8, "the mouse's pick is not shown while holding")
		step({ heldGuard = "ParryRight", blocking = false, parryReady = false })
		expect.colour(bar("Right").BackgroundColor3, C.brass, "recovery: brass, never red")
	end)

	test("strike chevron points the way the blade travels", function()
		step({ strike = "Right" })
		expect.truthy(hud.chevron[1].Visible, "shown")
		expect.near(hud.chevron[1].BackgroundTransparency, 0.55, "faint while idle")
		for _, c in hud.chevron do
			expect.truthy(c.Position.X.Offset < 0, "Right strike: points left")
		end
		step({ attack = "Overhead", strike = "Right" })
		expect.near(hud.chevron[1].BackgroundTransparency, 0, "solid during own attack")
		for _, c in hud.chevron do
			expect.truthy(c.Position.Y.Offset > 0, "Overhead: points down")
		end
		step({ attack = "Stab" })
		expect.falsy(hud.chevron[1].Visible, "a stab has no side")
		step({ heldGuard = "ParryLow" })
		expect.falsy(hud.chevron[1].Visible, "hidden while guarding")
	end)

	test("riposte window ring closes with the window", function()
		step({ riposteLeft = 0.3 })
		expect.truthy(hud.riposteRing.Visible, "shown")
		expect.eq(hud.riposteRing.Size.X.Offset, 24, "half closed")
		step({ riposteLeft = 0.3, attack = "Left" })
		expect.falsy(hud.riposteRing.Visible, "gone once the riposte is thrown")
		step({})
		expect.falsy(hud.riposteRing.Visible, "gone when the window ends")
	end)

	test("health chip lingers, then drains to the new health", function()
		step({ health = 100 })
		step({ health = 60 })
		expect.near(hud.healthFill.Size.X.Scale, 0.6, "fill drops at once")
		expect.truthy(hud.chip.Visible, "chip shown")
		expect.near(hud.chip.Size.X.Scale, 1, "chip holds the old health")
		step({ health = 60 }, 0.3)
		expect.near(hud.chip.Size.X.Scale, 1, "still holding")
		for _ = 1, 10 do
			step({ health = 60 }, 0.1)
		end
		expect.near(hud.chip.Size.X.Scale, 0.6, "drained", 1e-3)
		expect.falsy(hud.chip.Visible, "chip gone")
		expect.eq(hud.healthText.Text, "60", "number")
		step({ health = 100 })
		expect.near(hud.chip.Size.X.Scale, 1, "healing moves the chip with it")
	end)

	test("low health: red trim and number, faint edge beat", function()
		step({ health = 25 })
		expect.colour(hud.healthTrim.Color, C.danger, "trim")
		expect.colour(hud.healthText.TextColor3, C.danger, "number")
		local edge = hud.edges.EdgeTop.frame
		expect.truthy(edge.Visible, "edge beat")
		expect.truthy(edge.BackgroundTransparency > 0.8, "faint")
		step({ health = 100 })
		for _ = 1, 3 do
			step({ health = 100 }, 0.5)
		end
		expect.falsy(edge.Visible, "gone when healed")
	end)

	test("hurt from the right: right edge strongest, pointer on the right, then gone", function()
		hud:hurt(math.pi / 2, 30, 100)
		step({}, 0.05)
		local e = hud.edges
		expect.truthy(e.EdgeRight.frame.Visible, "right edge")
		expect.truthy(
			e.EdgeRight.frame.BackgroundTransparency < e.EdgeLeft.frame.BackgroundTransparency,
			"right stronger than left"
		)
		expect.truthy(hud.hurtPointer.Visible, "pointer")
		expect.truthy(hud.hurtPointer.Position.X.Offset > 50, "pointer on the right")
		expect.near(hud.hurtPointer.Rotation, 90, "pointer tangent")
		for _ = 1, 10 do
			step({}, 0.1)
		end
		expect.falsy(e.EdgeRight.frame.Visible, "edge gone within a second")
		expect.falsy(hud.hurtPointer.Visible, "pointer gone within a second")
		hud:hurt(nil, nil, nil) -- direction unknown: no pointer, no error
		step({}, 0.05)
		expect.falsy(hud.hurtPointer.Visible, "no pointer without a direction")
		expect.truthy(e.EdgeTop.frame.Visible and e.EdgeBottom.frame.Visible, "even flash")
		for _ = 1, 10 do
			step({}, 0.1)
		end
	end)

	test("blocked: brass callout, guard flash, ring opens", function()
		hud:blocked("ParryLeft")
		step({ guard = "ParryRight" }, 0.03)
		expect.truthy(hud.callout.Visible, "callout")
		expect.eq(hud.callout.Text, "BLOCKED")
		expect.colour(hud.callout.TextColor3, C.brass, "brass")
		expect.truthy(hud.ring.Visible, "ring")
		local s0 = hud.ring.Size.X.Offset
		expect.near(bar("Left").BackgroundTransparency, 0, "blocked side flashes solid")
		step({ guard = "ParryRight" }, 0.1)
		expect.truthy(hud.ring.Size.X.Offset > s0, "ring opens outward")
		for _ = 1, 10 do
			step({ guard = "ParryRight" }, 0.1)
		end
		expect.falsy(hud.callout.Visible, "callout gone within a second")
		expect.falsy(hud.ring.Visible, "ring gone")
		expect.near(bar("Left").BackgroundTransparency, 0.8, "flash over")
		hud:blocked(nil, true)
		step({}, 0.03)
		expect.eq(hud.callout.Text, "CHAMBER", "chamber")
	end)

	test("parried: danger callout, ring closes, crosshair jolts", function()
		hud:parried(false)
		step({}, 0.03)
		expect.eq(hud.callout.Text, "PARRIED")
		expect.colour(hud.callout.TextColor3, C.danger, "danger")
		local p = hud.compass.Position
		expect.truthy(math.abs(p.X.Offset) + math.abs(p.Y.Offset) >= 1, "jolt")
		local s0 = hud.ring.Size.X.Offset
		step({}, 0.1)
		expect.truthy(hud.ring.Size.X.Offset < s0, "ring closes inward")
		for _ = 1, 15 do
			step({}, 0.1)
		end
		p = hud.compass.Position
		expect.truthy(math.abs(p.X.Offset) + math.abs(p.Y.Offset) < 0.05, "settles back to centre")
		hud:parried(true)
		step({}, 0.03)
		expect.eq(hud.callout.Text, "CHAMBERED")
	end)

	test("wrong guard: the open sides flash red, the held one ash", function()
		hud:wrongGuard({ "ParryLeft", "ParryRight" }, "ParryHigh")
		step({ guard = "ParryLow" }, 0.05)
		expect.colour(bar("Left").BackgroundColor3, C.danger, "left open")
		expect.colour(bar("Right").BackgroundColor3, C.danger, "right open")
		expect.colour(bar("High").BackgroundColor3, C.ash, "held guard")
		expect.eq(hud.callout.Text, "WRONG GUARD")
		for _ = 1, 10 do
			step({ guard = "ParryLow" }, 0.1)
		end
		expect.colour(bar("Left").BackgroundColor3, C.parchment, "flash over")
		hud:wrongGuard(nil, nil) -- nothing known: still a callout, no error
		step({}, 0.05)
		expect.eq(hud.callout.Text, "WRONG GUARD")
	end)

	test("flinched: callout and a brief edge pulse", function()
		hud:flinched()
		step({}, 0.03)
		expect.eq(hud.callout.Text, "FLINCHED")
		expect.truthy(hud.edges.EdgeLeft.frame.Visible, "pulse")
		for _ = 1, 10 do
			step({}, 0.1)
		end
		expect.falsy(hud.edges.EdgeLeft.frame.Visible, "gone")
	end)

	test("hit and kill confirmation", function()
		hud:hitConfirmed(34, "Dummy")
		step({}, 0.03)
		expect.truthy(hud.hitTicks[1].frame.Visible, "hit marker")
		expect.colour(hud.hitTicks[1].frame.BackgroundColor3, C.parchment, "parchment")
		expect.truthy(hud.damage.Visible, "damage number")
		expect.eq(hud.damage.Text, "-34")
		for _ = 1, 10 do
			step({}, 0.1)
		end
		expect.falsy(hud.hitTicks[1].frame.Visible, "marker gone")
		expect.falsy(hud.damage.Visible, "number gone")
		hud:killed(80, "Dummy")
		step({}, 0.03)
		expect.colour(hud.hitTicks[1].frame.BackgroundColor3, C.danger, "kill marker red")
		expect.eq(hud.callout.Text, "SLAIN  DUMMY")
		expect.truthy(hud.rules[1].Visible and hud.rules[2].Visible, "rules either side")
		expect.truthy(hud.rules[1].Position.X.Offset < -hud.callout.TextBounds.X / 2, "left rule clear of the text")
		for _ = 1, 15 do
			step({}, 0.1)
		end
		expect.falsy(hud.callout.Visible, "callout gone")
		expect.falsy(hud.rules[1].Visible, "rules gone")
		hud:killed(nil, nil)
		step({}, 0.03)
		expect.eq(hud.callout.Text, "SLAIN", "no name")
	end)

	test("disarmed events", function()
		hud:disarmed()
		step({}, 0.03)
		expect.eq(hud.callout.Text, "DISARMED")
		expect.colour(hud.callout.TextColor3, C.danger, "danger")
		hud:disarmedOther("Bot")
		step({}, 0.03)
		expect.eq(hud.callout.Text, "DISARMED  BOT")
		expect.colour(hud.callout.TextColor3, C.brass, "brass: good news")
	end)

	test("finishers: landed, taken, coming, and the opponent's", function()
		for _ = 1, 15 do
			step({}, 0.1)
		end
		expect.falsy(hud.banner.Visible, "no banner at rest")
		step({ attack = "Overhead", finisher = "Cleaver" })
		expect.truthy(hud.banner.Visible, "own finisher coming")
		expect.eq(hud.banner.Text, "CLEAVER")
		expect.colour(hud.banner.TextColor3, C.brass, "brass")
		expect.near(hud.banner.TextTransparency, 0.45, "faint: a hint, not a promise")
		expect.falsy(hud.bannerRules[1].Visible, "no rules for a hint")
		step({ attack = "Overhead", finisher = "Cleaver", threat = "Reaper" })
		expect.eq(hud.banner.Text, "REAPER", "the opponent's finisher wins")
		expect.colour(hud.banner.TextColor3, C.danger, "danger")
		hud:finisher("Cleaver")
		step({ threat = "Reaper" }, 0.03)
		expect.eq(hud.banner.Text, "CLEAVER", "a landed finisher wins")
		expect.colour(hud.banner.TextColor3, C.brass, "brass")
		expect.truthy(hud.banner.TextSize > 22, "punches in large")
		expect.truthy(hud.bannerRules[1].Visible, "rules")
		for _ = 1, 15 do
			step({}, 0.1)
		end
		expect.falsy(hud.banner.Visible, "gone")
		hud:finisherTaken("Executioner")
		step({}, 0.03)
		expect.eq(hud.banner.Text, "EXECUTIONER")
		expect.colour(hud.banner.TextColor3, C.danger, "danger")
		for _ = 1, 15 do
			step({}, 0.1)
		end
		step({ disarmedLeft = 1, finisher = "Cleaver" })
		expect.falsy(hud.banner.Visible, "no hint while disarmed")
		step({})
	end)

	test("notice passes", function()
		hud:notice("hit rejected: too far")
		step({}, 0.03)
		expect.truthy(hud.noticeLabel.Visible, "shown")
		for _ = 1, 30 do
			step({}, 0.1)
		end
		expect.falsy(hud.noticeLabel.Visible, "gone")
	end)

	test("battle scoreboard: shown while a battle runs, kills in team colours, our side marked", function()
		expect.falsy(hud.battleBoard.Visible, "hidden with no battle")
		hud:setBattle({ running = true, teams = { "Red", "Blue" }, colors = BATTLE.colors, scores = { Red = 3, Blue = 7.4 }, team = "Red" })
		expect.truthy(hud.battleBoard.Visible, "shown")
		local red, blue = hud.battleSides[1], hud.battleSides[2]
		expect.eq(red.name.Text, "RED", "left: the first team")
		expect.eq(blue.name.Text, "BLUE", "right: the second")
		expect.eq(red.score.Text, "3", "red's kills")
		expect.eq(blue.score.Text, "7", "blue's kills, whole")
		expect.colour(red.strip.BackgroundColor3, BATTLE.colors.Red, "red strip")
		expect.colour(blue.strip.BackgroundColor3, BATTLE.colors.Blue, "blue strip")
		expect.colour(red.name.TextColor3, BATTLE.colors.Red:Lerp(C.parchment, 0.25), "red name in its colour")
		expect.truthy(red.you.Visible and not blue.you.Visible, "our side says YOU")
		expect.colour(red.stroke.Color, C.brass, "our side trimmed in brass")
		expect.truthy(contrast(red.name.TextColor3, C.iron) >= 3 and contrast(blue.name.TextColor3, C.iron) >= 3, "team names read on iron")
		-- the score moves, we change sides, then watch
		hud:setBattle({ running = true, colors = BATTLE.colors, scores = { Red = 4, Blue = 8 }, team = "Blue" })
		expect.eq(red.score.Text, "4", "updated")
		expect.truthy(blue.you.Visible and not red.you.Visible, "now Blue")
		hud:setBattle({ running = true, colors = BATTLE.colors, scores = {} })
		expect.truthy(not red.you.Visible and not blue.you.Visible, "watching: nobody's YOU")
		expect.eq(red.score.Text, "0", "no score yet: 0")
		-- over: gone
		hud:setBattle({ running = false })
		expect.falsy(hud.battleBoard.Visible, "running false hides it")
		hud:setBattle({ running = true, colors = BATTLE.colors, scores = {} })
		hud:setBattle(nil)
		expect.falsy(hud.battleBoard.Visible, "nil hides it")
		-- touch: the two sides stacked, both read from the left; back side by
		-- side, the right one mirrored, on a keyboard
		hud:setBattle(BATTLE)
		hud:setInputMode("Touch")
		task.wait()
		local r1, r2 = rect(red.frame), rect(blue.frame)
		expect.truthy(r2.y0 >= r1.y1 and math.abs(r1.x0 - r2.x0) < 1, "touch: stacked " .. rs(r1) .. " " .. rs(r2))
		expect.eq(blue.score.TextXAlignment, Enum.TextXAlignment.Right, "touch: the score at the right of both")
		expect.falsy(hud.battleVs.Visible, "no middle mark when stacked")
		hud:setInputMode("KeyboardAndMouse")
		task.wait()
		r1, r2 = rect(red.frame), rect(blue.frame)
		expect.truthy(r2.x0 >= r1.x1 and math.abs(r1.y0 - r2.y0) < 1, "keyboard: side by side " .. rs(r1) .. " " .. rs(r2))
		expect.truthy(rect(blue.score).x0 < rect(blue.name).x0, "the right side mirrored: its score by the middle")
		expect.truthy(hud.battleVs.Visible, "middle mark")
		hud:setBattle(nil)
	end)

	test("controls panel fades away and comes back on the key", function()
		local h2 = H.new({ full = root, safe = safe })
		h2:update(state(), 0.016)
		expect.truthy(h2.help.Visible, "shown at first")
		expect.falsy(h2.helpHint.Visible, "hint hidden while the panel is up")
		for _ = 1, 12 do
			h2:update(state(), 1)
		end
		expect.falsy(h2.help.Visible, "faded after a while")
		expect.truthy(h2.helpHint.Visible, "hint shown")
		expect.eq(h2.helpHint.TextTransparency, 0, "hint solid")
		h2:toggleHelp()
		h2:update(state(), 0.5)
		expect.truthy(h2.help.Visible, "back on the key")
		expect.near(h2.help.BackgroundTransparency, 0.28, "panel at full strength", 1e-3)
		h2:toggleHelp()
		h2:update(state(), 0.5)
		expect.falsy(h2.help.Visible, "hidden again on the key")
		h2:destroy()
	end)

	test("controls show the device's keys and every combo", function()
		hud:setControls({ Attack = "R2", Stab = "R1", Parry = "L2", Feint = "B", Help = "View" })
		expect.eq(hud.helpRows[1].cap.Text, "R2", "strike")
		expect.eq(hud.helpRows[6].cap.Text, "R2 / R1", "morph uses both")
		expect.eq(hud.helpHint.Text, "View  Controls", "hint names the key")
		hud:setControls({ Attack = "LMB", Stab = "F / MMB", Parry = "RMB", Feint = "Q", Help = "H" })
		expect.eq(hud.helpRows[2].cap.Text, "F / MMB", "stab")
		expect.eq(hud.helpRows[6].cap.Text, "LMB / F", "first key of each")
		for i, def in combos do
			local nameLabel = hud.help:FindFirstChild("ComboName" .. i)
			local seqLabel = hud.help:FindFirstChild("ComboSeq" .. i)
			expect.truthy(nameLabel and nameLabel.Text == def.name, "combo " .. def.name)
			expect.eq(seqLabel.Text, H.sequenceText(def.sequence), def.name .. " sequence")
		end
		expect.truthy(#combos >= 1, "the game lists combos")
		local before = hud.help.Size.Y.Offset
		hud:setCombos({})
		expect.truthy(hud.help.Size.Y.Offset < before, "panel shrinks without combos")
		expect.eq(hud.help:FindFirstChild("ComboTitle"), nil, "no combo rows")
		hud:setCombos(combos)
		expect.eq(hud.help.Size.Y.Offset, before, "and grows back")
	end)

	test("touch: bars at the top, panel top-right, opened only by a tap", function()
		hud:showHelp()
		hud:setInputMode("Touch")
		expect.falsy(hud:helpVisible(), "panel closes when touch takes over")
		hud:toggleHelp()
		expect.truthy(hud:helpVisible(), "tap opens it")
		expect.eq(hud.vitals.AnchorPoint, Vector2.new(0.5, 0), "vitals hang from the top")
		expect.eq(hud.help.AnchorPoint, Vector2.new(0.5, 0), "panel hangs under the bars")
		expect.eq(hud.helpHint.AnchorPoint, Vector2.new(1, 0), "hint top-right")
		expect.eq(hud.helpHint.Text, "Controls", "a button to tap")
		hud:setInputMode("KeyboardAndMouse")
		expect.eq(hud.vitals.AnchorPoint, Vector2.new(0.5, 1), "back to the bottom")
	end)

	test("dead or not directional", function()
		step({ alive = false, health = 0 })
		expect.falsy(hud.compass.Visible, "no crosshair while dead")
		expect.falsy(hud.healthFill.Visible, "empty bar")
		expect.eq(hud.healthText.Text, "0")
		step({ directional = false })
		expect.truthy(hud.compass.Visible, "back")
		for side, b in hud.brackets do
			expect.falsy(b.frame.Visible, side .. " hidden without directional guards")
		end
		expect.truthy(hud.dot.Visible, "plain dot")
		step({})
	end)

	test("destroy removes everything", function()
		local r2, s2 = viewport(Vector2.new(800, 600))
		local h2 = H.new({ full = r2, safe = s2 })
		h2:destroy()
		expect.eq(#r2:GetChildren(), 1, "only the test's safe frame is left")
		expect.eq(#s2:GetChildren(), 0, "safe root emptied")
		r2:Destroy()
	end)

	hud:destroy()
	screen:Destroy()

	local report = table.concat(lines, "\n")
		.. "\n"
		.. table.concat(notes, "\n")
		.. string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests

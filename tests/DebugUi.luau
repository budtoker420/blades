--!nonstrict
-- Tests for the debug menu's widgets: StarterPlayerScripts.DebugUi. Runs in
-- Edit mode on a fresh clone of the module, building widgets in a Frame
-- that is never parented to the place:
--   local T = require(game.ServerStorage.BladesTests.DebugUi:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- The contract is DebugUi's header: the plug-in tabs (DebugTools,
-- DebugTune) are written against it. How the panel looks needs a playtest.

local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local m = StarterPlayer.StarterPlayerScripts:FindFirstChild("DebugUi")
	assert(m and m:IsA("ModuleScript"), "missing StarterPlayerScripts.DebugUi")
	return require(m:Clone())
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

function Tests.run()
	local ui = load()
	local passed, failed, lines = 0, 0, {}
	local root = Instance.new("Frame")
	root.Size = UDim2.fromOffset(ui.WIDTH, 0)
	Instance.new("UIListLayout").Parent = root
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

	test("theme keeps the panel's colours and has every named colour", function()
		local T = ui.THEME
		expect.eq(T.bg, Color3.fromRGB(16, 18, 24), "bg")
		expect.eq(T.item, Color3.fromRGB(40, 44, 56), "item")
		expect.eq(T.itemOn, Color3.fromRGB(36, 86, 112), "itemOn")
		expect.eq(T.text, Color3.fromRGB(230, 233, 240), "text")
		expect.eq(T.dim, Color3.fromRGB(150, 156, 172), "dim")
		expect.eq(T.accent, Color3.fromRGB(60, 210, 255), "accent")
		for _, k in { "good", "warn", "bad" } do
			expect.eq(typeof(T[k]), "Color3", k)
		end
		expect.eq(ui.FONT, Enum.Font.GothamMedium, "FONT")
		expect.eq(ui.BOLD, Enum.Font.GothamBold, "BOLD")
		expect.eq(ui.MONO, Enum.Font.Code, "MONO")
		expect.eq(ui.WIDTH, 300, "WIDTH")
	end)

	test("make sets every property and parents last", function()
		local f = ui.make("Frame", { Name = "X", BackgroundTransparency = 0.5 }, root)
		expect.eq(f.Name, "X", "name")
		expect.eq(f.BackgroundTransparency, 0.5, "property")
		expect.eq(f.Parent, root, "parent")
		local loose = ui.make("Frame", {})
		expect.eq(loose.Parent, nil, "no parent")
		f:Destroy()
		loose:Destroy()
	end)

	test("rounded and pad add their modifiers", function()
		local f = ui.make("Frame", {}, root)
		ui.rounded(f)
		ui.pad(f, 5)
		expect.eq(f:FindFirstChildOfClass("UICorner").CornerRadius, UDim.new(0, 4), "default radius")
		local p = f:FindFirstChildOfClass("UIPadding")
		expect.eq(p.PaddingTop, UDim.new(0, 5), "top")
		expect.eq(p.PaddingRight, UDim.new(0, 5), "right")
		f:Destroy()
	end)

	test("button and setOn", function()
		local b = ui.button(root, "Go", 7)
		expect.eq(b.ClassName, "TextButton", "class")
		expect.eq(b.Text, "Go", "text")
		expect.eq(b.LayoutOrder, 7, "order")
		expect.eq(b.BackgroundColor3, ui.THEME.item, "unlit")
		ui.setOn(b, true)
		expect.eq(b.BackgroundColor3, ui.THEME.itemOn, "lit")
		ui.setOn(b, false)
		expect.eq(b.BackgroundColor3, ui.THEME.item, "unlit again")
		expect.eq(ui.button(root, "x").LayoutOrder, 0, "order defaults to 0")
		b:Destroy()
	end)

	test("heading and label", function()
		local h = ui.heading(root, "HEAD", 3)
		expect.eq(h.Size, UDim2.new(1, 0, 0, 16), "heading size")
		expect.eq(h.Font, ui.BOLD, "heading font")
		expect.eq(h.TextColor3, ui.THEME.dim, "heading colour")
		expect.eq(h.LayoutOrder, 3, "heading order")
		local l = ui.label(root, "words", 4)
		expect.eq(l.Size, UDim2.fromScale(1, 0), "label size")
		expect.eq(l.AutomaticSize, Enum.AutomaticSize.Y, "label grows")
		expect.truthy(l.TextWrapped, "label wraps")
		expect.eq(l.TextSize, 12, "label text size")
		expect.eq(l.TextXAlignment, Enum.TextXAlignment.Left, "label alignment")
		expect.eq(l.Font, ui.FONT, "label font")
		local m = ui.label(root, "1 2 3", 5, true)
		expect.eq(m.Font, ui.MONO, "mono label font")
		h:Destroy()
		l:Destroy()
		m:Destroy()
	end)

	test("grid, row and list lay out their children", function()
		local g = ui.grid(root, 0.25, 20, 1)
		local gl = g:FindFirstChildOfClass("UIGridLayout")
		expect.truthy(gl, "grid layout")
		expect.eq(gl.CellSize, UDim2.new(0.25, -4, 0, 20), "cell size")
		expect.eq(gl.SortOrder, Enum.SortOrder.LayoutOrder, "grid sort")
		local r = ui.row(root, 18, 2)
		local rl = r:FindFirstChildOfClass("UIListLayout")
		expect.eq(r.Size, UDim2.new(1, 0, 0, 18), "row size")
		expect.eq(rl.FillDirection, Enum.FillDirection.Horizontal, "row direction")
		expect.eq(rl.Padding, UDim.new(0, 4), "row padding")
		expect.eq(rl.SortOrder, Enum.SortOrder.LayoutOrder, "row sort")
		local l = ui.list(root, 3)
		local ll = l:FindFirstChildOfClass("UIListLayout")
		expect.eq(l.AutomaticSize, Enum.AutomaticSize.Y, "list grows")
		expect.eq(ll.FillDirection, Enum.FillDirection.Vertical, "list direction")
		expect.eq(ll.Padding, UDim.new(0, 4), "list padding")
		expect.eq(l.LayoutOrder, 3, "list order")
		g:Destroy()
		r:Destroy()
		l:Destroy()
	end)

	test("input is a TextBox that keeps its text on focus", function()
		local box = ui.input(root, "0.5", 6)
		expect.eq(box.ClassName, "TextBox", "class")
		expect.eq(box.Text, "0.5", "text")
		expect.eq(box.ClearTextOnFocus, false, "keeps text")
		expect.eq(box.Font, ui.MONO, "font")
		expect.eq(box.BackgroundColor3, ui.THEME.item, "styled like a button")
		expect.eq(box.LayoutOrder, 6, "order")
		box:Destroy()
	end)

	test("section: the body starts as asked and the mark follows body.Visible", function()
		local body, header = ui.section(root, "TUNING", 9, false)
		expect.eq(body.Visible, false, "starts closed")
		expect.eq(header.ClassName, "TextButton", "header class")
		expect.truthy(string.find(header.Text, "TUNING", 1, true), "header title")
		expect.truthy(string.sub(header.Text, 1, 1) == "+", "closed mark")
		expect.truthy(body:FindFirstChildOfClass("UIListLayout"), "body is a list")
		expect.eq(body.Parent.LayoutOrder, 9, "section order")
		body.Visible = true -- the way a plug-in opens it
		task.wait()
		expect.truthy(string.sub(header.Text, 1, 1) == "-", "open mark after body.Visible = true")
		body.Visible = false
		task.wait()
		expect.truthy(string.sub(header.Text, 1, 1) == "+", "closed mark again")
		local open = ui.section(root, "OPEN", 10, true)
		expect.eq(open.Visible, true, "starts open")
		body.Parent:Destroy()
		open.Parent:Destroy()
	end)

	root:Destroy()
	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests

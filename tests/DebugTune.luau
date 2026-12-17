--!nonstrict
-- Tests for the debug menu's Tune tab (StarterPlayerScripts.DebugTune): it
-- is built headless, on clones, with the context BladesDebug would hand it,
-- and its instances are read back. Runs in Edit mode.
--   local T = require(game.ServerStorage.BladesTests.DebugTune:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- Clicks cannot be made from a script, so what a button sends is not covered
-- here; what the tab shows for a given state of Tuning is.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local scripts = StarterPlayer:WaitForChild("StarterPlayerScripts")
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_DebugTuneTest"
	local blades = Instance.new("Folder")
	blades.Name = "Blades"
	blades.Parent = holder
	for _, name in { "Config", "SwingMath", "Weapons", "Tuning" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = blades
	end
	for _, name in { "DebugUi", "DebugTune" } do
		local m = scripts:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing StarterPlayerScripts." .. name)
		m:Clone().Parent = holder
	end
	local ui = require(holder.DebugUi)
	local page = ui.make("Frame", { Name = "Page", Size = UDim2.fromOffset(ui.WIDTH, 0), AutomaticSize = Enum.AutomaticSize.Y }, holder)
	ui.make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, page)
	local order = 0
	local sent = {}
	local remotes = Instance.new("Folder")
	local ctx = {
		ui = ui,
		page = page,
		order = function()
			order += 1
			return order
		end,
		Blades = blades,
		Config = require(blades.Config),
		Weapons = require(blades.Weapons),
		remotes = function()
			return remotes
		end,
		fire = function(...)
			table.insert(sent, { ... })
			return true
		end,
		invoke = function()
			return false, "no server"
		end,
		dummies = function()
			return {}
		end,
	}
	local plugin = require(holder.DebugTune)
	return { holder = holder, page = page, ctx = ctx, plugin = plugin, T = require(blades.Tuning), sent = sent }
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

-- the section (header + body) of a group, by its title
local function section(page: Instance, title: string): (Instance?, Instance?)
	for _, d in page:GetDescendants() do
		if d.Name == "Header" and d:IsA("TextButton") and string.sub(d.Text, 4) == title then
			return d, d.Parent:FindFirstChild("Body")
		end
	end
	return nil, nil
end

-- the row of a value in a group's body, by the name it shows
local function rowNamed(body: Instance, name: string): Instance?
	for _, row in body:GetChildren() do
		for _, c in row:GetChildren() do
			if c:IsA("TextLabel") and c.Text == name then
				return row
			end
		end
	end
	return nil
end

local function rowCount(body: Instance): number
	local n = 0
	for _, c in body:GetChildren() do
		if c:IsA("Frame") then
			n += 1
		end
	end
	return n
end

function Tests.run()
	local passed, failed, lines = 0, 0, {}
	local function test(name, fn)
		local okLoad, env = pcall(load)
		local ok, err = okLoad, env
		if okLoad then
			ok, err = pcall(fn, env)
			env.holder:Destroy()
		end
		if ok then
			passed += 1
			table.insert(lines, "[ ok ] " .. name)
		else
			failed += 1
			table.insert(lines, "[FAIL] " .. name .. " | " .. tostring(err))
		end
	end

	test("the plug-in has a title and builds without a server", function(env)
		expect.eq(env.plugin.title, "Tune", "title")
		local handle = env.plugin.build(env.ctx)
		expect.eq(type(handle.refresh), "function", "refresh")
		expect.eq(type(handle.shown), "function", "shown")
		handle.refresh()
		handle.shown(true)
		handle.shown(false)
	end)

	test("one closed group per part of Config, rows built on opening", function(env)
		env.plugin.build(env.ctx)
		local groups = {}
		for _, e in env.T.list(env.T.Base) do
			groups[e.group] = (groups[e.group] or 0) + 1
		end
		for group, count in groups do
			local header, body = section(env.page, group)
			expect.truthy(header and body, "section " .. group)
			expect.eq(body.Visible, false, group .. " starts closed")
			expect.eq(rowCount(body), 0, group .. " has no rows yet")
		end
		local _, body = section(env.page, "Stamina")
		body.Visible = true
		task.wait() -- property signals are deferred
		expect.eq(rowCount(body), groups.Stamina, "Stamina's rows")
		local row = rowNamed(body, "RegenRate")
		expect.truthy(row, "the RegenRate row")
		local box = row:FindFirstChildOfClass("TextBox")
		expect.eq(box.Text, "9", "shows Config's value")
	end)

	test("a row follows Tuning, and the group counts what is changed", function(env)
		local handle = env.plugin.build(env.ctx)
		local header, body = section(env.page, "Stamina")
		body.Visible = true
		task.wait() -- property signals are deferred
		local box = rowNamed(body, "RegenRate"):FindFirstChildOfClass("TextBox")
		local count = header:FindFirstChildOfClass("TextLabel")
		expect.truthy(not string.find(count.Text, "changed", 1, true), "nothing changed yet: " .. count.Text)
		env.T.set(env.T.Base, "Stamina.RegenRate", 12.5)
		expect.eq(box.Text, "12.5", "the new value")
		expect.eq(box.TextColor3, env.ctx.ui.THEME.accent, "lit")
		expect.truthy(string.find(count.Text, "1 changed", 1, true), "the count: " .. count.Text)
		env.T.resetAll()
		expect.eq(box.Text, "9", "back")
		expect.eq(box.TextColor3, env.ctx.ui.THEME.text, "unlit")
		handle.refresh()
	end)

	test("a switch shows on or off", function(env)
		env.plugin.build(env.ctx)
		local _, body = section(env.page, "Parry")
		body.Visible = true
		task.wait() -- property signals are deferred
		local row = rowNamed(body, "Directional")
		expect.truthy(row, "the Directional row")
		local flip
		for _, c in row:GetChildren() do
			if c:IsA("TextButton") and (c.Text == "on" or c.Text == "off") then
				flip = c
			end
		end
		expect.truthy(flip, "its button")
		expect.eq(flip.Text, "on", "Config has it on")
		env.T.set(env.T.Base, "Parry.Directional", false)
		expect.eq(flip.Text, "off", "follows")
	end)

	test("a filter opens the groups that match and hides the rest", function(env)
		env.plugin.build(env.ctx)
		local filterBox
		for _, d in env.page:GetDescendants() do
			if d:IsA("TextBox") and string.find(d.PlaceholderText, "filter", 1, true) then
				filterBox = d
			end
		end
		expect.truthy(filterBox, "the filter box")
		filterBox.Text = "RegenR"
		task.wait()
		local header, body = section(env.page, "Stamina")
		expect.eq(header.Parent.Visible, true, "Stamina shows")
		expect.eq(body.Visible, true, "and is open")
		expect.eq(rowNamed(body, "RegenRate").Visible, true, "the match shows")
		expect.eq(rowNamed(body, "Max").Visible, false, "the others do not")
		local other = section(env.page, "Movement")
		expect.eq(other.Parent.Visible, false, "a group with no match is hidden")
		filterBox.Text = ""
		task.wait()
		expect.eq(other.Parent.Visible, true, "back without a filter")
		expect.eq(rowNamed(body, "Max").Visible, true, "all rows back")
	end)

	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests

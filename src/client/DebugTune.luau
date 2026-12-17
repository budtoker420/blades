--!nonstrict
-- The debug menu's Tune tab: every number and switch of Config, changed
-- while the game runs. A plug-in of BladesDebug (which loads it, makes its
-- tab and hands build() the page and the widgets); the work is done by
-- ReplicatedStorage.Blades.Tuning, on the server, for everyone at once.
--
--   scope     Base (Config itself) or one weapon (what it has differently;
--             a value it does not have yet becomes a new exception)
--   filter    part of a path ("stam", "windup"); "changed" lists what is
--             changed in this scope
--   a row     name, -, the value (type a new one and press Enter), +, and x
--             to put it back; a changed value is lit. Switches are a button.
--   Reset all puts every scope back to Config.luau.
--   Export    writes the changes as Config lines, here (select and copy)
--             and to the Output window, to carry into Config.luau.
-- Nothing here is saved: a new server starts from Config.luau.
--
-- Groups build their rows when first opened, so the tab costs nothing
-- until used. The values shown are this client's Config, which follows the
-- server (Tuning.follow): a row shows a change once it has come back.

local UserInputService = game:GetService("UserInputService")

local NAME_WIDTH = 142
local MAX_MATCHES = 80 -- rows a filter may build at once

local function build(ctx)
	local ui = ctx.ui
	local THEME = ui.THEME
	local page = ctx.page
	local Tuning = require(ctx.Blades:WaitForChild("Tuning"))
	Tuning.follow()

	local scope = Tuning.Base
	local filter = ""
	local rows = {} -- [path] = { entry, show = fn }, the rows built for this scope
	local groups = {} -- [group] = { frame, body, header, count, entries, built, title }
	local groupList -- the frame the groups are in; rebuilt on a scope change
	local refusedConn = nil

	local function show(value): string
		if type(value) == "number" then
			return string.format("%.6g", value)
		end
		return tostring(value)
	end

	-- Top controls -----------------------------------------------------------------
	local scopes = Tuning.scopes()
	local scopeGrid = ui.grid(page, 1 / #scopes, 20, ctx.order())
	local scopeButtons = {}

	local filterRow = ui.row(page, 20, ctx.order())
	local filterBox = ui.input(filterRow, "", 1)
	filterBox.Size = UDim2.new(0, 168, 1, 0)
	filterBox.PlaceholderText = "filter: stam, windup, changed"
	filterBox.TextXAlignment = Enum.TextXAlignment.Left
	local changedButton = ui.button(filterRow, "Changed", 2)
	changedButton.Size = UDim2.new(0, 60, 1, 0)
	local clearButton = ui.button(filterRow, "Clear", 3)
	clearButton.Size = UDim2.new(0, 60, 1, 0)

	local actionGrid = ui.grid(page, 1 / 2, 20, ctx.order())
	local resetAllButton = ui.button(actionGrid, "Reset all", 1)
	local exportButton = ui.button(actionGrid, "Export changes", 2)

	local status = ui.label(page, "", ctx.order())
	local exportBox = ui.input(page, "", ctx.order())
	exportBox.Size = UDim2.new(1, 0, 0, 0)
	exportBox.AutomaticSize = Enum.AutomaticSize.Y
	exportBox.MultiLine = true
	exportBox.TextEditable = false
	exportBox.TextWrapped = true
	exportBox.TextTruncate = Enum.TextTruncate.None
	exportBox.TextSize = 11
	exportBox.TextXAlignment = Enum.TextXAlignment.Left
	exportBox.TextYAlignment = Enum.TextYAlignment.Top
	exportBox.Visible = false
	local listOrder = ctx.order()

	local note: string? = nil -- the last thing that happened, until the next
	local noteBad = false
	local function say(text: string?, bad: boolean?)
		note, noteBad = text, bad == true
	end

	local function updateStatus()
		local n = Tuning.count()
		if note then
			status.Text = note
			status.TextColor3 = if noteBad then THEME.bad else THEME.dim
		else
			status.TextColor3 = THEME.dim
			status.Text = if not ctx.remotes()
				then "waiting for BladesDebugServer..."
				elseif n == 0 then "nothing changed: the game runs on Config.luau"
				else string.format("%d value%s changed, for everyone, until the server stops", n, if n == 1 then "" else "s")
		end
		ui.setOn(resetAllButton, n > 0)
	end

	local function send(command: string, path: string?, value)
		say(nil)
		if not ctx.fire("Tune", command, scope, path, value) then
			say("the server has no DebugRemotes.Tune (BladesDebugServer not running?)", true)
		end
		updateStatus()
	end

	-- Rows -------------------------------------------------------------------------
	local function numberRow(parent, entry, order: number)
		local row = ui.row(parent, 20, order)
		local name = ui.make("TextLabel", {
			LayoutOrder = 1,
			Size = UDim2.new(0, NAME_WIDTH, 1, 0),
			BackgroundTransparency = 1,
			Font = ui.MONO,
			TextSize = 12,
			TextColor3 = THEME.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = entry.name,
		}, row)
		local minus = ui.button(row, "-", 2)
		minus.Size = UDim2.new(0, 20, 1, 0)
		local box = ui.input(row, "", 3)
		box.Size = UDim2.new(0, 70, 1, 0)
		local plus = ui.button(row, "+", 4)
		plus.Size = UDim2.new(0, 20, 1, 0)
		local back = ui.button(row, "x", 5)
		back.Size = UDim2.new(0, 20, 1, 0)

		local function nudge(sign: number)
			local value = Tuning.get(scope, entry.path)
			local default = Tuning.default(scope, entry.path)
			if type(value) ~= "number" then
				return
			end
			local step = Tuning.step(if type(default) == "number" and default ~= 0 then default else value)
			-- Shift: ten steps at once
			if UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or UserInputService:IsKeyDown(Enum.KeyCode.RightShift) then
				step *= 10
			end
			send("Set", entry.path, Tuning.round(value + sign * step))
		end
		minus.Activated:Connect(function()
			nudge(-1)
		end)
		plus.Activated:Connect(function()
			nudge(1)
		end)
		back.Activated:Connect(function()
			send("Reset", entry.path)
		end)
		box.FocusLost:Connect(function()
			local typed = tonumber(box.Text)
			local value = Tuning.get(scope, entry.path)
			if typed and typed ~= value then
				send("Set", entry.path, typed)
			elseif not typed then
				box.Text = show(value)
			end
		end)
		return {
			entry = entry,
			frame = row,
			show = function()
				local set = Tuning.isSet(scope, entry.path)
				if not box:IsFocused() then
					box.Text = show(Tuning.get(scope, entry.path))
				end
				box.TextColor3 = if set then THEME.accent else THEME.text
				name.TextColor3 = if set then THEME.accent else THEME.text
				ui.setOn(back, set)
			end,
		}
	end

	local function switchRow(parent, entry, order: number)
		local row = ui.row(parent, 20, order)
		local name = ui.make("TextLabel", {
			LayoutOrder = 1,
			Size = UDim2.new(0, NAME_WIDTH, 1, 0),
			BackgroundTransparency = 1,
			Font = ui.MONO,
			TextSize = 12,
			TextColor3 = THEME.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = entry.name,
		}, row)
		local flip = ui.button(row, "", 2)
		flip.Size = UDim2.new(0, 118, 1, 0)
		local back = ui.button(row, "x", 3)
		back.Size = UDim2.new(0, 20, 1, 0)
		flip.Activated:Connect(function()
			send("Set", entry.path, not Tuning.get(scope, entry.path))
		end)
		back.Activated:Connect(function()
			send("Reset", entry.path)
		end)
		return {
			entry = entry,
			frame = row,
			show = function()
				local set = Tuning.isSet(scope, entry.path)
				local value = Tuning.get(scope, entry.path) == true
				flip.Text = if value then "on" else "off"
				flip.TextColor3 = if value then THEME.good else THEME.dim
				name.TextColor3 = if set then THEME.accent else THEME.text
				ui.setOn(back, set)
			end,
		}
	end

	local function buildGroup(g)
		if g.built then
			return
		end
		g.built = true
		for i, entry in g.entries do
			local row = if entry.kind == "boolean" then switchRow(g.body, entry, i) else numberRow(g.body, entry, i)
			rows[entry.path] = row
			row.show()
		end
	end

	local function matches(entry): boolean
		if filter == "" then
			return true
		elseif filter == "changed" then
			return Tuning.isSet(scope, entry.path)
		end
		return string.find(string.lower(entry.path), filter, 1, true) ~= nil
	end

	-- group titles carry how many of their values are changed
	local function updateTitles()
		for _, g in groups do
			local changed = 0
			for _, entry in g.entries do
				if Tuning.isSet(scope, entry.path) then
					changed += 1
				end
			end
			g.count.Text = if changed > 0 then string.format("%d changed of %d", changed, #g.entries) else tostring(#g.entries)
			g.count.TextColor3 = if changed > 0 then THEME.accent else THEME.dim
			g.header.TextColor3 = if changed > 0 then THEME.accent else THEME.dim
		end
	end

	-- shows the groups and rows the filter lets through; with a filter, the
	-- groups that have a match open (up to MAX_MATCHES rows in all)
	local function applyFilter()
		local budget = MAX_MATCHES
		local cut = false
		for _, g in groups do
			local hits = 0
			for _, entry in g.entries do
				if matches(entry) then
					hits += 1
				end
			end
			g.frame.Visible = hits > 0
			if filter ~= "" and hits > 0 then
				if hits <= budget then
					budget -= hits
					buildGroup(g)
					g.body.Visible = true
				else
					cut = true
					g.body.Visible = false
				end
			elseif filter ~= "" then
				g.body.Visible = false
			end
			if g.built then
				for _, entry in g.entries do
					local row = rows[entry.path]
					if row then
						row.frame.Visible = matches(entry)
					end
				end
			end
		end
		if cut then
			say("more matches than fit: the closed groups have some too")
		end
		ui.setOn(changedButton, filter == "changed")
		updateStatus()
	end

	local function rebuild()
		if groupList then
			groupList:Destroy()
		end
		table.clear(rows)
		table.clear(groups)
		groupList = ui.list(page, listOrder)
		local names = {}
		for _, entry in Tuning.list(scope) do
			local g = groups[entry.group]
			if not g then
				g = { entries = {}, built = false, title = entry.group }
				groups[entry.group] = g
				table.insert(names, entry.group)
			end
			table.insert(g.entries, entry)
		end
		table.sort(names, function(a, b)
			-- Config's top-level values first
			if (a == "General") ~= (b == "General") then
				return a == "General"
			end
			return a < b
		end)
		for i, name in names do
			local g = groups[name]
			g.body, g.header = ui.section(groupList, name, i, false)
			g.frame = g.body.Parent -- the section's own frame: hides header and body together
			-- the header's text is the section's (its open mark); the counts sit at its right
			g.count = ui.make("TextLabel", {
				AnchorPoint = Vector2.new(1, 0),
				Position = UDim2.new(1, -6, 0, 0),
				Size = UDim2.new(0, 120, 1, 0),
				BackgroundTransparency = 1,
				Font = ui.MONO,
				TextSize = 11,
				TextColor3 = THEME.dim,
				TextXAlignment = Enum.TextXAlignment.Right,
				Text = "",
			}, g.header)
			g.body:GetPropertyChangedSignal("Visible"):Connect(function()
				if g.body.Visible then
					buildGroup(g)
				end
			end)
		end
		for _, name in scopes do
			ui.setOn(scopeButtons[name], name == scope)
		end
		updateTitles()
		applyFilter()
	end

	local function showAll()
		for _, row in rows do
			row.show()
		end
		updateTitles()
		if filter == "changed" then
			applyFilter()
		end
		updateStatus()
	end

	-- Wiring -----------------------------------------------------------------------
	for i, name in scopes do
		local b = ui.button(scopeGrid, name, i)
		b.TextSize = 11
		scopeButtons[name] = b
		b.Activated:Connect(function()
			if scope ~= name then
				scope = name
				say(nil)
				rebuild()
			end
		end)
	end

	local function setFilter(text: string)
		filter = string.lower(string.gsub(text, "%s", ""))
		if filterBox.Text ~= text then
			filterBox.Text = text
		end
		say(nil)
		applyFilter()
	end
	filterBox:GetPropertyChangedSignal("Text"):Connect(function()
		setFilter(filterBox.Text)
	end)
	changedButton.Activated:Connect(function()
		setFilter(if filter == "changed" then "" else "changed")
	end)
	clearButton.Activated:Connect(function()
		setFilter("")
		for _, g in groups do
			g.body.Visible = false
		end
	end)
	resetAllButton.Activated:Connect(function()
		send("ResetAll")
	end)
	exportButton.Activated:Connect(function()
		local text = Tuning.export()
		exportBox.Visible = text ~= "" and not exportBox.Visible
		if text == "" then
			say("nothing changed: nothing to export")
		elseif exportBox.Visible then
			exportBox.Text = text
			print("-- Blades tuning: changes to carry into Config.luau\n" .. text)
			say("also printed to the Output window; click Export again to hide")
		else
			say(nil)
		end
		updateStatus()
	end)

	Tuning.onChange(showAll)
	rebuild()

	return {
		refresh = function()
			-- the server's refusals (a value it would not take), once its remote is there
			if not refusedConn then
				local folder = ctx.remotes()
				local remote = folder and folder:FindFirstChild("Tune")
				if remote and remote:IsA("RemoteEvent") then
					refusedConn = remote.OnClientEvent:Connect(function(kind, reason)
						if kind == "Refused" then
							say("refused: " .. tostring(reason), true)
							showAll()
						end
					end)
				end
			end
			updateStatus()
		end,
		shown = function(visible: boolean)
			if visible then
				showAll()
			end
		end,
	}
end

return { title = "Tune", build = build }

--!nonstrict
-- The debug menu's "Tools" tab (a plug-in of BladesDebug): cheats and test
-- actions the server carries out through DebugRemotes.Tool (BladesDebugServer,
-- which documents every command).
--   options   what Kill cuts off first (none / a limb) and how far in front
--             of you Bring puts a dummy
--   You       God, Inf stamina (lit from your character's DebugGod /
--             DebugInfStamina; they stay on across respawns), Heal, Kill,
--             Respawn, Drain stamina, and the forced states: Stun (as if
--             parried) and Flinch wait for your next swing's release /
--             windup (lit from DebugArmed while they wait), Disarm is at once
--   Dummies   one block per dummy: Kill, Bring, Reset and the God, Inf
--             stamina, Defend (AutoDefend) and Face (FaceTarget) switches,
--             lit from its attributes. AutoAttack, Repeat, Heal, armour and
--             weapon are on the Fighters tab.
--   Reset all every dummy reset, your own cheats off
-- Nothing here holds state the server does not show: every light is an
-- attribute read back on refresh.

local CUTS = { "", "Head", "Right Arm", "Left Arm", "Right Leg", "Left Leg" }
local CUT_LABELS = {
	[""] = "none",
	Head = "head",
	["Right Arm"] = "R arm",
	["Left Arm"] = "L arm",
	["Right Leg"] = "R leg",
	["Left Leg"] = "L leg",
}
local BRING_STEPS = { 2, 3, 4, 6, 8, 10, 15, 20, 30 } -- the server clamps to 2..30

local Tab = { title = "Tools" }

function Tab.build(ctx)
	local ui = ctx.ui
	local T = ui.THEME
	local page = ctx.page
	local player = ctx.player
	local Rules = require(ctx.Blades:WaitForChild("CombatRules"))

	local cutIndex = 1
	local bringIndex = table.find(BRING_STEPS, 6) or 1
	local status, statusColour = "", T.dim
	local visible = false
	local refresh -- defined below

	-- one call to the server (yields, so on its own thread); the reply lands
	-- in the status line
	local function tool(command: string, target: Instance?, value: any)
		status, statusColour = command .. "...", T.dim
		task.spawn(function()
			local ok, reply = ctx.invoke("Tool", command, target, value)
			if not ok then
				status, statusColour = tostring(reply), T.bad
			elseif type(reply) ~= "table" then
				status, statusColour = "no reply from the server", T.bad
			elseif reply.ok then
				status = if type(reply.note) == "string" then reply.note else command .. " done"
				statusColour = if type(reply.note) == "string" then T.warn else T.good
			else
				status, statusColour = tostring(reply.error or "failed"), T.bad
			end
			if visible then
				refresh()
			end
		end)
	end

	local function fixedLabel(parent: Instance, text: string, width: number, order: number, mono: boolean?)
		return ui.make("TextLabel", {
			LayoutOrder = order,
			Size = UDim2.new(0, width, 1, 0),
			BackgroundTransparency = 1,
			Font = if mono then ui.MONO else ui.FONT,
			TextSize = 12,
			TextColor3 = T.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = text,
		}, parent)
	end

	local function sized(button: TextButton, width: number): TextButton
		button.Size = UDim2.new(0, width, 1, 0)
		return button
	end

	-- Options ------------------------------------------------------------------------
	local options = ui.row(page, 20, ctx.order())
	local cutButton = sized(ui.button(options, "", 1), 136)
	local fewer = sized(ui.button(options, "-", 2), 30)
	local bringLabel = fixedLabel(options, "", 92, 3)
	bringLabel.TextXAlignment = Enum.TextXAlignment.Center
	local more = sized(ui.button(options, "+", 4), 30)
	cutButton.Activated:Connect(function()
		cutIndex = cutIndex % #CUTS + 1
		refresh()
	end)
	fewer.Activated:Connect(function()
		bringIndex = math.max(1, bringIndex - 1)
		refresh()
	end)
	more.Activated:Connect(function()
		bringIndex = math.min(#BRING_STEPS, bringIndex + 1)
		refresh()
	end)

	local function cut(): string?
		local c = CUTS[cutIndex]
		return if c ~= "" then c else nil
	end

	-- You ------------------------------------------------------------------------------
	local you = ui.section(page, "You", ctx.order(), true)
	local youOrder = 0
	local function nextYou(): number
		youOrder += 1
		return youOrder
	end

	local function me(): Model?
		return player.Character
	end

	local switches = ui.grid(you, 0.5, 22, nextYou())
	local godButton = ui.button(switches, "God", 1)
	local staminaButton = ui.button(switches, "Inf stamina", 2)
	godButton.Activated:Connect(function()
		local c = me()
		if c then
			tool("God", c, c:GetAttribute("DebugGod") ~= true)
		end
	end)
	staminaButton.Activated:Connect(function()
		local c = me()
		if c then
			tool("InfStamina", c, c:GetAttribute("DebugInfStamina") ~= true)
		end
	end)

	local actions = ui.grid(you, 0.25, 22, nextYou())
	local function selfAction(text: string, i: number, command: string, value: (() -> any)?)
		ui.button(actions, text, i).Activated:Connect(function()
			local c = me()
			if c then
				tool(command, c, if value then value() else nil)
			end
		end)
	end
	selfAction("Heal", 1, "Heal")
	selfAction("Kill", 2, "Kill", cut)
	ui.button(actions, "Respawn", 3).Activated:Connect(function()
		tool("Respawn")
	end)
	selfAction("Drain stam", 4, "Drain")

	local forced = ui.grid(you, 1 / 3, 22, nextYou())
	local forcedButtons = {}
	for i, kind in { "Stun", "Flinch", "Disarm" } do
		local label = if kind == "Disarm" then "Disarm" else kind .. " next swing"
		local b = ui.button(forced, label, i)
		forcedButtons[kind] = b
		b.Activated:Connect(function()
			local c = me()
			if c then
				tool("Force", c, kind)
			end
		end)
	end
	local selfLine = ui.label(you, "", nextYou(), true)

	-- Dummies -----------------------------------------------------------------------------
	local dummySection = ui.section(page, "Dummies", ctx.order(), true)
	local dummyList = ui.list(dummySection, 1)
	local emptyLabel = ui.label(dummySection, "no dummies", 2)
	emptyLabel.TextColor3 = T.dim

	local rows = {} -- [model] = row
	local NAME_WIDTH = 96
	local ACTION_WIDTH = math.floor((ui.WIDTH - NAME_WIDTH - 3 * 4) / 3)

	local function dummyRow(model: Model, i: number)
		local row = rows[model]
		if row then
			row.frame.LayoutOrder = i
			return row
		end
		local frame = ui.list(dummyList, i)
		local top = ui.row(frame, 20, 1)
		local name = fixedLabel(top, model.Name, NAME_WIDTH, 1)
		local function act(text: string, order: number, fn)
			sized(ui.button(top, text, order), ACTION_WIDTH).Activated:Connect(fn)
		end
		act("Kill", 2, function()
			tool("Kill", model, cut())
		end)
		act("Bring", 3, function()
			tool("Bring", model, BRING_STEPS[bringIndex])
		end)
		act("Reset", 4, function()
			tool("Reset", model)
		end)
		local grid = ui.grid(frame, 0.25, 20, 2)
		local function switch(text: string, order: number, command: string, attribute: string)
			local b = ui.button(grid, text, order)
			b.Activated:Connect(function()
				tool(command, model, model:GetAttribute(attribute) ~= true)
			end)
			return b
		end
		row = {
			frame = frame,
			name = name,
			god = switch("God", 1, "God", "DebugGod"),
			stamina = switch("Inf stam", 2, "InfStamina", "DebugInfStamina"),
			defend = switch("Defend", 3, "Defend", "AutoDefend"),
			face = switch("Face", 4, "Face", "FaceTarget"),
		}
		rows[model] = row
		return row
	end

	local function busyText(model: Model): string?
		if model:GetAttribute("BattleTeam") ~= nil then
			return "battle"
		end
		local opp = model:GetAttribute("BotOpponent")
		if type(opp) == "string" and opp ~= "" then
			return "duel"
		end
		return nil
	end

	local function healthText(model: Model?): string
		local hum = model and model:FindFirstChildOfClass("Humanoid")
		if not hum then
			return "-"
		end
		if model:GetAttribute("Down") == true then
			return "down"
		end
		return tostring(math.floor(hum.Health + 0.5))
	end

	-- stamina now, run forward from the server's attributes as CombatRules does
	local function staminaOf(model: Model): number?
		local s = model:GetAttribute("BladeStamina")
		if type(s) ~= "number" then
			return nil
		end
		local at, regenAt = model:GetAttribute("BladeStaminaAt"), model:GetAttribute("BladeRegenAt")
		local ok, now = pcall(Rules.staminaAt, {
			stamina = s,
			staminaAt = if type(at) == "number" then at else 0,
			regenAt = if type(regenAt) == "number" then regenAt else 0,
		}, workspace:GetServerTimeNow(), ctx.Weapons.params(model))
		return if ok and type(now) == "number" then now else s
	end

	-- Reset all and the status line -------------------------------------------------------
	local resetAll = ui.button(page, "Reset all  (every dummy, your cheats off)", ctx.order())
	resetAll.Size = UDim2.new(1, 0, 0, 22)
	resetAll.Activated:Connect(function()
		tool("ResetAll")
	end)
	local statusLabel = ui.label(page, "", ctx.order())

	function refresh()
		cutButton.Text = "Kill cuts: " .. CUT_LABELS[CUTS[cutIndex]]
		bringLabel.Text = string.format("Bring %d studs", BRING_STEPS[bringIndex])

		local c = me()
		ui.setOn(godButton, c ~= nil and c:GetAttribute("DebugGod") == true)
		ui.setOn(staminaButton, c ~= nil and c:GetAttribute("DebugInfStamina") == true)
		local armed = c and c:GetAttribute("DebugArmed")
		armed = if type(armed) == "string" then "," .. armed .. "," else ""
		for kind, b in forcedButtons do
			ui.setOn(b, string.find(armed, "," .. kind .. ",", 1, true) ~= nil)
		end
		if c then
			local st = staminaOf(c)
			local disarmed = c:GetAttribute("BladeDisarmedUntil")
			local left = if type(disarmed) == "number" then disarmed - workspace:GetServerTimeNow() else 0
			selfLine.Text = string.format(
				"hp %s  stamina %s%s",
				healthText(c),
				if st then tostring(math.floor(st + 0.5)) else "-",
				if left > 0 then string.format("  disarmed %.1fs", left) else ""
			)
		else
			selfLine.Text = "no character"
		end

		local dummies = ctx.dummies()
		local keep = {}
		for i, model in dummies do
			keep[model] = true
			local row = dummyRow(model, i)
			local busy = busyText(model)
			row.name.Text = string.format("%s %s%s", model.Name, healthText(model), if busy then " (" .. busy .. ")" else "")
			row.name.TextColor3 = if busy then T.dim else T.text
			ui.setOn(row.god, model:GetAttribute("DebugGod") == true)
			ui.setOn(row.stamina, model:GetAttribute("DebugInfStamina") == true)
			ui.setOn(row.defend, model:GetAttribute("AutoDefend") == true)
			ui.setOn(row.face, model:GetAttribute("FaceTarget") == true)
		end
		for model, row in rows do
			if not keep[model] then
				row.frame:Destroy()
				rows[model] = nil
			end
		end
		emptyLabel.Visible = #dummies == 0

		local remotes = ctx.remotes()
		if not remotes then
			statusLabel.Text = "waiting for BladesDebugServer..."
			statusLabel.TextColor3 = T.dim
		elseif not remotes:FindFirstChild("Tool") then
			statusLabel.Text = "the server has no DebugRemotes.Tool (an older BladesDebugServer)"
			statusLabel.TextColor3 = T.warn
		else
			statusLabel.Text = if status ~= "" then status else "Stun / Flinch wait up to 10 s for your next swing"
			statusLabel.TextColor3 = if status ~= "" then statusColour else T.dim
		end
	end

	refresh()
	return {
		refresh = refresh,
		shown = function(on: boolean)
			visible = on
			if on then
				refresh()
			end
		end,
	}
end

return Tab

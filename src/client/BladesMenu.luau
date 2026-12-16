--!strict
-- The in-game menu (StarterPlayerScripts.BladesMenu): two tabs over the fight.
--   LOADOUT  pick who to equip (you, then each training dummy), then a weapon
--            and an armour set from cards that show what each one means
--            (derived from Config, never typed in). The card that is marked
--            is what the fighter carries or wears, read from its replicated
--            Weapon / Armor attribute; a click asks the server (Loadout
--            remote) and the card only shows it as pending until the
--            attribute changes, or gives up after PendingTimeout.
--   OPTIONS  direction sensitivity and field of view: sliders (mouse drag,
--            arrow keys on the focused slider, d-pad / stick on the selected
--            one), a read-out and a reset each. Applied live through
--            onOptions; sent to the server (Settings remote) at most once
--            every SaveGap seconds and when the menu closes.
--   BATTLE   the team battle (Config.Battle): bots per team, start and stop
--            it, join a side or leave, and a line that says how it stands.
--            Requests go to the server (Battle remote) at most once per
--            Config.Battle.Cooldown; what is so comes back through
--            setBattleState (the TrainingGround's and our own attributes).
-- Drawn in the HUD's style (iron, parchment, brass; frames, strokes and
-- built-in fonts only) and scaled the same way. Everything that moves is
-- advanced by update(dt), never by its own clock, so an Edit-mode test drives
-- it exactly as play does (tests/BladesMenu.luau).
--
--   local menu = BladesMenu.new({
--       parent = ScreenGui | Frame,        -- the safe area
--       config = Config, weapons = Weapons, options = PlayerOptions,
--       fighters = () -> { Fighter },      -- you first, then the dummies
--       contextParent = Instance?,         -- where its input contexts live
--       avoid = (() -> { GuiObject })?,    -- HUD parts the panel stays clear of
--       onOptions = ((values) -> ())?,     -- live, whenever an option changes
--       onOpen = ((open: boolean) -> ())?,
--       touchControls = ((enabled: boolean) -> boolean?)?, -- hide / restore
--   })
--   menu:setLoadoutSender(fn?)  fn(kind, target: Model?, value): target nil = own
--   menu:setSettingsSaver(fn?)  fn({ DirectionSensitivity, FieldOfView })
--   menu:setBattleSender(fn?)   fn(kind, value?): ("Start", teamSize) /
--                               ("Stop") / ("Join", team) / ("Leave")
--   menu:setBattleState(state?) { running, size?, scores = { [team] = kills },
--                               team? (the side we fight for) }
--   menu:setOpen(bool) / menu:toggle() / menu.open
--   menu:adopt(name, value)     a stored value from the server (ignored once
--                               the player has changed that option)
--   menu:setInputMode(mode)     "KeyboardAndMouse" | "Gamepad" | "Touch"
--   menu:update(dt)  menu:layout()  menu:destroy()

local GuiService = game:GetService("GuiService")
local UserInputService = game:GetService("UserInputService")

local BladesMenu = {}
BladesMenu.__index = BladesMenu

export type Fighter = { key: any, label: string, model: Model?, own: boolean }

BladesMenu.RefHeight = 1080
BladesMenu.RefWidth = 1500
BladesMenu.MinScale = 0.75
BladesMenu.MaxScale = 2.5
BladesMenu.PanelWidth = 780 -- reference px
BladesMenu.PanelHeight = 640
BladesMenu.PendingTimeout = 1.5 -- seconds a request may take before the card gives up
BladesMenu.SendGap = 0.25 -- seconds between loadout requests (the server allows one per 0.2)
BladesMenu.SaveGap = 1.0 -- seconds between option saves, at most one per this
BladesMenu.MinText = 15 -- smallest text, reference px
BladesMenu.ToggleKeys = { Enum.KeyCode.M, Enum.KeyCode.ButtonY }
BladesMenu.BackKeys = { Enum.KeyCode.ButtonB }
-- keys the debug panel opens with: never sunk, it may open over the menu
BladesMenu.KeepKeys = { Enum.KeyCode.F2, Enum.KeyCode.K, Enum.KeyCode.RightBracket }

-- the HUD's palette (BladesHud.Colours; a test keeps the two the same)
local COLOURS = {
	iron = Color3.fromRGB(19, 17, 15),
	ironEdge = Color3.fromRGB(64, 55, 44),
	parchment = Color3.fromRGB(238, 226, 198),
	parchmentDim = Color3.fromRGB(206, 194, 168),
	brass = Color3.fromRGB(206, 168, 94),
	brassDim = Color3.fromRGB(128, 104, 62),
	health = Color3.fromRGB(150, 30, 26),
	healthLight = Color3.fromRGB(196, 58, 44),
	chip = Color3.fromRGB(236, 212, 164),
	danger = Color3.fromRGB(232, 62, 40),
	ash = Color3.fromRGB(128, 122, 112),
}
BladesMenu.Colours = COLOURS

local SERIF = Font.new(Font.fromEnum(Enum.Font.Merriweather).Family, Enum.FontWeight.Bold)
local SANS = Font.new(Font.fromEnum(Enum.Font.SourceSans).Family, Enum.FontWeight.SemiBold)
local SANS_BOLD = Font.new(Font.fromEnum(Enum.Font.SourceSans).Family, Enum.FontWeight.Bold)

local function make(className: string, props: { [string]: any }, children: { Instance }?): any
	local inst: any = Instance.new(className)
	if inst:IsA("GuiObject") then
		inst.BorderSizePixel = 0
	end
	for k, v in props do
		if k ~= "Parent" then
			inst[k] = v
		end
	end
	if children then
		for _, c in children do
			c.Parent = inst
		end
	end
	if props.Parent then
		inst.Parent = props.Parent
	end
	return inst
end

local function corner(px: number): UICorner
	return make("UICorner", { CornerRadius = UDim.new(0, px) })
end

local function stroke(colour: Color3, thickness: number, transparency: number?): UIStroke
	return make("UIStroke", {
		Color = colour,
		Thickness = thickness,
		Transparency = transparency or 0,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end

local function label(props: { [string]: any }): TextLabel
	props.BackgroundTransparency = 1
	props.TextColor3 = props.TextColor3 or COLOURS.parchment
	props.FontFace = props.FontFace or SANS
	props.TextXAlignment = props.TextXAlignment or Enum.TextXAlignment.Left
	return make("TextLabel", props)
end

local function button(props: { [string]: any }, children: { Instance }?): TextButton
	props.AutoButtonColor = false
	props.BackgroundColor3 = props.BackgroundColor3 or COLOURS.iron
	props.TextColor3 = props.TextColor3 or COLOURS.parchment
	props.FontFace = props.FontFace or SANS_BOLD
	props.TextSize = props.TextSize or 17
	return make("TextButton", props, children)
end

local function round(x: number): number
	return math.floor(x + 0.5)
end

-- The scale for a viewport (pure; the HUD's rule).
function BladesMenu.scaleFor(viewport: Vector2): number
	local s = math.min(viewport.Y / BladesMenu.RefHeight, viewport.X / BladesMenu.RefWidth)
	return math.clamp(s, BladesMenu.MinScale, BladesMenu.MaxScale)
end

-- What the cards say -------------------------------------------------------------------

local STRIKES = { "Right", "Left", "Overhead", "Under" }

-- The weapons a menu offers: Config.WeaponOrder, known names only, once each.
function BladesMenu.weaponNames(config: any): { string }
	local list, seen = {}, {}
	for _, name in config.WeaponOrder or {} do
		if config.Weapons[name] and not seen[name] then
			table.insert(list, name)
			seen[name] = true
		end
	end
	if #list == 0 then
		table.insert(list, config.DefaultWeapon)
	end
	return list
end

export type WeaponStats = { reach: number, windup: number, cut: number, thrust: number, pierce: number }

-- A weapon's numbers, all read from Config.forWeapon and Weapons.geometry:
-- reach (studs, eye to the furthest tip), the mean strike windup (s), the mean
-- strike damage, the thrust's damage and the share of armour it ignores.
function BladesMenu.weaponStats(config: any, weapons: any, name: string): WeaponStats
	local P = config.forWeapon(name)
	local A = P.Actions
	local windup, cut = 0, 0
	for _, a in STRIKES do
		windup += A[a].windup / #STRIKES
		cut += A[a].damage / #STRIKES
	end
	return {
		reach = weapons.geometry(name).reach,
		windup = windup,
		cut = cut,
		thrust = A.Stab.damage,
		pierce = P.ArmorPierce or 0,
	}
end

export type StatRow = { label: string, text: string, fill: number, ref: number, compare: number }

-- The rows of every weapon card: a short number, a bar against the best of
-- all weapons (for windup, the quickest fills it), and the default weapon's
-- place on that bar; compare > 0 better than the default, < 0 worse.
function BladesMenu.weaponRows(config: any, weapons: any): { [string]: { StatRow } }
	local names = BladesMenu.weaponNames(config)
	local stats = {}
	local most = { reach = 0, cut = 0, thrust = 0, quickest = math.huge }
	for _, name in names do
		local s = BladesMenu.weaponStats(config, weapons, name)
		stats[name] = s
		most.reach = math.max(most.reach, s.reach)
		most.cut = math.max(most.cut, s.cut)
		most.thrust = math.max(most.thrust, s.thrust)
		most.quickest = math.min(most.quickest, s.windup)
	end
	local def = stats[config.DefaultWeapon] or BladesMenu.weaponStats(config, weapons, config.DefaultWeapon)
	local function sign(x: number): number
		return if math.abs(x) < 1e-6 then 0 elseif x > 0 then 1 else -1
	end
	local out = {}
	for _, name in names do
		local s = stats[name]
		out[name] = {
			{ label = "Reach", text = string.format("%.1f", s.reach), fill = s.reach / most.reach, ref = def.reach / most.reach, compare = sign(s.reach - def.reach) },
			{ label = "Windup", text = string.format("%.2fs", s.windup), fill = most.quickest / s.windup, ref = most.quickest / def.windup, compare = sign(def.windup - s.windup) },
			{ label = "Cut", text = tostring(round(s.cut)), fill = s.cut / most.cut, ref = def.cut / most.cut, compare = sign(s.cut - def.cut) },
			{ label = "Thrust", text = tostring(round(s.thrust)), fill = s.thrust / most.thrust, ref = def.thrust / most.thrust, compare = sign(s.thrust - def.thrust) },
			{ label = "Pierce", text = string.format("%d%%", round(s.pierce * 100)), fill = s.pierce, ref = def.pierce, compare = sign(s.pierce - def.pierce) },
		}
	end
	return out
end

export type ArmorCard = { set: string, name: string, rows: { StatRow } }

-- The armour cards: None, then every Config.Armor set from the lightest
-- protection to the heaviest; sets that protect alike (Leather and Hunter)
-- keep Config.ArmorOrder's order, then go by name. Rows: how much less a cut
-- and a thrust do, and the walking speed it leaves.
function BladesMenu.armorCards(config: any): { ArmorCard }
	local sets = {}
	for name, def in config.Armor or {} do
		table.insert(sets, { name = name, def = def })
	end
	local rank = {}
	for i, name in config.ArmorOrder or {} do
		rank[name] = rank[name] or i
	end
	local function guard(def: any): number
		local d = def.Damage or {}
		return (1 - (d.Strike or 1)) + (1 - (d.Stab or 1))
	end
	table.sort(sets, function(a, b)
		local ga, gb = guard(a.def), guard(b.def)
		if math.abs(ga - gb) > 1e-9 then
			return ga < gb
		end
		local ra, rb = rank[a.name] or math.huge, rank[b.name] or math.huge
		if ra ~= rb then
			return ra < rb
		end
		return a.name < b.name
	end)
	local most = 0
	for _, s in sets do
		local d = s.def.Damage or {}
		most = math.max(most, 1 - (d.Strike or 1), 1 - (d.Stab or 1))
	end
	most = math.max(most, 1e-6)
	local function rows(strike: number, stab: number, move: number): { StatRow }
		local function pct(x: number): string
			return if x <= 0.005 then "0%" else string.format("-%d%%", round(x * 100))
		end
		return {
			{ label = "Cuts", text = pct(1 - strike), fill = (1 - strike) / most, ref = 0, compare = if strike < 1 then 1 else 0 },
			{ label = "Thrusts", text = pct(1 - stab), fill = (1 - stab) / most, ref = 0, compare = if stab < 1 then 1 else 0 },
			{ label = "Speed", text = if move >= 0.995 then "full" else pct(1 - move), fill = move, ref = 1, compare = if move < 0.995 then -1 else 0 },
		}
	end
	local out: { ArmorCard } = { { set = "", name = "None", rows = rows(1, 1, 1) } }
	for _, s in sets do
		local d = s.def.Damage or {}
		table.insert(out, { set = s.name, name = s.name, rows = rows(d.Strike or 1, d.Stab or 1, s.def.MoveScale or 1) })
	end
	return out
end

-- What a fighter carries and wears now, from its replicated attributes.
function BladesMenu.worn(config: any, weapons: any, model: Model?): (string?, string?)
	if not model then
		return nil, nil
	end
	local set = model:GetAttribute("Armor")
	local armor = if type(set) == "string" and config.Armor and config.Armor[set] then set else ""
	return weapons.of(model), armor
end

-- Every key the combat context binds (the debug panel's keys left out), as
-- { [InputActionType] = { KeyCode } }: what the menu sinks while it is open.
function BladesMenu.sinkKeys(combat: Instance?): { [EnumItem]: { Enum.KeyCode } }
	local out: { [EnumItem]: { Enum.KeyCode } } = {}
	local seen = {}
	local function add(kind: EnumItem, key: Enum.KeyCode)
		if key == Enum.KeyCode.Unknown or seen[key] or table.find(BladesMenu.KeepKeys, key) then
			return
		end
		seen[key] = true
		out[kind] = out[kind] or {}
		table.insert(out[kind], key)
	end
	if combat then
		for _, action in combat:GetChildren() do
			if action:IsA("InputAction") then
				for _, b in action:GetChildren() do
					if b:IsA("InputBinding") then
						add(action.Type, b.KeyCode)
					end
				end
			end
		end
	end
	-- the camera's own keyboard turn and right-drag, and the guard flick
	for _, key in { Enum.KeyCode.Left, Enum.KeyCode.Right, Enum.KeyCode.MouseRightButton, Enum.KeyCode.MouseLeftButton } do
		add(Enum.InputActionType.Bool, key)
	end
	for _, key in { Enum.KeyCode.MouseDelta, Enum.KeyCode.Thumbstick2 } do
		add(Enum.InputActionType.Direction2D, key)
	end
	return out
end

-- The team battle --------------------------------------------------------------------------

export type BattleState = { running: boolean, size: number?, scores: { [string]: number }, team: string? }

-- Config.Battle with every field the menu reads, filled in when missing.
function BladesMenu.battleConfig(config: any): any
	local B = (config and config.Battle) or {}
	local min = if type(B.MinTeamSize) == "number" then B.MinTeamSize else 1
	local max = if type(B.MaxTeamSize) == "number" then math.max(B.MaxTeamSize, min) else math.max(8, min)
	return {
		teams = if type(B.Teams) == "table" and #B.Teams > 0 then B.Teams else { "Red", "Blue" },
		colors = if type(B.Colors) == "table" then B.Colors else {},
		min = min,
		max = max,
		default = math.clamp(if type(B.TeamSize) == "number" then B.TeamSize else 4, min, max),
		cooldown = if type(B.Cooldown) == "number" then B.Cooldown else 1,
	}
end

-- The line that says how the battle stands (pure).
function BladesMenu.battleText(config: any, state: BattleState): string
	if not state.running then
		return "No battle running. Choose how many bots a side, then start one."
	end
	local teams = BladesMenu.battleConfig(config).teams
	local function score(team: string): number
		return math.floor((state.scores[team] or 0) + 0.5)
	end
	local tally
	if #teams == 2 then
		tally = string.format("%s %d : %d %s", teams[1], score(teams[1]), score(teams[2]), teams[2])
	else
		local parts = {}
		for _, team in teams do
			table.insert(parts, string.format("%s %d", team, score(team)))
		end
		tally = table.concat(parts, ", ")
	end
	local size = if state.size then string.format(", %d a side", state.size) else ""
	local who = if state.team then "You fight for " .. state.team .. "." else "You are watching: join a side to fight."
	return string.format("Battle on%s.  %s.  %s", size, tally, who)
end

-- Construction ---------------------------------------------------------------------------

local OPTION_TEXT = {
	DirectionSensitivity = {
		title = "Direction sensitivity",
		help = "How far the mouse must move to pick a strike or guard side. Higher: a smaller flick picks it.",
	},
	FieldOfView = {
		title = "Field of view",
		help = "How much of the world you see, in degrees. Your arms and weapon keep their size.",
	},
}
BladesMenu.OptionText = OPTION_TEXT

local PAD = 18
local HEADER = 46
local FOOTER = 30
local GAP = 10
local STAT_H = 27

function BladesMenu.new(deps: any): any
	local self: any = setmetatable({}, BladesMenu)
	self.deps = deps
	self.config = deps.config
	self.weapons = deps.weapons
	self.opt = deps.options
	self.now = 0
	self.open = false
	self.tab = "Loadout"
	self.inputMode = "KeyboardAndMouse"
	self.connections = {}
	self.ranges = self.opt.ranges(self.config)
	self.values = {}
	for _, name in self.opt.Names do
		self.values[name] = self.ranges[name].Default
	end
	self.touched = {}
	self.dirty = false
	self.lastSave = -math.huge
	self.saves = 0
	self.fighterList = {} :: { Fighter }
	self.selectedKey = nil :: any
	self.pending = {} :: { any }
	self.lastSend = -math.huge
	self.sent = 0
	self.focus = nil :: string?
	self.drag = nil :: any
	self.hold = nil :: any -- a held arrow key / d-pad / stick: { dir, wait }
	self.noteUntil = 0
	self.listAt = -math.huge
	self.battleCfg = BladesMenu.battleConfig(self.config)
	self.battle = { running = false, size = nil, scores = {}, team = nil } :: BattleState
	self.battleSize = self.battleCfg.default -- the size Start asks for
	self.battleSizeTouched = false
	self.lastBattleSend = -math.huge
	self.battleSent = 0

	local root = make("Frame", {
		Name = "BladesMenu",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Parent = deps.parent,
	})
	self.root = root

	-- frees the mouse in first person while the menu is up
	self.modal = button({
		Name = "MouseFree",
		Modal = true,
		Visible = false,
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(1, 1),
		Text = "",
		Selectable = false,
		Parent = root,
	})

	-- the small corner button: opens and closes it on any device
	self.cornerButton = button({
		Name = "MenuButton",
		Position = UDim2.fromOffset(16, 16),
		Size = UDim2.fromOffset(96, 26),
		BackgroundTransparency = 0.35,
		FontFace = SANS,
		TextSize = 16,
		TextColor3 = COLOURS.parchmentDim,
		Text = "M  Menu",
		Parent = root,
	}, { corner(3), stroke(COLOURS.brassDim, 1, 0.3) })
	self.cornerScale = make("UIScale", { Parent = self.cornerButton })
	table.insert(self.connections, self.cornerButton.Activated:Connect(function()
		self:toggle()
	end))

	local panel = make("Frame", {
		Name = "Panel",
		Size = UDim2.fromOffset(BladesMenu.PanelWidth, BladesMenu.PanelHeight),
		BackgroundColor3 = COLOURS.iron,
		BackgroundTransparency = 0.08,
		Active = true,
		Visible = false,
		Parent = root,
	}, { corner(6), stroke(COLOURS.brassDim, 1.5, 0.1) })
	self.panel = panel
	self.panelScale = make("UIScale", { Parent = panel })

	-- header: tabs, close
	self.tabs = {}
	for i, name in { "Loadout", "Options", "Battle" } do
		local b = button({
			Name = "Tab" .. name,
			Position = UDim2.fromOffset(PAD + (i - 1) * 128, 8),
			Size = UDim2.fromOffset(120, 32),
			BackgroundTransparency = 1,
			FontFace = SERIF,
			TextSize = 19,
			Text = string.upper(name),
			Parent = panel,
		})
		local underline = make("Frame", {
			Name = "Underline",
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(0.5, 0, 1, 2),
			Size = UDim2.new(0.8, 0, 0, 2),
			BackgroundColor3 = COLOURS.brass,
			Parent = b,
		})
		self.tabs[name] = { button = b, underline = underline }
		table.insert(self.connections, b.Activated:Connect(function()
			self:setTab(name)
		end))
	end
	self.closeButton = button({
		Name = "Close",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -PAD, 0, 10),
		Size = UDim2.fromOffset(110, 28),
		BackgroundColor3 = COLOURS.ironEdge,
		BackgroundTransparency = 0.45,
		FontFace = SANS,
		TextSize = 16,
		TextColor3 = COLOURS.parchmentDim,
		Text = "M  Close",
		Parent = panel,
	}, { corner(3), stroke(COLOURS.brassDim, 1, 0.3) })
	table.insert(self.connections, self.closeButton.Activated:Connect(function()
		self:setOpen(false)
	end))
	make("Frame", {
		Name = "HeaderRule",
		Position = UDim2.fromOffset(PAD, HEADER),
		Size = UDim2.new(1, -2 * PAD, 0, 1),
		BackgroundColor3 = COLOURS.brassDim,
		BackgroundTransparency = 0.3,
		Parent = panel,
	})

	local function page(name: string): ScrollingFrame
		return make("ScrollingFrame", {
			Name = name .. "Page",
			Position = UDim2.fromOffset(PAD, HEADER + 10),
			-- the content keeps to the padding; the scroll bar runs in it
			Size = UDim2.new(1, -2 * PAD + 12, 1, -(HEADER + 10 + FOOTER)),
			BackgroundTransparency = 1,
			ScrollBarThickness = 6,
			ScrollBarImageColor3 = COLOURS.brassDim,
			ScrollingDirection = Enum.ScrollingDirection.Y,
			CanvasSize = UDim2.fromOffset(0, 0),
			Selectable = false,
			Parent = panel,
		})
	end
	self.pages = { Loadout = page("Loadout"), Options = page("Options"), Battle = page("Battle") }

	self.status = label({
		Name = "Status",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, PAD, 1, -6),
		Size = UDim2.new(1, -2 * PAD, 0, 20),
		TextSize = 15,
		TextColor3 = COLOURS.ash,
		Text = "",
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = panel,
	})

	self:_buildLoadout()
	self:_buildOptions()
	self:_buildBattle()

	-- input: the menu's keys, and a sink for everything combat binds
	local ctxParent = deps.contextParent
	local ctx = make("InputContext", { Name = "BladesMenuContext", Priority = 3500, Sink = false })
	local toggleAction = make("InputAction", { Name = "Menu", Type = Enum.InputActionType.Bool }, nil)
	for i, key in BladesMenu.ToggleKeys do
		make("InputBinding", { Name = "Key" .. i, KeyCode = key, Parent = toggleAction })
	end
	toggleAction.Parent = ctx
	local backAction = make("InputAction", { Name = "Back", Type = Enum.InputActionType.Bool }, nil)
	for i, key in BladesMenu.BackKeys do
		make("InputBinding", { Name = "Key" .. i, KeyCode = key, Parent = backAction })
	end
	backAction.Parent = ctx
	self.context, self.toggleAction, self.backAction = ctx, toggleAction, backAction
	table.insert(self.connections, toggleAction.Pressed:Connect(function()
		self:toggle()
	end))
	table.insert(self.connections, backAction.Pressed:Connect(function()
		if self.open then
			self:setOpen(false)
		end
	end))
	local sink = make("InputContext", { Name = "BladesMenuSink", Priority = 3000, Sink = true, Enabled = false })
	for kind, keys in BladesMenu.sinkKeys(deps.combatContext) do
		local a = make("InputAction", { Name = "Block" .. kind.Name, Type = kind }, nil)
		for i, key in keys do
			make("InputBinding", { Name = "Key" .. i, KeyCode = key, Parent = a })
		end
		a.Parent = sink
	end
	self.sink = sink
	if ctxParent then
		ctx.Parent = ctxParent
		sink.Parent = ctxParent
	end

	-- slider keys, drags and the stick
	table.insert(self.connections, UserInputService.InputBegan:Connect(function(input)
		self:_inputBegan(input)
	end))
	table.insert(self.connections, UserInputService.InputChanged:Connect(function(input)
		self:_inputChanged(input)
	end))
	table.insert(self.connections, UserInputService.InputEnded:Connect(function(input)
		self:_inputEnded(input)
	end))
	table.insert(self.connections, UserInputService.WindowFocusReleased:Connect(function()
		self.drag, self.hold = nil, nil
	end))
	table.insert(self.connections, root:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		self:layout()
	end))

	self:setTab("Loadout")
	self:setInputMode("KeyboardAndMouse")
	self:layout()
	self:_paintOptions()
	self:_paintBattle()
	return self
end

-- Loadout tab ----------------------------------------------------------------------------

local function statRows(parent: Instance, rows: { StatRow }, y0: number): { any }
	local out = {}
	for i, row in rows do
		local y = y0 + (i - 1) * STAT_H
		local name = label({
			Name = "Label" .. i,
			Position = UDim2.fromOffset(12, y),
			Size = UDim2.fromOffset(64, 22),
			TextSize = 16,
			TextColor3 = COLOURS.parchmentDim,
			Text = row.label,
			Parent = parent,
		})
		local back = make("Frame", {
			Name = "Bar" .. i,
			Position = UDim2.fromOffset(80, y + 8),
			Size = UDim2.new(1, -80 - 66, 0, 7),
			BackgroundColor3 = COLOURS.ironEdge,
			BackgroundTransparency = 0.2,
			Parent = parent,
		}, { corner(2) })
		local fill = make("Frame", {
			Name = "Fill",
			Size = UDim2.fromScale(math.clamp(row.fill, 0, 1), 1),
			BackgroundColor3 = COLOURS.brass,
			BackgroundTransparency = 0.1,
			Parent = back,
		}, { corner(2) })
		-- where the default weapon (or no armour) stands on this bar
		local tick = make("Frame", {
			Name = "Ref",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(math.clamp(row.ref, 0, 1), 0.5),
			Size = UDim2.new(0, 2, 1, 6),
			BackgroundColor3 = COLOURS.parchment,
			BackgroundTransparency = 0.25,
			Visible = row.ref > 0 and row.ref < 1,
			ZIndex = 2,
			Parent = back,
		})
		local value = label({
			Name = "Value" .. i,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, -10, 0, y),
			Size = UDim2.fromOffset(56, 22),
			FontFace = SANS_BOLD,
			TextSize = 16,
			TextXAlignment = Enum.TextXAlignment.Right,
			TextColor3 = if row.compare > 0 then COLOURS.brass elseif row.compare < 0 then COLOURS.ash else COLOURS.parchment,
			Text = row.text,
			Parent = parent,
		})
		out[i] = { label = name, bar = back, fill = fill, tick = tick, value = value }
	end
	return out
end

local function card(parent: Instance, name: string, title: string, rows: { StatRow }, height: number): any
	local s = stroke(COLOURS.ironEdge, 1, 0)
	local b = button({
		Name = name,
		Size = UDim2.fromOffset(200, height),
		BackgroundColor3 = COLOURS.iron,
		BackgroundTransparency = 0.25,
		Text = "",
		Parent = parent,
	}, { corner(4), s })
	local titleLabel = label({
		Name = "Title",
		Position = UDim2.fromOffset(12, 8),
		Size = UDim2.new(1, -24 - 84, 0, 26),
		FontFace = SERIF,
		TextSize = 19,
		Text = title,
		Parent = b,
	})
	local tag = label({
		Name = "Tag",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -10, 0, 10),
		Size = UDim2.fromOffset(84, 22),
		FontFace = SANS_BOLD,
		TextSize = 15,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = COLOURS.brass,
		Text = "",
		Parent = b,
	})
	return { button = b, stroke = s, title = titleLabel, tag = tag, rows = statRows(b, rows, 44), height = height }
end

function BladesMenu:_buildLoadout()
	local pageFrame = self.pages.Loadout
	local function heading(name: string, text: string): TextLabel
		return label({ Name = name, Size = UDim2.fromOffset(300, 24), FontFace = SERIF, TextSize = 17, TextColor3 = COLOURS.brass, Text = text, Parent = pageFrame })
	end
	self.fighterHeading = heading("FighterHeading", "Equip")
	self.fighterButtons = {}
	self.summary = label({
		Name = "Summary",
		Size = UDim2.fromOffset(300, 22),
		TextSize = 17,
		TextColor3 = COLOURS.parchmentDim,
		Text = "",
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = pageFrame,
	})
	self.weaponHeading = heading("WeaponHeading", "Weapon")
	self.weaponNote = label({
		Name = "WeaponNote",
		AnchorPoint = Vector2.new(1, 0),
		Size = UDim2.fromOffset(300, 24),
		TextSize = 15,
		TextColor3 = COLOURS.ash,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = "white mark: the " .. tostring(self.config.DefaultWeapon),
		Parent = pageFrame,
	})
	self.weaponCards = {}
	local rows = BladesMenu.weaponRows(self.config, self.weapons)
	for _, name in BladesMenu.weaponNames(self.config) do
		local c = card(pageFrame, "Weapon" .. name, name, rows[name], 44 + 5 * STAT_H + 6)
		c.value = name
		table.insert(self.weaponCards, c)
		table.insert(self.connections, c.button.Activated:Connect(function()
			self:choose("Weapon", name)
		end))
	end
	self.armorHeading = heading("ArmorHeading", "Armour")
	self.armorCards = {}
	for _, a in BladesMenu.armorCards(self.config) do
		local c = card(pageFrame, "Armor" .. a.name, a.name, a.rows, 44 + 3 * STAT_H + 6)
		c.value = a.set
		table.insert(self.armorCards, c)
		table.insert(self.connections, c.button.Activated:Connect(function()
			self:choose("Armor", a.set)
		end))
	end
end

-- Rebuilds the row of fighter buttons when who is there has changed.
function BladesMenu:refreshFighters()
	local list: { Fighter } = if self.deps.fighters then self.deps.fighters() else {}
	self.listAt = self.now
	local same = #list == #self.fighterList
	if same then
		for i, f in list do
			local old = self.fighterList[i]
			if old.key ~= f.key or old.label ~= f.label then
				same = false
				break
			end
		end
	end
	self.fighterList = list
	local present = false
	for _, f in list do
		if f.key == self.selectedKey then
			present = true
		end
	end
	if not present then
		self.selectedKey = if list[1] then list[1].key else nil
	end
	if not same then
		for _, b in self.fighterButtons do
			b:Destroy()
		end
		self.fighterButtons = {}
		for i, f in list do
			local b = button({
				Name = "Fighter" .. i,
				Size = UDim2.fromOffset(120, 34),
				BackgroundColor3 = COLOURS.ironEdge,
				BackgroundTransparency = 0.5,
				FontFace = SANS_BOLD,
				TextSize = 17,
				Text = f.label,
				Parent = self.pages.Loadout,
			}, { corner(3), stroke(COLOURS.brassDim, 1, 0.3) })
			local key = f.key
			table.insert(self.connections, b.Activated:Connect(function()
				self:selectFighter(key)
			end))
			self.fighterButtons[i] = b
		end
		self:_layoutPages()
	end
end

function BladesMenu:selectFighter(key: any)
	self.selectedKey = key
	self:_paintLoadout()
end

function BladesMenu:selected(): Fighter?
	for _, f in self.fighterList do
		if f.key == self.selectedKey then
			return f
		end
	end
	return nil
end

local function pendingFor(self: any, kind: string, model: Model?): any
	for _, p in self.pending do
		if p.kind == kind and p.model == model then
			return p
		end
	end
	return nil
end

-- A card was clicked: ask the server for `value` on the selected fighter. The
-- card is only marked once the attribute says so.
function BladesMenu:choose(kind: string, value: string)
	local f = self:selected()
	local model = f and f.model
	if not f or not model then
		self:note("Nobody to equip right now.")
		return
	end
	if not self.sendLoadout then
		self:note("The server does not take loadout requests yet.")
		return
	end
	local weapon, armor = BladesMenu.worn(self.config, self.weapons, model)
	local now = if kind == "Weapon" then weapon else armor
	local old = pendingFor(self, kind, model)
	if old then
		table.remove(self.pending, table.find(self.pending, old) :: number)
	end
	if now == value then
		return -- already so: nothing to ask
	end
	table.insert(self.pending, { kind = kind, model = model, own = f.own, value = value, sentAt = nil, label = f.label })
	self:_sendQueued()
	self:_paintLoadout()
end

-- Sends the oldest request not yet sent, if the gap since the last allows.
function BladesMenu:_sendQueued()
	if self.now - self.lastSend < BladesMenu.SendGap or not self.sendLoadout then
		return
	end
	for _, p in self.pending do
		if not p.sentAt then
			p.sentAt = self.now
			self.lastSend = self.now
			self.sent += 1
			self.sendLoadout(p.kind, if p.own then nil else p.model, p.value)
			return
		end
	end
end

-- Options tab ----------------------------------------------------------------------------

function BladesMenu:_buildOptions()
	local pageFrame = self.pages.Options
	self.sliders = {}
	for i, name in self.opt.Names do
		local text = OPTION_TEXT[name]
		local row = make("Frame", { Name = name, BackgroundTransparency = 1, Size = UDim2.fromOffset(300, 120), Parent = pageFrame })
		local title = label({ Name = "Title", Position = UDim2.fromOffset(0, 0), Size = UDim2.new(1, -110, 0, 26), FontFace = SERIF, TextSize = 19, Text = text.title, Parent = row })
		local readout = label({
			Name = "Readout",
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, 0, 0, 0),
			Size = UDim2.fromOffset(100, 26),
			FontFace = SERIF,
			TextSize = 19,
			TextColor3 = COLOURS.brass,
			TextXAlignment = Enum.TextXAlignment.Right,
			Text = "",
			Parent = row,
		})
		local help = label({
			Name = "Help",
			Position = UDim2.fromOffset(0, 28),
			Size = UDim2.new(1, 0, 0, 40),
			TextSize = 16,
			TextColor3 = COLOURS.parchmentDim,
			TextWrapped = true,
			TextYAlignment = Enum.TextYAlignment.Top,
			Text = text.help,
			Parent = row,
		})
		local trackStroke = stroke(COLOURS.brass, 1.5, 1)
		local track = button({
			Name = "Track",
			Position = UDim2.fromOffset(0, 78),
			Size = UDim2.new(1, -112, 0, 30),
			BackgroundTransparency = 1,
			Text = "",
			Parent = row,
		}, { corner(4), trackStroke })
		local rail = make("Frame", {
			Name = "Rail",
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.new(0, 0, 0.5, 0),
			Size = UDim2.new(1, 0, 0, 8),
			BackgroundColor3 = COLOURS.ironEdge,
			Parent = track,
		}, { corner(3), stroke(COLOURS.brassDim, 1, 0.4) })
		local fill = make("Frame", { Name = "Fill", Size = UDim2.fromScale(0, 1), BackgroundColor3 = COLOURS.brass, Parent = rail }, { corner(3) })
		local defaultTick = make("Frame", {
			Name = "Default",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(self.opt.fraction(self.ranges[name].Default, self.ranges[name]), 0.5),
			Size = UDim2.new(0, 2, 1, 8),
			BackgroundColor3 = COLOURS.parchment,
			BackgroundTransparency = 0.3,
			Parent = rail,
		})
		local knob = make("Frame", {
			Name = "Knob",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0, 0.5),
			Size = UDim2.fromOffset(18, 18),
			BackgroundColor3 = COLOURS.parchment,
			ZIndex = 2,
			Parent = rail,
		}, { corner(9), stroke(COLOURS.iron, 1.5, 0.2) })
		local reset = button({
			Name = "Reset",
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, 0, 0, 79),
			Size = UDim2.fromOffset(100, 28),
			BackgroundColor3 = COLOURS.ironEdge,
			BackgroundTransparency = 0.45,
			FontFace = SANS,
			TextSize = 16,
			TextColor3 = COLOURS.parchmentDim,
			Text = "Reset",
			Parent = row,
		}, { corner(3), stroke(COLOURS.brassDim, 1, 0.3) })
		-- the d-pad's left and right move the value, not the selection
		track.NextSelectionLeft, track.NextSelectionRight = track, track
		local s = { name = name, row = row, title = title, readout = readout, help = help, track = track, trackStroke = trackStroke, rail = rail, fill = fill, knob = knob, reset = reset, defaultTick = defaultTick, index = i }
		self.sliders[name] = s
		table.insert(self.connections, track.InputBegan:Connect(function(input)
			local t = input.UserInputType
			if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
				self.focus = name
				self.drag = { name = name, input = if t == Enum.UserInputType.Touch then input else nil }
				self:dragTo(name, input.Position.X)
			end
		end))
		table.insert(self.connections, track.SelectionGained:Connect(function()
			self.focus = name
			self:_paintOptions()
		end))
		table.insert(self.connections, reset.Activated:Connect(function()
			self:resetOption(name)
		end))
	end
	self.saveNote = label({
		Name = "SaveNote",
		Size = UDim2.fromOffset(300, 22),
		TextSize = 15,
		TextColor3 = COLOURS.ash,
		TextWrapped = true,
		Text = "",
		Parent = pageFrame,
	})
end

-- Sets an option (clamped to its range, on a step) and applies it at once.
function BladesMenu:setOption(name: string, value: number)
	local range = self.ranges[name]
	if not range then
		return
	end
	local v = self.opt.clamp(value, range)
	self.touched[name] = true
	if v == self.values[name] then
		return
	end
	self.values[name] = v
	self.dirty = true
	self:_paintOptions()
	if self.deps.onOptions then
		self.deps.onOptions(table.clone(self.values))
	end
end

function BladesMenu:resetOption(name: string)
	local range = self.ranges[name]
	if range then
		self.focus = name
		self:setOption(name, range.Default)
		self:_paintOptions()
	end
end

-- One step up (+1) or down (-1) on the focused slider.
function BladesMenu:nudge(steps: number)
	local name = self.focus
	if not self.open or self.tab ~= "Options" or not name or not self.ranges[name] then
		return
	end
	self:setOption(name, self.opt.nudge(self.values[name], self.ranges[name], steps))
end

-- The slider's value at screen x (the same space as AbsolutePosition).
function BladesMenu:dragTo(name: string, x: number)
	local s = self.sliders[name]
	if not s then
		return
	end
	local rail = s.rail
	local w = rail.AbsoluteSize.X
	if w <= 0 then
		return
	end
	self:setOption(name, self.opt.fromFraction((x - rail.AbsolutePosition.X) / w, self.ranges[name]))
end

-- A value the server has kept for this player. Taken unless the player has
-- already moved that slider this session.
function BladesMenu:adopt(name: string, value: any)
	local range = self.ranges[name]
	if not range or self.touched[name] or type(value) ~= "number" then
		return
	end
	local v = self.opt.clamp(value, range)
	if v == self.values[name] then
		return
	end
	self.values[name] = v
	self:_paintOptions()
	if self.deps.onOptions then
		self.deps.onOptions(table.clone(self.values))
	end
end

function BladesMenu:value(name: string): number
	return self.values[name]
end

function BladesMenu:_save()
	if not self.dirty or not self.saveSettings then
		return
	end
	self.dirty = false
	self.lastSave = self.now
	self.saves += 1
	self.saveSettings(table.clone(self.values))
end

-- Battle tab -----------------------------------------------------------------------------------

local BATTLE_BUTTON_W = 180
local BATTLE_BUTTON_H = 34

function BladesMenu:_buildBattle()
	local pageFrame = self.pages.Battle
	local B = self.battleCfg
	local function heading(name: string, text: string): TextLabel
		return label({ Name = name, Size = UDim2.fromOffset(300, 24), FontFace = SERIF, TextSize = 17, TextColor3 = COLOURS.brass, Text = text, Parent = pageFrame })
	end
	local function action(name: string, text: string, width: number?): any
		local s = stroke(COLOURS.brassDim, 1, 0.3)
		local b = button({
			Name = name,
			Size = UDim2.fromOffset(width or BATTLE_BUTTON_W, BATTLE_BUTTON_H),
			BackgroundColor3 = COLOURS.ironEdge,
			BackgroundTransparency = 0.45,
			TextSize = 17,
			Text = text,
			Parent = pageFrame,
		}, { corner(3), s })
		return { button = b, stroke = s, enabled = true }
	end
	self.battleHeading = heading("BattleHeading", "Team battle")
	self.battleLine = label({
		Name = "BattleState",
		Size = UDim2.fromOffset(300, 22),
		TextSize = 17,
		TextColor3 = COLOURS.parchment,
		Text = "",
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = pageFrame,
	})
	self.sizeHeading = heading("SizeHeading", "Bots per team")
	self.sizeDown = action("SizeDown", "-", 44)
	self.sizeValue = label({
		Name = "SizeValue",
		Size = UDim2.fromOffset(48, BATTLE_BUTTON_H),
		FontFace = SERIF,
		TextSize = 19,
		TextColor3 = COLOURS.brass,
		TextXAlignment = Enum.TextXAlignment.Center,
		Text = "",
		Parent = pageFrame,
	})
	self.sizeUp = action("SizeUp", "+", 44)
	self.sizeNote = label({
		Name = "SizeNote",
		Size = UDim2.fromOffset(300, BATTLE_BUTTON_H),
		TextSize = 15,
		TextColor3 = COLOURS.ash,
		Text = string.format("%d to %d a side; used when a battle starts.", B.min, B.max),
		Parent = pageFrame,
	})
	self.startButton = action("Start", "Start battle")
	self.stopButton = action("Stop", "Stop battle")
	self.joinHeading = heading("JoinHeading", "Join the fight")
	self.joinButtons = {}
	for _, team in B.teams do
		local j = action("Join" .. team, "Join " .. team)
		j.team = team
		table.insert(self.joinButtons, j)
		table.insert(self.connections, j.button.Activated:Connect(function()
			self:battleRequest("Join", team)
		end))
	end
	self.leaveButton = action("Leave", "Leave")
	self.battleNote = label({
		Name = "BattleNote",
		Size = UDim2.fromOffset(300, 44),
		TextSize = 15,
		TextColor3 = COLOURS.ash,
		TextWrapped = true,
		TextYAlignment = Enum.TextYAlignment.Top,
		Text = "Joining takes the place of one of that side's bots. Teammates' blades pass through each other.",
		Parent = pageFrame,
	})
	table.insert(self.connections, self.sizeDown.button.Activated:Connect(function()
		self:stepBattleSize(-1)
	end))
	table.insert(self.connections, self.sizeUp.button.Activated:Connect(function()
		self:stepBattleSize(1)
	end))
	table.insert(self.connections, self.startButton.button.Activated:Connect(function()
		self:battleRequest("Start", self.battleSize)
	end))
	table.insert(self.connections, self.stopButton.button.Activated:Connect(function()
		self:battleRequest("Stop")
	end))
	table.insert(self.connections, self.leaveButton.button.Activated:Connect(function()
		self:battleRequest("Leave")
	end))
end

-- One more (+1) or one fewer (-1) bot a side for the next Start.
function BladesMenu:stepBattleSize(steps: number)
	local B = self.battleCfg
	self.battleSizeTouched = true
	self.battleSize = math.clamp(self.battleSize + steps, B.min, B.max)
	self:_paintBattle()
end

-- What the server says is so: whether a battle runs, its size, the kills of
-- each team and the side we fight for (nil: not in it).
function BladesMenu:setBattleState(state: any)
	local s = if type(state) == "table" then state else {}
	local scores = {}
	if type(s.scores) == "table" then
		for team, v in s.scores do
			if type(v) == "number" then
				scores[team] = v
			end
		end
	end
	local size = if type(s.size) == "number" and s.size == s.size then s.size else nil
	self.battle = {
		running = s.running == true,
		size = size,
		scores = scores,
		team = if type(s.team) == "string" and s.team ~= "" then s.team else nil,
	}
	-- the stepper follows the server's size until the player picks one
	if size and not self.battleSizeTouched then
		self.battleSize = math.clamp(round(size), self.battleCfg.min, self.battleCfg.max)
	end
	self:_paintBattle()
end

-- Asks the server for a battle change; refused here, with a word in the
-- status line, when it could do nothing or comes too soon after the last.
function BladesMenu:battleRequest(kind: string, value: any?): boolean
	local st = self.battle
	if not self.sendBattle then
		self:note("The battle server is unavailable.")
		return false
	end
	if kind == "Start" and st.running then
		self:note("A battle is already running: stop it first to start a new one.")
		return false
	elseif kind == "Stop" and not st.running then
		self:note("No battle is running.")
		return false
	elseif kind == "Join" then
		if not st.running then
			self:note("Start a battle first, then join a side.")
			return false
		elseif st.team == value then
			self:note("You already fight for " .. tostring(value) .. ".")
			return false
		end
	elseif kind == "Leave" and not st.team then
		self:note("You are not in the battle.")
		return false
	end
	-- the server takes one request per Cooldown; a little more, for the trip
	if self.now - self.lastBattleSend < self.battleCfg.cooldown + 0.1 then
		self:note("One moment: one battle request a second.")
		return false
	end
	self.lastBattleSend = self.now
	self.battleSent += 1
	self.sendBattle(kind, value)
	if kind == "Start" then
		self:note(string.format("Starting a battle, %d a side...", value))
	elseif kind == "Stop" then
		self:note("Stopping the battle...")
	elseif kind == "Join" then
		self:note("Joining " .. tostring(value) .. "...")
	else
		self:note("Leaving the battle...")
	end
	return true
end

function BladesMenu:_paintBattle()
	if not self.battleLine then
		return
	end
	local st, B = self.battle, self.battleCfg
	local usable = self.sendBattle ~= nil
	self.battleLine.Text = BladesMenu.battleText(self.config, st)
	self.sizeValue.Text = tostring(self.battleSize)
	local function paint(a: any, enabled: boolean, colour: Color3?, marked: boolean?)
		a.enabled = enabled
		a.button.TextColor3 = if not enabled then COLOURS.ash elseif marked then COLOURS.brass else colour or COLOURS.parchment
		a.button.BackgroundTransparency = if marked then 0.1 else 0.45
		a.stroke.Color = if marked then COLOURS.brass else colour or COLOURS.brassDim
		a.stroke.Thickness = if marked then 2 else 1
		a.stroke.Transparency = if enabled or marked then 0.1 else 0.6
	end
	paint(self.sizeDown, self.battleSize > B.min)
	paint(self.sizeUp, self.battleSize < B.max)
	paint(self.startButton, usable and not st.running)
	paint(self.stopButton, usable and st.running)
	for _, j in self.joinButtons do
		local mine = st.team == j.team
		j.button.Text = if mine then "On " .. j.team .. " (you)" else "Join " .. j.team
		local colour = B.colors[j.team]
		paint(j, usable and st.running and not mine, if typeof(colour) == "Color3" then colour:Lerp(COLOURS.parchment, 0.3) else nil, mine)
	end
	paint(self.leaveButton, usable and st.team ~= nil)
	if not usable and self.tab == "Battle" and self.now >= self.noteUntil then
		self.status.Text = "Battle: the battle server is unavailable."
	end
end

-- Wiring -----------------------------------------------------------------------------------

function BladesMenu:setLoadoutSender(fn: any)
	self.sendLoadout = fn
	self:_paintLoadout()
end

function BladesMenu:setSettingsSaver(fn: any)
	self.saveSettings = fn
	self:_paintOptions()
end

function BladesMenu:setBattleSender(fn: any)
	self.sendBattle = fn
	self:_paintBattle()
end

function BladesMenu:note(text: string, seconds: number?)
	self.status.Text = text
	self.noteUntil = self.now + (seconds or 3)
end

function BladesMenu:setTab(name: string)
	if not self.pages[name] then
		return
	end
	self.tab = name
	for n, t in self.tabs do
		local on = n == name
		t.button.TextColor3 = if on then COLOURS.brass else COLOURS.ash
		t.underline.Visible = on
		self.pages[n].Visible = on
	end
	if name ~= "Options" then
		self.drag, self.hold = nil, nil
	end
	if name == "Battle" then
		self:_paintBattle()
	end
	self:_selectFirst()
end

-- With a gamepad, something in the menu is always selected.
function BladesMenu:_selectFirst()
	if not self.open or self.inputMode ~= "Gamepad" then
		return
	end
	local first = if self.tab == "Options"
		then self.sliders[self.opt.Names[1]].track
		elseif self.tab == "Battle" then self.startButton.button
		else (self.fighterButtons[1] or self.weaponCards[1].button)
	pcall(function()
		GuiService.SelectedObject = first
	end)
end

function BladesMenu:setOpen(open: boolean)
	if open == self.open then
		return
	end
	self.open = open
	self.panel.Visible = open
	self.modal.Visible = open
	self.sink.Enabled = open
	self.cornerButton.Visible = not open
	self.drag, self.hold = nil, nil
	if open then
		self:refreshFighters()
		self:layout()
		self:setTab(self.tab)
		self:_paintLoadout()
		self:_paintOptions()
		self:_paintBattle()
		if self.inputMode == "Touch" and self.deps.touchControls then
			self.touchWas = self.deps.touchControls(false)
		end
	else
		self.focus = nil
		pcall(function()
			local sel = GuiService.SelectedObject
			if sel and sel:IsDescendantOf(self.root) then
				GuiService.SelectedObject = nil
			end
		end)
		if self.touchWas ~= nil and self.deps.touchControls then
			self.deps.touchControls(self.touchWas)
		end
		self.touchWas = nil
		self:_save() -- on close, whatever the gap
	end
	if self.deps.onOpen then
		self.deps.onOpen(open)
	end
end

function BladesMenu:toggle()
	self:setOpen(not self.open)
end

-- Combat input must not reach the fight while this is true.
function BladesMenu:blocksCombat(): boolean
	return self.open
end

function BladesMenu:setInputMode(mode: string)
	self.inputMode = mode
	local key = UserInputService:GetStringForKeyCode(Enum.KeyCode.M)
	key = if key ~= "" then key else "M"
	if mode == "Touch" then
		self.cornerButton.Text, self.closeButton.Text = "Menu", "Close"
	elseif mode == "Gamepad" then
		self.cornerButton.Text, self.closeButton.Text = "Y  Menu", "B  Close"
	else
		self.cornerButton.Text, self.closeButton.Text = key .. "  Menu", key .. "  Close"
	end
	self:layout()
	self:_selectFirst()
end

-- Input --------------------------------------------------------------------------------------

local LEFT = { [Enum.KeyCode.Left] = true, [Enum.KeyCode.DPadLeft] = true }
local RIGHT = { [Enum.KeyCode.Right] = true, [Enum.KeyCode.DPadRight] = true }
local REPEAT_DELAY, REPEAT_EVERY = 0.35, 0.07

function BladesMenu:_padFocus()
	-- a gamepad's selection is its focus
	local ok, sel = pcall(function()
		return GuiService.SelectedObject
	end)
	if ok and sel then
		for name, s in self.sliders do
			if s.track == sel then
				self.focus = name
			end
		end
	end
end

function BladesMenu:_inputBegan(input: InputObject)
	if not self.open then
		return
	end
	local dir = if LEFT[input.KeyCode] then -1 elseif RIGHT[input.KeyCode] then 1 else 0
	if dir ~= 0 then
		self:_padFocus()
		self:nudge(dir)
		self.hold = { dir = dir, key = input.KeyCode, wait = REPEAT_DELAY }
	end
end

function BladesMenu:_inputChanged(input: InputObject)
	if not self.open then
		return
	end
	local drag = self.drag
	if drag then
		local t = input.UserInputType
		if (t == Enum.UserInputType.MouseMovement and not drag.input) or (t == Enum.UserInputType.Touch and input == drag.input) then
			self:dragTo(drag.name, input.Position.X)
		end
	end
	if input.KeyCode == Enum.KeyCode.Thumbstick1 then
		local x = input.Position.X
		local dir = if x > 0.6 then 1 elseif x < -0.6 then -1 else 0
		local held = self.hold and self.hold.key == Enum.KeyCode.Thumbstick1
		if dir == 0 then
			if held then
				self.hold = nil
			end
		elseif not (held and self.hold.dir == dir) then
			self:_padFocus()
			self:nudge(dir)
			self.hold = { dir = dir, key = Enum.KeyCode.Thumbstick1, wait = REPEAT_DELAY }
		end
	end
end

function BladesMenu:_inputEnded(input: InputObject)
	local t = input.UserInputType
	if self.drag and (t == Enum.UserInputType.MouseButton1 or (t == Enum.UserInputType.Touch and input == self.drag.input)) then
		self.drag = nil
	end
	if self.hold and self.hold.key == input.KeyCode then
		self.hold = nil
	end
end

-- Per frame -----------------------------------------------------------------------------------

function BladesMenu:update(dt: number)
	self.now += dt
	-- held arrow keys repeat
	local hold = self.hold
	if hold and self.open then
		hold.wait -= dt
		while hold.wait <= 0 do
			hold.wait += REPEAT_EVERY
			self:nudge(hold.dir)
		end
	end
	-- loadout requests: confirmed by the attribute, or given up
	for i = #self.pending, 1, -1 do
		local p = self.pending[i]
		local weapon, armor = BladesMenu.worn(self.config, self.weapons, p.model)
		local now = if p.kind == "Weapon" then weapon else armor
		if not p.model.Parent then
			table.remove(self.pending, i)
		elseif now == p.value then
			table.remove(self.pending, i)
		elseif p.sentAt and self.now - p.sentAt > BladesMenu.PendingTimeout then
			table.remove(self.pending, i)
			self:note(string.format("%s: no change (%s %s)", p.label, if p.kind == "Weapon" then "weapon" else "armour", if p.value == "" then "none" else p.value))
		end
	end
	self:_sendQueued()
	-- options: saved at most once per SaveGap
	if self.dirty and self.now - self.lastSave >= BladesMenu.SaveGap then
		self:_save()
	end
	if self.now >= self.noteUntil and self.status.Text ~= "" then
		self.status.Text = ""
	end
	if self.open then
		if self.now - self.listAt > 0.5 then
			self:refreshFighters()
		end
		self:_paintLoadout()
		if self.tab == "Battle" then
			self:_paintBattle()
		end
	end
end

function BladesMenu:_paintLoadout()
	local f = self:selected()
	local model = f and f.model
	local weapon, armor = BladesMenu.worn(self.config, self.weapons, model)
	for i, b in self.fighterButtons do
		local fi = self.fighterList[i]
		local on = fi ~= nil and fi.key == self.selectedKey
		b.BackgroundTransparency = if on then 0.1 else 0.5
		b.TextColor3 = if on then COLOURS.brass else COLOURS.parchmentDim
		local s = b:FindFirstChildOfClass("UIStroke")
		if s then
			s.Color = if on then COLOURS.brass else COLOURS.brassDim
			s.Transparency = if on then 0 else 0.3
		end
	end
	local who = if f then f.label else "Nobody"
	if not model then
		self.summary.Text = if f and f.own then "You are not on the field: choose once you are back." else "Nobody to equip."
	else
		local hum = model:FindFirstChildOfClass("Humanoid")
		local down = hum and hum.Health <= 0
		local carry = if f and f.own then "You carry" else who .. " carries"
		local wear = if f and f.own then "wear" else "wears"
		self.summary.Text = string.format("%s the %s and %s %s.%s", carry, tostring(weapon), wear, if armor == "" then "no armour" else armor, if down and f and f.own then " (down: wait for the respawn)" else "")
	end
	local usable = model ~= nil and self.sendLoadout ~= nil
	local pulse = 0.5 + 0.5 * math.sin(self.now * 9)
	local function paint(cards: { any }, kind: string, current: string?)
		local p = pendingFor(self, kind, model)
		for _, c in cards do
			local on = current == c.value
			local waiting = p ~= nil and p.value == c.value
			c.stroke.Color = if on or waiting then COLOURS.brass else COLOURS.ironEdge
			c.stroke.Thickness = if on then 2.5 elseif waiting then 2 else 1
			c.stroke.Transparency = if waiting then 0.15 + 0.6 * pulse else 0
			c.button.BackgroundTransparency = if on then 0.05 else 0.25
			c.title.TextColor3 = if not usable then COLOURS.ash elseif on then COLOURS.brass else COLOURS.parchment
			c.tag.Text = if on then (if kind == "Weapon" then "CARRIED" else "WORN") elseif waiting then "ASKING" else ""
			c.tag.TextColor3 = if waiting then COLOURS.parchmentDim else COLOURS.brass
			c.marked, c.waiting = on, waiting
		end
	end
	paint(self.weaponCards, "Weapon", weapon)
	paint(self.armorCards, "Armor", armor)
	if not self.sendLoadout and self.now >= self.noteUntil then
		self.status.Text = "Loadout: waiting for the server."
	end
end

function BladesMenu:_paintOptions()
	for name, s in self.sliders do
		local v = self.values[name]
		local f = self.opt.fraction(v, self.ranges[name])
		s.fill.Size = UDim2.fromScale(f, 1)
		s.knob.Position = UDim2.fromScale(f, 0.5)
		s.readout.Text = self.opt.text(name, v)
		local focused = self.focus == name
		s.trackStroke.Transparency = if focused then 0.2 else 1
		s.knob.BackgroundColor3 = if focused then COLOURS.brass else COLOURS.parchment
		s.reset.TextColor3 = if math.abs(v - self.ranges[name].Default) < 1e-9 then COLOURS.ash else COLOURS.parchmentDim
	end
	if self.saveNote then
		self.saveNote.Text = if self.saveSettings
			then "Kept for your next visit. Arrow keys move the slider you last touched."
			else "Applied now; not kept: the server does not take options yet."
	end
end

-- Layout ----------------------------------------------------------------------------------------

-- The panel: centred in the safe area, clear of the HUD's bars (deps.avoid),
-- as large as PanelWidth x PanelHeight allows; a page scrolls if it is
-- taller than the room there is.
function BladesMenu:layout()
	local root = self.root
	local area = root.AbsoluteSize
	if area.X <= 0 or area.Y <= 0 then
		return
	end
	local s = BladesMenu.scaleFor(area)
	self.scale = s
	local edge = round(16 * s)
	local gap = round(8 * s)
	self.cornerScale.Scale = s
	self.cornerButton.Position = UDim2.fromOffset(edge, edge)
	local top, bottom = edge, area.Y - edge
	local origin = root.AbsolutePosition
	if self.deps.avoid then
		for _, g in self.deps.avoid() do
			if typeof(g) == "Instance" and g:IsA("GuiObject") then
				local p, z = g.AbsolutePosition - origin, g.AbsoluteSize
				if z.X > 0 and z.Y > 0 then
					if p.Y + z.Y / 2 > area.Y / 2 then
						bottom = math.min(bottom, p.Y - gap)
					else
						top = math.max(top, p.Y + z.Y + gap)
					end
				end
			end
		end
	end
	local w = math.min(BladesMenu.PanelWidth, (area.X - 2 * edge) / s)
	local h = math.max(math.min(BladesMenu.PanelHeight, (bottom - top) / s), 160)
	self.panelScale.Scale = s
	self.panel.Size = UDim2.fromOffset(round(w), round(h))
	self.panel.Position = UDim2.fromOffset(round((area.X - round(w) * s) / 2), round(top + math.max(0, (bottom - top) - round(h) * s) / 2))
	self.limits = { top = top, bottom = bottom }
	self:_layoutPages()
end

function BladesMenu:_layoutPages()
	local w = self.panel.Size.X.Offset
	local cw = w - 2 * PAD -- (the scroll bar runs in the padding beside it)
	-- loadout
	local y = 0
	self.fighterHeading.Position = UDim2.fromOffset(0, y)
	y += 28
	local n = #self.fighterButtons
	local bw = 120
	if n > 0 then
		local perRow = math.max(1, math.floor((cw + 8) / (bw + 8)))
		for i, b in self.fighterButtons do
			local col, row = (i - 1) % perRow, (i - 1) // perRow
			b.Position = UDim2.fromOffset(col * (bw + 8), y + row * 42)
			b.Size = UDim2.fromOffset(bw, 34)
		end
		y += math.ceil(n / perRow) * 42
	end
	self.summary.Position = UDim2.fromOffset(0, y)
	self.summary.Size = UDim2.fromOffset(cw, 22)
	y += 34
	local function cards(headingLabel: TextLabel, list: { any }, note: TextLabel?)
		headingLabel.Position = UDim2.fromOffset(0, y)
		if note then
			note.Position = UDim2.fromOffset(cw, y)
			note.Size = UDim2.fromOffset(math.max(0, cw - 120), 24)
		end
		y += 30
		local cols = math.clamp(math.floor((cw + GAP) / (200 + GAP)), 1, math.max(1, #list))
		local cardW = math.floor((cw - (cols - 1) * GAP) / cols)
		local rowH = 0
		for i, c in list do
			local col, row = (i - 1) % cols, (i - 1) // cols
			c.button.Position = UDim2.fromOffset(col * (cardW + GAP), y + row * (c.height + GAP))
			c.button.Size = UDim2.fromOffset(cardW, c.height)
			rowH = c.height
		end
		y += math.ceil(#list / cols) * (rowH + GAP) + 6
	end
	cards(self.weaponHeading, self.weaponCards, self.weaponNote)
	cards(self.armorHeading, self.armorCards, nil)
	self.pages.Loadout.CanvasSize = UDim2.fromOffset(0, y)
	-- options
	y = 0
	for _, name in self.opt.Names do
		local s = self.sliders[name]
		s.row.Position = UDim2.fromOffset(0, y)
		s.row.Size = UDim2.fromOffset(cw, 112)
		y += 124
	end
	self.saveNote.Position = UDim2.fromOffset(0, y)
	self.saveNote.Size = UDim2.fromOffset(cw, 44)
	y += 48
	self.pages.Options.CanvasSize = UDim2.fromOffset(0, y)
	-- battle
	y = 0
	local bw2, bh = BATTLE_BUTTON_W, BATTLE_BUTTON_H
	self.battleHeading.Position = UDim2.fromOffset(0, y)
	y += 28
	self.battleLine.Position = UDim2.fromOffset(0, y)
	self.battleLine.Size = UDim2.fromOffset(cw, 22)
	y += 38
	self.sizeHeading.Position = UDim2.fromOffset(0, y)
	y += 30
	self.sizeDown.button.Position = UDim2.fromOffset(0, y)
	self.sizeValue.Position = UDim2.fromOffset(52, y)
	self.sizeUp.button.Position = UDim2.fromOffset(108, y)
	self.sizeNote.Position = UDim2.fromOffset(168, y)
	self.sizeNote.Size = UDim2.fromOffset(math.max(0, cw - 168), bh)
	y += bh + 12
	-- a row of buttons, wrapping when the page is narrow
	local function row(list: { any })
		local perRow = math.max(1, math.floor((cw + 10) / (bw2 + 10)))
		for i, a in list do
			local col, r = (i - 1) % perRow, (i - 1) // perRow
			a.button.Position = UDim2.fromOffset(col * (bw2 + 10), y + r * (bh + 8))
		end
		y += math.ceil(#list / perRow) * (bh + 8) + 8
	end
	row({ self.startButton, self.stopButton })
	self.joinHeading.Position = UDim2.fromOffset(0, y)
	y += 30
	local joins = table.clone(self.joinButtons)
	table.insert(joins, self.leaveButton)
	row(joins)
	self.battleNote.Position = UDim2.fromOffset(0, y)
	self.battleNote.Size = UDim2.fromOffset(cw, 44)
	y += 48
	self.pages.Battle.CanvasSize = UDim2.fromOffset(0, y)
end

function BladesMenu:destroy()
	if self.open then
		self:setOpen(false)
	end
	for _, c in self.connections do
		c:Disconnect()
	end
	self.context:Destroy()
	self.sink:Destroy()
	self.root:Destroy()
end

return BladesMenu

--!strict
-- The fight HUD: health and stamina bars, the guard compass round the
-- crosshair, short combat cues (block, parried, wrong guard, hurt, hit, kill,
-- disarmed) and a controls panel that tucks itself away. Drawn from frames,
-- strokes, gradients and built-in fonts only: no image assets.
--
-- Pure presentation. It reads nothing from the game: BladesClient gathers a
-- plain State table every frame and calls the event functions when the
-- server's Feedback says something happened. Every animation is advanced by
-- update(state, dt), never by its own clock or tweens, so the HUD does the
-- same thing in an Edit-mode test as in play.
--
--   local hud = BladesHud.new({ full = ScreenGui | Frame, safe = ScreenGui | Frame? })
--       full  covers the whole screen: crosshair at its centre, edge flashes
--       safe  the safe area (no top bar, no notch): bars and controls panel;
--             defaults to full
--   hud:update(state, dt)            every frame (see State below)
--   hud:layout(viewport)             rescale for a viewport size; called by
--                                    itself whenever `full` changes size
--   hud:setControls(keys)            key labels { Attack, Stab, Parry, Feint, Help }
--   hud:setInputMode(mode)           "KeyboardAndMouse" | "Gamepad" | "Touch"
--   hud:toggleHelp()  hud:showHelp(seconds?)
--   hud:blocked(guard?, chamber?)    our guard (or chamber) stopped a blow
--   hud:parried(chamber?)            our swing was parried (or chambered)
--   hud:wrongGuard(open, held?)      hit through a guard held on the wrong
--                                    side; `open` lists the guards that would
--                                    have stopped it
--   hud:flinched()                   our windup or parry was knocked out
--   hud:hurt(angle?, damage, maxHp)  we were hit; angle (radians) of the
--                                    attacker from straight ahead, + = right
--   hud:hitConfirmed(damage, name?)  our blow landed
--   hud:killed(damage, name?)        our blow killed
--   hud:disarmed()                   we ran out of stamina blocking
--   hud:disarmedOther(name?)         we disarmed someone
--   hud:finisher(name)               our empowered combo finisher landed
--   hud:finisherTaken(name)          an empowered finisher landed on us
--   hud:notice(text)                 a small passing line above the bars
--   hud:setBattle(state?)            the team battle's scoreboard at the top
--                                    centre (on touch, stacked at the top left
--                                    under the menu button), shown only while
--                                    one runs (see Battle below; nil hides it)
--   hud:setCombos(list)              the named combos for the controls panel
--                                    ({ { name, sequence = { attack, ... } } })
--   hud:destroy()
--
-- Above the crosshair one line names a combo: a finisher that landed (with
-- punch), else the finisher the opponent in front is throwing (danger,
-- pulsing), else the one our own windup would finish (faint brass).
--
-- Guards and strikes use the game's action names: ParryLeft / ParryRight /
-- ParryHigh / ParryLow, and Right / Left / Overhead / Under / Stab.

local BladesHud = {}
BladesHud.__index = BladesHud

export type State = {
	alive: boolean?,
	health: number,
	maxHealth: number,
	stamina: number,
	staminaMax: number,
	regenIn: number?, -- seconds until stamina starts to refill (0: refilling or full)
	regenDelay: number?, -- the whole regen delay, for the delay strip
	disarmedLeft: number?, -- seconds of disarm left (0: armed)
	disarmTime: number?, -- the whole disarm
	parryReady: boolean?, -- a parry pressed now would do something
	directional: boolean?, -- guards have sides (false: one plain parry)
	guard: string?, -- the guard the mouse picks now
	heldGuard: string?, -- the guard being held (own parry action), nil otherwise
	blocking: boolean?, -- the held guard's block window is open
	strike: string?, -- the strike the mouse picks now
	attack: string?, -- own attack in progress
	riposteLeft: number?, -- seconds of riposte window left
	riposteWindow: number?,
	finisher: string?, -- the named combo our attack in windup would finish (a hint, not a promise)
	threat: string?, -- the named combo the opponent in front of us is finishing
	weapon: string?, -- the weapon carried, named small above the right end of the bars
}

export type Combo = { name: string, sequence: { string } }

-- The team battle as the scoreboard shows it: the first two teams, left and
-- right, each in its colour with its kills; our own side marked YOU.
export type Battle = {
	running: boolean?, -- false hides the board, as nil does
	teams: { string }?, -- default { "Red", "Blue" }
	colors: { [string]: Color3 }?,
	scores: { [string]: number }?,
	team: string?, -- the side we fight for
}

export type Keys = { Attack: string, Stab: string, Parry: string, Feint: string, Help: string }

-- Layout is designed at 1080 px tall and scaled by the viewport, within limits
-- so a phone stays readable and a 4K screen does not get a postage stamp.
BladesHud.RefHeight = 1080
BladesHud.RefWidth = 1500
BladesHud.MinScale = 0.75
BladesHud.MaxScale = 2.5

local COLOURS = {
	iron = Color3.fromRGB(19, 17, 15), -- panel and bar backs
	ironEdge = Color3.fromRGB(64, 55, 44),
	parchment = Color3.fromRGB(238, 226, 198), -- text, lit marks
	parchmentDim = Color3.fromRGB(206, 194, 168),
	brass = Color3.fromRGB(206, 168, 94), -- stamina, trim, good news
	brassDim = Color3.fromRGB(128, 104, 62),
	health = Color3.fromRGB(150, 30, 26),
	healthLight = Color3.fromRGB(196, 58, 44),
	chip = Color3.fromRGB(236, 212, 164), -- damage just taken
	danger = Color3.fromRGB(232, 62, 40), -- the one danger accent
	ash = Color3.fromRGB(128, 122, 112), -- disarmed, inactive
}
BladesHud.Colours = COLOURS

local SERIF = Font.new(Font.fromEnum(Enum.Font.Merriweather).Family, Enum.FontWeight.Bold)
local SANS = Font.new(Font.fromEnum(Enum.Font.SourceSans).Family, Enum.FontWeight.SemiBold)
local SANS_BOLD = Font.new(Font.fromEnum(Enum.Font.SourceSans).Family, Enum.FontWeight.Bold)

-- guard -> compass side; side -> screen direction (y down)
local SIDE_OF = { ParryLeft = "Left", ParryRight = "Right", ParryHigh = "High", ParryLow = "Low" }
local DIR = {
	Left = Vector2.new(-1, 0),
	Right = Vector2.new(1, 0),
	High = Vector2.new(0, -1),
	Low = Vector2.new(0, 1),
}
-- the way a strike's blade travels across the screen (the way the mouse was
-- flicked): a Right strike starts on the right and cuts to the left
local TRAVEL = {
	Right = Vector2.new(-1, 0),
	Left = Vector2.new(1, 0),
	Overhead = Vector2.new(0, 1),
	Under = Vector2.new(0, -1),
}
BladesHud.SideOf = SIDE_OF
BladesHud.Travel = TRAVEL

local BRACKET_RADIUS = 22
local CHEVRON_TIP = 13
local CLUSTER_HALF = 150 -- half the widest word shown round the crosshair
local BOARD_SIDE = 172 -- the battle scoreboard: two sides and the gap between
local BOARD_GAP = 16
local BOARD_H = 36
local BOARD_STACK_GAP = 6 -- between the sides when stacked (touch)
local BOARD_TOUCH_TOP = 34 -- on touch: below the menu's corner button (BladesMenu, 16 + 26 tall)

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

local function corner(radius: UDim): UICorner
	return make("UICorner", { CornerRadius = radius })
end

local function stroke(colour: Color3, thickness: number, transparency: number?, border: boolean?): UIStroke
	return make("UIStroke", {
		Color = colour,
		Thickness = thickness,
		Transparency = transparency or 0,
		ApplyStrokeMode = if border then Enum.ApplyStrokeMode.Border else Enum.ApplyStrokeMode.Contextual,
	})
end

local function label(props: { [string]: any }): TextLabel
	props.BackgroundTransparency = 1
	props.TextColor3 = props.TextColor3 or COLOURS.parchment
	props.FontFace = props.FontFace or SANS
	local l = make("TextLabel", props, { stroke(COLOURS.iron, 1.2, 0.35) })
	return l
end

local function at(x: number, y: number): UDim2
	return UDim2.new(0.5, x, 0.5, y)
end

local function clamp01(x: number): number
	return math.clamp(x, 0, 1)
end

-- ease out: fast start, settles
local function out(x: number): number
	x = clamp01(x)
	return 1 - (1 - x) * (1 - x)
end

-- The scale for a viewport (pure; exposed for tests).
function BladesHud.scaleFor(viewport: Vector2): number
	local s = math.min(viewport.Y / BladesHud.RefHeight, viewport.X / BladesHud.RefWidth)
	return math.clamp(s, BladesHud.MinScale, BladesHud.MaxScale)
end

-- Places a chevron's two arms so it points along `d` with its tip `tip` px
-- from the centre (pure; returns centre and rotation of each arm).
function BladesHud.chevronArms(d: Vector2, tip: number, armLength: number): { { pos: Vector2, rot: number } }
	local p = Vector2.new(-d.Y, d.X)
	local tipAt = d * tip
	local arms = {}
	for _, sgn in { -1, 1 } do
		local arm = (-d + p * sgn).Unit
		local c = tipAt + arm * (armLength / 2)
		table.insert(arms, { pos = c, rot = math.deg(math.atan2(arm.Y, arm.X)) })
	end
	return arms
end

-- Edge flash weight for an attacker at `angle` (radians from straight ahead,
-- + = right) on the edge facing `edgeAngle` (top = 0, right = pi/2).
function BladesHud.edgeWeight(angle: number?, edgeAngle: number): number
	if not angle then
		return 0.6
	end
	return 0.25 + 0.75 * math.max(0, math.cos(angle - edgeAngle))
end

-- Fading groups: remembers each element's own transparencies so the whole
-- group can be faded by one alpha.
type FadeEntry = { inst: any, prop: string, base: number }
local function collectFade(root: Instance): { FadeEntry }
	local list: { FadeEntry } = {}
	local function add(inst: Instance)
		if inst:IsA("GuiObject") and (inst :: any).BackgroundTransparency < 1 then
			table.insert(list, { inst = inst, prop = "BackgroundTransparency", base = (inst :: any).BackgroundTransparency })
		end
		if inst:IsA("TextLabel") or inst:IsA("TextButton") then
			table.insert(list, { inst = inst, prop = "TextTransparency", base = (inst :: any).TextTransparency })
		end
		if inst:IsA("UIStroke") then
			table.insert(list, { inst = inst, prop = "Transparency", base = inst.Transparency })
		end
	end
	add(root)
	for _, d in root:GetDescendants() do
		add(d)
	end
	return list
end
local function applyFade(list: { FadeEntry }, alpha: number)
	for _, e in list do
		e.inst[e.prop] = 1 - (1 - e.base) * alpha
	end
end

-- Help panel rows: key ids (first label of each) and what they do.
local HELP_ROWS = {
	{ keys = { "Attack" }, text = "Strike (flick to pick the side)" },
	{ keys = { "Stab" }, text = "Stab" },
	{ keys = { "Parry" }, text = "Parry (flick toward the attack)" },
	{ keys = { "Feint" }, text = "Feint" },
	{ keys = { "Parry" }, text = "In windup: feint into a parry" },
	{ keys = { "Attack", "Stab" }, text = "In windup, other attack: morph" },
	{ keys = { "Attack", "Stab" }, text = "In release: combo" },
}
BladesHud.HelpRows = HELP_ROWS
local HELP_SHOW = 10 -- seconds the panel stays up when shown
local HELP_FADE = 0.35

local DEFAULT_KEYS: Keys = { Attack = "LMB", Stab = "F / MMB", Parry = "RMB", Feint = "Q", Help = "H" }

local function firstKey(s: string): string
	return (string.split(s, " / ")[1])
end

-- Construction -------------------------------------------------------------------

function BladesHud.new(roots: { full: Instance, safe: Instance? }): any
	local self: any = setmetatable({}, BladesHud)
	self.now = 0
	self.connections = {}

	local full = make("Frame", {
		Name = "HudFull",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Parent = roots.full,
	})
	local safe = make("Frame", {
		Name = "HudSafe",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Parent = roots.safe or roots.full,
	})
	self.full, self.safe = full, safe

	-- screen-edge flashes: hurt (by side) and low health -------------------------
	self.edges = {}
	local function edge(name: string, size: UDim2, anchor: Vector2, pos: UDim2, rotation: number, edgeAngle: number)
		local f = make("Frame", {
			Name = name,
			Size = size,
			AnchorPoint = anchor,
			Position = pos,
			BackgroundColor3 = COLOURS.danger,
			BackgroundTransparency = 1,
			Visible = false,
			Parent = full,
		}, {
			make("UIGradient", {
				Rotation = rotation,
				Transparency = NumberSequence.new({
					NumberSequenceKeypoint.new(0, 0),
					NumberSequenceKeypoint.new(0.45, 0.65),
					NumberSequenceKeypoint.new(1, 1),
				}),
			}),
		})
		self.edges[name] = { frame = f, angle = edgeAngle }
	end
	edge("EdgeTop", UDim2.fromScale(1, 0.2), Vector2.zero, UDim2.fromScale(0, 0), 90, 0)
	edge("EdgeBottom", UDim2.fromScale(1, 0.2), Vector2.new(0, 1), UDim2.fromScale(0, 1), 270, math.pi)
	edge("EdgeLeft", UDim2.fromScale(0.16, 1), Vector2.zero, UDim2.fromScale(0, 0), 0, -math.pi / 2)
	edge("EdgeRight", UDim2.fromScale(0.16, 1), Vector2.new(1, 0), UDim2.fromScale(1, 0), 180, math.pi / 2)

	-- guard compass round the crosshair ------------------------------------------
	local compass = make("Frame", {
		Name = "Compass",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(64, 64),
		BackgroundTransparency = 1,
		Parent = full,
	})
	self.compass = compass
	self.compassScale = make("UIScale", { Parent = compass })

	self.dot = make("Frame", {
		Name = "Dot",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = at(0, 0),
		Size = UDim2.fromOffset(4, 4),
		BackgroundColor3 = COLOURS.parchment,
		ZIndex = 3,
		Parent = compass,
	}, { corner(UDim.new(0.5, 0)), stroke(COLOURS.iron, 1, 0.45, true) })

	-- a bracket per guard: a bar across the side with two nubs turned inward
	self.brackets = {}
	for side, d in DIR do
		local b = make("Frame", {
			Name = "Guard" .. side,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = at(d.X * BRACKET_RADIUS, d.Y * BRACKET_RADIUS),
			Size = UDim2.fromOffset(0, 0),
			BackgroundTransparency = 1,
			ZIndex = 2,
			Parent = compass,
		})
		local parts = {}
		for _, n in { "Bar", "NubA", "NubB" } do
			parts[n] = make("Frame", {
				Name = n,
				AnchorPoint = Vector2.new(0.5, 0.5),
				BackgroundColor3 = COLOURS.parchment,
				ZIndex = 2,
				Parent = b,
			}, { stroke(COLOURS.iron, 1, 0.6, true) })
		end
		self.brackets[side] = { frame = b, parts = parts, dir = d, look = "" }
	end

	-- strike chevron: which way the blade will travel
	self.chevron = {}
	for i = 1, 2 do
		self.chevron[i] = make("Frame", {
			Name = "Chevron" .. i,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(6, 2),
			BackgroundColor3 = COLOURS.brass,
			Visible = false,
			ZIndex = 2,
			Parent = compass,
		}, { stroke(COLOURS.iron, 1, 0.6, true) })
	end
	self.chevronDir = Vector2.zero

	-- hit marker: four diagonal ticks
	self.hitTicks = {}
	for i, q in { Vector2.new(1, 1), Vector2.new(-1, 1), Vector2.new(1, -1), Vector2.new(-1, -1) } do
		self.hitTicks[i] = {
			dir = q.Unit,
			frame = make("Frame", {
				Name = "HitTick" .. i,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Size = UDim2.fromOffset(8, 2),
				Rotation = if q.X * q.Y > 0 then 45 else -45,
				BackgroundColor3 = COLOURS.parchment,
				Visible = false,
				ZIndex = 4,
				Parent = compass,
			}, { stroke(COLOURS.iron, 1, 0.5, true) }),
		}
	end

	-- disarmed: a cross over the crosshair
	self.disarmX = {}
	for i, rot in { 45, -45 } do
		self.disarmX[i] = make("Frame", {
			Name = "DisarmX" .. i,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = at(0, 0),
			Size = UDim2.fromOffset(22, 3),
			Rotation = rot,
			BackgroundColor3 = COLOURS.danger,
			Visible = false,
			ZIndex = 4,
			Parent = compass,
		}, { stroke(COLOURS.iron, 1, 0.4, true) })
	end

	-- rings: one pulse ring (block / parried), one riposte ring
	local function ring(name: string): (Frame, UIStroke)
		local s = stroke(COLOURS.brass, 2, 0, true)
		local f = make("Frame", {
			Name = name,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = at(0, 0),
			Size = UDim2.fromOffset(0, 0),
			BackgroundTransparency = 1,
			Visible = false,
			ZIndex = 1,
			Parent = compass,
		}, { corner(UDim.new(0.5, 0)), s })
		return f, s
	end
	self.ring, self.ringStroke = ring("Ring")
	self.riposteRing, self.riposteStroke = ring("RiposteRing")

	-- hurt pointer: a short red arc toward whoever hit us
	self.hurtPointer = make("Frame", {
		Name = "HurtPointer",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Size = UDim2.fromOffset(36, 4),
		BackgroundColor3 = COLOURS.danger,
		Visible = false,
		ZIndex = 1,
		Parent = compass,
	}, {
		corner(UDim.new(0.5, 0)),
		make("UIGradient", {
			Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 1),
				NumberSequenceKeypoint.new(0.5, 0),
				NumberSequenceKeypoint.new(1, 1),
			}),
		}),
	})
	self.hurtRadius = 58

	-- callout: a word under the crosshair, with rules either side for a kill
	self.callout = label({
		Name = "Callout",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = at(0, 48),
		Size = UDim2.fromOffset(360, 26),
		FontFace = SERIF,
		TextSize = 19,
		Text = "",
		Visible = false,
		ZIndex = 5,
		Parent = compass,
	})
	self.calloutStroke = self.callout:FindFirstChildOfClass("UIStroke")
	self.rules = {}
	for i = 1, 2 do
		self.rules[i] = make("Frame", {
			Name = "Rule" .. i,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(28, 2),
			BackgroundColor3 = COLOURS.danger,
			Visible = false,
			ZIndex = 5,
			Parent = compass,
		})
	end

	-- damage number beside the crosshair
	self.damage = label({
		Name = "Damage",
		AnchorPoint = Vector2.new(0, 1),
		Position = at(18, -14),
		Size = UDim2.fromOffset(80, 20),
		FontFace = SERIF,
		TextSize = 16,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "",
		Visible = false,
		ZIndex = 5,
		Parent = compass,
	})
	self.damageStroke = self.damage:FindFirstChildOfClass("UIStroke")

	-- banner above the crosshair: a named combo finisher
	self.banner = label({
		Name = "Banner",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = at(0, -46),
		Size = UDim2.fromOffset(360, 30),
		FontFace = SERIF,
		TextSize = 22,
		Text = "",
		Visible = false,
		ZIndex = 5,
		Parent = compass,
	})
	self.bannerStroke = self.banner:FindFirstChildOfClass("UIStroke")
	self.bannerRules = {}
	for i = 1, 2 do
		self.bannerRules[i] = make("Frame", {
			Name = "BannerRule" .. i,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(34, 2),
			BackgroundColor3 = COLOURS.brass,
			Visible = false,
			ZIndex = 5,
			Parent = compass,
		})
	end

	-- vitals: health over stamina ---------------------------------------------------
	local vitals = make("Frame", {
		Name = "Vitals",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -22),
		Size = UDim2.fromOffset(400, 38),
		BackgroundTransparency = 1,
		Parent = safe,
	})
	self.vitals = vitals
	self.vitalsScale = make("UIScale", { Parent = vitals })

	self.healthText = label({
		Name = "HealthText",
		Position = UDim2.fromOffset(0, -2),
		Size = UDim2.fromOffset(44, 20),
		FontFace = SERIF,
		TextSize = 17,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = "100",
		Parent = vitals,
	})

	local function bar(name: string, y: number, height: number, trim: Color3): (Frame, UIStroke)
		local s = stroke(trim, 1, 0.1, true)
		local back = make("Frame", {
			Name = name,
			Position = UDim2.fromOffset(52, y),
			Size = UDim2.new(1, -52, 0, height),
			BackgroundColor3 = COLOURS.iron,
			BackgroundTransparency = 0.2,
			ClipsDescendants = true,
			Parent = vitals,
		}, { corner(UDim.new(0, 3)), s })
		return back, s
	end
	local gloss = function(): UIGradient
		return make("UIGradient", {
			Rotation = 90,
			Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(170, 170, 170)),
		})
	end

	self.healthBack, self.healthTrim = bar("HealthBar", 0, 16, COLOURS.brassDim)
	self.chip = make("Frame", {
		Name = "Chip",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = COLOURS.chip,
		BackgroundTransparency = 0.15,
		Parent = self.healthBack,
	}, { corner(UDim.new(0, 3)) })
	self.healthFill = make("Frame", {
		Name = "Fill",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = COLOURS.health,
		ZIndex = 2,
		Parent = self.healthBack,
	}, { corner(UDim.new(0, 3)), gloss() })

	self.staminaBack, self.staminaTrim = bar("StaminaBar", 23, 9, COLOURS.ironEdge)
	self.staminaFill = make("Frame", {
		Name = "Fill",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = COLOURS.brass,
		Parent = self.staminaBack,
	}, { corner(UDim.new(0, 3)), gloss() })

	-- under the stamina bar: the regen delay (or the disarm) running out
	self.delayStrip = make("Frame", {
		Name = "DelayStrip",
		Position = UDim2.fromOffset(52, 35),
		Size = UDim2.new(1, -52, 0, 2),
		BackgroundTransparency = 1,
		Parent = vitals,
	})
	self.delayFill = make("Frame", {
		Name = "Fill",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0),
		Size = UDim2.fromScale(0, 1),
		BackgroundColor3 = COLOURS.brassDim,
		Visible = false,
		Parent = self.delayStrip,
	})

	-- status above the bars (DISARMED), and a passing notice above that
	self.status = label({
		Name = "Status",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 26, 0, -6),
		Size = UDim2.fromOffset(300, 20),
		FontFace = SERIF,
		TextSize = 16,
		TextColor3 = COLOURS.danger,
		Text = "",
		Visible = false,
		Parent = vitals,
	})
	self.noticeLabel = label({
		Name = "Notice",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 26, 0, -28),
		Size = UDim2.fromOffset(420, 18),
		TextSize = 15,
		TextColor3 = COLOURS.parchmentDim,
		Text = "",
		Visible = false,
		Parent = vitals,
	})
	self.noticeStroke = self.noticeLabel:FindFirstChildOfClass("UIStroke")
	-- the weapon carried, small and dim over the right end of the health bar
	self.weaponLabel = label({
		Name = "Weapon",
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, 0, 0, -1),
		Size = UDim2.fromOffset(130, 16),
		FontFace = SANS,
		TextSize = 14,
		TextColor3 = COLOURS.parchmentDim,
		TextTransparency = 0.25,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = "",
		Visible = false,
		Parent = vitals,
	})

	-- battle scoreboard at the top centre, while a team battle runs ----------------
	local board = make("Frame", {
		Name = "Battle",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 16),
		Size = UDim2.fromOffset(2 * BOARD_SIDE + BOARD_GAP, BOARD_H),
		BackgroundTransparency = 1,
		Visible = false,
		Parent = safe,
	})
	self.battleBoard = board
	self.battleScale = make("UIScale", { Parent = board })
	self.battleShown = false
	self.battleSides = {}
	for i = 1, 2 do
		local sideStroke = stroke(COLOURS.ironEdge, 1, 0.2, true)
		local side = make("Frame", {
			Name = "Side" .. i,
			Size = UDim2.fromOffset(BOARD_SIDE, BOARD_H),
			BackgroundColor3 = COLOURS.iron,
			BackgroundTransparency = 0.28,
			Parent = board,
		}, { corner(UDim.new(0, 4)), sideStroke })
		local strip = make("Frame", {
			Name = "Strip",
			Size = UDim2.fromOffset(5, BOARD_H),
			BackgroundColor3 = COLOURS.parchment,
			Parent = side,
		}, { corner(UDim.new(0, 3)) })
		local teamName = label({
			Name = "Team",
			Size = UDim2.fromOffset(68, BOARD_H),
			FontFace = SERIF,
			TextSize = 17,
			Text = "",
			Parent = side,
		})
		local you = label({
			Name = "You",
			Size = UDim2.fromOffset(32, BOARD_H),
			FontFace = SANS_BOLD,
			TextSize = 14,
			TextColor3 = COLOURS.brass,
			Text = "YOU",
			Visible = false,
			Parent = side,
		})
		local score = label({
			Name = "Score",
			Size = UDim2.fromOffset(44, BOARD_H),
			FontFace = SERIF,
			TextSize = 22,
			Text = "0",
			Parent = side,
		})
		self.battleSides[i] = { frame = side, stroke = sideStroke, strip = strip, name = teamName, you = you, score = score }
	end
	self.battleVs = label({
		Name = "Vs",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0),
		Size = UDim2.fromOffset(BOARD_GAP, BOARD_H),
		FontFace = SERIF,
		TextSize = 17,
		TextColor3 = COLOURS.parchmentDim,
		TextXAlignment = Enum.TextXAlignment.Center,
		Text = ":",
		Parent = board,
	})

	-- controls panel and the hint that brings it back ------------------------------
	local rowH, gap, pad, titleH = 20, 3, 9, 20
	local help = make("Frame", {
		Name = "Help",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 16, 1, -16),
		Size = UDim2.fromOffset(330, pad * 2 + titleH + 4 + #HELP_ROWS * (rowH + gap) - gap),
		BackgroundColor3 = COLOURS.iron,
		BackgroundTransparency = 0.28,
		Parent = safe,
	}, { corner(UDim.new(0, 4)), stroke(COLOURS.brassDim, 1, 0.2, true) })
	self.help = help
	self.helpScale = make("UIScale", { Parent = help })
	self.helpTitle = label({
		Name = "Title",
		Position = UDim2.fromOffset(pad + 2, pad),
		Size = UDim2.new(1, -2 * pad - 2, 0, titleH),
		FontFace = SERIF,
		TextSize = 15,
		TextColor3 = COLOURS.brass,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "Controls",
		Parent = help,
	})
	self.helpClose = label({
		Name = "CloseHint",
		Position = UDim2.fromOffset(pad, pad),
		Size = UDim2.new(1, -2 * pad, 0, titleH),
		TextSize = 14,
		TextColor3 = COLOURS.ash,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = "H to hide",
		Parent = help,
	})
	self.helpRows = {}
	for i, row in HELP_ROWS do
		local y = pad + titleH + 4 + (i - 1) * (rowH + gap)
		local cap = make("Frame", {
			Name = "Key" .. i,
			Position = UDim2.fromOffset(pad, y),
			Size = UDim2.fromOffset(78, rowH),
			BackgroundColor3 = COLOURS.ironEdge,
			BackgroundTransparency = 0.45,
			Parent = help,
		}, { corner(UDim.new(0, 3)), stroke(COLOURS.brassDim, 1, 0.3, true) })
		local capText = label({
			Name = "Text",
			Size = UDim2.fromScale(1, 1),
			FontFace = SANS_BOLD,
			TextSize = 15,
			Text = "",
			Parent = cap,
		})
		local desc = label({
			Name = "Desc" .. i,
			Position = UDim2.fromOffset(pad + 78 + 9, y),
			Size = UDim2.new(1, -(2 * pad + 78 + 9), 0, rowH),
			TextSize = 16,
			TextColor3 = COLOURS.parchmentDim,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = row.text,
			Parent = help,
		})
		self.helpRows[i] = { cap = capText, desc = desc }
	end
	self.helpGeom = { rowH = rowH, gap = gap, pad = pad, titleH = titleH, height = help.Size.Y.Offset }

	self.helpHint = make("TextButton", {
		Name = "HelpHint",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 16, 1, -16),
		Size = UDim2.fromOffset(112, 24),
		BackgroundColor3 = COLOURS.iron,
		BackgroundTransparency = 0.35,
		AutoButtonColor = false,
		FontFace = SANS,
		TextSize = 15,
		TextColor3 = COLOURS.parchmentDim,
		Text = "H  Controls",
		Visible = false,
		Parent = safe,
	}, { corner(UDim.new(0, 3)), stroke(COLOURS.brassDim, 1, 0.3, true) })
	self.hintScale = make("UIScale", { Parent = self.helpHint })
	table.insert(
		self.connections,
		self.helpHint.Activated:Connect(function()
			self:toggleHelp()
		end)
	)

	self.helpFade = collectFade(help)
	self.hintFade = collectFade(self.helpHint)
	self.helpAlpha = 1
	self.helpUntil = HELP_SHOW

	-- running effects (times on self.now)
	self.fx = {}
	self.flash = {} -- side -> { colour, at, dur }
	self.shake = 0
	self.hpShown = 1
	self.chipAt = 1
	self.chipHoldUntil = 0
	self.lowHealth = false

	self.inputMode = "KeyboardAndMouse"
	self:setControls(DEFAULT_KEYS)
	self:setInputMode("KeyboardAndMouse")

	table.insert(
		self.connections,
		full:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
			self:layout(full.AbsoluteSize)
		end)
	)
	table.insert(
		self.connections,
		safe:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
			self:setInputMode(self.inputMode)
		end)
	)
	self:layout(full.AbsoluteSize)
	return self
end

-- Settings ------------------------------------------------------------------------

function BladesHud:layout(viewport: Vector2)
	local s = BladesHud.scaleFor(viewport)
	self.scale = s
	self.compassScale.Scale = s
	self.vitalsScale.Scale = s
	self.helpScale.Scale = s
	self.hintScale.Scale = s
	self.battleScale.Scale = s
	self:setInputMode(self.inputMode) -- margins grow with the scale
end

function BladesHud:setControls(keys: Keys)
	self.keys = keys
	for i, row in HELP_ROWS do
		local parts = {}
		for _, k in row.keys do
			local v = (keys :: any)[k] or "?"
			table.insert(parts, if #row.keys > 1 then firstKey(v) else v)
		end
		self.helpRows[i].cap.Text = table.concat(parts, " / ")
	end
	self:_hintText()
end

-- The scoreboard's two sides: side by side, the right one mirrored (its strip,
-- name and YOU at the outer edge, the score by the middle), or stacked, both
-- read from the left.
function BladesHud:_placeBattle(stacked: boolean)
	local board = self.battleBoard
	board.Size = if stacked
		then UDim2.fromOffset(BOARD_SIDE, 2 * BOARD_H + BOARD_STACK_GAP)
		else UDim2.fromOffset(2 * BOARD_SIDE + BOARD_GAP, BOARD_H)
	self.battleVs.Visible = not stacked
	for i, side in self.battleSides do
		local mirror = i == 2 and not stacked
		local f = side.frame
		if stacked then
			f.AnchorPoint, f.Position = Vector2.zero, UDim2.fromOffset(0, (i - 1) * (BOARD_H + BOARD_STACK_GAP))
		else
			f.AnchorPoint, f.Position = Vector2.new(if mirror then 1 else 0, 0), UDim2.fromScale(if mirror then 1 else 0, 0)
		end
		local function x(offset: number, width: number): UDim2
			return if mirror then UDim2.new(1, -offset - width, 0, 0) else UDim2.fromOffset(offset, 0)
		end
		local align = if mirror then Enum.TextXAlignment.Right else Enum.TextXAlignment.Left
		side.strip.Position = x(0, 5)
		side.name.Position, side.name.TextXAlignment = x(12, 68), align
		side.you.Position, side.you.TextXAlignment = x(82, 32), align
		side.score.Position = x(BOARD_SIDE - 10 - 44, 44)
		side.score.TextXAlignment = if mirror then Enum.TextXAlignment.Left else Enum.TextXAlignment.Right
	end
end

-- on touch the hint is a button to tap; elsewhere it names the key
function BladesHud:_hintText()
	local touch = self.inputMode == "Touch"
	self.helpHint.Text = if touch then "Controls" else `{self.keys.Help}  Controls`
	self.helpClose.Text = if touch then "" else `{self.keys.Help} to hide` -- on touch it fades by itself
end

-- Touch: the thumbstick and jump button own the bottom corners, so the bars go
-- to the top centre and the controls hint to the top right; the panel opens
-- only on a tap, under the bars.
function BladesHud:setInputMode(mode: string)
	local touch = mode == "Touch"
	if touch and self.inputMode ~= "Touch" then
		-- on a touch screen the panel would cover the thumbstick or jump
		-- button: it opens only when the hint is tapped
		self.helpUntil = math.min(self.helpUntil, self.now)
	end
	self.inputMode = mode
	local v, h, hint = self.vitals, self.help, self.helpHint
	local s = self.scale or 1
	local edge, bottom, top = math.floor(16 * s + 0.5), math.floor(22 * s + 0.5), math.floor(30 * s + 0.5)
	-- the battle scoreboard: the top centre; on touch the bars have that, and
	-- it stands stacked in the top-left corner, under the menu button
	self:_placeBattle(touch)
	if touch then
		self.battleBoard.AnchorPoint = Vector2.zero
		self.battleBoard.Position = UDim2.fromOffset(edge, edge + math.floor(BOARD_TOUCH_TOP * s + 0.5))
	else
		self.battleBoard.AnchorPoint = Vector2.new(0.5, 0)
		self.battleBoard.Position = UDim2.new(0.5, 0, 0, edge)
	end
	local boardBottom = if self.battleShown and not touch then edge + math.floor((BOARD_H + 8) * s + 0.5) else 0
	if touch then
		v.AnchorPoint, v.Position = Vector2.new(0.5, 0), UDim2.new(0.5, 0, 0, top)
		self.status.AnchorPoint, self.status.Position = Vector2.new(0.5, 0), UDim2.new(0.5, 26, 1, 4)
		self.noticeLabel.AnchorPoint, self.noticeLabel.Position = Vector2.new(0.5, 0), UDim2.new(0.5, 26, 1, 24)
		-- opened by a tap, it hangs under the bars as a reference sheet
		h.AnchorPoint, h.Position = Vector2.new(0.5, 0), UDim2.new(0.5, 0, 0, top + math.floor(84 * s + 0.5))
		hint.AnchorPoint, hint.Position = Vector2.new(1, 0), UDim2.new(1, -edge, 0, edge)
	else
		v.AnchorPoint, v.Position = Vector2.new(0.5, 1), UDim2.new(0.5, 0, 1, -bottom)
		self.status.AnchorPoint, self.status.Position = Vector2.new(0.5, 1), UDim2.new(0.5, 26, 0, -6)
		self.noticeLabel.AnchorPoint, self.noticeLabel.Position = Vector2.new(0.5, 1), UDim2.new(0.5, 26, 0, -28)
		hint.AnchorPoint, hint.Position = Vector2.new(0, 1), UDim2.new(0, edge, 1, -edge)
	end
	-- on a narrow screen the panel sits above the bars instead of beside them,
	-- and it shrinks if it would not fit the height there is
	local area = self.safe.AbsoluteSize
	local helpTop, helpBottom = edge, edge
	if touch then
		helpTop = top + math.floor(84 * s + 0.5)
	else
		if edge + h.Size.X.Offset * s > area.X / 2 - v.Size.X.Offset / 2 * s - 8 then
			helpBottom = bottom + math.floor(90 * s + 0.5)
		end
		-- and below the scoreboard, should it be tall enough to reach it
		helpTop = math.max(helpTop, boardBottom)
	end
	if not touch then
		h.AnchorPoint, h.Position = Vector2.new(0, 1), UDim2.new(0, edge, 1, -helpBottom)
	end
	local room, tall = area.Y - helpTop - helpBottom, h.Size.Y.Offset
	local fit = s
	if area.Y > 0 and tall * s > room then
		fit = room / tall
	end
	if not touch and area.X > 0 then
		-- and stays clear of the words under and over the crosshair
		local wide = area.X / 2 - CLUSTER_HALF * s - edge - 8
		fit = math.min(fit, wide / h.Size.X.Offset)
	end
	self.helpScale.Scale = math.max(fit, 0.4)
	self:_hintText()
end

-- Short names for the attacks in a combo sequence.
local ATTACK_SHORT = { Right = "Right", Left = "Left", Overhead = "Over", Under = "Under", Stab = "Stab" }
BladesHud.AttackShort = ATTACK_SHORT

-- The weapon line over the bars: the weapon's name, "" for none (pure).
function BladesHud.weaponText(name: string?): string
	if typeof(name) ~= "string" then
		return ""
	end
	return name
end

-- The text of a combo's sequence for the panel (pure; exposed for tests).
function BladesHud.sequenceText(sequence: { string }): string
	local parts = {}
	for _, a in sequence do
		table.insert(parts, ATTACK_SHORT[a] or a)
	end
	return table.concat(parts, " > ")
end

-- Lists the named combos under the controls, from the game's combo table.
function BladesHud:setCombos(list: { Combo }?)
	local help, g = self.help, self.helpGeom
	for _, c in help:GetChildren() do
		if string.sub(c.Name, 1, 5) == "Combo" then
			c:Destroy()
		end
	end
	local height = g.height
	if list and #list > 0 then
		local y = height - g.pad + 6
		label({
			Name = "ComboTitle",
			Position = UDim2.fromOffset(g.pad + 2, y),
			Size = UDim2.new(1, -2 * g.pad - 2, 0, g.titleH),
			FontFace = SERIF,
			TextSize = 15,
			TextColor3 = COLOURS.brass,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = "Combos",
			Parent = help,
		})
		label({
			Name = "ComboNote",
			Position = UDim2.fromOffset(g.pad, y),
			Size = UDim2.new(1, -2 * g.pad, 0, g.titleH),
			TextSize = 14,
			TextColor3 = COLOURS.ash,
			TextXAlignment = Enum.TextXAlignment.Right,
			Text = "chain them; the last blow is heavier",
			Parent = help,
		})
		y += g.titleH + 4
		for i, def in list do
			label({
				Name = "ComboName" .. i,
				Position = UDim2.fromOffset(g.pad + 2, y),
				Size = UDim2.fromOffset(84, g.rowH),
				FontFace = SERIF,
				TextSize = 14,
				TextColor3 = COLOURS.parchment,
				TextXAlignment = Enum.TextXAlignment.Left,
				Text = def.name,
				Parent = help,
			})
			label({
				Name = "ComboSeq" .. i,
				Position = UDim2.fromOffset(g.pad + 87, y),
				Size = UDim2.new(1, -(2 * g.pad + 87), 0, g.rowH),
				TextSize = 16,
				TextColor3 = COLOURS.parchmentDim,
				TextXAlignment = Enum.TextXAlignment.Left,
				Text = BladesHud.sequenceText(def.sequence),
				Parent = help,
			})
			y += g.rowH + g.gap
		end
		height = y - g.gap + g.pad
	end
	help.Size = UDim2.fromOffset(help.Size.X.Offset, height)
	self:setInputMode(self.inputMode) -- refit the taller panel
	-- the new rows fade with the panel
	applyFade(self.helpFade, 1)
	self.helpFade = collectFade(help)
	applyFade(self.helpFade, self.helpAlpha)
end

function BladesHud:showHelp(seconds: number?)
	self.helpUntil = self.now + (seconds or HELP_SHOW)
end

function BladesHud:toggleHelp()
	if self.now < self.helpUntil then
		self.helpUntil = self.now
	else
		self:showHelp()
	end
end

function BladesHud:helpVisible(): boolean
	return self.now < self.helpUntil
end

-- Events --------------------------------------------------------------------------

function BladesHud:_play(name: string, dur: number, data: any?)
	self.fx[name] = { at = self.now, dur = dur, data = data or {} }
end

function BladesHud:_callout(text: string, colour: Color3, hold: number?, rules: boolean?)
	self.callout.Text = text
	self.callout.TextColor3 = colour
	for _, r in self.rules do
		r.BackgroundColor3 = colour
	end
	self:_play("callout", (hold or 0.5) + 0.3, { hold = hold or 0.5, rules = rules == true })
end

function BladesHud:_flash(side: string?, colour: Color3, dur: number)
	if side then
		self.flash[side] = { colour = colour, at = self.now, dur = dur }
	end
end

function BladesHud:blocked(guard: string?, chamber: boolean?)
	self:_flash(guard and SIDE_OF[guard], COLOURS.parchment, 0.3)
	self:_play("ring", 0.32, { from = 18, to = 64, colour = if chamber then COLOURS.parchment else COLOURS.brass })
	self:_callout(if chamber then "CHAMBER" else "BLOCKED", COLOURS.brass, 0.45)
end

function BladesHud:parried(chamber: boolean?)
	self:_play("ring", 0.3, { from = 64, to = 14, colour = COLOURS.danger })
	self.shake = math.max(self.shake, 1)
	self:_callout(if chamber then "CHAMBERED" else "PARRIED", COLOURS.danger, 0.5)
end

function BladesHud:wrongGuard(open: { string }?, held: string?)
	for _, g in open or {} do
		self:_flash(SIDE_OF[g], COLOURS.danger, 0.7)
	end
	self:_flash(held and SIDE_OF[held], COLOURS.ash, 0.7)
	self:_callout("WRONG GUARD", COLOURS.danger, 0.6)
end

function BladesHud:flinched()
	self.shake = math.max(self.shake, 0.8)
	self:_play("flinch", 0.35)
	self:_callout("FLINCHED", COLOURS.danger, 0.4)
end

function BladesHud:hurt(angle: number?, damage: number?, maxHealth: number?)
	local share = clamp01((damage or 20) / math.max(1, maxHealth or 100))
	self:_play("hurt", 0.65, { angle = angle, strength = 0.45 + 0.55 * clamp01(share * 2.5) })
	if angle then
		self:_play("pointer", 0.9, { angle = angle })
	end
	self.shake = math.max(self.shake, 0.6)
end

function BladesHud:hitConfirmed(damage: number?, _name: string?)
	self:_play("hit", 0.22, { kill = false })
	if damage then
		self.damage.Text = `-{math.floor(damage + 0.5)}`
		self.damage.TextColor3 = COLOURS.parchment
		self:_play("damage", 0.7)
	end
end

function BladesHud:killed(damage: number?, name: string?)
	self:_play("hit", 0.45, { kill = true })
	if damage then
		self.damage.Text = `-{math.floor(damage + 0.5)}`
		self.damage.TextColor3 = COLOURS.danger
		self:_play("damage", 0.8)
	end
	self:_callout(if name and name ~= "" then `SLAIN  {string.upper(name)}` else "SLAIN", COLOURS.danger, 0.9, true)
end

function BladesHud:disarmed()
	self:_play("ring", 0.4, { from = 70, to = 12, colour = COLOURS.ash })
	self.shake = math.max(self.shake, 1)
	self:_callout("DISARMED", COLOURS.danger, 0.7)
end

function BladesHud:disarmedOther(name: string?)
	self:_callout(if name and name ~= "" then `DISARMED  {string.upper(name)}` else "DISARMED", COLOURS.brass, 0.6)
end

function BladesHud:finisher(name: string?)
	self:_play("banner", 1.15, { text = string.upper(name or "Finisher"), colour = COLOURS.brass, hold = 0.8 })
	self:_play("ring", 0.4, { from = 20, to = 84, colour = COLOURS.brass })
	self.shake = math.max(self.shake, 0.5)
end

function BladesHud:finisherTaken(name: string?)
	self:_play("banner", 1.15, { text = string.upper(name or "Finisher"), colour = COLOURS.danger, hold = 0.8 })
	self:_play("ring", 0.4, { from = 84, to = 14, colour = COLOURS.danger })
	self.shake = math.max(self.shake, 1.2)
end

function BladesHud:notice(text: string)
	self.noticeLabel.Text = text
	self:_play("notice", 2.5)
end

-- The battle scoreboard: shown while a battle runs, hidden for nil.
function BladesHud:setBattle(state: Battle?)
	local on = state ~= nil and state.running ~= false
	self.battleBoard.Visible = on
	if on and state then
		local teams = state.teams or { "Red", "Blue" }
		local scores = state.scores or {}
		for i, side in self.battleSides do
			local team = teams[i]
			side.frame.Visible = team ~= nil
			if team then
				local colour = (state.colors and state.colors[team]) or COLOURS.parchment
				local mine = state.team == team
				side.strip.BackgroundColor3 = colour
				side.name.Text = string.upper(team)
				side.name.TextColor3 = colour:Lerp(COLOURS.parchment, 0.25) -- a shade lighter: read on iron
				local kills = scores[team]
				side.score.Text = tostring(if type(kills) == "number" then math.max(0, math.floor(kills + 0.5)) else 0)
				side.you.Visible = mine
				side.stroke.Color = if mine then COLOURS.brass else COLOURS.ironEdge
				side.stroke.Thickness = if mine then 2 else 1
				side.stroke.Transparency = if mine then 0 else 0.2
			end
		end
	end
	if on ~= self.battleShown then
		self.battleShown = on
		self:setInputMode(self.inputMode) -- the controls panel keeps clear of it
	end
end

-- Per frame -----------------------------------------------------------------------

-- Progress (0..1) of a running effect, or nil when it is over.
function BladesHud:_progress(name: string): (number?, any)
	local fx = self.fx[name]
	if not fx then
		return nil, nil
	end
	local p = (self.now - fx.at) / fx.dur
	if p >= 1 then
		self.fx[name] = nil
		return nil, nil
	end
	return math.max(0, p), fx.data
end

local function paintBracket(b: any, colour: Color3, transparency: number, thick: number, length: number)
	local d: Vector2 = b.dir
	local t = Vector2.new(math.abs(d.Y), math.abs(d.X)) -- along the bar
	local look = `{colour}|{transparency}|{thick}|{length}`
	if b.look == look then
		return
	end
	b.look = look
	local bar, a, c = b.parts.Bar, b.parts.NubA, b.parts.NubB
	bar.Size = UDim2.fromOffset(t.X * length + math.abs(d.X) * thick, t.Y * length + math.abs(d.Y) * thick)
	bar.Position = UDim2.fromOffset(0, 0)
	for i, nub in { a, c } do
		local sgn = if i == 1 then -1 else 1
		local centre = t * sgn * (length / 2 - thick / 2) - d * (thick / 2 + 1.5)
		nub.Size = UDim2.fromOffset(math.abs(d.X) * 3 + t.X * thick, math.abs(d.Y) * 3 + t.Y * thick)
		nub.Position = UDim2.fromOffset(centre.X, centre.Y)
	end
	for _, p in { bar, a, c } do
		p.BackgroundColor3 = colour
		p.BackgroundTransparency = transparency
		local s = p:FindFirstChildOfClass("UIStroke")
		if s then
			s.Transparency = 0.6 + 0.4 * transparency
		end
	end
end

function BladesHud:update(s: State, dt: number)
	self.now += dt
	local now = self.now
	local alive = s.alive ~= false
	local disarmedLeft = s.disarmedLeft or 0
	local disarmed = disarmedLeft > 0

	-- health, with the chip of what was just lost lingering then draining
	local hp = clamp01(s.health / math.max(1, s.maxHealth))
	if hp < self.hpShown - 1e-4 then
		self.chipHoldUntil = now + 0.45
	end
	if hp > self.chipAt then
		self.chipAt = hp
	elseif now >= self.chipHoldUntil then
		self.chipAt = math.max(hp, self.chipAt - dt * 0.8)
	end
	self.hpShown = hp
	self.healthFill.Size = UDim2.fromScale(hp, 1)
	self.healthFill.Visible = hp > 0
	self.chip.Size = UDim2.fromScale(self.chipAt, 1)
	self.chip.Visible = self.chipAt > hp + 1e-4
	self.healthText.Text = tostring(math.max(0, math.ceil(s.health)))
	local low = alive and hp > 0 and hp <= 0.3
	self.lowHealth = low
	local beat = 0.5 + 0.5 * math.sin(now * 5)
	self.healthTrim.Color = if low then COLOURS.danger else COLOURS.brassDim
	self.healthTrim.Transparency = if low then 0.1 + 0.5 * beat else 0.1
	self.healthText.TextColor3 = if low then COLOURS.danger else COLOURS.parchment
	local weapon = BladesHud.weaponText(s.weapon)
	if self.weaponLabel.Text ~= weapon then
		self.weaponLabel.Text = weapon
	end
	self.weaponLabel.Visible = weapon ~= "" and alive

	-- stamina: brass refilling, dim while the regen delay holds, red when low,
	-- ash while disarmed
	local st = clamp01(s.stamina / math.max(1, s.staminaMax))
	local regenIn = if st >= 1 then 0 else (s.regenIn or 0)
	local staminaLow = st < 0.25
	self.staminaFill.Size = UDim2.fromScale(st, 1)
	self.staminaFill.Visible = st > 0
	self.staminaFill.BackgroundColor3 = if disarmed
		then COLOURS.ash
		elseif staminaLow then COLOURS.danger
		elseif regenIn > 0 then COLOURS.brassDim
		else COLOURS.brass
	self.staminaTrim.Color = if disarmed or staminaLow then COLOURS.danger else COLOURS.ironEdge
	self.staminaTrim.Transparency = if disarmed or staminaLow then 0.15 + 0.45 * beat else 0.1
	local strip, frac = self.delayFill, 0
	if disarmed then
		frac = clamp01(disarmedLeft / math.max(0.01, s.disarmTime or 1.5))
		strip.BackgroundColor3 = COLOURS.danger
	elseif regenIn > 0 then
		frac = clamp01(regenIn / math.max(0.01, s.regenDelay or 1.3))
		strip.BackgroundColor3 = COLOURS.brassDim
	end
	strip.Size = UDim2.fromScale(frac, 1)
	strip.Visible = frac > 0

	self.status.Visible = disarmed
	if disarmed then
		self.status.Text = string.format("DISARMED  %.1f", disarmedLeft)
	end

	local np = self:_progress("notice")
	self.noticeLabel.Visible = np ~= nil
	if np then
		local a = if np < 0.8 then 1 else 1 - (np - 0.8) / 0.2
		self.noticeLabel.TextTransparency = 1 - a
		self.noticeStroke.Transparency = 1 - a * 0.65
	end

	-- compass ------------------------------------------------------------------------
	self.compass.Visible = alive
	local directional = s.directional ~= false
	local ready = s.parryReady ~= false
	local held = s.heldGuard and SIDE_OF[s.heldGuard]
	local selected = (not held) and s.guard and SIDE_OF[s.guard] or nil

	self.shake *= math.exp(-dt / 0.12)
	local sh = self.shake * 4 -- whole pixels: offsets are integers
	self.compass.Position = UDim2.new(0.5, sh * math.sin(now * 83), 0.5, sh * math.cos(now * 61))

	self.dot.BackgroundColor3 = if disarmed then COLOURS.ash elseif ready then COLOURS.parchment else COLOURS.danger
	self.dot.Visible = not disarmed
	for _, x in self.disarmX do
		x.Visible = disarmed
		x.BackgroundTransparency = 0.15 + 0.35 * beat
	end

	for side, b in self.brackets do
		b.frame.Visible = directional
		local colour, tr, thick, len = COLOURS.parchment, 0.8, 2, 13
		if disarmed then
			colour, tr = COLOURS.ash, 0.7
		elseif side == held then
			colour, tr, thick, len = if s.blocking then COLOURS.parchment else COLOURS.brass, 0, 4, 22
		elseif side == selected then
			colour, tr, thick, len = if ready then COLOURS.parchment else COLOURS.danger, 0.05, 3, 17
		elseif not ready then
			colour, tr = COLOURS.danger, 0.8
		end
		local f = self.flash[side]
		if f then
			local p = (now - f.at) / f.dur
			if p >= 1 then
				self.flash[side] = nil
			else
				local blink = if p < 0.6 then 1 else 1 - (p - 0.6) / 0.4
				colour = colour:Lerp(f.colour, blink)
				tr = tr * (1 - blink)
				thick = math.max(thick, 4)
				len = math.max(len, 20 + 6 * (1 - out(p)))
			end
		end
		paintBracket(b, colour, tr, thick, len)
	end

	-- strike chevron: own attack solid, otherwise the mouse's pick faint
	local travel = if s.attack then TRAVEL[s.attack] elseif not held and s.strike then TRAVEL[s.strike] else nil
	local showChevron = travel ~= nil and not disarmed and directional
	for _, c in self.chevron do
		c.Visible = showChevron
	end
	if showChevron and travel then
		if travel ~= self.chevronDir then
			self.chevronDir = travel
			for i, arm in BladesHud.chevronArms(travel, CHEVRON_TIP, 6) do
				self.chevron[i].Position = at(arm.pos.X, arm.pos.Y)
				self.chevron[i].Rotation = arm.rot
			end
		end
		local tr = if s.attack then 0 else 0.55
		for _, c in self.chevron do
			c.BackgroundTransparency = tr
			c.BackgroundColor3 = COLOURS.brass
		end
	end

	-- riposte window: a brass ring closing on the crosshair
	local rl, rw = s.riposteLeft or 0, s.riposteWindow or 0.6
	local riposte = rl > 0 and not disarmed and s.attack == nil
	self.riposteRing.Visible = riposte
	if riposte then
		local f = clamp01(rl / math.max(0.01, rw))
		local size = 14 + 20 * f
		self.riposteRing.Size = UDim2.fromOffset(size, size)
		self.riposteStroke.Color = COLOURS.brass
		self.riposteStroke.Transparency = 0.15 + 0.55 * (1 - f)
	end

	-- pulse ring (block, parried, disarmed)
	local rp, rd = self:_progress("ring")
	self.ring.Visible = rp ~= nil
	if rp and rd then
		local size = rd.from + (rd.to - rd.from) * out(rp)
		self.ring.Size = UDim2.fromOffset(size, size)
		self.ringStroke.Color = rd.colour
		self.ringStroke.Transparency = out(rp)
		self.ringStroke.Thickness = 3 - rp
	end

	-- hit marker
	local hp2, hd = self:_progress("hit")
	for _, h in self.hitTicks do
		h.frame.Visible = hp2 ~= nil
	end
	if hp2 and hd then
		local r = (if hd.kill then 13 else 10) + 4 * out(hp2)
		local a = if hp2 < 0.5 then 0 else (hp2 - 0.5) / 0.5
		for _, h in self.hitTicks do
			h.frame.Position = at(h.dir.X * r, h.dir.Y * r)
			h.frame.BackgroundColor3 = if hd.kill then COLOURS.danger else COLOURS.parchment
			h.frame.BackgroundTransparency = a
			h.frame.Size = UDim2.fromOffset(if hd.kill then 11 else 8, if hd.kill then 3 else 2)
		end
	end

	-- damage number, rising
	local dp = self:_progress("damage")
	self.damage.Visible = dp ~= nil
	if dp then
		self.damage.Position = at(18, -14 - 14 * out(dp))
		local a = if dp < 0.55 then 1 else 1 - (dp - 0.55) / 0.45
		self.damage.TextTransparency = 1 - a
		self.damageStroke.Transparency = 1 - a * 0.65
	end

	-- callout under the crosshair: pops in, holds, fades
	local cp, cd = self:_progress("callout")
	self.callout.Visible = cp ~= nil
	local showRules = false
	if cp and cd then
		local e = cp * (cd.hold + 0.3)
		local a = if e < cd.hold then 1 else 1 - (e - cd.hold) / 0.3
		self.callout.TextSize = 19 + 5 * (1 - out(e / 0.12))
		self.callout.TextTransparency = 1 - a
		self.calloutStroke.Transparency = 1 - a * 0.65
		if cd.rules then
			showRules = true
			local w = self.callout.TextBounds.X / (2 * (self.scale or 1)) + 22 -- TextBounds is scaled
			for i, r in self.rules do
				r.Position = at(if i == 1 then -w else w, 48 + 13)
				r.BackgroundTransparency = 1 - a
			end
		end
	end
	for _, r in self.rules do
		r.Visible = showRules
	end

	-- banner above the crosshair: a landed finisher, else the opponent's
	-- finisher coming, else our own
	local bp, bd = self:_progress("banner")
	local btext, bcolour, balpha, bsize, brules = nil, COLOURS.brass, 0, 16, false
	if bp and bd then
		local e = bp * (bd.hold + 0.35)
		btext, bcolour, brules = bd.text, bd.colour, true
		balpha = if e < bd.hold then 1 else 1 - (e - bd.hold) / 0.35
		bsize = 22 + 9 * (1 - out(e / 0.14))
	elseif alive and s.threat and s.threat ~= "" then
		btext, bcolour = string.upper(s.threat), COLOURS.danger
		balpha = 0.55 + 0.4 * (0.5 + 0.5 * math.sin(now * 14))
	elseif alive and s.finisher and s.finisher ~= "" and not disarmed then
		btext, bcolour, balpha = string.upper(s.finisher), COLOURS.brass, 0.55
	end
	self.banner.Visible = btext ~= nil
	if btext then
		self.banner.Text = btext
		self.banner.TextColor3 = bcolour
		self.banner.TextSize = bsize
		self.banner.TextTransparency = 1 - balpha
		self.bannerStroke.Transparency = 1 - balpha * 0.65
	end
	for i, r in self.bannerRules do
		r.Visible = brules
		if brules then
			local w = self.banner.TextBounds.X / (2 * (self.scale or 1)) + 24
			r.Position = at(if i == 1 then -w else w, -46 - 15)
			r.BackgroundColor3 = bcolour
			r.BackgroundTransparency = 1 - balpha
		end
	end

	-- hurt pointer toward the attacker
	local pp, pd = self:_progress("pointer")
	self.hurtPointer.Visible = pp ~= nil and alive
	if pp and pd then
		local a = pd.angle
		local r = self.hurtRadius
		self.hurtPointer.Position = at(math.sin(a) * r, -math.cos(a) * r)
		self.hurtPointer.Rotation = math.deg(a)
		self.hurtPointer.BackgroundTransparency = out(pp)
	end

	-- screen edges: the hurt flash leans to the attacker's side; low health
	-- keeps a faint beat on all four
	local hp3, hdata = self:_progress("hurt")
	local fp = self:_progress("flinch")
	for _, e in self.edges do
		local i = 0
		if hp3 and hdata then
			i = hdata.strength * 0.55 * (1 - out(hp3)) * BladesHud.edgeWeight(hdata.angle, e.angle)
		end
		if fp then
			i = math.max(i, 0.25 * (1 - fp))
		end
		if low then
			i = math.max(i, 0.08 + 0.07 * beat)
		end
		e.frame.Visible = i > 0.005
		e.frame.BackgroundTransparency = 1 - i
	end

	-- controls panel fades out after a while, the hint fades in
	local target = if now < self.helpUntil then 1 else 0
	local step = dt / HELP_FADE
	self.helpAlpha = if target > self.helpAlpha
		then math.min(target, self.helpAlpha + step)
		else math.max(target, self.helpAlpha - step)
	applyFade(self.helpFade, self.helpAlpha)
	applyFade(self.hintFade, 1 - self.helpAlpha)
	self.help.Visible = self.helpAlpha > 0.01
	self.helpHint.Visible = self.helpAlpha < 0.99
end

function BladesHud:destroy()
	for _, c in self.connections do
		c:Disconnect()
	end
	self.full:Destroy()
	self.safe:Destroy()
end

return BladesHud

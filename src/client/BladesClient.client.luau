--!strict
-- Client side of the combat prototype: first-person viewmodel, input,
-- local hit detection, and drawing everyone else's sword and arms.

local CollectionService = game:GetService("CollectionService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera :: Camera

local Blades = ReplicatedStorage:WaitForChild("Blades")
local Config = require(Blades:WaitForChild("Config"))
local SwingMath = require(Blades:WaitForChild("SwingMath"))
local Sweep = require(Blades:WaitForChild("Sweep"))
local Rules = require(Blades:WaitForChild("CombatRules"))
local Prediction = require(Blades:WaitForChild("Prediction"))
local DebugBus = require(Blades:WaitForChild("DebugBus")) -- no-op hooks unless BladesDebug is on
-- Config follows the server's live tuning (the debug menu's Tune tab), so
-- prediction runs on the numbers the server uses
task.spawn(function()
	local tuning = Blades:WaitForChild("Tuning", 10)
	if tuning and tuning:IsA("ModuleScript") then
		(require(tuning) :: any).follow()
	end
end)
local Remotes = Blades:WaitForChild("Remotes")
local ActionRemote = Remotes:WaitForChild("Action") :: RemoteEvent
local HitRemote = Remotes:WaitForChild("Hit") :: RemoteEvent
local FeedbackRemote = Remotes:WaitForChild("Feedback") :: RemoteEvent
local LookRemote = Remotes:WaitForChild("Look") :: UnreliableRemoteEvent

local context = ReplicatedStorage:WaitForChild("Inputs"):WaitForChild("CombatContext")
local attackAction = context:WaitForChild("Attack") :: InputAction
local parryAction = context:WaitForChild("Parry") :: InputAction
local stabAction = context:WaitForChild("Stab") :: InputAction
local directionAction = context:WaitForChild("SwingDirection") :: InputAction
local feintAction = context:WaitForChild("Feint", 10) :: InputAction?

-- Weapons: every fighter carries one (the server's "Weapon" attribute on its
-- character); its parameters, timing, model and hit geometry come from it.
-- Models are drawn from ReplicatedStorage.Assets (the default weapon's model
-- stands in for one not imported yet, Weapons.asset); a change there (a model
-- imported or replaced) rebuilds every drawn weapon.
local Weapons = require(Blades:WaitForChild("Weapons"))
local WeaponView = require(script.Parent:WaitForChild("WeaponView"))
local assetsFolder = ReplicatedStorage:WaitForChild("Assets")
assetsFolder:WaitForChild((Config :: any).Weapons[Config.DefaultWeapon].Asset) -- the stand-in for every weapon
local assetsVersion = 0
local function assetsChanged()
	assetsVersion += 1
	Weapons.refresh() -- a model's own attributes may have changed
end
assetsFolder.ChildAdded:Connect(assetsChanged)
assetsFolder.ChildRemoved:Connect(assetsChanged)

player.CameraMode = Enum.CameraMode.LockFirstPerson

-- The player's options (PlayerOptions; set in BladesMenu, kept by the
-- server): direction sensitivity scales how much mouse movement picks a
-- strike or guard, the field of view is the camera's, held every frame.
local PlayerOptions = require(script.Parent:WaitForChild("PlayerOptions"))
local options: { [string]: number } = {}
for name, range in PlayerOptions.ranges(Config) do
	options[name] = range.Default
end
camera.FieldOfView = options.FieldOfView

-- Viewmodel -------------------------------------------------------------------
local viewmodel = Instance.new("Model")
viewmodel.Name = "Viewmodel"
viewmodel.Parent = camera

-- Robloxian 2.0 R6 arms, each in two pieces (the forearm and fist, the upper
-- arm), in the body colours or dressed in the armour the fighter wears
-- (ViewmodelArms: it builds them, keeps every armour part on its piece and
-- follows the character). The elbows are solved by SwingMath.viewmodelRig.
local ViewmodelArms = require(script.Parent:WaitForChild("ViewmodelArms"))
local vmArms = ViewmodelArms.new(viewmodel)
type ArmPiece = ViewmodelArms.Piece
local function placeArm(piece: ArmPiece, cf: CFrame, length: number)
	vmArms:place(piece, cf, length)
end
local ARMS = SwingMath.Arms
local rightFore, leftFore = vmArms:build("Right", "Fore", ARMS.Width), vmArms:build("Left", "Fore", ARMS.Width)
local rightUpper, leftUpper = vmArms:build("Right", "Upper", ARMS.UpperWidth), vmArms:build("Left", "Upper", ARMS.UpperWidth)
local lastRig: any = nil -- last frame's arms, so a fist never spins round
local freeHand: any = {} -- a one-handed weapon's free hand, trailing its place (SwingMath.offHandTrail)
local freeWeapon = "" -- the weapon it was trailing for
local VM_LOOK = Vector3.new(0, 0, -1) -- the weapon's, from the grip to the tip

-- Purely visual, never seen by the hit sweep: pose jumps fade instead of
-- snapping, and the viewmodel sways, bobs, dips and recoils (ViewmodelFeel).
local ViewmodelFeel = require(script.Parent:WaitForChild("ViewmodelFeel"))
local poseBlend = ViewmodelFeel.blend()
local motion = ViewmodelFeel.motion()
local lastDrawnTip: Vector3? = nil -- eye space, gives the blade's direction at a hit
local wasHitStop = false

-- The local fighter's weapon: its name, parameters (P, every rule and timing
-- for the local fighter reads these) and where it hits. Set by equip below.
local myWeapon: string = Config.DefaultWeapon
local P: any = Config
local geom: Weapons.Geometry = Weapons.geometry(myWeapon)

-- the viewmodel's weapon and its blade trail (visible only while the swing
-- can hit), rebuilt whenever the weapon changes
local vmSword: Model = Instance.new("Model")
local a0, a1 = Instance.new("Attachment"), Instance.new("Attachment")
local trail = Instance.new("Trail")
trail.Attachment0, trail.Attachment1 = a0, a1
trail.Lifetime = 0.11
trail.LightEmission = 0.4
trail.Color = ColorSequence.new(Color3.fromRGB(235, 238, 245))
trail.Transparency = NumberSequence.new(0.55, 1)
trail.Enabled = false
local vmKey = "" -- weapon and assets version the viewmodel was built for
local vmBaseScale = 1 -- the model's own scale as installed
local vmScale = 1 -- the share of it drawn now (field of view, PlayerOptions.squash)

-- Draws the viewmodel's weapon at `s` times its installed size.
local function scaleViewmodelWeapon(s: number)
	if math.abs(s - vmScale) > 0.002 then
		vmSword:ScaleTo(vmBaseScale * s)
		vmScale = s
	end
end

local function buildViewmodelWeapon()
	local key = `{myWeapon}:{assetsVersion}`
	if key == vmKey then
		return
	end
	vmKey = key
	trail.Enabled = false
	trail.Parent = nil
	a0.Parent, a1.Parent = nil, nil
	vmSword:Destroy()
	vmSword = WeaponView.clone(myWeapon)
	vmBaseScale, vmScale = vmSword:GetScale(), 1
	for _, d in vmSword:GetDescendants() do
		if d:IsA("BasePart") then
			d.CastShadow = false
		end
	end
	-- the trail runs along the hitting part (an axe: along its edge),
	-- placed with the pivot at the origin
	vmSword:PivotTo(CFrame.identity)
	local host = WeaponView.trailHost(vmSword)
	if host then
		local p0, p1 = WeaponView.trailPoints(geom)
		a0.Parent, a1.Parent = host, host
		a0.WorldPosition, a1.WorldPosition = p0, p1
		trail.Parent = host
	end
	vmSword.Parent = viewmodel
end
buildViewmodelWeapon()

-- HUD ---------------------------------------------------------------------------
-- BladesHud draws it; this script only gathers the state and forwards events.
-- Two ScreenGuis: one over the whole screen (the crosshair sits at the true
-- centre of the view), one inside the device safe area for the bars and panel.
local BladesHud = require(script.Parent:WaitForChild("BladesHud"))
pcall(function()
	StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Health, false) -- ours replaces it
end)
local playerGui = player:WaitForChild("PlayerGui")
local function hudGui(name: string, insets: Enum.ScreenInsets, order: number): ScreenGui
	local old = playerGui:FindFirstChild(name)
	if old then
		old:Destroy()
	end
	local g = Instance.new("ScreenGui")
	g.Name = name
	g.ResetOnSpawn = false
	g.ScreenInsets = insets
	g.DisplayOrder = order
	g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	g.Parent = playerGui
	return g
end
local hud = BladesHud.new({
	full = hudGui("BladesHud", Enum.ScreenInsets.None, 5),
	safe = hudGui("BladesHudSafe", Enum.ScreenInsets.CoreUISafeInsets, 6),
})
local combos = {}
for _, def in (Config.Combos and Config.Combos.List) or {} do
	table.insert(combos, { name = def.name, sequence = def.sequence })
end
hud:setCombos(combos)

-- In-game menu (BladesMenu): weapon and armour for you and the training
-- dummies, and the options. While it is open the mouse is free (a Modal
-- button, and MouseBehavior Default after the camera every frame), the view
-- holds still (capTurn), combat input is sunk by the menu's own input context
-- and refused by press() as well, and the cursor shows (BladesCursor below).
local BladesMenu = require(script.Parent:WaitForChild("BladesMenu"))
local function menuFighters(): { BladesMenu.Fighter }
	local list: { BladesMenu.Fighter } = { { key = "You", label = "You", model = player.Character, own = true } }
	local loadout = (Config :: any).Loadout
	if type(loadout) == "table" and loadout.Dummies == false then
		return list
	end
	local dummies = {}
	for _, model in CollectionService:GetTagged("Combatant") do
		-- (battle bots are left out: they come and go with the battle)
		if model:IsA("Model") and model:GetAttribute("IsDummy") == true and model:GetAttribute("BattleTeam") == nil and model ~= player.Character then
			table.insert(dummies, model)
		end
	end
	table.sort(dummies, function(a, b)
		return a.Name < b.Name
	end)
	for _, model in dummies do
		table.insert(list, { key = model, label = model.Name, model = model, own = false })
	end
	return list
end
local menu = BladesMenu.new({
	parent = hudGui("BladesMenu", Enum.ScreenInsets.CoreUISafeInsets, 20),
	config = Config,
	weapons = Weapons,
	options = PlayerOptions,
	fighters = menuFighters,
	contextParent = ReplicatedStorage:WaitForChild("Inputs"),
	combatContext = context,
	avoid = function()
		return { hud.vitals, hud.status, hud.noticeLabel, hud.weaponLabel }
	end,
	onOptions = function(values)
		for name, value in values do
			options[name] = value
		end
	end,
	onOpen = function(open)
		if open and hud:helpVisible() then
			hud:toggleHelp() -- the menu is the reference now
		end
	end,
	touchControls = function(enabled: boolean): boolean?
		local was: boolean? = nil
		pcall(function()
			was = GuiService.TouchControlsEnabled
			GuiService.TouchControlsEnabled = enabled
		end)
		return was
	end,
})
-- the server's side (BladesLoadout); without it the menu still opens and says so
task.spawn(function()
	local r = Remotes:WaitForChild("Loadout", 20)
	if r and r:IsA("RemoteEvent") then
		menu:setLoadoutSender(function(kind: string, target: Model?, value: string)
			r:FireServer(kind, target, value)
		end)
	end
end)
task.spawn(function()
	local r = Remotes:WaitForChild("Settings", 20)
	if r and r:IsA("RemoteEvent") then
		menu:setSettingsSaver(function(values)
			r:FireServer("Save", values)
		end)
	end
end)

-- Team battle (Config.Battle; run by BladesServer): started, joined and left
-- from the menu's Battle tab through the Battle remote. How it stands is read
-- from the TrainingGround's attributes (BattleRunning, BattleSize,
-- BattleScore<Team>) and our own BattleTeam, and shown in the menu and on
-- the HUD's scoreboard. The server's notices pass on the HUD (and in the
-- menu's status line, should it be open).
local battleConfig = (Config :: any).Battle or {}
local battleTeams: { string } = battleConfig.Teams or { "Red", "Blue" }
local function syncBattle()
	local ground = workspace:FindFirstChild("TrainingGround")
	local scores = {}
	for _, team in battleTeams do
		local v = ground and ground:GetAttribute("BattleScore" .. team)
		scores[team] = if type(v) == "number" then v else 0
	end
	local size = ground and ground:GetAttribute("BattleSize")
	local team = player:GetAttribute("BattleTeam")
	local state = {
		running = ground ~= nil and ground:GetAttribute("BattleRunning") == true,
		size = if type(size) == "number" then size else nil,
		scores = scores,
		team = if type(team) == "string" and team ~= "" then team else nil,
		teams = battleTeams,
		colors = battleConfig.Colors,
	}
	menu:setBattleState(state)
	hud:setBattle(if state.running then state else nil)
end
local groundWatch: RBXScriptConnection? = nil
local function watchGround()
	if groundWatch then
		groundWatch:Disconnect()
		groundWatch = nil
	end
	local ground = workspace:FindFirstChild("TrainingGround")
	if ground then
		groundWatch = ground.AttributeChanged:Connect(function(name: string)
			if string.sub(name, 1, 6) == "Battle" then
				syncBattle()
			end
		end)
	end
	syncBattle()
end
workspace.ChildAdded:Connect(function(child)
	if child.Name == "TrainingGround" then
		watchGround()
	end
end)
workspace.ChildRemoved:Connect(function(child)
	if child.Name == "TrainingGround" then
		watchGround()
	end
end)
player:GetAttributeChangedSignal("BattleTeam"):Connect(syncBattle)
watchGround()
task.spawn(function()
	local r = Remotes:WaitForChild("Battle", 20)
	if r and r:IsA("RemoteEvent") then
		menu:setBattleSender(function(kind: string, value: any?)
			r:FireServer(kind, value)
		end)
		r.OnClientEvent:Connect(function(kind: any, text: any)
			if kind == "Notice" and type(text) == "string" then
				hud:notice(text)
				if menu.open then
					menu:note(text, 4)
				end
			end
		end)
	end
end)

-- options kept from an earlier visit arrive as Player attributes
for _, name in PlayerOptions.Names do
	local function adopt()
		menu:adopt(name, player:GetAttribute(name))
	end
	player:GetAttributeChangedSignal(name):Connect(adopt)
	adopt()
end

-- The cursor: hidden in play (the guard compass is the crosshair), shown
-- whenever something needs a pointer (PlayerOptions.cursorWanted). Read
-- again every frame, last, after the camera and the debug panel have set the
-- mouse, so no sequence of opening, closing, dying or losing focus can leave
-- it hidden.
RunService:BindToRenderStep("BladesCursor", Enum.RenderPriority.Last.Value, function()
	local coreMenu = false
	pcall(function()
		coreMenu = GuiService.MenuIsOpen
	end)
	local want = PlayerOptions.cursorWanted({
		preferred = UserInputService.PreferredInput,
		menuOpen = menu.open,
		coreMenuOpen = coreMenu,
		mouseBehavior = UserInputService.MouseBehavior,
	})
	if UserInputService.MouseIconEnabled ~= want then
		UserInputService.MouseIconEnabled = want
	end
end)

-- Key labels for the controls panel, read from the input bindings of the
-- device the player is using (UserInputService.PreferredInput).
local MOUSE_KEYS = { MouseLeftButton = "LMB", MouseRightButton = "RMB", MouseMiddleButton = "MMB" }
local function keyLabel(action: Instance?, gamepad: boolean): string
	if not action then
		return "?"
	end
	local keys, mouse = {}, {}
	for _, b in action:GetChildren() do
		if b:IsA("InputBinding") and b.KeyCode ~= Enum.KeyCode.Unknown then
			local name = b.KeyCode.Name
			local isPad = string.sub(name, 1, 6) == "Button" or string.sub(name, 1, 4) == "DPad"
			if gamepad and isPad then
				table.insert(keys, (string.gsub(name, "^Button", "")))
			elseif not gamepad and MOUSE_KEYS[name] then
				table.insert(mouse, MOUSE_KEYS[name])
			elseif not gamepad and not isPad and not string.find(name, "Thumbstick") then
				local shown = UserInputService:GetStringForKeyCode(b.KeyCode)
				table.insert(keys, if shown ~= "" then shown else name)
			end
		end
	end
	table.sort(keys)
	table.sort(mouse)
	for _, m in mouse do
		table.insert(keys, m)
	end
	return if #keys > 0 then table.concat(keys, " / ") else "?"
end

-- the controls panel comes back on H (View on a gamepad)
local hudContext = Instance.new("InputContext")
hudContext.Name = "HudContext"
local helpAction = Instance.new("InputAction")
helpAction.Name = "Help"
helpAction.Parent = hudContext
for _, key in { Enum.KeyCode.H, Enum.KeyCode.ButtonSelect } do
	local binding = Instance.new("InputBinding")
	binding.KeyCode = key
	binding.Parent = helpAction
end
hudContext.Parent = ReplicatedStorage:WaitForChild("Inputs")
helpAction.Pressed:Connect(function()
	hud:toggleHelp()
end)

local function applyInputMode()
	local preferred = UserInputService.PreferredInput
	local mode = if preferred == Enum.PreferredInput.Gamepad
		then "Gamepad"
		elseif preferred == Enum.PreferredInput.Touch then "Touch"
		else "KeyboardAndMouse"
	local pad = mode == "Gamepad"
	hud:setControls({
		Attack = keyLabel(attackAction, pad),
		Stab = keyLabel(stabAction, pad),
		Parry = keyLabel(parryAction, pad),
		Feint = keyLabel(feintAction, pad),
		Help = if pad then "View" else keyLabel(helpAction, false),
	})
	hud:setInputMode(mode)
	menu:setInputMode(mode) -- after the HUD: the panel stays clear of the bars where they are now
end
UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(applyInputMode)
applyInputMode()

-- Local swing state ---------------------------------------------------------
type Swing = { action: string, elapsed: number, seq: number, total: number, hit: { [Model]: boolean } }

local current: Swing? = nil
local predict = Prediction.new() -- keeps this copy of our fighter and the server's in step

-- The local fighter: CombatRules state on the server clock, predicted here
-- and corrected by the server (Feedback, and the stamina attributes).
local function clock(): number
	return workspace:GetServerTimeNow()
end
local fighter: Rules.State = Rules.new(clock(), P)
local swingKey = "" -- seq:action:began of the swing on screen
local swingHit: { [Model]: boolean } = {}
local lastElapsed = 0
local appliedKick = CFrame.identity -- camera kick added last frame
local hitStopUntil = 0
local guardFromMouse: () -> string
local shake = 0
local directionAccum = Vector2.zero
local lastEye: CFrame? = nil
local drawnPose = SwingMath.idleOf(nil) -- last pose put on screen
local blendFrom: CFrame? = nil -- eases a jump in swing time (being parried)
local blendLeft = 0
local BLEND_TIME = 0.14
-- Our own feint, while it is drawn: the swing `key` (as swingKey had it) was
-- feinted `cut` seconds into `action` at server time `at`. The sword checks
-- and comes back to guard (SwingMath.feintPose); a flinch or a disarm cancels
-- the same way in the rules but is not one, so it still snaps.
local feintBack: { action: string, cut: number, at: number, key: string }? = nil
local walkSmooth = 1 -- eased movement scale (Rules.moveStep)

local sweepParams = RaycastParams.new()
sweepParams.FilterType = Enum.RaycastFilterType.Exclude
local sweep = Sweep.new(sweepParams, geom.base, geom.tip, P.BladeSamples, geom.edge, geom.span, geom.tipSpan)

-- The sweep skips the player's own body and view, and severed limbs and
-- dropped weapons, which lie around as physics parts: a blade passes through
-- them. Every "BladesGore" folder is skipped, not the first found (a place can
-- carry stale empty ones), and the tagged pieces wherever they are. Rebuilt
-- before each frame's sweep, so a folder made or replaced later is caught.
local function filterSweep(character: Model?)
	local skip: { Instance } = { viewmodel }
	if character then
		table.insert(skip, character)
	end
	for _, child in workspace:GetChildren() do
		if child.Name == "BladesGore" then
			table.insert(skip, child)
		end
	end
	for _, tag in { "SeveredLimb", "DroppedWeapon" } do
		for _, inst in CollectionService:GetTagged(tag) do
			table.insert(skip, inst)
		end
	end
	sweepParams.FilterDescendantsInstances = skip
end

-- Stamina is the server's; between its updates the local rules predict it.
local function syncStamina(character: Model)
	local s, at, regen = character:GetAttribute("BladeStamina"), character:GetAttribute("BladeStaminaAt"), character:GetAttribute("BladeRegenAt")
	if typeof(s) == "number" and typeof(at) == "number" and typeof(regen) == "number" then
		fighter.stamina, fighter.staminaAt, fighter.regenAt = s, at, regen
	end
	local disarmed = character:GetAttribute("BladeDisarmedUntil")
	if typeof(disarmed) == "number" then
		fighter.disarmedUntil = disarmed
	end
end

-- Takes up the weapon `character` carries (none: the default): its
-- parameters, hit geometry and sweep, and the viewmodel's model and trail.
-- Returns whether the weapon changed.
local function equip(character: Model?): boolean
	local info = WeaponView.fighter(character)
	local changed = info.name ~= myWeapon
	myWeapon, P, geom = info.name, info.P, info.geom
	sweep = Sweep.new(sweepParams, geom.base, geom.tip, P.BladeSamples, geom.edge, geom.span, geom.tipSpan)
	buildViewmodelWeapon()
	return changed
end

-- A fresh local fighter, as the server makes one on a respawn or a change of
-- weapon: whatever was swinging is dropped (mid-swing too) and the view
-- eases back to guard; stamina follows the server's attributes again.
local function resetFighter()
	fighter = Rules.new(clock(), P)
	predict.held, predict.driftSince = nil, nil
	current = nil
	swingKey = ""
	feintBack = nil
	hitStopUntil = 0
	lastEye = nil
	blendFrom, blendLeft = drawnPose, BLEND_TIME
end

local function onCharacter(character: Model)
	filterSweep(character)
	equip(character)
	resetFighter()
	motion:equip() -- the weapon is drawn up into view
	walkSmooth = 1
	character:GetAttributeChangedSignal(Weapons.Attribute):Connect(function()
		if player.Character == character and equip(character) then
			resetFighter()
			motion:equip(true) -- a dip as the new weapon comes up
			syncStamina(character)
		end
	end)
	vmArms:watch(character) -- body colours, the armour worn
	for _, name in { "BladeStamina", "BladeStaminaAt", "BladeRegenAt", "BladeDisarmedUntil" } do
		character:GetAttributeChangedSignal(name):Connect(function()
			syncStamina(character)
		end)
	end
	syncStamina(character)
	task.spawn(function()
		local hum = character:WaitForChild("Humanoid", 10)
		if hum and hum:IsA("Humanoid") then
			-- the same rule as the server: only a real jump costs stamina
			hum.StateChanged:Connect(function(old, new)
				Rules.onMoveState(fighter, old.Name, new.Name, clock(), P)
			end)
		end
	end)
end
player.CharacterAdded:Connect(onCharacter)
if player.Character then
	onCharacter(player.Character)
end

local function lookPitch(): number
	return math.asin(math.clamp(camera.CFrame.LookVector.Y, -1, 1))
end

-- Feeds one input to the local rules and tells the server what it became
-- (the server checks that claim with a little slack for the trip).
local function press(input: string)
	if menu.open then
		return -- (the menu's sink should have kept it from arriving at all)
	end
	local character = player.Character
	local hum = character and character:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 then
		return
	end
	local t = clock()
	Rules.tick(fighter, t, P)
	local was, wasStart = fighter.action, fighter.start
	-- a buffered attack is not sent here but when it starts (stepFighter)
	local result, message = Prediction.press(predict, fighter, input, t, P)
	if message then
		ActionRemote:FireServer(message.seq, message.input, lookPitch(), message.claim)
	end
	local wasCfg = was and P.Actions[was]
	if result and result.kind == "Feint" and not fighter.action and wasCfg and wasCfg.kind ~= "Parry" and t - wasStart < wasCfg.windup then
		feintBack = { action = was :: string, cut = t - wasStart, at = t, key = swingKey }
	end
end

-- Advances the local fighter one frame; returns the swing to draw and the
-- swing time at the previous frame (where this frame's sweep starts).
local function stepFighter(dt: number): (Swing?, number)
	if os.clock() < hitStopUntil then
		Rules.delay(fighter, dt * 0.96) -- hit-stop: the swing nearly freezes
	end
	local t = clock()
	Rules.tick(fighter, t, P)
	-- a buffered attack that has just started: now the server hears of it
	local began = Prediction.step(predict, fighter)
	if began then
		ActionRemote:FireServer(began.seq, began.input, lookPitch(), began.claim)
	end
	-- and if the server's view of our action and ours have split for longer
	-- than a trip explains, ours gives way (the swing on screen eases over)
	local me = player.Character
	if me then
		local sAction, sStart, sSeq = me:GetAttribute("BladeAction"), me:GetAttribute("BladeStart"), me:GetAttribute("BladeSeq")
		if typeof(sAction) == "string" and typeof(sStart) == "number" and typeof(sSeq) == "number" then
			Prediction.reconcile(predict, fighter, sAction, sStart, sSeq, t, Config.Validation.DriftGrace, P)
		end
	end

	local action = fighter.action
	if not action then
		if swingKey ~= "" then
			-- a feint of this swing: the render step draws the pull-back
			if not (feintBack and feintBack.key == swingKey) then
				feintBack = nil
				-- cut short (flinch, disarm): ease back to the rest pose
				if current and lastElapsed < current.total - 0.05 then
					blendFrom, blendLeft = drawnPose, BLEND_TIME
				end
			end
			swingKey = ""
		end
		current = nil
		return nil, 0
	end
	local el = t - fighter.start
	local prevT = lastElapsed
	local key = `{fighter.seq}:{action}:{fighter.began}`
	if key ~= swingKey then
		-- a new swing, combo, riposte or morph: ease in from what is on screen
		-- (which may be a feint's pull-back, part way home)
		blendFrom, blendLeft = drawnPose, BLEND_TIME
		feintBack = nil
		if not current or current.seq ~= fighter.seq then
			swingHit = {}
		end
		swingKey = key
		sweep:reset()
		lastEye = nil
		prevT = el
	end
	lastElapsed = el
	current = { action = action, elapsed = el, seq = fighter.seq, total = SwingMath.duration(action, myWeapon), hit = swingHit }
	return current, prevT
end

-- Combat movement, predicted: WalkSpeed follows the same CombatRules.moveStep
-- the server runs, from the move input against the facing. This client owns
-- the character's physics, so setting it here makes it instant; the server's
-- own writes arrive later and are overwritten the next frame.
local function stepWalk(dt: number)
	local character = player.Character
	local hum = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not hum or hum.Health <= 0 or not root or not root:IsA("BasePart") then
		return
	end
	local move = hum.MoveDirection * Vector3.new(1, 0, 1)
	local look = root.CFrame.LookVector * Vector3.new(1, 0, 1)
	local forward = if move.Magnitude > 0.1 and look.Magnitude > 1e-3 then look.Unit:Dot(move.Unit) else nil
	-- armour (the server's Armor attribute) slows the same on both sides
	local mult, eased = Rules.moveStep(walkSmooth, fighter, clock(), dt, P, forward, (character :: Model):GetAttribute("Armor"))
	walkSmooth = eased
	local speed = P.Movement.WalkSpeed * mult
	if math.abs(hum.WalkSpeed - speed) > 1e-3 then
		hum.WalkSpeed = speed
	end
end

-- Own armour (BladesArmor) is drawn exactly when the limb it is welded to
-- is: each piece copies its limb's LocalTransparencyModifier, so in first
-- person the head and torso pieces vanish with the body and never block the
-- view, whatever hides the body.
local function stepArmorVisibility()
	local character = player.Character
	local folder = character and character:FindFirstChild("Armor")
	if not character or not folder then
		return
	end
	for _, d in folder:GetDescendants() do
		if d:IsA("BasePart") then
			local limbName = d:GetAttribute("ArmorLimb")
			local limb = if typeof(limbName) == "string" then character:FindFirstChild(limbName) else nil
			if limb and limb:IsA("BasePart") and d.LocalTransparencyModifier ~= limb.LocalTransparencyModifier then
				d.LocalTransparencyModifier = limb.LocalTransparencyModifier
			end
		end
	end
end

-- Camera turn cap (Mordhau's "turncap"): while attacking, the view may turn
-- at most Config.TurnCap deg/s. The default camera builds each frame's view
-- from the previous camera.CFrame plus this frame's look input, so clamping
-- the change here (after the camera, before anything reads the view) and
-- writing it back holds: the excess turn is dropped, the character faces the
-- clamped view, and gamepad look goes through the same path. The kick added
-- last frame is taken out first so it never accumulates.
-- While the menu is open the view is held where it was when it opened (the
-- same write-back, with no turn allowed), whatever moves the mouse or stick.
local capYaw: number? = nil
local capPitch = 0
local heldView: Vector2? = nil
local function capTurn(dt: number)
	local cf = camera.CFrame * appliedKick:Inverse()
	local hadKick = appliedKick ~= CFrame.identity
	appliedKick = CFrame.identity
	local look = cf.LookVector
	local yaw, pitch = math.atan2(-look.X, -look.Z), math.asin(math.clamp(look.Y, -1, 1))
	local focus = camera.Focus.Position
	local dist = (cf.Position - focus).Magnitude
	local firstPerson = camera.CameraType == Enum.CameraType.Custom and dist < 2
	local holding = menu.open and firstPerson
	if holding then
		heldView = heldView or Vector2.new(yaw, pitch)
		local held = heldView :: Vector2
		yaw, pitch = held.X, held.Y
	else
		heldView = nil
	end
	local limit = if firstPerson and capYaw and not holding then Rules.turnCap(fighter, clock(), P) else nil
	if limit and capYaw then
		local maxYaw, maxPitch = math.rad(limit.X) * dt, math.rad(limit.Y) * dt
		local dYaw = (yaw - capYaw + math.pi) % (2 * math.pi) - math.pi
		yaw = capYaw + math.clamp(dYaw, -maxYaw, maxYaw)
		pitch = capPitch + math.clamp(pitch - capPitch, -maxPitch, maxPitch)
	end
	capYaw, capPitch = if firstPerson then yaw else nil, pitch
	if limit or hadKick or holding then
		local rot = CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0)
		local pos = if firstPerson then focus - rot.LookVector * dist else cf.Position
		camera.CFrame = CFrame.new(pos) * rot
	end
end

-- The strike follows the mouse: the blade travels the way the mouse moved.
-- Direction sensitivity scales the movement before the dead zone
-- (PlayerOptions.strike); at 1 it is the pick it always was.
local function strikeFromMouse(): string
	return PlayerOptions.strike(directionAccum, options.DirectionSensitivity)
end

-- The guard follows the mouse: flick left to guard the left side, up to
-- guard high. (A strike is named for where it starts, so the flick that
-- guards a side is the same one that would throw a strike from the other.)
function guardFromMouse(): string
	local directional = if P.Parry.Directional then true else false
	return PlayerOptions.guard(directionAccum, options.DirectionSensitivity, directional, P.Parry.DefaultGuard)
end

attackAction.Pressed:Connect(function()
	press(strikeFromMouse())
end)
stabAction.Pressed:Connect(function()
	press("Stab")
end)
parryAction.Pressed:Connect(function()
	press(guardFromMouse())
end)
if feintAction then
	feintAction.Pressed:Connect(function()
		press("Feint")
	end)
end

-- The named combo (Config.Combos) the nearest opponent in front of us is
-- finishing with the attack they are throwing now (their BladeFinisher), so
-- the HUD can warn that this one is heavier to parry.
local THREAT_RANGE = 14 -- studs
local THREAT_COS = math.cos(math.rad(60))
local function threatFinisher(): string?
	local character = player.Character
	local eye = camera.CFrame
	local best, bestDist = nil, THREAT_RANGE
	for _, model in CollectionService:GetTagged("Combatant") do
		local name = model:GetAttribute("BladeFinisher")
		if model ~= character and typeof(name) == "string" and name ~= "" then
			local root = model:FindFirstChild("HumanoidRootPart")
			local hum = model:FindFirstChildOfClass("Humanoid")
			if root and root:IsA("BasePart") and hum and hum.Health > 0 then
				local to = root.Position - eye.Position
				local dist = to.Magnitude
				if dist < bestDist and dist > 1e-3 and eye.LookVector:Dot(to / dist) >= THREAT_COS then
					best, bestDist = name, dist
				end
			end
		end
	end
	return best
end

-- Everything the HUD shows, from the local fighter's predicted rules state.
local function hudState(): BladesHud.State
	local t = clock()
	local character = player.Character
	local hum = character and character:FindFirstChildOfClass("Humanoid")
	local action = fighter.action
	local parrying = Rules.kindOf(action, P) == "Parry"
	local attack = if action and not parrying then action else nil
	-- the combo this windup would finish: named only, the bonus needs hits
	-- the server confirms, so the HUD does not promise it
	local finisher: string? = nil
	local finisherOf = (Rules :: any).finisher
	if attack and finisherOf and Rules.phaseOf(fighter, t, P) == "Windup" then
		local ok, def = pcall(finisherOf, fighter, P)
		if ok and def then
			finisher = def.name
		end
	end
	return {
		alive = hum ~= nil and hum.Health > 0,
		health = if hum then hum.Health else 0,
		maxHealth = if hum then hum.MaxHealth else 100,
		stamina = Rules.staminaAt(fighter, t, P),
		staminaMax = P.Stamina.Max,
		regenIn = math.max(0, fighter.regenAt - t),
		regenDelay = P.Stamina.RegenDelay,
		disarmedLeft = math.max(0, fighter.disarmedUntil - t),
		disarmTime = P.Stamina.DisarmTime,
		parryReady = Rules.parryReady(fighter, t, P),
		directional = P.Parry.Directional == true,
		guard = guardFromMouse(),
		heldGuard = if parrying then action else nil,
		blocking = parrying and t >= fighter.parryFrom and t <= fighter.parryUntil,
		strike = strikeFromMouse(),
		attack = attack,
		riposteLeft = if attack then 0 else math.max(0, fighter.parrySuccessAt + P.Riposte.Window - t),
		riposteWindow = P.Riposte.Window,
		finisher = finisher,
		threat = threatFinisher(),
		weapon = myWeapon,
	}
end

-- Where `model` stands, as an angle from straight ahead (+ = right), or nil.
local function angleTo(model: any): number?
	local root = if typeof(model) == "Instance" then model:FindFirstChild("HumanoidRootPart") else nil
	if not root or not root:IsA("BasePart") then
		return nil
	end
	local rel = camera.CFrame:PointToObjectSpace(root.Position)
	if rel.X * rel.X + rel.Z * rel.Z < 1e-4 then
		return nil
	end
	return math.atan2(rel.X, -rel.Z)
end

local KICK: { [string]: Vector3 } = { -- pitch, yaw, roll in degrees at mid-release
	Right = Vector3.new(-0.6, 1.2, 2.2),
	Left = Vector3.new(-0.6, -1.2, -2.2),
	Overhead = Vector3.new(-2.4, 0, 0),
	Under = Vector3.new(1.8, 0, 0.6),
	Stab = Vector3.new(0, 0, 0),
}

local function registerHit(swing: Swing, result: RaycastResult)
	local target = Sweep.findCombatant(result.Instance)
	if not target or swing.hit[target] or target == player.Character then
		return
	end
	-- a teammate in the battle: the blade passes through (the server refuses
	-- such a hit anyway), and the swing goes on to whoever is behind them
	local side = target:GetAttribute("BattleTeam")
	local character = player.Character
	if side ~= nil and character and side == character:GetAttribute("BattleTeam") then
		return
	end
	local hum = target:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 or target:GetAttribute("Down") then
		return -- dead, or a body on the ground (BladesRagdoll): the blade passes through
	end
	swing.hit[target] = true
	fighter.hitAny = true -- a connecting swing costs no miss stamina
	HitRemote:FireServer(swing.seq, target, result.Instance.Name)
	DebugBus.hitSent(swing.seq, target, result)
	hitStopUntil = os.clock() + P.HitStop
	shake = 1
end

RunService:BindToRenderStep("BladesViewmodel", Enum.RenderPriority.Camera.Value + 1, function(dt)
	-- the field of view the player chose, held against anything that resets
	-- it (a respawn, a new camera subject); the debug panel's spectator
	-- camera (Scriptable) keeps its own and hands this one back after
	local fov = options.FieldOfView
	if camera.CameraType ~= Enum.CameraType.Scriptable and math.abs(camera.FieldOfView - fov) > 1e-3 then
		camera.FieldOfView = fov
	end

	-- the mouse picks a side; with the menu open, its movement is the menu's
	local d = directionAction:GetState()
	if typeof(d) == "Vector2" then
		directionAccum = PlayerOptions.accumulate(directionAccum, if menu.open then Vector2.zero else d, dt)
	end

	if vmKey ~= `{myWeapon}:{assetsVersion}` then
		equip(player.Character) -- a weapon model was imported or replaced
	end
	local swing, prevT = stepFighter(dt)
	stepWalk(dt)
	stepArmorVisibility()
	-- the swing, a feint's pull-back or the weapon's own rest pose, and the
	-- drawn motion and how far into it (a feint goes on as its swing did)
	local now = clock()
	local pose, phase, progress, feinting = WeaponView.viewPose(myWeapon, swing, if swing then nil else feintBack, now)
	local drawKey, drawT = swingKey, if swing then swing.elapsed else 0
	if feinting and feintBack then
		drawKey, drawT = feintBack.key, feintBack.cut + (now - feintBack.at)
	elseif not swing then
		feintBack = nil
	end
	capTurn(dt)
	if menu.open then
		-- after the camera, which locks it to the centre in first person
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	end

	-- camera kick and impact shake; the default camera resets it every frame
	local kick = swing and phase == "Release" and KICK[swing.action]
	if kick or shake > 0.01 then
		local k = kick and math.sin(math.pi * progress) or 0
		local kv = kick or Vector3.zero
		local s = shake * 0.012
		local n = os.clock() * 28 -- smooth noise, not a fresh random jolt every frame
		appliedKick = CFrame.Angles(
			math.rad(kv.X) * k + math.noise(n, 0.5) * s,
			math.rad(kv.Y) * k + math.noise(0.5, n) * s,
			math.rad(kv.Z) * k + math.noise(n, 7.5) * s * 0.5
		)
		camera.CFrame *= appliedKick -- capTurn takes it back out next frame
	end
	shake *= math.exp(-dt / 0.08)

	local eye = camera.CFrame

	local cfg = swing and P.Actions[swing.action]
	if swing and cfg and cfg.kind ~= "Parry" and not fighter.stopped then
		-- sweep the slice of this frame that overlaps the release window,
		-- starting from the exact release-start pose and including its tail
		local r0, r1 = cfg.windup, cfg.windup + cfg.release
		if swing.elapsed > r0 and prevT < r1 then
			local span = swing.elapsed - prevT
			local t0, t1 = math.max(prevT, r0), math.min(swing.elapsed, r1 - 1e-6)
			local steps = math.clamp(math.ceil((t1 - t0) * P.SubstepHz), 1, P.MaxSubsteps)
			local results = {}
			filterSweep(player.Character)
			for i = (prevT < r0 and 0 or 1), steps do
				local t = t0 + (t1 - t0) * (i / steps)
				local p = SwingMath.poseAt(swing.action, t, myWeapon)
				local e = lastEye and span > 0 and lastEye:Lerp(eye, (t - prevT) / span) or eye
				DebugBus.sweep(sweep, e * p, results, swing.action, t)
				sweep:step(e * p, results)
			end
			for _, result in results do
				registerHit(swing, result)
			end
		end
	end
	lastEye = eye
	DebugBus.localState(swing, fighter, phase, progress)

	-- what is drawn: the authored pose, any jump in it (new swing, feint,
	-- morph, parried) faded out over the motion instead of snapped
	if blendFrom then
		poseBlend:jump(blendFrom)
		blendFrom = nil
	end
	local shown = poseBlend:step(dt, pose, drawKey, drawT)
	drawnPose = shown

	-- debug: freeze the viewmodel on one moment of an action (for captures)
	local debugAction = Blades:GetAttribute("DebugAction")
	if typeof(debugAction) == "string" and debugAction ~= "" then
		local debugTime = Blades:GetAttribute("DebugTime")
		shown = SwingMath.poseAt(debugAction, typeof(debugTime) == "number" and debugTime or 0, myWeapon)
	end

	-- secondary motion: turn lag, lean, walk bob, jump and landing, breathing,
	-- look, the draw, hit recoil (ViewmodelFeel)
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local hum = character and character:FindFirstChildOfClass("Humanoid")
	local vel = if root and root:IsA("BasePart") then root.AssemblyLinearVelocity else Vector3.zero
	local hitStop = os.clock() < hitStopUntil
	local tip = shown * Vector3.new(0, geom.edge, -geom.tip)
	local hitDir: Vector3? = nil
	if hitStop and not wasHitStop and lastDrawnTip and (tip - lastDrawnTip).Magnitude > 1e-3 then
		hitDir = (tip - lastDrawnTip).Unit
	end
	wasHitStop, lastDrawnTip = hitStop, tip
	local sway = motion:step(dt, eye, {
		speed = Vector2.new(vel.X, vel.Z).Magnitude,
		grounded = hum ~= nil and hum.FloorMaterial ~= Enum.Material.Air,
		fall = -vel.Y,
		swinging = swing ~= nil,
		hit = hitDir,
		velocity = eye:VectorToObjectSpace(vel),
		stamina = Rules.staminaAt(fighter, now, P) / P.Stamina.Max,
		weight = ViewmodelFeel.weaponWeight(P, Config),
		-- dead or down (as `gone` below): drawn up again when back
		hidden = character ~= nil and hum ~= nil and (hum.Health <= 0 or character:GetAttribute("Down") == true),
	})
	-- a one-handed weapon's free hand swings loose behind where it belongs
	local freeAt: Vector3? = nil
	if select(2, SwingMath.grip(myWeapon)) == nil then
		if freeWeapon ~= myWeapon then
			freeHand, freeWeapon = {}, myWeapon
		end
		freeAt = SwingMath.offHandTrail(freeHand, shown, myWeapon, dt)
	else
		freeWeapon = ""
	end
	local rig = SwingMath.viewmodelRig(shown, lastRig, dt, myWeapon, freeAt)
	lastRig = rig
	-- dead or down (BladesRagdoll): the weapon has left our hands (the server
	-- drops it, BladesWeaponDrop), so the viewmodel's weapon and arms are put
	-- out of sight until the respawn or the stand-up
	local gone = character ~= nil and hum ~= nil and (hum.Health <= 0 or character:GetAttribute("Down") == true)
	if gone then
		local away = CFrame.new(0, -500, 0)
		scaleViewmodelWeapon(1)
		vmSword:PivotTo(away * shown)
		placeArm(rightFore, away * rig.rightFore, rig.foreLength)
		placeArm(leftFore, away * rig.leftFore, rig.foreLength)
		placeArm(rightUpper, away * rig.rightUpper, rig.rightUpperLength)
		placeArm(leftUpper, away * rig.leftUpper, rig.leftUpperLength)
	else
		-- drawn as if the view were PlayerOptions.ViewmodelFov wide, whatever
		-- the field of view: camera depth squashed (PlayerOptions.squash), so
		-- the arms and weapon keep their size and place on screen. The hit
		-- sweep above never sees this.
		local k = PlayerOptions.depthScale(camera.FieldOfView)
		local swordAt, swordScale = PlayerOptions.squash(sway * shown, k, VM_LOOK)
		scaleViewmodelWeapon(swordScale)
		vmSword:PivotTo(eye * swordAt)
		-- (the fists stay on the grip, the elbows joined: PlayerOptions.squashArms)
		local arms = PlayerOptions.squashArms(rig, sway, shown, k, ARMS.RightHand, ARMS.LeftHand)
		placeArm(rightFore, eye * arms.rightFore.cf, arms.rightFore.length)
		placeArm(leftFore, eye * arms.leftFore.cf, arms.leftFore.length)
		placeArm(rightUpper, eye * arms.rightUpper.cf, arms.rightUpper.length)
		placeArm(leftUpper, eye * arms.leftUpper.cf, arms.leftUpper.length)
	end
	trail.Enabled = not gone and phase == "Release" and cfg ~= nil and cfg.kind ~= "Parry"

	hud:update(hudState(), dt)
	menu:update(dt)
end)

task.spawn(function()
	while true do
		task.wait(1 / 15)
		LookRemote:FireServer(lookPitch())
	end
end)

-- The server turned down an input: take its view of our swing, unless we
-- have pressed something newer since.
local function resync(deniedSeq: any, action: any, start: any, serverSeq: any)
	Prediction.denied(predict, fighter, deniedSeq, action, start, serverSeq, clock(), P)
end

FeedbackRemote.OnClientEvent:Connect(function(kind, attacker, target, damage, _position, how)
	local me = player.Character
	local targetName = if typeof(target) == "Instance" then target.Name else nil
	local amount = if typeof(damage) == "number" then damage else nil
	if kind == "Rejected" then
		hud:notice("hit rejected: " .. tostring(attacker))
	elseif kind == "Denied" then
		-- ("Denied", seq, reason, action, start, serverSeq)
		resync(attacker, damage, _position, how)
	elseif kind == "Parried" then
		local chamber = how == "Chamber"
		if attacker == me then
			hud:parried(chamber)
			if fighter.action then -- knocked straight into recovery
				Rules.onStopped(fighter, clock(), P)
				blendFrom, blendLeft = drawnPose, BLEND_TIME
			end
			shake = 1.5
		elseif target == me then
			if chamber then
				hud:blocked(nil, true) -- our attack goes on
			else
				Prediction.onParrySuccess(predict, fighter, clock(), P) -- riposte now (a buffered attack is it)
				hud:blocked(fighter.parryGuard, false)
			end
			shake = 0.8
		end
	elseif kind == "WrongGuard" then
		if target == me then
			-- the guards that would have stopped the blow that just landed
			local attack = if typeof(attacker) == "Instance" then attacker:GetAttribute("BladeAction") else nil
			local open = {}
			local AP = Weapons.params(attacker) -- the attacker's weapon
			if typeof(attack) == "string" and AP.Actions[attack] then
				for _, guard in Rules.guardsFor(attack, AP) do
					if guard ~= "Parry" then
						table.insert(open, guard)
					end
				end
			end
			hud:wrongGuard(open, fighter.parryGuard)
		end
	elseif kind == "Flinched" then
		if target == me then
			Rules.onFlinched(fighter, clock(), P)
			hud:flinched()
			if feintBack then -- hit as we pulled back: knocked out of it
				feintBack = nil
				blendFrom, blendLeft = drawnPose, BLEND_TIME
			end
		end
	elseif kind == "Disarmed" then
		if target == me then
			Rules.onDisarmed(fighter, clock(), P)
			hud:disarmed()
			if feintBack then
				feintBack = nil
				blendFrom, blendLeft = drawnPose, BLEND_TIME
			end
		elseif attacker == me then
			hud:disarmedOther(targetName)
		end
	elseif kind == "Hit" or kind == "Kill" then
		if attacker == me then
			if kind == "Kill" then
				hud:killed(amount, targetName)
			else
				hud:hitConfirmed(amount, targetName)
			end
		elseif target == me then
			Rules.onHurt(fighter, clock(), P) -- slowed for a moment
			local hum = me and me:FindFirstChildOfClass("Humanoid")
			hud:hurt(angleTo(attacker), amount, if hum then hum.MaxHealth else 100)
			shake = 1.5
		end
	elseif kind == "Finisher" then
		-- ("Finisher", attacker, target, damage, position, combo name): an
		-- empowered combo finisher landed
		local name = if typeof(how) == "string" then how else nil
		if attacker == me then
			hud:finisher(name)
		elseif target == me then
			hud:finisherTaken(name)
		end
	end
end)

-- Everyone else's sword and arms ----------------------------------------------
-- The whole body is posed by ThirdPerson from the same eye-space pose the
-- attacker's own client sweeps with: torso twist and lean, head, stance and
-- both arms on the grip. Joints are written in PreSimulation, after the
-- Animator, so walking legs survive underneath the stance. Dummies have no
-- walk animation and an anchored root the server slides (its velocity reads
-- zero), so ThirdPerson.stepMotion walks their legs from how they really move
-- and draws them from a root that moves smoothly between replicated steps.
-- Each fighter is drawn with its own weapon (its Weapon attribute): that
-- model in its hands, that weapon's timing for the pose and the feint. The
-- model is swapped when the attribute (or the imported assets) change. Our
-- own character is drawn this way too while the viewmodel is put away
-- (BladesDebug's spectator camera), so it is never seen empty-handed.
local ThirdPerson = require(Blades:WaitForChild("ThirdPerson"))

local remoteFolder = Instance.new("Folder")
remoteFolder.Name = "BladesRemote"
remoteFolder.Parent = workspace

type Drawn = { model: Model, weapon: string, key: string }
local remoteSwords: { [Model]: Drawn } = {}
local held: { [Model]: CFrame } = {} -- this frame's sword, root space
local memories: { [Model]: ThirdPerson.Memory } = {}
local pitches: { [Model]: number } = {} -- drawn look pitch
local motions: { [Model]: ThirdPerson.Motion } = {} -- dummies' walk and drawn root
-- Feints, drawn as a check and a pull-back to guard (ThirdPerson.Feint):
local seenAction: { [Model]: { action: string, start: any } } = {} -- last frame's BladeAction / BladeStart
local feints: { [Model]: { action: string, cut: number, at: number, seenAt: number, late: boolean } } = {}
local healths: { [Model]: number } = {}
local hurtAt: { [Model]: number } = {} -- os.clock() its health last dropped

-- An attack dropped during its windup is a feint, unless its fighter was
-- just hurt (a flinch) or disarmed: those cancel the same way and should
-- snap (BladesEffects tells a feint the same way for its sound). The
-- server stamps BladeStart with the cancel, so the cut is known; the
-- pull-back is timed from when it was seen here, so it starts from the pose
-- on screen. A hurt seen after that (a late flinch) drops it.
local FEINT_HURT = 0.2 -- seconds: a health drop this recent makes a cancel a flinch
local function feintOf(model: Model, action: string, startedAt: any, serverNow: number, dt: number, weapon: string): ThirdPerson.Feint?
	local prev = seenAction[model]
	seenAction[model] = { action = action, start = startedAt }
	local f = feints[model]
	if action ~= "" then
		f = nil
	elseif prev and prev.action ~= "" then
		f = nil
		local cfg = Weapons.params(weapon).Actions[prev.action]
		local hurt = hurtAt[model]
		local disarmed = model:GetAttribute("BladeDisarmedUntil")
		if
			cfg
			and cfg.kind ~= "Parry"
			and typeof(startedAt) == "number"
			and typeof(prev.start) == "number"
			and startedAt > prev.start
			and startedAt - prev.start < cfg.windup
			and not (hurt and os.clock() - hurt < FEINT_HURT)
			and not (typeof(disarmed) == "number" and disarmed > serverNow)
		then
			-- (seen after the windup had already run out here: the release was
			-- drawn, so the pull-back starts from the windup's end and the jump
			-- fade joins it up)
			local at = serverNow - dt / 2
			local drawnCut = at - prev.start
			f = {
				action = prev.action,
				cut = math.min(drawnCut, cfg.windup),
				at = at,
				seenAt = os.clock(),
				late = drawnCut > cfg.windup,
			}
		end
	end
	if f then
		local hurt = hurtAt[model]
		if serverNow - f.at >= SwingMath.feintRecoverTime() or (hurt and hurt > f.seenAt) then
			f = nil
		end
	end
	if not f then
		feints[model] = nil
		return nil
	end
	feints[model] = f
	return { action = f.action, cut = f.cut, since = serverNow - f.at, late = f.late }
end

-- The weapon model drawn for `model`, made or swapped to match the weapon it
-- carries now (and the assets as they are now).
local HIDDEN = CFrame.new(0, -500, 0)
local function drawnWeapon(model: Model): Drawn
	local weapon = Weapons.of(model)
	local key = `{weapon}:{assetsVersion}`
	local drawn = remoteSwords[model]
	if not drawn or drawn.key ~= key then
		if drawn then
			drawn.model:Destroy()
			-- the old weapon's feint timing no longer applies
			seenAction[model] = nil
			feints[model] = nil
		end
		local sword = WeaponView.clone(weapon)
		sword:PivotTo(HIDDEN)
		sword.Parent = remoteFolder
		drawn = { model = sword, weapon = weapon, key = key }
		remoteSwords[model] = drawn
	end
	return drawn :: Drawn
end

local function track(model: Instance)
	if model:IsA("Model") and not remoteSwords[model] then
		drawnWeapon(model)
	end
end
local function untrack(model: Instance)
	local drawn = remoteSwords[model :: Model]
	if drawn then
		drawn.model:Destroy()
		remoteSwords[model :: Model] = nil
	end
	held[model :: Model] = nil
	memories[model :: Model] = nil
	pitches[model :: Model] = nil
	motions[model :: Model] = nil
	seenAction[model :: Model] = nil
	feints[model :: Model] = nil
	healths[model :: Model] = nil
	hurtAt[model :: Model] = nil
end
CollectionService:GetInstanceAddedSignal("Combatant"):Connect(track)
CollectionService:GetInstanceRemovedSignal("Combatant"):Connect(untrack)
for _, model in CollectionService:GetTagged("Combatant") do
	track(model)
end

-- LookPitch arrives 15 times a second; the drawn pitch eases after it so the
-- body and sword do not step
local PITCH_SMOOTH = 0.04

RunService.PreSimulation:Connect(function(dt)
	local serverNow = workspace:GetServerTimeNow()
	for model in remoteSwords do
		held[model] = nil
		local weapon = drawnWeapon(model).weapon
		local root = model:FindFirstChild("HumanoidRootPart")
		local hum = model:FindFirstChildOfClass("Humanoid")
		-- ours is drawn from the viewmodel, unless that is put away
		local firstPerson = model == player.Character and viewmodel.Parent ~= nil
		if firstPerson or not root or not root:IsA("BasePart") or (hum and hum.Health <= 0) or model:GetAttribute("Down") then
			-- dead, down (a ragdoll: no pose, and its weapon lies on the
			-- ground as the server's BladesWeaponDrop copy), streamed out or ours:
			-- start afresh when it is back, so a respawn, stand-up or stream-in
			-- never blends from a stale pose
			memories[model] = nil
			pitches[model] = nil
			motions[model] = nil
			seenAction[model] = nil
			feints[model] = nil
			healths[model] = nil
			continue
		end
		local action = model:GetAttribute("BladeAction")
		local startedAt = model:GetAttribute("BladeStart")
		local look = model:GetAttribute("LookPitch")
		local pitch = typeof(look) == "number" and look or 0
		local lastPitch = pitches[model]
		if lastPitch then
			pitch = lastPitch + (pitch - lastPitch) * (1 - math.exp(-dt / PITCH_SMOOTH))
		end
		pitches[model] = pitch
		local t = 0
		if typeof(action) ~= "string" or typeof(startedAt) ~= "number" then
			action = ""
		else
			t = serverNow - startedAt
		end
		local memory = memories[model]
		if not memory then
			memory = { dt = 0 }
			memories[model] = memory
		end
		memory.dt = dt
		local speed: number, gait: ThirdPerson.Gait?, at: CFrame?
		if model:GetAttribute("IsDummy") then
			local motion = motions[model]
			if not motion then
				motion = ThirdPerson.newMotion()
				motions[model] = motion
			end
			at, gait, speed = ThirdPerson.stepMotion(
				motion,
				root.CFrame,
				model:GetAttribute("MoveVelocity"),
				model:GetAttribute("MoveTeleport"),
				dt
			)
		else
			motions[model] = nil
			local v = root.AssemblyLinearVelocity
			speed = Vector2.new(v.X, v.Z).Magnitude
		end
		if hum then
			local lastHp = healths[model]
			if lastHp and hum.Health < lastHp - 1e-3 then
				hurtAt[model] = os.clock()
			end
			healths[model] = hum.Health
		end
		local feint = feintOf(model, action :: string, startedAt, serverNow, dt, weapon)
		local sol = ThirdPerson.solveAction(action :: string, t, pitch, speed, memory, gait, feint, weapon)
		-- standing still: we pose the legs; moving: the walk animation keeps
		-- them (dummies have none: their walk is ours)
		if ThirdPerson.apply(model, sol, true, gait ~= nil or speed < 1.5, at) then
			held[model] = if at then at * sol.sword else sol.sword
		end
	end
end)

-- Placed after physics from the root's final CFrame, so the sword stays in
-- the hands of a moving character instead of trailing a frame behind.
RunService.PostSimulation:Connect(function()
	for model, drawn in remoteSwords do
		local grip = held[model]
		local root = model:FindFirstChild("HumanoidRootPart")
		if grip and root and root:IsA("BasePart") then
			drawn.model:PivotTo(root.CFrame * grip)
		else
			drawn.model:PivotTo(HIDDEN)
		end
	end
end)

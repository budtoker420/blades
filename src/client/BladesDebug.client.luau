--!nonstrict
-- Debug menu for the combat prototype. It exists only in Studio or for the
-- place's creator (the owner, for a group game); for anyone else this script
-- stops on its first lines. The DebugMenu input action (F2 / K / ]) or the DBG
-- button in the top-right corner opens the panel.
--
-- This script is the host: the overlays, the panel and its tabs, and the
-- wiring. Its siblings:
--   DebugUi     theme and widgets (also used by the plug-in tabs)
--   DebugDraw   adornment Channel pools and the line / dot / disc helpers
--   DebugStats  the Stats tab's numbers, read live from Config
--   DebugLog    the Log tab's line buffer and line text
--   DebugTools, DebugTune   plug-in tabs, loaded if they are there (below)
--
-- The panel has a tab bar under its title and shows one page at a time; it
-- grows with the page up to the screen's height, then the page scrolls. The
-- open tab is kept for the session. Built-in tabs:
--   Overlays  six independent toggles and a colour legend (rebuilt from the
--             live Config each time the tab is shown). Each overlay costs
--             nothing while off: its DebugBus hooks stay no-ops, its
--             adornments are destroyed, and the render step is unbound once
--             every overlay is off.
--     Blade hitbox  the swept blade: sample points and the rays each sub-step
--                   casts, held ~1 s as a fading fan coloured by phase (red
--                   where a ray hit). The local swing is the real sweep data
--                   from BladesClient; everyone else is rebuilt from their
--                   BladeAction / BladeStart / LookPitch attributes.
--     Hurtboxes     every part a ray can hit on every other combatant, tinted
--                   by damage multiplier, flashing when hit.
--     Hit markers   client contact point, client-seen and server-seen part
--                   centres, both blades at the hit, and a label with the result.
--     State         the local swing, the client's combat rules state (queued
--                   input, combo, stamina...) and character attributes, and the
--                   same for the combatant under the crosshair.
--     Reach/parry   ground rings at the blade's reach and the server's range
--                   limit, and the parry cones.
--     Net / perf    ping, FPS, sweep sub-steps and time, hit counters, and the
--                   server-minus-client swing start offset.
--   Time      scrub the viewmodel freeze (Blades DebugAction / DebugTime).
--   Fighters  one block per fighter (you, then each dummy): health; for a
--             dummy auto-attack, repeat one attack, heal; armour (None or a
--             Config.Armor set) and weapon (Config.WeaponOrder) buttons; Heal
--             all. All through DebugRemotes.Dummy (BladesDebugServer).
--   Bots      pick two dummies and start / stop a duel the server bot AI runs
--             (BladesDebugServer relays to BladesBotControl), or have one
--             fight you; live score, health and stamina. Spectate swaps first
--             person for an orbit camera on the duel (right-drag orbits, wheel
--             zooms, Follow A / Follow B / Wide), hides the viewmodel and
--             blocks the local attack and movement inputs.
--   Stats     per weapon and attack: windup / release / recovery, damage,
--             reach, armour pierce, parry, combo and stamina numbers, read
--             live from Config when shown and on Refresh.
--   Log       a combat log: every Feedback event, every server hit report and
--             the local player's swing (start and phase changes), stamped with
--             seconds since the log was started, and a SWING line for every
--             swing that makes contact, anyone's: how early or late it came
--             against a plain swing (ACCEL / DRAG, in ms) and how far the
--             fighter had turned with or against the blade (DebugManip),
--             and a BOTPLAN line for every swing a bot dragged or
--             accelerated: what it planned (DebugManip.planText, sent by
--             BladesDebugServer through DebugRemotes.Plans).
--             Record switches it on and
--             stays on with the panel closed; it hooks nothing while off.
-- Then a tab per plug-in module (DebugTools, DebugTune) that is there: it
-- returns { title, build(ctx) -> handle? } and is built the first time its
-- tab is shown; see `ctx` below. A plug-in that errors shows the error on its
-- page. Built-in tabs use the same mechanism, built at load.
--
-- While the panel is open the camera mode is Classic and the cursor free,
-- so the panel can always be clicked; closing it puts first person back.
-- While a TextBox in the panel has focus the keyboard is sunk, so typing
-- neither moves the character nor attacks nor closes the panel.
-- Overlays are adornments, plus invisible anchor parts for the hit labels
-- (CanCollide / CanQuery / CanTouch off, so the sweep never sees them), all
-- under one local workspace folder, BladesDebug.
--
-- Attribute StartWith on this script (comma-separated ids: blade, hurt,
-- markers, state, arcs, perf, and log to start recording) switches those on
-- at start.

local CollectionService = game:GetService("CollectionService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer

local function authorised(): boolean
	if RunService:IsStudio() then
		return true
	end
	if game.CreatorType == Enum.CreatorType.User then
		return player.UserId == game.CreatorId
	end
	local ok, rank = pcall(player.GetRankInGroup, player, game.CreatorId)
	return ok and rank >= 255
end
if not authorised() then
	return
end

local camera = workspace.CurrentCamera
local Blades = ReplicatedStorage:WaitForChild("Blades")
local Config = require(Blades:WaitForChild("Config"))
local SwingMath = require(Blades:WaitForChild("SwingMath"))
local Sweep = require(Blades:WaitForChild("Sweep"))
local DebugBus = require(Blades:WaitForChild("DebugBus"))
local Rules = require(Blades:WaitForChild("CombatRules"))
local SpectateMath = require(script.Parent:WaitForChild("SpectateMath"))
local WeaponView = require(script.Parent:WaitForChild("WeaponView"))
local ui = require(script.Parent:WaitForChild("DebugUi"))
local Draw = require(script.Parent:WaitForChild("DebugDraw"))
local DebugStats = require(script.Parent:WaitForChild("DebugStats"))
local DebugLog = require(script.Parent:WaitForChild("DebugLog"))
local Manip = require(script.Parent:WaitForChild("DebugManip"))
local BotBrain = require(Blades:WaitForChild("BotBrain")) -- for where a plain swing arrives (hitEta)
local FeedbackRemote = Blades:WaitForChild("Remotes"):WaitForChild("Feedback")
local THEME = ui.THEME

-- Every fighter's blade is drawn where its own weapon hits (Weapons.geometry
-- of its Weapon attribute) and timed by that weapon; the local swing and the
-- Time tools by the local player's weapon, read fresh each time. Config
-- numbers are read where they are used, never cached: the Tune tab changes
-- them at runtime.
local Weapons = require(Blades:WaitForChild("Weapons"))
local function myWeapon(): string
	return Weapons.of(player.Character)
end

local FAN_LIFE = 1.0
local MARKER_LIFE = 6
local FRAME = 1 / 60

local RED = Color3.fromRGB(255, 55, 55)
local YELLOW = Color3.fromRGB(255, 235, 80)
local WHITE = Color3.new(1, 1, 1)
local PHASE_COLOURS = {
	Idle = Color3.fromRGB(150, 150, 150),
	Windup = Color3.fromRGB(255, 190, 50),
	Release = Color3.fromRGB(60, 210, 255),
	Recovery = Color3.fromRGB(175, 125, 255),
}
local OUTCOME_COLOURS = {
	Hit = Color3.fromRGB(90, 255, 120),
	Kill = Color3.fromRGB(90, 255, 120),
	Parried = Color3.fromRGB(110, 170, 255),
	Rejected = Color3.fromRGB(255, 150, 40),
	Passed = Color3.fromRGB(200, 255, 200),
}

-- any phase or result name the combat code adds later gets a stable colour
local function namedColour(map, name: string, s: number?): Color3
	local c = map[name]
	if not c then
		local h = 7
		for i = 1, #name do
			h = (h * 31 + string.byte(name, i)) % 3600
		end
		c = Color3.fromHSV(h / 3600, s or 0.55, 1)
		map[name] = c
	end
	return c
end
local function phaseColour(phase: string): Color3
	return namedColour(PHASE_COLOURS, phase)
end
local function outcomeColour(kind: string): Color3
	return namedColour(OUTCOME_COLOURS, kind, 0.8)
end

local function ms(seconds: number): number
	return math.floor(seconds * 1000 + 0.5)
end

-- every training dummy, by name
local function dummies(): { Model }
	local list = {}
	for _, model in CollectionService:GetTagged("Combatant") do
		if model:IsA("Model") and model:GetAttribute("IsDummy") then
			table.insert(list, model)
		end
	end
	table.sort(list, function(a, b)
		return a.Name < b.Name
	end)
	return list
end

-- every action name in Config.Actions, sorted
local function sortedActions(): { string }
	local names = {}
	for name in Config.Actions do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

-- Drawing (DebugDraw) -----------------------------------------------------------
local line, dot, disc = Draw.line, Draw.dot, Draw.disc
local bladePoints, outlineEnds = Draw.bladePoints, Draw.outlineEnds
local bladeCh = Draw.new("Blade")
local hurtCh = Draw.new("Hurt")
local markerCh = Draw.new("Markers")
local arcCh = Draw.new("Arcs")

-- Shared state ------------------------------------------------------------------
local on = {} -- [toggle id] = true
local pendingSteps = {} -- this frame's local sweep steps, waiting for their hits
local perf = {
	frames = 0,
	steps = 0,
	sweepTime = 0,
	frameSweep = 0,
	maxSweep = 0,
	window = os.clock(),
	sent = 0,
	kinds = {}, -- Feedback kind -> count (the ones about our own hits)
	offset = nil, -- server minus client swing start, ms
	text = "",
}
local localSwing, localRules, localPhase, localProgress = nil, nil, "Idle", 0
local lastSwingKey = ""
local clientStart = nil -- server-clock time the newest local swing started on this client
local spectating = false -- the bot-duel spectator camera has the view (Bots tab)
local getDuelFighters -- () -> (Model?, Model?), set by the Bots tab
local spectateStep -- (camera, dt), set by the Bots tab
local reportsLive = false -- the server is sending validation reports
local bladeMem = setmetatable({}, { __mode = "k" }) -- [model] = { start, t, prev }
local timeAction: string? = nil -- the frozen viewmodel action (Time tab)
local timeT = 0
local playSpeed: number? = nil
local debugRemotes: Instance? = nil
local refresh -- () installs / removes hooks for what is switched on; defined in Wiring

-- the combat log (Log tab); recording only while `on`
local logState = {
	on = false,
	begun = false,
	log = DebugLog.new(),
	manip = Manip.new(), -- every fighter's turn through its current swing (drag / accel measure)
	contact = nil :: any, -- the local swing as it was when its last hit claim went out
}
local function logLine(text: string, mine: boolean, colour: Color3?)
	local e = logState.log:push(os.clock(), text, mine)
	e.colour = colour
end

-- Drag / accel measure (DebugManip), while the log records: every frame each
-- attacking fighter's heading and pitch are sampled, and when a swing makes
-- contact (a Hit, Kill or Parried feedback) a SWING line says how early or
-- late it came against a plain swing and how far the fighter had turned.
local CONTACT_KINDS = { Hit = true, Kill = true, Parried = true }

local function isAttack(action: any): boolean
	local cfg = type(action) == "string" and Config.Actions[action]
	return cfg ~= nil and cfg ~= false and cfg.kind ~= "Parry"
end

local function sampleManip()
	local me = player.Character
	for _, model in CollectionService:GetTagged("Combatant") do
		local action, start = model:GetAttribute("BladeAction"), model:GetAttribute("BladeStart")
		if not isAttack(action) or type(start) ~= "number" then
			continue
		end
		-- our own view is the camera (the attributes trail it); anyone else's
		-- is their root's heading and the LookPitch the server relays
		local look, pitch
		if model == me and not spectating then
			look = camera.CFrame.LookVector
			pitch = math.deg(math.asin(math.clamp(look.Y, -1, 1)))
		else
			local root = model:FindFirstChild("HumanoidRootPart")
			if not root or not root:IsA("BasePart") then
				continue
			end
			look = root.CFrame.LookVector
			local p = model:GetAttribute("LookPitch")
			pitch = if type(p) == "number" then math.deg(p) else 0
		end
		logState.manip:sample(model, start, action, math.deg(math.atan2(-look.X, -look.Z)), pitch, os.clock())
	end
end

-- How far apart two fighters stand: root to root on the flat, and how far
-- the target's root is above the attacker's; nil without both roots.
local function separation(attacker: any, target: any): (number?, number?)
	local function rootOf(who: any): BasePart?
		if typeof(who) ~= "Instance" then
			return nil
		end
		local model = if who:IsA("Model") then who else who:FindFirstAncestorOfClass("Model")
		local root = model and model:FindFirstChild("HumanoidRootPart")
		return if root and root:IsA("BasePart") then root else nil
	end
	local a, b = rootOf(attacker), rootOf(target)
	if not a or not b or a == b then
		return nil, nil
	end
	local d = b.Position - a.Position
	return Vector3.new(d.X, 0, d.Z).Magnitude, d.Y
end

-- the SWING line for `attacker`, whose swing just made contact
local function logManip(kind: string, attacker: any, target: any)
	-- (a fighter "hitting" itself is the Tools tab forcing a state on it)
	if not CONTACT_KINDS[kind] or typeof(attacker) ~= "Instance" or not attacker:IsA("Model") or attacker == target then
		return
	end
	local me = player.Character
	local mine = me ~= nil and attacker == me
	-- the swing as it was sampled: a parry rewrites BladeStart (the server puts
	-- the attacker at the end of its release) before this event arrives
	local swing = logState.manip:contact(attacker, os.clock())
	local action, start = attacker:GetAttribute("BladeAction"), attacker:GetAttribute("BladeStart")
	if swing then
		action, start = swing.action, swing.id
	elseif kind == "Parried" then
		return -- never sampled, and its start no longer says when it made contact
	end
	local elapsed = if type(start) == "number" then workspace:GetServerTimeNow() - start else nil
	-- our own contact is the moment the claim went out, not when the server's
	-- answer came back
	local c = logState.contact
	local distance, rise = separation(attacker, target)
	if mine and c and os.clock() - c.at < 1 then
		action, elapsed = c.action, c.elapsed
		if c.distance then
			distance, rise = c.distance, c.rise
		end
	end
	if not isAttack(action) or not elapsed then
		return
	end
	local weapon = Weapons.of(attacker)
	local P = Weapons.params(attacker)
	local cfg = P.Actions[action]
	local _, phase, progress = SwingMath.poseAt(action, elapsed, weapon)
	local share = Manip.releaseShare(phase, progress, cfg)
	if not share then
		return
	end
	-- where a plain blade first reaches the target from where they stood at
	-- contact; the bots' fighting-distance share when that cannot be told
	local plainShare = if distance then Manip.plainShare(action, weapon, distance, rise) else nil
	local plainAt = if plainShare then plainShare * cfg.release else BotBrain.hitEta(action, 0, P)
	local m = Manip.measure(action, share, cfg.release, plainAt, swing and swing.turn)
	logLine(Manip.text(if mine then "You" else attacker.Name, m), mine, if m.label == "plain" then THEME.dim else YELLOW)
end

-- the BOTPLAN line: what a bot planned for a swing it dragged or accelerated
-- (DebugRemotes.Plans, sent only while we are subscribed: the log records)
local function onPlan(model: any, record: any)
	if not logState.on or typeof(model) ~= "Instance" or type(record) ~= "table" then
		return
	end
	local mine = model == player.Character
	logLine(Manip.planText(if mine then "You" else model.Name, record), mine, THEME.accent)
end

-- DebugBus handlers ---------------------------------------------------------------
local wrappedSweeps = setmetatable({}, { __mode = "k" })

-- times the real step; installed on the sweep object only while Net/perf is on
local function timedStep(self, swordCFrame, out)
	local t0 = os.clock()
	Sweep.step(self, swordCFrame, out)
	local spent = os.clock() - t0
	perf.sweepTime += spent
	perf.frameSweep += spent
end

local function onSweep(sweepObj, swordCFrame: CFrame, results, action, t)
	perf.steps += 1
	if on.perf and type(sweepObj) == "table" and not wrappedSweeps[sweepObj] then
		wrappedSweeps[sweepObj] = true
		sweepObj.step = timedStep
	end
	if on.blade or on.markers then
		table.insert(pendingSteps, {
			sweep = sweepObj,
			prev = sweepObj.prev, -- the points this step's rays start from (nil on the first step)
			cf = swordCFrame,
			results = results,
			first = #results, -- results past this index came from this step (or a later one)
			action = action,
			t = t,
		})
	end
end

local function unwrapSweeps()
	for obj in wrappedSweeps do
		obj.step = nil
	end
	table.clear(wrappedSweeps)
end

-- swing: the swing on screen (or nil); rules: the client's whole combat
-- state (shown field by field, whatever it holds)
local function onLocalState(swing, rules, phase, progress)
	localSwing, localRules = swing, rules
	localPhase, localProgress = phase, progress
	local key = if type(swing) == "table" then tostring(swing.seq) .. ":" .. tostring(swing.action) else ""
	if key ~= lastSwingKey then
		lastSwingKey = key
		if type(swing) == "table" and type(swing.elapsed) == "number" then
			clientStart = workspace:GetServerTimeNow() - swing.elapsed
		end
	end
	if logState.on then
		local text = logState.log:swing(swing, phase)
		if text then
			logLine(text, true, if type(phase) == "string" then phaseColour(phase) else nil)
		end
	end
end

-- Hurtboxes ----------------------------------------------------------------------
local drawHurtboxes, flashPart, flashNearest, multiplierColour
do
	local partCache = setmetatable({}, { __mode = "k" })
	local flashUntil = setmetatable({}, { __mode = "k" })

	local function hitParts(model: Model): { BasePart }
		local now = os.clock()
		local c = partCache[model]
		if not c or now - c.at > 1 then
			local parts = {}
			for _, d in model:GetDescendants() do
				if d:IsA("BasePart") and d.CanQuery then
					table.insert(parts, d)
				end
			end
			c = { parts = parts, at = now }
			partCache[model] = c
		end
		return c.parts
	end

	-- same zone rule BladesServer applies to a hit part
	local function multiplierOf(part: BasePart): number
		local zone = if part.Name == "HumanoidRootPart" then "Torso" else part.Name
		return Config.ZoneMultiplier[zone] or Config.LimbMultiplier
	end

	-- the lowest and highest multiplier, from the live Config
	local function multRange(): (number, number)
		local lo, hi = Config.LimbMultiplier, Config.LimbMultiplier
		for _, m in Config.ZoneMultiplier do
			lo, hi = math.min(lo, m), math.max(hi, m)
		end
		return lo, hi
	end

	function multiplierColour(m: number, lo: number?, hi: number?): Color3
		if not lo or not hi then
			lo, hi = multRange()
		end
		local u = if hi > lo then math.clamp((m - lo) / (hi - lo), 0, 1) else 0.5
		return Color3.fromHSV((1 - u) * 0.33, 0.85, 1) -- green (low) to red (high)
	end

	function flashPart(part: Instance?)
		if part then
			flashUntil[part] = os.clock() + 0.35
		end
	end

	function flashNearest(model: Model, pos: Vector3)
		local best, bestD = nil, math.huge
		for _, p in hitParts(model) do
			local d = (p.Position - pos).Magnitude
			if d < bestD then
				best, bestD = p, d
			end
		end
		flashPart(best)
	end

	function drawHurtboxes(now: number)
		local me = player.Character
		local lo, hi = multRange()
		for _, model in CollectionService:GetTagged("Combatant") do
			if model == me or not model:IsA("Model") then
				continue
			end
			for _, part in hitParts(model) do
				if not part.Parent then
					continue
				end
				local box = hurtCh:frameItem("SelectionBox")
				box.Adornee = part
				local flash = (flashUntil[part] or 0) > now
				local colour = if flash then WHITE else multiplierColour(multiplierOf(part), lo, hi)
				box.Color3 = colour
				box.SurfaceColor3 = colour
				box.LineThickness = if flash then 0.06 else 0.025
				box.SurfaceTransparency = if flash then 0.35 else 0.88
				box.Transparency = 0
			end
		end
	end
end

-- Blades -------------------------------------------------------------------------
local drawBlades
do
	local function drawLocalSteps()
		for i, e in pendingSteps do
			local nxt = pendingSteps[i + 1]
			local sameFrame = nxt ~= nil and nxt.results == e.results
			local last = if sameFrame then nxt.first else #e.results
			local hit = last > e.first
			local sw = e.sweep
			local n = sw.samples
			local cur = bladePoints(e.cf, sw.base, sw.tip, n, sw.edge)
			local phase = if type(e.action) == "string" and type(e.t) == "number"
				then select(2, SwingMath.poseAt(e.action, e.t, myWeapon()))
				else "Release"
			local colour = if hit then RED else phaseColour(phase)
			-- the guard-to-tip ray (and its reverse) ...
			line(bladeCh, cur[1], cur[n], colour, if hit then 3 else 2, FAN_LIFE, 0.25, false)
			-- ... the rays down the blade's outline ...
			for _, ends in outlineEnds(e.cf, sw.base, sw.tip, sw.lines) do
				line(bladeCh, ends[1], ends[2], colour, 1, FAN_LIFE, 0.35, false)
			end
			-- ... and every sample's ray from where it was last step
			local prev = e.prev
			if prev then
				for k = 1, n do
					line(bladeCh, prev[k], cur[k], colour, 1.5, FAN_LIFE, 0.15, false)
				end
			end
			for k = e.first + 1, last do
				dot(bladeCh, e.results[k].Position, 0.1, RED, FAN_LIFE, 0, true)
			end
			if not sameFrame then -- sample points, once per frame
				for k = 1, n do
					dot(bladeCh, cur[k], 0.03, colour, FAN_LIFE, 0.2, false)
				end
			end
		end
	end

	local function drawRemoteBlade(model: Model, serverNow: number, samples: number)
		local root = model:FindFirstChild("HumanoidRootPart")
		if not root or not root:IsA("BasePart") then
			return
		end
		local action = model:GetAttribute("BladeAction")
		local start = model:GetAttribute("BladeStart")
		local pitch = model:GetAttribute("LookPitch")
		local t = 0
		if typeof(action) ~= "string" or typeof(start) ~= "number" then
			action, start = "", 0
		else
			t = serverNow - start
		end
		local eye = SwingMath.eyeFromRoot(root.CFrame, if typeof(pitch) == "number" then pitch else 0)
		local weapon = Weapons.of(model)
		local g = Weapons.geometry(weapon)
		local pose, phase = SwingMath.poseAt(action, t, weapon)
		local pts = bladePoints(eye * pose, g.base, g.tip, samples, g.edge)
		local colour = phaseColour(phase)
		line(bladeCh, pts[1], pts[samples], colour, 3, nil, 0, true)
		for _, ends in outlineEnds(eye * pose, g.base, g.tip, Sweep.outline(g.edge, g.span, g.tipSpan)) do
			line(bladeCh, ends[1], ends[2], colour, 1, nil, 0.2, true)
		end
		for k = 1, samples do
			dot(bladeCh, pts[k], 0.05, colour, nil, 0.2, true)
		end
		-- the steps an attacker's sweep would take between last frame and this one
		local mem = bladeMem[model]
		if mem and mem.start == start and phase ~= "Idle" and t > mem.t and mem.prev and #mem.prev == samples then
			local steps = math.clamp(math.ceil((t - mem.t) * Config.SubstepHz), 1, Config.MaxSubsteps)
			local prev = mem.prev
			for i = 1, steps do
				local ti = mem.t + (t - mem.t) * (i / steps)
				local p, ph = SwingMath.poseAt(action, ti, weapon)
				local cur = if i == steps then pts else bladePoints(eye * p, g.base, g.tip, samples, g.edge)
				local c = phaseColour(ph)
				local release = ph == "Release"
				line(bladeCh, cur[1], cur[samples], c, if release then 2 else 1, FAN_LIFE, if release then 0.25 else 0.6, false)
				if release and prev then
					for k = 1, samples do
						line(bladeCh, prev[k], cur[k], c, 1, FAN_LIFE, 0.2, false)
					end
				end
				prev = cur
			end
		end
		if not mem then
			mem = {}
			bladeMem[model] = mem
		end
		mem.start, mem.t, mem.prev = start, t, pts
	end

	function drawBlades(serverNow: number)
		local samples = math.max(Config.BladeSamples, 2)
		drawLocalSteps()
		local me = player.Character
		for _, model in CollectionService:GetTagged("Combatant") do
			if model ~= me and model:IsA("Model") then
				drawRemoteBlade(model, serverNow, samples)
			end
		end
		-- the local blade where the sweep would test it right now, and the frozen
		-- action; both hang off the camera, so not while spectating
		if spectating then
			return
		end
		local swing = localSwing
		local action = if type(swing) == "table" and type(swing.action) == "string" then swing.action else ""
		local elapsed = if type(swing) == "table" and type(swing.elapsed) == "number" then swing.elapsed else 0
		local weapon = myWeapon()
		local geom = Weapons.geometry(weapon)
		local pose, phase = SwingMath.poseAt(action, elapsed, weapon)
		local pts = bladePoints(camera.CFrame * pose, geom.base, geom.tip, samples, geom.edge)
		line(bladeCh, pts[1], pts[samples], phaseColour(phase), 1.5, nil, 0.3, true)
		for _, ends in outlineEnds(camera.CFrame * pose, geom.base, geom.tip, Sweep.outline(geom.edge, geom.span, geom.tipSpan)) do
			line(bladeCh, ends[1], ends[2], phaseColour(phase), 1, nil, 0.5, true)
		end
		-- the frozen action's whole path, and the frozen pose
		if timeAction then
			local eye = camera.CFrame
			local duration = SwingMath.duration(timeAction, weapon)
			local n = math.clamp(math.floor(duration * 30), 2, 90)
			for i = 0, n do
				local p, ph = SwingMath.poseAt(timeAction, duration * i / n, weapon)
				local g = bladePoints(eye * p, geom.base, geom.tip, 2, geom.edge)
				line(bladeCh, g[1], g[2], phaseColour(ph), 1.5, nil, 0.4, false)
			end
			local p, ph = SwingMath.poseAt(timeAction, timeT, weapon)
			local f = bladePoints(eye * p, geom.base, geom.tip, samples, geom.edge)
			line(bladeCh, f[1], f[samples], phaseColour(ph), 4, nil, 0, true)
			for k = 1, samples do
				dot(bladeCh, f[k], 0.04, WHITE, nil, 0, true)
			end
		end
	end
end

-- Hit markers ----------------------------------------------------------------------
-- One record per hit claim (ours) or server result (anyone's). Ours are
-- filled in as the server's report and the Feedback event arrive. The same
-- events feed the combat log while it records.
local onHitSent, onReport, onFeedback, drawRecords, clearRecords
do
	local records = {}

	local function stepOf(result)
		for i = #pendingSteps, 1, -1 do
			local e = pendingSteps[i]
			if table.find(e.results, result, e.first + 1) then
				return e
			end
		end
		return nil
	end

	function onHitSent(seq, target, result)
		perf.sent += 1
		local part = result and result.Instance
		if logState.on then
			logLine(string.format("CLAIM     #%s > %s %s", tostring(seq), DebugLog.describe(target), if part then part.Name else "-"), true, YELLOW)
			local sw = localSwing
			if type(sw) == "table" and type(sw.action) == "string" and type(sw.elapsed) == "number" then
				local distance, rise = separation(player.Character, target)
				logState.contact = { at = os.clock(), action = sw.action, elapsed = sw.elapsed, distance = distance, rise = rise }
			end
		end
		if on.hurt then
			flashPart(part)
		end
		if not on.markers or not result then
			return
		end
		local rec = {
			born = os.clock(),
			mine = true,
			seq = seq,
			target = target,
			partName = part and part.Name,
			contact = result.Position,
			clientPart = part and part:IsA("BasePart") and part.Position,
		}
		local e = stepOf(result)
		if e then
			local pts = bladePoints(e.cf, e.sweep.base, e.sweep.tip, 2, e.sweep.edge)
			rec.clientBlade = pts
		end
		table.insert(records, rec)
	end

	function onReport(r)
		if type(r) ~= "table" then
			return
		end
		if logState.on then
			local text, mine = DebugLog.report(player.Character, r)
			logLine(text, mine, outcomeColour(tostring(r.result or "Passed")))
		end
		if not on.markers then
			return
		end
		reportsLive = true
		local rec
		if r.attacker ~= nil and r.attacker == player.Character then
			for _, x in records do
				if x.mine and not x.server and x.seq == r.seq and x.target == r.target then
					rec = x
					break
				end
			end
		end
		if not rec then
			rec = { born = os.clock(), mine = false, seq = r.seq, target = r.target, partName = r.partName }
			table.insert(records, rec)
		end
		rec.server = r
		if r.result == "Rejected" then
			rec.outcome = { kind = "Rejected", text = r.reason }
		end
		rec.dirty = true
	end

	local function describe(...): string
		local parts = {}
		for i = 1, select("#", ...) do
			local v = select(i, ...)
			table.insert(parts, if typeof(v) == "Instance" then v.Name else tostring(v))
		end
		return table.concat(parts, " ")
	end

	function onFeedback(kind, a, b, c, d, ...)
		if type(kind) ~= "string" then
			return
		end
		local me = player.Character
		if logState.on then
			local text, mine = DebugLog.feedback(me, kind, a, b, c, d, ...)
			logLine(text, mine, outcomeColour(kind))
			logManip(kind, a, b)
		end
		local aboutMe = typeof(a) ~= "Instance" or (me ~= nil and a == me)
		if aboutMe then
			perf.kinds[kind] = (perf.kinds[kind] or 0) + 1
		end
		if on.hurt and typeof(b) == "Instance" and b:IsA("Model") and typeof(d) == "Vector3" then
			flashNearest(b, d)
		end
		if not on.markers then
			return
		end
		if typeof(a) == "Instance" then
			-- (kind, attacker, target, damage, position, ...)
			local rec
			if me and a == me then
				for _, x in records do
					if x.mine and not x.outcome and x.target == b then
						rec = x
						break
					end
				end
			end
			if not rec then
				rec = { born = os.clock(), mine = false, attacker = a, target = b }
				table.insert(records, rec)
			end
			rec.outcome = { kind = kind, damage = c, pos = if typeof(d) == "Vector3" then d else nil, text = (select("#", ...) > 0) and describe(...) or nil }
			rec.dirty = true
		elseif kind == "Rejected" and not reportsLive then
			-- ("Rejected", reason) without the debug server: pin it on our oldest open claim.
			-- Other message kinds (e.g. Denied, about inputs) are only counted.
			for _, x in records do
				if x.mine and not x.outcome then
					x.outcome = { kind = kind, text = describe(a, b, c, d, ...) }
					x.dirty = true
					break
				end
			end
		end
	end

	-- a BillboardGui on an invisible part nothing can touch, hit or query
	local function labelFor(rec)
		local anchor = Instance.new("Part")
		anchor.Name = "HitLabel"
		anchor.Anchored = true
		anchor.CanCollide = false
		anchor.CanQuery = false
		anchor.CanTouch = false
		anchor.CastShadow = false
		anchor.Transparency = 1
		anchor.Size = Vector3.new(0.05, 0.05, 0.05)
		local bb = Instance.new("BillboardGui")
		bb.AlwaysOnTop = true
		bb.LightInfluence = 0
		bb.MaxDistance = 80
		bb.Size = UDim2.fromOffset(260, 64)
		bb.SizeOffset = Vector2.new(0, 0.6)
		local text = Instance.new("TextLabel")
		text.Name = "Text"
		text.Size = UDim2.fromScale(1, 1)
		text.BackgroundTransparency = 1
		text.Font = Enum.Font.Code
		text.TextSize = 14
		text.TextStrokeTransparency = 0.25
		text.TextYAlignment = Enum.TextYAlignment.Bottom
		text.TextColor3 = WHITE
		text.Parent = bb
		bb.Parent = anchor
		anchor.Parent = markerCh:holder()
		rec.label, rec.text = anchor, text
		return text
	end

	local function recordText(rec): (string, Color3)
		local o, s = rec.outcome, rec.server
		local kind = (o and o.kind) or (s and s.result) or "waiting"
		local lines = {}
		local head = tostring(rec.partName or (rec.target and typeof(rec.target) == "Instance" and rec.target.Name) or "?")
		if o and type(o.damage) == "number" and o.damage ~= 0 then
			head ..= "  -" .. tostring(o.damage)
		end
		table.insert(lines, head .. "  " .. string.upper(kind))
		if o and o.text then
			table.insert(lines, tostring(o.text))
		end
		local serverPos = (s and s.partPosition) or (o and o.pos)
		if rec.clientPart and serverPos then
			table.insert(lines, string.format("client/server part gap %.2f studs", (serverPos - rec.clientPart).Magnitude))
		end
		if s and type(s.elapsed) == "number" then
			table.insert(lines, string.format("server: %d ms into %s (%s %d%%)", ms(s.elapsed), tostring(s.action), tostring(s.phase), math.floor((s.progress or 0) * 100)))
		end
		if not rec.mine and typeof(rec.attacker) == "Instance" then
			table.insert(lines, "by " .. rec.attacker.Name)
		end
		local colour = if kind == "waiting" then WHITE else outcomeColour(kind)
		return table.concat(lines, "\n"), colour
	end

	function drawRecords(now: number)
		local w = 0
		local n = #records
		for i = 1, n do
			local rec = records[i]
			if now - rec.born > MARKER_LIFE then
				if rec.label then
					rec.label:Destroy()
				end
				continue
			end
			w += 1
			records[w] = rec
			local o, s = rec.outcome, rec.server
			local kind = (o and o.kind) or (s and s.result) or "waiting"
			local colour = if kind == "waiting" then WHITE else outcomeColour(kind)
			local alpha = math.clamp((now - rec.born) / MARKER_LIFE, 0, 1) ^ 3
			local serverPos = (s and s.partPosition) or (o and o.pos)
			if rec.contact then
				dot(markerCh, rec.contact, 0.12, YELLOW, nil, alpha, true)
			end
			if rec.clientPart then
				dot(markerCh, rec.clientPart, 0.08, YELLOW, nil, alpha, true)
			end
			if serverPos then
				dot(markerCh, serverPos, 0.15, colour, nil, alpha, true)
				if rec.clientPart then
					line(markerCh, rec.clientPart, serverPos, WHITE, 2, nil, alpha, true)
				end
			end
			if rec.clientBlade then
				line(markerCh, rec.clientBlade[1], rec.clientBlade[2], YELLOW, 2, nil, alpha, true)
			end
			if s and s.bladeBase and s.bladeTip then
				line(markerCh, s.bladeBase, s.bladeTip, colour, 2, nil, alpha, true)
			end
			local anchor = serverPos or rec.contact
			if anchor then
				local text = rec.text or labelFor(rec)
				if rec.dirty or not rec.labelDone then
					local str, c = recordText(rec)
					text.Text = str
					text.TextColor3 = c
					rec.dirty, rec.labelDone = false, true
				end
				rec.label.CFrame = CFrame.new(anchor)
				text.TextTransparency = alpha
				text.TextStrokeTransparency = 0.25 + 0.75 * alpha
			end
		end
		for i = w + 1, n do
			records[i] = nil
		end
	end

	function clearRecords()
		for _, rec in records do
			if rec.label then
				rec.label:Destroy()
			end
		end
		table.clear(records)
	end
end

-- Reach and parry arcs ---------------------------------------------------------------
local function isParryAction(action): boolean
	local cfg = type(action) == "string" and Config.Actions[action]
	return cfg and cfg.kind == "Parry" or false
end

local function drawArcs()
	local facing = Config.ParryFacingDot
	local cone = Config.Parry and Config.Parry.ConeDeg
	local tolerance = (Config.Validation and Config.Validation.RangeTolerance) or 0
	for _, model in CollectionService:GetTagged("Combatant") do
		local root = model:FindFirstChild("HumanoidRootPart")
		if not root or not root:IsA("BasePart") then
			continue
		end
		local ground = root.Position - Vector3.new(0, root.Size.Y / 2 + 1.8, 0) -- R6 legs are 2 studs; sit 0.2 above the feet
		local look = root.CFrame.LookVector
		-- this fighter's weapon's reach, and the server's limit on it
		local reach = Weapons.geometry(Weapons.of(model)).reach
		local limit = reach + tolerance
		disc(arcCh, ground, look, reach, reach - 0.12, 360, Color3.fromRGB(60, 210, 255), 0.15)
		disc(arcCh, ground, look, limit, limit - 0.06, 360, Color3.fromRGB(255, 150, 40), 0.45)
		local parrying = isParryAction(model:GetAttribute("BladeAction"))
		if type(facing) == "number" then
			-- where the attacker must stand for this defender's parry to count
			local half = math.deg(math.acos(math.clamp(facing, -1, 1)))
			disc(arcCh, ground + Vector3.new(0, 0.02, 0), look, reach, 0, half * 2, Color3.fromRGB(110, 170, 255), if parrying then 0.45 else 0.8)
		end
		if type(cone) == "number" then
			-- the angle the blade must come from, relative to the view
			disc(arcCh, ground + Vector3.new(0, 0.04, 0), look, reach * 0.6, reach * 0.6 - 0.1, cone * 2, Color3.fromRGB(200, 120, 255), if parrying then 0.1 else 0.5)
		end
	end
end

-- State readout ----------------------------------------------------------------------
local phaseText, stateText
do
	local function fmt(v, serverNow: number): string
		local t = typeof(v)
		if t == "number" then
			if v ~= v then
				return "nan"
			elseif math.abs(v) >= 1e8 then -- a server-clock timestamp
				return string.format("%+.3fs", v - serverNow)
			elseif v == math.floor(v) then
				return tostring(v)
			end
			return string.format("%.3f", v)
		elseif t == "table" then
			-- small flat tables inline, anything bigger as a count
			local parts, n = {}, 0
			for k, x in v do
				n += 1
				if n <= 3 and type(x) ~= "table" then
					table.insert(parts, (if typeof(k) == "Instance" then k.Name else tostring(k)) .. "=" .. fmt(x, serverNow))
				end
			end
			if n > 0 and n <= 3 and #parts == n then
				return "{" .. table.concat(parts, ",") .. "}"
			end
			return "{" .. n .. "}"
		elseif t == "Instance" then
			return v.Name
		elseif t == "Vector3" then
			return string.format("(%.1f,%.1f,%.1f)", v.X, v.Y, v.Z)
		elseif t == "Vector2" then
			return string.format("(%.1f,%.1f)", v.X, v.Y)
		elseif t == "CFrame" then
			return fmt(v.Position, serverNow)
		elseif t == "string" then
			return if v == "" then '""' else v
		end
		return tostring(v)
	end

	local function fields(tbl, serverNow: number): string
		local keys = {}
		for k in tbl do
			if type(k) == "string" then
				table.insert(keys, k)
			end
		end
		table.sort(keys)
		local out = {}
		for i, k in keys do
			table.insert(out, k .. "=" .. fmt(tbl[k], serverNow))
			if i % 4 == 0 and i < #keys then
				table.insert(out, "\n        ")
			end
		end
		return table.concat(out, "  ")
	end

	function phaseText(action, phase, progress, weapon: string?): string
		if type(phase) ~= "string" then
			return "-"
		end
		progress = if type(progress) == "number" then progress else 0
		local cfg = type(action) == "string" and Weapons.params(weapon).Actions[action]
		local len = cfg and cfg[string.lower(phase)]
		if type(len) == "number" then
			return string.format("%s %d/%d ms (%d%%)", phase, ms(progress * len), ms(len), math.floor(progress * 100))
		end
		return string.format("%s %d%%", phase, math.floor(progress * 100))
	end

	local aimParams = RaycastParams.new()
	aimParams.FilterType = Enum.RaycastFilterType.Exclude
	local aimTarget, aimAt = nil, 0

	local function crosshairTarget()
		local filter = { camera }
		if player.Character then
			table.insert(filter, player.Character)
		end
		aimParams.FilterDescendantsInstances = filter
		local cf = camera.CFrame
		local hit = workspace:Raycast(cf.Position, cf.LookVector * 40, aimParams)
		local model = hit and Sweep.findCombatant(hit.Instance)
		if model and model ~= player.Character then
			aimTarget, aimAt = model, os.clock()
		elseif aimTarget and (not aimTarget.Parent or os.clock() - aimAt > 3) then
			aimTarget = nil
		end
		return aimTarget
	end

	function stateText(serverNow: number): string
		local lines = {}
		local swing = localSwing
		local action = type(swing) == "table" and swing.action or nil
		table.insert(lines, string.format("LOCAL   %s   %s   %s", tostring(action or "-"), phaseText(action, localPhase, localProgress, myWeapon()), myWeapon()))
		table.insert(lines, "swing   " .. (if type(swing) == "table" then fields(swing, serverNow) else "none"))
		table.insert(lines, "rules   " .. (if type(localRules) == "table" then fields(localRules, serverNow) else "none"))
		local me = player.Character
		if me then
			local hum = me:FindFirstChildOfClass("Humanoid")
			if hum then
				table.insert(lines, string.format("health  %d/%d", math.floor(hum.Health + 0.5), math.floor(hum.MaxHealth + 0.5)))
			end
			table.insert(lines, "attrs   " .. fields(me:GetAttributes(), serverNow))
		end
		local function combatant(label: string, target: Model, from: Model?)
			table.insert(lines, "")
			local tAction = target:GetAttribute("BladeAction")
			local tStart = target:GetAttribute("BladeStart")
			local phase, progress = "Idle", 0
			local tWeapon = Weapons.of(target)
			if type(tAction) == "string" and type(tStart) == "number" then
				local _
				_, phase, progress = SwingMath.poseAt(tAction, serverNow - tStart, tWeapon)
			end
			local hum = target:FindFirstChildOfClass("Humanoid")
			local root = target:FindFirstChild("HumanoidRootPart")
			local fromRoot = from and from:FindFirstChild("HumanoidRootPart")
			local dist = if root and fromRoot then (root.Position - fromRoot.Position).Magnitude else nil
			table.insert(lines, string.format("%-7s %s   %s   %s   %s", label, target.Name, tostring(if tAction == "" then "-" else tAction), phaseText(tAction, phase, progress, tWeapon), tWeapon))
			table.insert(lines, string.format("health  %s   dist %s", if hum then string.format("%d/%d", math.floor(hum.Health + 0.5), math.floor(hum.MaxHealth + 0.5)) else "-", if dist then string.format("%.1f", dist) else "-"))
			table.insert(lines, "attrs   " .. fields(target:GetAttributes(), serverNow))
		end
		if spectating and getDuelFighters then
			-- both duellists instead of the crosshair target (dist is to each other)
			local a, b = getDuelFighters()
			if a then
				combatant("DUEL A", a, b)
			end
			if b then
				combatant("DUEL B", b, a)
			end
		else
			local target = crosshairTarget()
			if target then
				combatant("TARGET", target, me)
			end
		end
		return table.concat(lines, "\n")
	end
end

-- Net / perf ------------------------------------------------------------------------
local perfText, watchStart, stopWatchingStart
do
	local KNOWN_KINDS = { "Hit", "Kill", "Parried", "Rejected" }

	function perfText(now: number): string
		local span = now - perf.window
		if span >= 0.25 then
			local frames = math.max(perf.frames, 1)
			local fps = perf.frames / span
			local steps = perf.steps / frames
			local sweepMs = perf.sweepTime * 1000 / frames
			local counts = { "sent " .. perf.sent }
			local seen = {}
			for _, k in KNOWN_KINDS do
				table.insert(counts, k .. " " .. (perf.kinds[k] or 0))
				seen[k] = true
			end
			for k, n in perf.kinds do
				if not seen[k] then
					table.insert(counts, k .. " " .. n)
				end
			end
			perf.text = string.format(
				"ping %d ms | %d fps | sweep %.1f steps %.3f ms/frame (max %.3f) | %s | start offset %s",
				ms(player:GetNetworkPing()),
				math.floor(fps + 0.5),
				steps,
				sweepMs,
				perf.maxSweep * 1000,
				table.concat(counts, " "),
				if perf.offset then string.format("%+d ms", math.floor(perf.offset + 0.5)) else "-"
			)
			perf.frames, perf.steps, perf.sweepTime, perf.maxSweep, perf.window = 0, 0, 0, 0, now
		end
		return perf.text
	end

	-- the server stamps BladeStart when our Action remote arrives
	local startConns = {}
	function stopWatchingStart()
		for _, c in startConns do
			c:Disconnect()
		end
		table.clear(startConns)
	end
	function watchStart(character: Model)
		stopWatchingStart()
		table.insert(startConns, character:GetAttributeChangedSignal("BladeStart"):Connect(function()
			local s = character:GetAttribute("BladeStart")
			if typeof(s) == "number" and s > 0 and clientStart then
				perf.offset = (s - clientStart) * 1000
			end
		end))
	end
end

-- Panel ------------------------------------------------------------------------------
-- The box (panelFrame) holds the header (title, close hint, tab bar) and
-- under it `scroll`, which holds every tab's page; only the shown tab's page
-- is visible. The box grows with that page up to the screen's height, then
-- the page scrolls.
local gui = ui.make("ScreenGui", { Name = "BladesDebug", ResetOnSpawn = false, DisplayOrder = 50, ZIndexBehavior = Enum.ZIndexBehavior.Sibling })

local openButton = ui.make("TextButton", {
	Name = "Open",
	AnchorPoint = Vector2.new(1, 0),
	Position = UDim2.new(1, -10, 0, 6),
	Size = UDim2.fromOffset(46, 22),
	BackgroundColor3 = THEME.bg,
	BackgroundTransparency = 0.2,
	BorderSizePixel = 0,
	Font = ui.BOLD,
	TextSize = 12,
	TextColor3 = THEME.accent,
	Text = "DBG",
}, gui)
ui.rounded(openButton)

-- a visible Modal button frees the mouse from first-person lock
local mouseUnlock = ui.make("TextButton", { Name = "MouseUnlock", Modal = true, Visible = false, BackgroundTransparency = 1, Size = UDim2.fromOffset(1, 1), Text = "" }, gui)

local PANEL = { top = 34, pad = 8, gap = 6 }
PANEL.width = ui.WIDTH + 4 + PANEL.pad * 2 -- a page, the scroll bar, the padding
local panelFrame = ui.make("Frame", {
	Name = "Panel",
	AnchorPoint = Vector2.new(1, 0),
	Position = UDim2.new(1, -10, 0, PANEL.top),
	Size = UDim2.fromOffset(PANEL.width, 200),
	BackgroundColor3 = THEME.bg,
	BackgroundTransparency = 0.08,
	BorderSizePixel = 0,
	Visible = false,
}, gui)
ui.rounded(panelFrame, 6)
ui.pad(panelFrame, PANEL.pad)
ui.make("UIListLayout", { Padding = UDim.new(0, PANEL.gap), SortOrder = Enum.SortOrder.LayoutOrder }, panelFrame)

local header = ui.list(panelFrame, 1)
header.Name = "Header"
local hintLabel
do
	local titleRow = ui.make("Frame", { LayoutOrder = 1, Size = UDim2.new(1, 0, 0, 18), BackgroundTransparency = 1 }, header)
	ui.make("TextLabel", {
		Size = UDim2.fromScale(0.45, 1),
		BackgroundTransparency = 1,
		Font = ui.BOLD,
		TextSize = 14,
		TextColor3 = THEME.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "BLADES DEBUG",
	}, titleRow)
	hintLabel = ui.make("TextLabel", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromScale(0.55, 1),
		BackgroundTransparency = 1,
		Font = ui.FONT,
		TextSize = 11,
		TextColor3 = THEME.dim,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = "DBG to close",
	}, titleRow)
end
local tabBar = ui.grid(header, 0.25, 20, 2)
tabBar.Name = "Tabs"

local scroll = ui.make("ScrollingFrame", {
	Name = "Pages",
	LayoutOrder = 2,
	Size = UDim2.new(1, 0, 0, 100),
	BackgroundTransparency = 1,
	BorderSizePixel = 0,
	ScrollingDirection = Enum.ScrollingDirection.Y,
	ScrollBarThickness = 4,
	ScrollBarImageColor3 = THEME.dim,
	VerticalScrollBarInset = Enum.ScrollBarInset.Always,
	CanvasSize = UDim2.new(),
}, panelFrame)

-- Tabs -------------------------------------------------------------------------------
-- tab = { title, page, layout, button, build, ctx, built, handle?, errorLabel? }
local tabs = {}
local shownTab = nil

local function fitPanel()
	local content = if shownTab then shownTab.layout.AbsoluteContentSize.Y else 0
	scroll.CanvasSize = UDim2.fromOffset(0, content)
	local headerHeight = header.AbsoluteSize.Y
	local room = gui.AbsoluteSize.Y - PANEL.top - 10 - PANEL.pad * 2 - headerHeight - PANEL.gap
	local height = math.max(math.min(content, room), 40)
	scroll.Size = UDim2.new(1, 0, 0, height)
	panelFrame.Size = UDim2.fromOffset(PANEL.width, headerHeight + PANEL.gap + height + PANEL.pad * 2)
end
header:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitPanel)
gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitPanel)

-- an error from a tab's build, refresh or shown, at the bottom of its page
local function tabError(tab, err)
	local l = tab.errorLabel
	if not l then
		l = ui.label(tab.page, "", 2 ^ 30)
		l.TextColor3 = THEME.bad
		tab.errorLabel = l
	end
	l.Text = tostring(err)
end

local function callHandle(tab, key: string, ...)
	local h = tab.handle
	local fn = type(h) == "table" and h[key]
	if type(fn) == "function" then
		local ok, err = pcall(fn, ...)
		if not ok then
			tabError(tab, err)
		end
	end
end

local function buildTab(tab)
	if tab.built then
		return
	end
	tab.built = true
	if type(tab.build) ~= "function" then
		return
	end
	local ok, res = pcall(tab.build, tab.ctx)
	if ok then
		tab.handle = res
	else
		tabError(tab, res)
	end
end

local function showTab(tab)
	if shownTab == tab then
		return
	end
	local open = panelFrame.Visible
	local old = shownTab
	if old then
		old.page.Visible = false
		ui.setOn(old.button, false)
		if open then
			callHandle(old, "shown", false)
		end
	end
	shownTab = tab
	tab.page.Visible = true
	ui.setOn(tab.button, true)
	buildTab(tab)
	scroll.CanvasPosition = Vector2.zero
	if open then
		callHandle(tab, "shown", true)
		callHandle(tab, "refresh")
	end
	fitPanel()
end

-- What every tab's build gets, besides its own page and order.
local function remotes(): Instance?
	if not (debugRemotes and debugRemotes.Parent) then
		debugRemotes = Blades:FindFirstChild("DebugRemotes")
	end
	return debugRemotes
end

local function remoteOf(name: string, className: string): Instance?
	local f = remotes()
	local r = f and f:FindFirstChild(name)
	return if r and r:IsA(className) then r else nil
end

local function fire(name: string, ...): boolean
	local r = remoteOf(name, "RemoteEvent")
	if not r then
		return false
	end
	r:FireServer(...)
	return true
end

local function invoke(name: string, ...): (boolean, any)
	local r = remoteOf(name, "RemoteFunction")
	if not r then
		return false, if remotes() then "the server has no DebugRemotes." .. name else "waiting for BladesDebugServer..."
	end
	return pcall(r.InvokeServer, r, ...)
end

-- eager: build now (the built-in tabs); else on first show (plug-ins)
local function addTab(title: string, build, eager: boolean)
	local page = ui.make("Frame", {
		Name = title,
		Size = UDim2.fromOffset(ui.WIDTH, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Visible = false,
	}, scroll)
	local layout = ui.make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, page)
	local button = ui.button(tabBar, title, #tabs + 1)
	button.TextTruncate = Enum.TextTruncate.AtEnd
	local counter = 0
	local tab = {
		title = title,
		page = page,
		layout = layout,
		button = button,
		build = build,
		built = false,
	}
	tab.ctx = {
		ui = ui,
		page = page,
		order = function(): number
			counter += 1
			return counter
		end,
		player = player,
		Blades = Blades,
		Config = Config,
		Weapons = Weapons,
		remotes = remotes,
		fire = fire,
		invoke = invoke,
		dummies = dummies,
	}
	table.insert(tabs, tab)
	layout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
		if shownTab == tab then
			fitPanel()
		end
	end)
	button.Activated:Connect(function()
		showTab(tab)
	end)
	if eager then
		buildTab(tab)
	end
	if not shownTab then
		showTab(tab)
	end
	return tab
end

-- Rows keyed by anything, one per key in `keys` order: made by create(key) the
-- first time ({ frame = <Instance>, ... }), updated by update(row, key) every
-- time, destroyed once their key is gone.
local function reconcile(rows, keys: { any }, create, update)
	local keep = {}
	for i, key in keys do
		local row = rows[key]
		if not row then
			row = create(key)
			rows[key] = row
		end
		row.frame.LayoutOrder = i
		keep[key] = true
		update(row, key)
	end
	for key, row in rows do
		if not keep[key] then
			row.frame:Destroy()
			rows[key] = nil
		end
	end
end

-- Free cursor ----------------------------------------------------------------------------
-- While the panel is open or spectating: camera mode Classic (zoom held at
-- first person, so the view does not move) and MouseBehavior Default, set
-- every frame after the default camera, on top of the Modal button. Closing
-- puts the saved mode back (LockFirstPerson) and locks the mouse again.
local updateCursor
do
	local cursorSaved: { mode: Enum.CameraMode, maxZoom: number }? = nil

	local function cameraStep(dt: number)
		local cam = workspace.CurrentCamera
		if not cam then
			return
		end
		if spectating and spectateStep then
			spectateStep(cam, dt)
		else
			UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		end
	end

	function updateCursor()
		local want = panelFrame.Visible or spectating
		if want and not cursorSaved then
			cursorSaved = { mode = player.CameraMode, maxZoom = player.CameraMaxZoomDistance }
			player.CameraMaxZoomDistance = player.CameraMinZoomDistance
			player.CameraMode = Enum.CameraMode.Classic
			RunService:BindToRenderStep("BladesDebugCamera", Enum.RenderPriority.Camera.Value + 2, cameraStep)
		elseif not want and cursorSaved then
			RunService:UnbindFromRenderStep("BladesDebugCamera")
			local saved = cursorSaved
			cursorSaved = nil
			player.CameraMaxZoomDistance = saved.maxZoom
			player.CameraMode = saved.mode
			UserInputService.MouseBehavior = if saved.mode == Enum.CameraMode.LockFirstPerson
				then Enum.MouseBehavior.LockCenter
				else Enum.MouseBehavior.Default
		end
	end
end

-- Overlays tab ---------------------------------------------------------------------------
local TOGGLES = {
	{ id = "blade", label = "Blade hitbox" },
	{ id = "hurt", label = "Hurtboxes" },
	{ id = "markers", label = "Hit markers" },
	{ id = "state", label = "State readout" },
	{ id = "arcs", label = "Reach & parry" },
	{ id = "perf", label = "Net / perf" },
}
local toggleButtons = {} -- [id] = { button, box }
local setToggle -- defined in Wiring

addTab("Overlays", function(ctx)
	local page = ctx.page
	ui.heading(page, "OVERLAYS", ctx.order())
	local toggleGrid = ui.grid(page, 0.5, 24, ctx.order())
	for i, t in TOGGLES do
		local b = ui.button(toggleGrid, "", i)
		local box = ui.make("Frame", {
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.new(0, 7, 0.5, 0),
			Size = UDim2.fromOffset(12, 12),
			BackgroundColor3 = THEME.bg,
			BorderSizePixel = 0,
		}, b)
		ui.rounded(box, 3)
		ui.make("UIStroke", { Color = THEME.dim, Thickness = 1 }, box)
		ui.make("TextLabel", {
			Position = UDim2.new(0, 26, 0, 0),
			Size = UDim2.new(1, -30, 1, 0),
			BackgroundTransparency = 1,
			Font = ui.FONT,
			TextSize = 13,
			TextColor3 = THEME.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = t.label,
		}, b)
		toggleButtons[t.id] = { button = b, box = box }
		b.Activated:Connect(function()
			setToggle(t.id, not on[t.id])
		end)
	end

	-- the legend, from the live config
	local function swatch(c: Color3, text: string): string
		return string.format('<font color="#%s">%s</font>', c:ToHex(), text)
	end
	local function legendText(): string
		local zones = {}
		for zone, m in Config.ZoneMultiplier do
			table.insert(zones, { zone, m })
		end
		table.sort(zones, function(a, b)
			return a[2] > b[2]
		end)
		local zoneText = {}
		for _, z in zones do
			table.insert(zoneText, swatch(multiplierColour(z[2]), string.format("%s x%g", string.lower(z[1]), z[2])))
		end
		table.insert(zoneText, swatch(multiplierColour(Config.LimbMultiplier), string.format("other x%g", Config.LimbMultiplier)))
		local cone = Config.Parry and Config.Parry.ConeDeg
		return "blade  "
			.. swatch(PHASE_COLOURS.Windup, "windup")
			.. "  "
			.. swatch(PHASE_COLOURS.Release, "release")
			.. "  "
			.. swatch(PHASE_COLOURS.Recovery, "recovery")
			.. "  "
			.. swatch(RED, "ray hit")
			.. "\nhurt   "
			.. table.concat(zoneText, "  ")
			.. "\nmarks  "
			.. swatch(YELLOW, "client")
			.. "  "
			.. swatch(OUTCOME_COLOURS.Hit, "hit")
			.. "  "
			.. swatch(OUTCOME_COLOURS.Parried, "parried")
			.. "  "
			.. swatch(OUTCOME_COLOURS.Rejected, "rejected")
			.. "\nrings  "
			.. swatch(Color3.fromRGB(60, 210, 255), "weapon reach")
			.. "  "
			.. swatch(Color3.fromRGB(255, 150, 40), string.format("server limit +%.1f", (Config.Validation and Config.Validation.RangeTolerance) or 0))
			.. "  "
			.. swatch(Color3.fromRGB(110, 170, 255), "parry facing")
			.. (if type(cone) == "number" then "  " .. swatch(Color3.fromRGB(200, 120, 255), "parry cone") else "")
	end
	local legend = ui.label(page, "", ctx.order())
	legend.RichText = true
	legend.Text = legendText()

	return {
		shown = function(visible: boolean)
			if visible then
				legend.Text = legendText()
			end
		end,
	}
end, true)

-- Time tab ---------------------------------------------------------------------------------
local timeUi = {} -- rebuild(): the phase bar; update(): buttons, slider, label (set by the Time tab)

local function setFreeze(action: string?, t: number)
	local changed = action ~= timeAction
	timeAction = action
	if action then
		local duration = SwingMath.duration(action, myWeapon())
		timeT = math.clamp(t, 0, math.max(duration - 1e-4, 0))
		Blades:SetAttribute("DebugAction", action)
		Blades:SetAttribute("DebugTime", timeT)
	else
		timeT = 0
		playSpeed = nil
		Blades:SetAttribute("DebugAction", nil)
		Blades:SetAttribute("DebugTime", nil)
	end
	if changed then
		if timeUi.rebuild then
			timeUi.rebuild()
		end
		refresh()
	end
	if timeUi.update then
		timeUi.update()
	end
end

addTab("Time", function(ctx)
	local page = ctx.page
	ui.heading(page, "TIME  (freezes the viewmodel)", ctx.order())
	local actionNames = sortedActions()
	local actionButtons = {}
	local timeLabel, sliderFill, sliderKnob, phaseBar

	function timeUi.rebuild()
		for _, c in phaseBar:GetChildren() do
			c:Destroy()
		end
		if not timeAction then
			return
		end
		-- colour runs of the same phase, sampled through the action (timed by the
		-- local player's weapon, as the frozen viewmodel is)
		local weapon = myWeapon()
		local duration = SwingMath.duration(timeAction, weapon)
		local N = 120
		local runStart, runPhase = 0, nil
		local function flush(u: number)
			if runPhase then
				ui.make("Frame", {
					Position = UDim2.fromScale(runStart, 0),
					Size = UDim2.fromScale(u - runStart, 1),
					BackgroundColor3 = phaseColour(runPhase),
					BackgroundTransparency = 0.35,
					BorderSizePixel = 0,
				}, phaseBar)
			end
		end
		for i = 0, N do
			local u = i / N
			local _, phase = SwingMath.poseAt(timeAction, math.min(u * duration, duration - 1e-4), weapon)
			if phase ~= runPhase then
				flush(u)
				runStart, runPhase = u, phase
			end
		end
		flush(1)
	end

	function timeUi.update()
		for name, b in actionButtons do
			ui.setOn(b, (name == "" and timeAction == nil) or name == timeAction)
		end
		if not timeAction then
			sliderFill.Size = UDim2.fromScale(0, 1)
			sliderKnob.Position = UDim2.fromScale(0, 0.5)
			timeLabel.Text = "off: pick an action to freeze on"
			return
		end
		local weapon = myWeapon()
		local duration = SwingMath.duration(timeAction, weapon)
		local u = if duration > 0 then math.clamp(timeT / duration, 0, 1) else 0
		sliderFill.Size = UDim2.fromScale(u, 1)
		sliderKnob.Position = UDim2.fromScale(u, 0.5)
		local _, phase, progress = SwingMath.poseAt(timeAction, timeT, weapon)
		timeLabel.Text = string.format(
			"%s  t=%d/%d ms  %s%s",
			timeAction,
			ms(timeT),
			ms(duration),
			phaseText(timeAction, phase, progress, weapon),
			if playSpeed then string.format("  playing x%g", playSpeed) else ""
		)
	end

	local actionGrid = ui.grid(page, 0.25, 20, ctx.order())
	do
		local off = ui.button(actionGrid, "Off", 0)
		actionButtons[""] = off
		off.Activated:Connect(function()
			setFreeze(nil, 0)
		end)
		for i, name in actionNames do
			local b = ui.button(actionGrid, name, i)
			actionButtons[name] = b
			b.Activated:Connect(function()
				setFreeze(name, if timeAction then timeT else 0)
			end)
		end
	end

	local slider = ui.make("Frame", {
		LayoutOrder = ctx.order(),
		Size = UDim2.new(1, 0, 0, 16),
		BackgroundColor3 = THEME.item,
		BorderSizePixel = 0,
	}, page)
	ui.rounded(slider, 3)
	phaseBar = ui.make("Frame", { Size = UDim2.new(1, 0, 0, 4), Position = UDim2.new(0, 0, 1, -4), BackgroundTransparency = 1, ClipsDescendants = true }, slider)
	sliderFill = ui.make("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = THEME.accent, BackgroundTransparency = 0.6, BorderSizePixel = 0 }, slider)
	ui.rounded(sliderFill, 3)
	sliderKnob = ui.make("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0, 0.5),
		Size = UDim2.fromOffset(4, 20),
		BackgroundColor3 = WHITE,
		BorderSizePixel = 0,
		ZIndex = 2,
	}, slider)

	local dragConns = {}
	local function setFromX(x: number)
		local action = timeAction or actionNames[1]
		if not action then
			return
		end
		local u = math.clamp((x - slider.AbsolutePosition.X) / math.max(slider.AbsoluteSize.X, 1), 0, 1)
		setFreeze(action, u * SwingMath.duration(action, myWeapon()))
	end
	slider.InputBegan:Connect(function(input)
		local kind = input.UserInputType
		if kind ~= Enum.UserInputType.MouseButton1 and kind ~= Enum.UserInputType.Touch then
			return
		end
		playSpeed = nil
		setFromX(input.Position.X)
		for _, c in dragConns do
			c:Disconnect()
		end
		dragConns = {
			UserInputService.InputChanged:Connect(function(i)
				if i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch then
					setFromX(i.Position.X)
				end
			end),
			UserInputService.InputEnded:Connect(function(i)
				if i.UserInputType == kind then
					for _, c in dragConns do
						c:Disconnect()
					end
					dragConns = {}
				end
			end),
		}
	end)

	local controls = ui.grid(page, 1 / 6, 20, ctx.order())
	local function control(text: string, i: number, fn)
		ui.button(controls, text, i).Activated:Connect(fn)
	end
	control("-1f", 1, function()
		playSpeed = nil
		setFreeze(timeAction or actionNames[1], timeT - FRAME)
	end)
	control("+1f", 2, function()
		playSpeed = nil
		setFreeze(timeAction or actionNames[1], timeT + FRAME)
	end)
	for i, speed in { 0.1, 0.25, 1 } do
		control(string.format("%gx", speed), 2 + i, function()
			if not timeAction then
				setFreeze(actionNames[1], 0)
			end
			playSpeed = speed
			refresh()
		end)
	end
	control("pause", 6, function()
		playSpeed = nil
		refresh()
		timeUi.update()
	end)

	timeLabel = ui.make("TextLabel", {
		LayoutOrder = ctx.order(),
		Size = UDim2.new(1, 0, 0, 16),
		BackgroundTransparency = 1,
		Font = ui.MONO,
		TextSize = 12,
		TextColor3 = THEME.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = "",
	}, page)

	return {
		-- the action's timing may have been tuned since
		shown = function(visible: boolean)
			if visible then
				timeUi.rebuild()
				timeUi.update()
			end
		end,
	}
end, true)

-- Fighters tab -----------------------------------------------------------------------------
-- One block per fighter: you, then each dummy by name. A dummy's top row
-- toggles auto-attack, cycles a forced attack and heals it; the armour row
-- is None or a Config.Armor set (BladesDebugServer -> BladesArmor); the
-- weapon row is every weapon of Config.WeaponOrder (BladesDebugServer sets
-- the Weapon attribute, which resets that fighter's combat state). The lit
-- buttons are the attributes as they replicated back.
addTab("Fighters", function(ctx)
	local page = ctx.page
	ui.heading(page, "FIGHTERS  (server)", ctx.order())
	local status = ui.label(page, "", ctx.order())
	local healAll = ui.button(page, "Heal all dummies", ctx.order())
	healAll.Size = UDim2.new(1, 0, 0, 20)
	healAll.Activated:Connect(function()
		fire("Dummy", "HealAll")
	end)
	local list = ui.list(page, ctx.order())
	list:FindFirstChildOfClass("UIListLayout").Padding = UDim.new(0, 6)

	-- "" = none, then Config.ArmorOrder, then any other set by name
	local function armourChoices(): { string }
		local choices = { "" }
		local armour = Config.Armor or {}
		local listed = {}
		for _, name in (Config.ArmorOrder or {}) do
			if armour[name] and not listed[name] then
				listed[name] = true
				table.insert(choices, name)
			end
		end
		local sets = {}
		for name in armour do
			if not listed[name] then
				table.insert(sets, name)
			end
		end
		table.sort(sets)
		for _, name in sets do
			table.insert(choices, name)
		end
		return choices
	end

	-- "" = off (random attacks), then every action that is not a parry
	local function repeatChoices(): { string }
		local choices = { "" }
		for _, name in sortedActions() do
			if Config.Actions[name].kind ~= "Parry" then
				table.insert(choices, name)
			end
		end
		return choices
	end

	local function targetOf(key): Model?
		return if key == "self" then player.Character else key
	end

	-- a row of buttons sharing the width, one per choice, each sending (command, fighter, choice)
	local function choiceRow(block: Instance, order: number, choices: { string }, command: string, key)
		local r = ui.row(block, 18, order)
		local n = math.max(#choices, 1)
		local buttons = {}
		for j, choice in choices do
			local b = ui.button(r, if choice == "" then "None" else choice, j)
			b.Size = UDim2.new(1 / n, -4 * (n - 1) / n, 1, 0)
			b.TextSize = 11
			b.TextTruncate = Enum.TextTruncate.AtEnd
			b.Activated:Connect(function()
				local target = targetOf(key)
				if target then
					fire("Dummy", command, target, choice)
				end
			end)
			buttons[choice] = b
		end
		return buttons
	end

	local function makeBlock(key)
		local isSelf = key == "self"
		local block = ui.make("Frame", {
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundColor3 = THEME.item,
			BackgroundTransparency = 0.7,
			BorderSizePixel = 0,
		}, list)
		ui.rounded(block)
		ui.pad(block, 4)
		ui.make("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, block)
		local top = ui.row(block, 20, 1)
		local NAME_WIDTH = 92
		local name = ui.make("TextLabel", {
			LayoutOrder = 1,
			Size = if isSelf then UDim2.fromScale(1, 1) else UDim2.new(0, NAME_WIDTH, 1, 0),
			BackgroundTransparency = 1,
			Font = ui.BOLD,
			TextSize = 12,
			TextColor3 = THEME.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = "",
		}, top)
		local row = { frame = block, name = name }
		if not isSelf then
			local auto = ui.button(top, "", 2)
			auto.Size = UDim2.new(0, 56, 1, 0)
			local rep = ui.button(top, "", 3)
			rep.Size = UDim2.new(0, 92, 1, 0)
			local heal = ui.button(top, "Heal", 4)
			heal.Size = UDim2.new(1, -(NAME_WIDTH + 56 + 92 + 12), 1, 0)
			auto.Activated:Connect(function()
				fire("Dummy", "AutoAttack", key, not key:GetAttribute("AutoAttack"))
			end)
			rep.Activated:Connect(function()
				local choices = repeatChoices()
				local current = key:GetAttribute("DebugRepeat") or ""
				local i = table.find(choices, current) or 1
				fire("Dummy", "Repeat", key, choices[i % #choices + 1])
			end)
			heal.Activated:Connect(function()
				fire("Dummy", "Heal", key)
			end)
			row.auto, row.rep = auto, rep
		end
		row.armour = choiceRow(block, 2, armourChoices(), "Armor", key)
		row.weapons = choiceRow(block, 3, WeaponView.choices(), "Weapon", key)
		return row
	end

	local function update(row, key)
		local model = targetOf(key)
		local label = if key == "self" then "you" else key.Name
		local hum = model and model:FindFirstChildOfClass("Humanoid")
		row.name.Text = if hum then string.format("%s  %d", label, math.floor(hum.Health + 0.5)) else label
		if row.auto then
			local autoOn = key:GetAttribute("AutoAttack") == true
			row.auto.Text = if autoOn then "attacks" else "idle"
			ui.setOn(row.auto, autoOn)
			local rep = key:GetAttribute("DebugRepeat")
			row.rep.Text = if typeof(rep) == "string" then "repeat " .. rep else "random"
			ui.setOn(row.rep, typeof(rep) == "string")
		end
		local worn = model and model:GetAttribute("Armor")
		local current = if type(worn) == "string" then worn else ""
		for choice, b in row.armour do
			ui.setOn(b, choice == current)
		end
		local weapon = Weapons.of(model)
		for choice, b in row.weapons do
			ui.setOn(b, choice == weapon)
		end
	end

	local rows = {}
	local function refreshFighters()
		local keys = { "self" }
		for _, model in dummies() do
			table.insert(keys, model)
		end
		reconcile(rows, keys, makeBlock, update)
		status.Text = if remotes()
			then "dummies: toggle attacking / cycle the forced attack / heal; armour and weapon for anyone"
			else "waiting for BladesDebugServer..."
	end
	refreshFighters()
	return { refresh = refreshFighters }
end, true)

-- Bots tab ---------------------------------------------------------------------------------
local refreshBots, pollBots, setSpectate
addTab("Bots", function(ctx)
	local page = ctx.page
	-- Bot duel ------------------------------------------------------------------------------
	-- Start / Stop / Status go through DebugRemotes.Bots to the server bot AI.
	-- The score comes from TrainingGround's BotDuelScore attribute, who is
	-- fighting whom from the dummies' BotOpponent attributes (and Status), health
	-- and stamina from each dummy's Humanoid and Blade* attributes.
	ui.heading(page, "BOT DUEL  (server AI)", ctx.order())

	local pickA, pickB = "Dummy2", "Dummy3"
	local duel = { running = false, a = nil, b = nil, score = nil } -- the last Status the server sent
	local botNote = "" -- what the last Start / Stop did
	local botError: string? = nil -- why the last relay call failed
	local botBusy = false

	local function dummyNamed(name: any): Model?
		if type(name) ~= "string" then
			return nil
		end
		for _, model in CollectionService:GetTagged("Combatant") do
			if model:IsA("Model") and model.Name == name and model:GetAttribute("IsDummy") then
				return model
			end
		end
		return nil
	end

	local function opponentOf(model: Model): Model?
		local name = model:GetAttribute("BotOpponent")
		if type(name) == "string" and name ~= "" then
			return dummyNamed(name)
		end
		return nil
	end

	-- the running duel (the server's Status, then the BotOpponent attributes),
	-- else the two picked dummies
	function getDuelFighters(): (Model?, Model?)
		if duel.running then
			local a, b = dummyNamed(duel.a), dummyNamed(duel.b)
			if a and b then
				return a, b
			end
		end
		local a = dummyNamed(pickA)
		local b = a and opponentOf(a)
		if a and b then
			return a, b
		end
		for _, model in dummies() do
			local other = opponentOf(model)
			if other then
				return model, other
			end
		end
		return a, dummyNamed(pickB)
	end

	-- the next dummy after `current` that is not `other`
	local function cyclePick(current: string, other: string): string
		local names = {}
		for _, model in dummies() do
			table.insert(names, model.Name)
		end
		local n = #names
		local i = table.find(names, current) or 0
		for step = 1, n do
			local name = names[(i + step - 1) % n + 1]
			if name ~= other then
				return name
			end
		end
		return current
	end

	local pickRow = ui.row(page, 20, ctx.order())
	local pickAButton = ui.button(pickRow, "", 1)
	pickAButton.Size = UDim2.new(0, 136, 1, 0)
	ui.make("TextLabel", {
		LayoutOrder = 2,
		Size = UDim2.new(0, 20, 1, 0),
		BackgroundTransparency = 1,
		Font = ui.FONT,
		TextSize = 12,
		TextColor3 = THEME.dim,
		Text = "vs",
	}, pickRow)
	local pickBButton = ui.button(pickRow, "", 3)
	pickBButton.Size = UDim2.new(0, 136, 1, 0)

	local duelGrid = ui.grid(page, 0.25, 20, ctx.order())
	local startButton = ui.button(duelGrid, "Start", 1)
	local stopButton = ui.button(duelGrid, "Stop", 2)
	local spectateButton = ui.button(duelGrid, "Spectate", 3)
	local viewButton = ui.button(duelGrid, "", 4)
	-- difficulty of bot A and bot B (Config.Dummy.Levels); A's is also the
	-- level of the bot that duels you
	local meGrid = ui.grid(page, 1 / 3, 20, ctx.order())
	local LEVELS = (Config.Dummy.LevelOrder or { "Normal" }) :: { string }
	local levelA = math.max(1, table.find(LEVELS, Config.Dummy.ChallengeLevel) or 1)
	local levelB = levelA
	local levelAButton = ui.button(meGrid, "A: " .. LEVELS[levelA], 1)
	local levelBButton = ui.button(meGrid, "B: " .. LEVELS[levelB], 2)
	local meButton = ui.button(meGrid, "Fight me (A)", 3)

	local function monoLine(): TextLabel
		return ui.make("TextLabel", {
			LayoutOrder = ctx.order(),
			Size = UDim2.new(1, 0, 0, 14),
			BackgroundTransparency = 1,
			Font = ui.MONO,
			TextSize = 12,
			TextColor3 = THEME.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = "",
		}, page)
	end
	local scoreLabel = monoLine()

	local HEALTH_GREEN = THEME.good
	local function fighterRow()
		local f = ui.make("Frame", { LayoutOrder = ctx.order(), Size = UDim2.new(1, 0, 0, 21), BackgroundTransparency = 1 }, page)
		local label = ui.make("TextLabel", {
			Size = UDim2.new(1, 0, 0, 14),
			BackgroundTransparency = 1,
			Font = ui.MONO,
			TextSize = 12,
			TextColor3 = THEME.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = "",
		}, f)
		local function bar(x: number, colour: Color3): Frame
			local back = ui.make("Frame", {
				Position = UDim2.new(x, if x > 0 then 2 else 0, 0, 16),
				Size = UDim2.new(0.5, -2, 0, 4),
				BackgroundColor3 = THEME.item,
				BorderSizePixel = 0,
			}, f)
			return ui.make("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = colour, BorderSizePixel = 0 }, back)
		end
		return { label = label, health = bar(0, HEALTH_GREEN), stamina = bar(0.5, YELLOW) }
	end
	local rowA, rowB = fighterRow(), fighterRow()

	local botStatus = ui.label(page, "", ctx.order())
	botStatus.TextSize = 11

	-- the server's stamina, run forward to now the way CombatRules does
	local function staminaOf(model: Model, serverNow: number): number?
		local s = model:GetAttribute("BladeStamina")
		if type(s) ~= "number" then
			local plainStamina = model:GetAttribute("Stamina")
			return if type(plainStamina) == "number" then plainStamina else nil
		end
		local at, regenAt = model:GetAttribute("BladeStaminaAt"), model:GetAttribute("BladeRegenAt")
		local ok, now = pcall(Rules.staminaAt, {
			stamina = s,
			staminaAt = if type(at) == "number" then at else 0,
			regenAt = if type(regenAt) == "number" then regenAt else 0,
		}, serverNow, Weapons.params(model))
		return if ok and type(now) == "number" then now else s
	end

	local function showFighter(row, tag: string, model: Model?, serverNow: number)
		if not model then
			row.label.Text = tag .. "  -"
			row.health.Size = UDim2.fromScale(0, 1)
			row.stamina.Size = UDim2.fromScale(0, 1)
			return
		end
		local hum = model:FindFirstChildOfClass("Humanoid")
		local hp, maxHp = 0, 100
		if hum then
			hp, maxHp = math.max(hum.Health, 0), math.max(hum.MaxHealth, 1)
		end
		local st = staminaOf(model, serverNow)
		local action = model:GetAttribute("BladeAction")
		local start = model:GetAttribute("BladeStart")
		local phase = "Idle"
		if type(action) == "string" and action ~= "" and type(start) == "number" then
			local _, p = SwingMath.poseAt(action, serverNow - start, Weapons.of(model))
			phase = if p == "Idle" then "Idle" else action .. " " .. p
		end
		row.label.Text = string.format(
			"%s %-7s hp %3d/%d  st %s  %s",
			tag,
			model.Name,
			math.floor(hp + 0.5),
			math.floor(maxHp + 0.5),
			if st then string.format("%3d", math.floor(st + 0.5)) else "  -",
			phase
		)
		row.health.Size = UDim2.fromScale(math.clamp(hp / maxHp, 0, 1), 1)
		row.health.BackgroundColor3 = if hp / maxHp > 0.3 then HEALTH_GREEN else RED
		local staminaMax = (Config.Stamina and Config.Stamina.Max) or 100
		row.stamina.Size = UDim2.fromScale(if st then math.clamp(st / math.max(staminaMax, 1), 0, 1) else 0, 1)
	end

	local function botsRemote(): RemoteFunction?
		return remoteOf("Bots", "RemoteFunction")
	end

	-- calls the relay (yields); returns its reply table
	local function botsCall(command: string, a: string?, b: string?, la: string?, lb: string?)
		local ok, reply = invoke("Bots", command, a, b, la, lb)
		if not ok then
			return { ok = false, error = tostring(reply) }
		end
		return if type(reply) == "table" then reply else { ok = false, error = "no reply" }
	end

	local function takeReply(reply)
		if type(reply.status) == "table" then
			local s = reply.status
			duel.running = s.running == true
			duel.a = if type(s.a) == "string" then s.a else nil
			duel.b = if type(s.b) == "string" then s.b else nil
			duel.score = s.score
		end
		botError = if reply.ok then nil else tostring(reply.error or "failed")
	end

	local function scoreText(): string
		local ground = workspace:FindFirstChild("TrainingGround")
		local score = ground and ground:GetAttribute("BotDuelScore")
		if type(score) ~= "string" or score == "" then
			score = duel.score
		end
		if type(score) == "table" then
			local parts = {}
			for k, v in score do
				table.insert(parts, tostring(k) .. " " .. tostring(v))
			end
			table.sort(parts)
			score = table.concat(parts, "  ")
		end
		local live = duel.running
		if not live then
			for _, model in dummies() do
				if opponentOf(model) then
					live = true
					break
				end
			end
		end
		if score == nil or score == "" then
			return if live then "score  -   (running)" else "score  -   (no duel)"
		end
		return "score  " .. tostring(score) .. (if live then "" else "   (stopped)")
	end

	local function botCommand(command: string)
		if botBusy then
			return
		end
		botBusy = true
		botNote = if command == "Start"
			then string.format("starting %s (%s) vs %s (%s)...", pickA, LEVELS[levelA], pickB, LEVELS[levelB])
			elseif command == "Challenge" then string.format("%s is coming for you (%s)...", pickA, LEVELS[levelA])
			else "stopping..."
		refreshBots()
		task.spawn(function()
			local reply = botsCall(command, pickA, if command == "Challenge" then LEVELS[levelA] else pickB, LEVELS[levelA], LEVELS[levelB])
			botBusy = false
			takeReply(reply)
			botNote = if not reply.ok
				then ""
				elseif command == "Start" then string.format("started %s (%s) vs %s (%s)", pickA, LEVELS[levelA], pickB, LEVELS[levelB])
				elseif command == "Challenge" then string.format("%s duels you (%s)", pickA, LEVELS[levelA])
				else "stopped"
			refreshBots()
		end)
	end

	pickAButton.Activated:Connect(function()
		pickA = cyclePick(pickA, pickB)
		refreshBots()
	end)
	pickBButton.Activated:Connect(function()
		pickB = cyclePick(pickB, pickA)
		refreshBots()
	end)
	startButton.Activated:Connect(function()
		botCommand("Start")
	end)
	stopButton.Activated:Connect(function()
		botCommand("Stop")
	end)
	meButton.Activated:Connect(function()
		botCommand("Challenge")
	end)
	levelAButton.Activated:Connect(function()
		levelA = levelA % #LEVELS + 1
		levelAButton.Text = "A: " .. LEVELS[levelA]
	end)
	levelBButton.Activated:Connect(function()
		levelB = levelB % #LEVELS + 1
		levelBButton.Text = "B: " .. LEVELS[levelB]
	end)

	-- Spectator camera ----------------------------------------------------------------------
	-- A Scriptable camera orbiting the duel, stepped by the free-cursor render
	-- step, bound after BladesClient's viewmodel step (Camera+1) so it has the
	-- last word on the view: that step's turn cap only acts in first person on
	-- a Custom camera, and any kick or shake it adds is overwritten here. The
	-- first-person viewmodel (the Model "Viewmodel" under the camera) is
	-- unparented while spectating and put back after. A sink context blocks
	-- the local attacks and movement; the character stays where it is and
	-- does not turn with the view.
	local VIEW_MODES = { "Wide", "A", "B" }
	local VIEW_LABELS = { Wide = "Wide", A = "Follow A", B = "Follow B" }
	local spec = {
		mode = "Wide",
		yaw = 0, -- the user's orbit, on top of the framing's own heading
		pitch = SpectateMath.Tuning.PitchDefault,
		zoom = 1,
		focus = nil :: Vector3?,
		dist = nil :: number?,
		heading = nil :: number?,
		dragging = false,
		dragStarted = false,
		saved = nil :: any, -- the camera as it was before spectating
		hidden = {} :: { [Instance]: Instance }, -- viewmodel -> the camera it came from
		rotHum = nil :: Humanoid?, -- the humanoid whose AutoRotate is off...
		rotWas = true, -- ...and what it was
	}

	local specSink = ui.make("InputContext", { Name = "BladesSpectateSink", Priority = 3000, Sink = true, Enabled = false })
	do
		local function block(name: string, actionType: Enum.InputActionType, keys: { Enum.KeyCode })
			local a = ui.make("InputAction", { Name = name, Type = actionType }, specSink)
			for i, key in keys do
				ui.make("InputBinding", { Name = name .. i, KeyCode = key }, a)
			end
		end
		local K = Enum.KeyCode
		block("Attacks", Enum.InputActionType.Bool, {
			K.MouseLeftButton,
			K.MouseRightButton,
			K.MouseMiddleButton,
			K.F,
			K.Q,
			K.ButtonR2,
			K.ButtonL2,
			K.ButtonR1,
			K.ButtonB,
		})
		block("Move", Enum.InputActionType.Bool, { K.W, K.A, K.S, K.D, K.Space, K.Up, K.Down, K.Left, K.Right, K.ButtonA })
		block("Stick", Enum.InputActionType.Direction2D, { K.Thumbstick1 })
	end
	specSink.Parent = script

	local function hideViewmodels(cam: Camera)
		for _, child in cam:GetChildren() do
			if child.Name == "Viewmodel" and child:IsA("Model") then
				spec.hidden[child] = cam
				child.Parent = nil
			end
		end
	end

	local function showViewmodels()
		local cam = workspace.CurrentCamera
		for model, from in spec.hidden do
			model.Parent = if from.Parent then from else cam
		end
		table.clear(spec.hidden)
	end

	local function rootOf(model: Model?): BasePart?
		local root = model and model:FindFirstChild("HumanoidRootPart")
		return if root and root:IsA("BasePart") then root else nil
	end

	-- the panel and the DBG button, in GetMouseLocation's coordinates
	local function overPanel(at: Vector2): boolean
		local p = at - GuiService:GetGuiInset()
		for _, g in { panelFrame, openButton } do
			if g.Visible then
				local lo, size = g.AbsolutePosition, g.AbsoluteSize
				if p.X >= lo.X and p.Y >= lo.Y and p.X <= lo.X + size.X and p.Y <= lo.Y + size.Y then
					return true
				end
			end
		end
		return false
	end

	function spectateStep(cam: Camera, dt: number)
		local T = SpectateMath.Tuning
		-- right-drag orbits, with the cursor held still; drags start off the panel
		local held = UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
		if held and not spec.dragging then
			spec.dragging = not overPanel(UserInputService:GetMouseLocation())
			spec.dragStarted = spec.dragging
		elseif not held then
			spec.dragging = false
		end
		if spec.dragging then
			local d = UserInputService:GetMouseDelta()
			if spec.dragStarted then
				spec.dragStarted = false -- the first delta belongs to the free cursor
			else
				spec.yaw -= d.X * T.OrbitSpeed
				spec.pitch = math.clamp(spec.pitch - d.Y * T.OrbitSpeed, T.PitchMin, T.PitchMax)
			end
		end
		UserInputService.MouseBehavior = if spec.dragging then Enum.MouseBehavior.LockCurrentPosition else Enum.MouseBehavior.Default

		if cam.CameraType ~= Enum.CameraType.Scriptable then
			cam.CameraType = Enum.CameraType.Scriptable -- a respawn can hand the camera back
		end
		cam.FieldOfView = T.Fov
		hideViewmodels(cam)

		-- the character keeps still: no turning towards the spectator's view
		local character = player.Character
		local hum = character and character:FindFirstChildOfClass("Humanoid")
		if hum and hum ~= spec.rotHum then
			spec.rotHum, spec.rotWas = hum, hum.AutoRotate
			hum.AutoRotate = false
		end

		local a, b = getDuelFighters()
		local ra, rb = rootOf(a), rootOf(b)
		local size = cam.ViewportSize
		local aspect = if size.Y > 0 then size.X / size.Y else 16 / 9
		local focus, dist, heading = SpectateMath.frame(
			spec.mode,
			ra and ra.Position,
			rb and rb.Position,
			T.Fov,
			aspect,
			spec.heading,
			ra and ra.CFrame.LookVector,
			rb and rb.CFrame.LookVector
		)
		if not focus then
			-- nobody to watch: the dummies' ground, else where we stand
			local ground = workspace:FindFirstChild("TrainingGround")
			local mine = rootOf(character)
			local at = (ground and ground:IsA("Model") and ground:GetPivot().Position) or (mine and mine.Position) or Vector3.zero
			focus, dist, heading = SpectateMath.frame("Wide", at, nil, T.Fov, aspect, spec.heading, nil, nil)
		end
		if not spec.focus or not spec.dist or not spec.heading then
			spec.focus, spec.dist, spec.heading = focus, dist, heading
		else
			local k = SpectateMath.blend(6, dt)
			spec.focus = spec.focus:Lerp(focus :: Vector3, k)
			spec.dist += (dist - spec.dist) * k
			spec.heading += SpectateMath.angleDiff(heading, spec.heading) * SpectateMath.blend(3, dt)
		end
		local at = spec.focus :: Vector3
		cam.CFrame = SpectateMath.pose(at, (spec.dist :: number) * spec.zoom, (spec.heading :: number) + spec.yaw, spec.pitch)
		cam.Focus = CFrame.new(at)
	end

	function setSpectate(want: boolean)
		if want == spectating then
			return
		end
		local cam = workspace.CurrentCamera
		if want then
			spectating = true
			spec.saved = { cameraType = cam.CameraType, fov = cam.FieldOfView, cframe = cam.CFrame }
			spec.focus, spec.dist, spec.heading = nil, nil, nil
			spec.yaw, spec.pitch, spec.zoom = 0, SpectateMath.Tuning.PitchDefault, 1
			spec.dragging = false
			specSink.Enabled = true
			cam.CameraType = Enum.CameraType.Scriptable
			hideViewmodels(cam)
		else
			spectating = false
			specSink.Enabled = false
			spec.dragging = false
			local saved = spec.saved or {}
			spec.saved = nil
			if spec.rotHum then
				spec.rotHum.AutoRotate = spec.rotWas
				spec.rotHum = nil
			end
			local character = player.Character
			local hum = character and character:FindFirstChildOfClass("Humanoid")
			local head = character and character:FindFirstChild("Head")
			cam.CameraType = if saved.cameraType and saved.cameraType ~= Enum.CameraType.Scriptable
				then saved.cameraType
				else Enum.CameraType.Custom
			if hum then
				cam.CameraSubject = hum
			end
			cam.FieldOfView = saved.fov or 85
			-- look the way we looked before, from where the head is now
			local rot = (saved.cframe or cam.CFrame).Rotation
			local eye = if head and head:IsA("BasePart") then head.Position else (saved.cframe or cam.CFrame).Position
			cam.Focus = CFrame.new(eye)
			cam.CFrame = CFrame.new(eye - rot.LookVector * 0.5) * rot
			showViewmodels()
		end
		updateCursor()
		refreshBots()
	end

	spectateButton.Activated:Connect(function()
		setSpectate(not spectating)
	end)
	viewButton.Activated:Connect(function()
		local i = table.find(VIEW_MODES, spec.mode) or 1
		spec.mode = VIEW_MODES[i % #VIEW_MODES + 1]
		spec.yaw, spec.pitch, spec.zoom = 0, SpectateMath.Tuning.PitchDefault, 1
		refreshBots()
	end)

	UserInputService.InputChanged:Connect(function(input)
		if spectating and input.UserInputType == Enum.UserInputType.MouseWheel and not overPanel(UserInputService:GetMouseLocation()) then
			local T = SpectateMath.Tuning
			spec.zoom = math.clamp(spec.zoom * T.WheelStep ^ input.Position.Z, T.ZoomMin, T.ZoomMax)
		end
	end)

	function refreshBots()
		local serverNow = workspace:GetServerTimeNow()
		local models = dummies()
		local function present(name: string): boolean
			for _, m in models do
				if m.Name == name then
					return true
				end
			end
			return false
		end
		if #models > 0 and not present(pickA) then
			pickA = cyclePick(pickA, pickB)
		end
		if #models > 1 and (not present(pickB) or pickB == pickA) then
			pickB = cyclePick(pickB, pickA)
		end
		pickAButton.Text = "A: " .. pickA
		pickBButton.Text = "B: " .. pickB
		ui.setOn(startButton, duel.running)
		startButton.Text = if botBusy then "..." else "Start"
		ui.setOn(spectateButton, spectating)
		viewButton.Text = VIEW_LABELS[spec.mode] or spec.mode
		scoreLabel.Text = scoreText()
		local a, b = getDuelFighters()
		showFighter(rowA, "A", a, serverNow)
		showFighter(rowB, "B", b, serverNow)
		if botError then
			botStatus.Text = botError
			botStatus.TextColor3 = OUTCOME_COLOURS.Rejected
		elseif not botsRemote() then
			botStatus.TextColor3 = THEME.dim
			botStatus.Text = if remotes() then "the server has no DebugRemotes.Bots relay" else "waiting for BladesDebugServer..."
		else
			botStatus.TextColor3 = THEME.dim
			botStatus.Text = if botNote ~= "" then botNote
				elseif spectating then "right-drag orbits, wheel zooms; " .. VIEW_LABELS[spec.mode] .. " view"
				else "pick two dummies, Start, then Spectate"
		end
	end

	-- one Status call; the open panel polls this every couple of seconds
	function pollBots()
		if botsRemote() and not botBusy then
			takeReply(botsCall("Status"))
		end
	end

	refreshBots()
	return { refresh = refreshBots }
end, true)

-- Stats tab --------------------------------------------------------------------------------
addTab("Stats", function(ctx)
	local page = ctx.page
	ui.heading(page, "STATS  (live from Config)", ctx.order())
	local refreshButton = ui.button(page, "Refresh", ctx.order())
	refreshButton.Size = UDim2.new(1, 0, 0, 20)
	local text = ui.label(page, "", ctx.order(), true)
	text.TextSize = 11
	text.TextWrapped = false
	local function update()
		local ok, res = pcall(function()
			return table.concat(DebugStats.lines(DebugStats.rows(Config, Weapons)), "\n")
		end)
		text.Text = if ok then res else "stats failed: " .. tostring(res)
		text.TextColor3 = if ok then THEME.text else THEME.bad
	end
	refreshButton.Activated:Connect(update)
	update()
	return {
		shown = function(visible: boolean)
			if visible then
				update()
			end
		end,
	}
end, true)

-- Log tab ----------------------------------------------------------------------------------
-- The buffer (DebugLog) fills while Record is on, open panel or not; the
-- page redraws from it only while it is showing, and not while paused.
local function setRecording(want: boolean)
	if want == logState.on then
		return
	end
	logState.on = want
	if want and not logState.begun then
		logState.begun = true
		logState.log:start(os.clock())
	end
	refresh()
end

addTab("Log", function(ctx)
	local page = ctx.page
	ui.heading(page, "COMBAT LOG", ctx.order())
	local controls = ui.grid(page, 0.25, 20, ctx.order())
	local recordButton = ui.button(controls, "Record", 1)
	local pauseButton = ui.button(controls, "Pause", 2)
	local mineButton = ui.button(controls, "All", 3)
	local clearButton = ui.button(controls, "Clear", 4)
	local status = ui.label(page, "", ctx.order())
	status.TextSize = 11

	local view = ui.make("ScrollingFrame", {
		LayoutOrder = ctx.order(),
		Size = UDim2.new(1, 0, 0, 320),
		BackgroundColor3 = THEME.item,
		BackgroundTransparency = 0.7,
		BorderSizePixel = 0,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = THEME.dim,
		VerticalScrollBarInset = Enum.ScrollBarInset.Always,
		CanvasSize = UDim2.new(),
	}, page)
	ui.make("UIPadding", { PaddingLeft = UDim.new(0, 3), PaddingRight = UDim.new(0, 3) }, view)
	local viewLayout = ui.make("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }, view)
	-- keeps to the newest line unless scrolled up
	viewLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
		local height = viewLayout.AbsoluteContentSize.Y
		local window = view.AbsoluteWindowSize.Y
		local atBottom = view.CanvasPosition.Y >= math.max(view.CanvasSize.Y.Offset - window, 0) - 6
		view.CanvasSize = UDim2.fromOffset(0, height)
		if atBottom then
			view.CanvasPosition = Vector2.new(0, math.max(height - window, 0))
		end
	end)

	local labels = {} -- [entry id] = TextLabel
	local paused, mineOnly = false, false
	local drawn = -1 -- the log version on screen

	local function sync(force: boolean?)
		local log = logState.log
		ui.setOn(recordButton, logState.on)
		recordButton.Text = if logState.on then "Recording" else "Record"
		ui.setOn(pauseButton, paused)
		ui.setOn(mineButton, mineOnly)
		mineButton.Text = if mineOnly then "Mine" else "All"
		local count = #log.entries
		status.Text = if not logState.on and count == 0
			then "off: Record to start (nothing is hooked while off)"
			else string.format(
				"%s  %d line%s%s%s",
				if logState.on then "recording" else "stopped",
				count,
				if count == 1 then "" else "s",
				if paused and drawn ~= log.version then "  (paused: newer lines held)" elseif paused then "  (paused)" else "",
				if logState.on and not remoteOf("Report", "RemoteEvent") then "  no server reports" else ""
			)
		if paused or (not force and drawn == log.version) then
			return
		end
		drawn = log.version
		local want = {}
		for _, e in log:visible(mineOnly) do
			want[e.id] = e
		end
		for id, l in labels do
			if not want[id] then
				l:Destroy()
				labels[id] = nil
			end
		end
		for id, e in want do
			if not labels[id] then
				labels[id] = ui.make("TextLabel", {
					LayoutOrder = id,
					Size = UDim2.fromScale(1, 0),
					AutomaticSize = Enum.AutomaticSize.Y,
					BackgroundTransparency = 1,
					Font = ui.MONO,
					TextSize = 11,
					TextWrapped = true,
					TextColor3 = e.colour or THEME.text,
					TextXAlignment = Enum.TextXAlignment.Left,
					Text = DebugLog.stamp(e) .. "  " .. e.text,
				}, view)
			end
		end
	end

	recordButton.Activated:Connect(function()
		setRecording(not logState.on)
		sync(true)
	end)
	pauseButton.Activated:Connect(function()
		paused = not paused
		sync(true)
	end)
	mineButton.Activated:Connect(function()
		mineOnly = not mineOnly
		sync(true)
	end)
	clearButton.Activated:Connect(function()
		logState.log:start(os.clock())
		logState.begun = true
		sync(true)
	end)

	sync(true)
	return {
		refresh = function()
			sync(false)
		end,
		shown = function(visible: boolean)
			if visible then
				sync(true)
			end
		end,
	}
end, true)

-- Readout labels ----------------------------------------------------------------------
local stateLabel = ui.make("TextLabel", {
	Name = "State",
	Position = UDim2.fromOffset(10, 8),
	Size = UDim2.fromOffset(0, 0),
	AutomaticSize = Enum.AutomaticSize.XY,
	BackgroundColor3 = THEME.bg,
	BackgroundTransparency = 0.3,
	BorderSizePixel = 0,
	Font = ui.MONO,
	TextSize = 13,
	TextColor3 = THEME.text,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextYAlignment = Enum.TextYAlignment.Top,
	Visible = false,
	Text = "",
}, gui)
ui.pad(stateLabel, 6)
ui.rounded(stateLabel)

local perfLabel = ui.make("TextLabel", {
	Name = "Perf",
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.new(0.5, 0, 0, 6),
	Size = UDim2.fromOffset(0, 0),
	AutomaticSize = Enum.AutomaticSize.XY,
	BackgroundColor3 = THEME.bg,
	BackgroundTransparency = 0.3,
	BorderSizePixel = 0,
	Font = ui.MONO,
	TextSize = 13,
	TextColor3 = THEME.text,
	Visible = false,
	Text = "",
}, gui)
ui.pad(perfLabel, 4)
ui.rounded(perfLabel)

-- Input -----------------------------------------------------------------------------------
-- While the panel is open, a higher-priority context sinks the mouse buttons
-- so clicking the panel does not also swing the sword. While a TextBox in the
-- panel has focus, a still higher one sinks every keyboard key, so typing
-- neither moves, attacks nor closes the panel (the DebugMenu keys work again
-- as soon as the box lets go).
local sink = ui.make("InputContext", { Name = "BladesDebugSink", Priority = 3000, Sink = true, Enabled = false })
do
	local block = ui.make("InputAction", { Name = "Block", Type = Enum.InputActionType.Bool }, sink)
	for i, key in { Enum.KeyCode.MouseLeftButton, Enum.KeyCode.MouseRightButton, Enum.KeyCode.MouseMiddleButton } do
		ui.make("InputBinding", { Name = "Mouse" .. i, KeyCode = key }, block)
	end
end
sink.Parent = script

local typingSink = ui.make("InputContext", { Name = "BladesDebugTyping", Priority = 4000, Sink = true, Enabled = false })
do
	local keys = ui.make("InputAction", { Name = "Keys", Type = Enum.InputActionType.Bool }, typingSink)
	local SKIP = { "^Unknown$", "^Mouse", "^Button", "^Thumbstick", "^DPad", "^World" }
	for _, key in Enum.KeyCode:GetEnumItems() do
		local name = key.Name
		local skip = key.Value <= 0 or key.Value >= 1000
		for _, pattern in SKIP do
			if string.find(name, pattern) then
				skip = true
				break
			end
		end
		if not skip then
			pcall(function()
				ui.make("InputBinding", { Name = name, KeyCode = key }, keys)
			end)
		end
	end
end
typingSink.Parent = script

local function panelTyping(): boolean
	local box = UserInputService:GetFocusedTextBox()
	return box ~= nil and box:IsDescendantOf(gui)
end
UserInputService.TextBoxFocused:Connect(function(box)
	if box:IsDescendantOf(gui) then
		typingSink.Enabled = true
	end
end)
UserInputService.TextBoxFocusReleased:Connect(function()
	typingSink.Enabled = panelTyping()
end)

local loops = { panel = false, bots = false } -- the open panel's refresh and Status polls are running
local function setPanel(open: boolean)
	panelFrame.Visible = open
	mouseUnlock.Visible = open
	sink.Enabled = open
	openButton.TextColor3 = if open then THEME.text else THEME.accent
	if not open then
		if panelTyping() then
			UserInputService:GetFocusedTextBox():ReleaseFocus()
		end
		typingSink.Enabled = false
		if setSpectate then
			setSpectate(false) -- closing the panel always hands the view back
		end
	end
	updateCursor()
	if open then
		fitPanel()
	end
	if shownTab then
		callHandle(shownTab, "shown", open)
	end
	if open and not loops.panel then
		-- the shown tab's refresh, four times a second while the panel is open
		loops.panel = true
		task.spawn(function()
			while panelFrame.Visible do
				if shownTab then
					callHandle(shownTab, "refresh")
				end
				task.wait(0.25)
			end
			loops.panel = false
		end)
	end
	if open and not loops.bots and pollBots then
		-- the duel's Status, every couple of seconds while the panel is open
		loops.bots = true
		task.spawn(function()
			while panelFrame.Visible do
				pollBots()
				task.wait(2)
			end
			loops.bots = false
		end)
	end
end
openButton.Activated:Connect(function()
	setPanel(not panelFrame.Visible)
end)

-- Wiring ------------------------------------------------------------------------------------
-- feedback / character connections, whether subscribed to reports, whether the render step is bound
local wired = { feedback = nil :: RBXScriptConnection?, character = nil :: RBXScriptConnection?, subscribed = false, plans = false, bound = false }

-- the server's validation reports: for the hit markers and the log
local function wantReports(): boolean
	return on.markers == true or logState.on
end

local function subscribe(want: boolean)
	if want == wired.subscribed then
		return
	end
	local r = remoteOf("Subscribe", "RemoteEvent")
	if r then
		wired.subscribed = want
		pcall(r.FireServer, r, want)
	end
	if not want then
		reportsLive = false
	end
end

-- the bots' drag / accel plans: for the log only
local function subscribePlans(want: boolean)
	if want == wired.plans then
		return
	end
	local r = remoteOf("Plans", "RemoteEvent")
	if r then
		wired.plans = want
		pcall(r.FireServer, r, want)
	end
end

local function step(dt: number)
	local now = os.clock()
	local serverNow = workspace:GetServerTimeNow()
	perf.frames += 1
	perf.maxSweep = math.max(perf.maxSweep, perf.frameSweep)
	perf.frameSweep = 0

	if playSpeed and timeAction then
		local duration = SwingMath.duration(timeAction, myWeapon())
		local t = timeT + dt * playSpeed
		if t >= duration then
			t = 0
		end
		setFreeze(timeAction, t)
	end

	if logState.on then
		sampleManip()
	end
	for _, ch in Draw.channels do
		ch:beginFrame()
	end
	if on.blade then
		drawBlades(serverNow)
	end
	table.clear(pendingSteps)
	if on.hurt then
		drawHurtboxes(now)
	end
	if on.markers then
		drawRecords(now)
	end
	if on.arcs then
		drawArcs()
	end
	for _, ch in Draw.channels do
		ch:fade(now)
	end
	if on.state then
		stateLabel.Text = stateText(serverNow)
	end
	if on.perf then
		perfLabel.Text = perfText(now)
	end
end

local CHANNEL_OF = { blade = bladeCh, hurt = hurtCh, markers = markerCh, arcs = arcCh }

-- Installs the DebugBus hooks, remote connections and render step that what
-- is switched on (overlays, the log's Record) needs, and removes the rest.
function refresh()
	local logOn = logState.on
	local hooks = {
		sweep = (on.blade or on.markers or on.perf) and onSweep,
		localState = (on.blade or on.state or on.perf or logOn) and onLocalState,
		hitSent = (on.markers or on.hurt or on.perf or logOn) and onHitSent,
	}
	for name, fn in hooks do
		DebugBus[name] = fn or DebugBus.noop
	end
	if not hooks.sweep then
		table.clear(pendingSteps)
	end

	local wantFeedback = on.markers or on.hurt or on.perf or logOn
	if wantFeedback and not wired.feedback then
		local ok, conn = pcall(function()
			return FeedbackRemote.OnClientEvent:Connect(onFeedback)
		end)
		wired.feedback = ok and conn or nil
	elseif not wantFeedback and wired.feedback then
		wired.feedback:Disconnect()
		wired.feedback = nil
	end
	subscribe(wantReports())
	subscribePlans(logOn)

	if on.perf then
		if not wired.character then
			wired.character = player.CharacterAdded:Connect(watchStart)
			if player.Character then
				watchStart(player.Character)
			end
		end
	else
		if wired.character then
			wired.character:Disconnect()
			wired.character = nil
		end
		stopWatchingStart()
		unwrapSweeps()
		perf.offset = nil
	end

	for id, ch in CHANNEL_OF do
		if not on[id] then
			ch:clear()
		end
	end
	if not on.markers then
		clearRecords()
	end
	if not on.blade then
		table.clear(bladeMem)
	end
	stateLabel.Visible = on.state == true
	perfLabel.Visible = on.perf == true
	Draw.tidy()

	local wantLoop = next(on) ~= nil or logState.on or (playSpeed ~= nil and timeAction ~= nil)
	if wantLoop and not wired.bound then
		RunService:BindToRenderStep("BladesDebug", Enum.RenderPriority.Camera.Value + 3, step) -- after BladesDebugCamera
		wired.bound = true
	elseif not wantLoop and wired.bound then
		RunService:UnbindFromRenderStep("BladesDebug")
		wired.bound = false
	end
end

function setToggle(id: string, value: boolean)
	on[id] = if value then true else nil
	local tb = toggleButtons[id]
	if tb then
		tb.box.BackgroundColor3 = if value then THEME.accent else THEME.bg
		ui.setOn(tb.button, value)
	end
	refresh()
end

task.spawn(function()
	local folder = Blades:WaitForChild("DebugRemotes", 30)
	if folder then
		debugRemotes = folder
		local report = folder:WaitForChild("Report", 10)
		if report then
			pcall(function()
				report.OnClientEvent:Connect(onReport)
			end)
		end
		wired.subscribed = false
		subscribe(wantReports())
		local plans = folder:WaitForChild("Plans", 10)
		if plans and plans:IsA("RemoteEvent") then
			pcall(function()
				plans.OnClientEvent:Connect(onPlan)
			end)
		end
		wired.plans = false
		subscribePlans(logState.on)
	end
end)

-- the DebugMenu action opens and closes the panel; the title shows its keys
task.spawn(function()
	local inputs = ReplicatedStorage:WaitForChild("Inputs", 30)
	local context = inputs and inputs:WaitForChild("CombatContext", 30)
	local action = context and context:WaitForChild("DebugMenu", 30)
	if action and action:IsA("InputAction") then
		action.Pressed:Connect(function()
			setPanel(not panelFrame.Visible)
		end)
		local keys = {}
		for _, b in action:GetChildren() do
			if b:IsA("InputBinding") and b.KeyCode ~= Enum.KeyCode.Unknown then
				local name = b.KeyCode.Name
				if not (string.find(name, "^Button") or string.find(name, "^DPad") or string.find(name, "Thumbstick")) then
					local shown = UserInputService:GetStringForKeyCode(b.KeyCode)
					table.insert(keys, if shown ~= "" then shown else name)
				end
			end
		end
		table.sort(keys)
		table.insert(keys, "DBG")
		hintLabel.Text = table.concat(keys, " / ") .. " to close"
	end
end)

-- pick up a freeze someone set before this script started
do
	local action = Blades:GetAttribute("DebugAction")
	if type(action) == "string" and Config.Actions[action] then
		timeAction = action
		local t = Blades:GetAttribute("DebugTime")
		timeT = if type(t) == "number" then t else 0
		if timeUi.rebuild then
			timeUi.rebuild()
		end
		refresh()
	end
	if timeUi.update then
		timeUi.update()
	end
end

local startWith = script:GetAttribute("StartWith")
if type(startWith) == "string" then
	for _, id in string.split(startWith, ",") do
		id = string.gsub(id, "%s", "")
		if toggleButtons[id] then
			setToggle(id, true)
		elseif id == "log" then
			setRecording(true)
		end
	end
end

-- Plug-in tabs: { title, build(ctx) -> handle? } from these sibling modules,
-- in this order, if they turn up within a couple of seconds of the start.
task.spawn(function()
	local deadline = os.clock() + 2
	for _, name in { "DebugTools", "DebugTune" } do
		local module = script.Parent:FindFirstChild(name)
		if not module then
			local left = deadline - os.clock()
			if left > 0 then
				module = script.Parent:WaitForChild(name, left)
			end
		end
		if module and module:IsA("ModuleScript") then
			local ok, spec = pcall(require, module)
			if ok and type(spec) == "table" and type(spec.build) == "function" then
				addTab(if type(spec.title) == "string" then spec.title else name, spec.build, false)
			else
				local tab = addTab(name, nil, false)
				tabError(tab, if ok then name .. " did not return { title, build }" else tostring(spec))
			end
		end
	end
end)

gui.Parent = player:WaitForChild("PlayerGui")
fitPanel()

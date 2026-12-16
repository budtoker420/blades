--!nonstrict
-- Debug menu for the combat prototype. It exists only in Studio or for the
-- place's creator (the owner, for a group game); for anyone else this script
-- stops on its first lines. F2 (the DebugMenu input action) or the DBG button
-- in the top-right corner opens the panel.
--
-- Every overlay is an independent toggle and costs nothing while off: its
-- DebugBus hooks stay no-ops, its adornments are destroyed, and the render
-- step is unbound once every overlay is off.
--   Blade hitbox  the swept blade: sample points and the rays each sub-step
--                 casts, held ~1 s as a fading fan coloured by phase (red
--                 where a ray hit). The local swing is the real sweep data
--                 from BladesClient; everyone else is rebuilt from their
--                 BladeAction / BladeStart / LookPitch attributes.
--   Hurtboxes     every part a ray can hit on every other combatant, tinted
--                 by damage multiplier, flashing when hit.
--   Hit markers   client contact point, client-seen and server-seen part
--                 centres, both blades at the hit, and a label with the result.
--   State         the local swing, the client's combat rules state (queued
--                 input, combo, stamina...) and character attributes, and the
--                 same for the combatant under the crosshair.
--   Reach/parry   ground rings at the blade's reach and the server's range
--                 limit, and the parry cones.
--   Net / perf    ping, FPS, sweep sub-steps and time, hit counters, and the
--                 server-minus-client swing start offset.
--   Time          scrub the viewmodel freeze (Blades DebugAction / DebugTime).
--   Dummies       auto-attack, repeat one attack, heal (BladesDebugServer).
--   Armour        None / Leather / Hunter / Plate on yourself or any dummy
--                 (BladesDebugServer -> BladesArmor).
--   Weapon        any weapon of Config.WeaponOrder on yourself or any dummy
--                 (BladesDebugServer sets the Weapon attribute).
--   Bot duel      pick two dummies and start / stop a duel the server bot AI
--                 runs (BladesDebugServer relays to BladesBotControl); live
--                 score, health and stamina. Spectate swaps first person for
--                 an orbit camera on the duel (right-drag orbits, wheel
--                 zooms, Follow A / Follow B / Wide), hides the viewmodel and
--                 blocks the local attack and movement inputs.
-- While the panel is open the camera mode is Classic and the cursor free,
-- so the panel can always be clicked; closing it puts first person back.
-- Overlays are adornments, plus invisible anchor parts for the hit labels
-- (CanCollide / CanQuery / CanTouch off, so the sweep never sees them), all
-- under one local workspace folder, BladesDebug.
--
-- Attribute StartWith on this script (comma-separated toggle ids: blade,
-- hurt, markers, state, arcs, perf) switches overlays on at start.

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
local FeedbackRemote = Blades:WaitForChild("Remotes"):WaitForChild("Feedback")

-- Every fighter's blade is drawn where its own weapon hits (Weapons.geometry
-- of its Weapon attribute) and timed by that weapon; the local swing and the
-- Time tools by the local player's weapon, read fresh each time.
local Weapons = require(Blades:WaitForChild("Weapons"))
local SAMPLES = Config.BladeSamples
local function myWeapon(): string
	return Weapons.of(player.Character)
end

local FAN_LIFE = 1.0
local MARKER_LIFE = 6
local MAX_FADING = 2500 -- per overlay; the oldest go first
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

-- n points along the hitting part, `edge` off the axis (an axe), as Sweep samples it
local function bladePoints(sword: CFrame, base: number, tip: number, n: number, edge: number?): { Vector3 }
	local pts = table.create(n)
	for i = 1, n do
		local along = base + (tip - base) * ((i - 1) / (n - 1))
		pts[i] = sword * Vector3.new(0, edge or 0, -along)
	end
	return pts
end

-- the ends of each line Sweep casts down the blade's outline besides the edge
-- line (Sweep.outline: { up at base, up at tip } per line)
local function outlineEnds(sword: CFrame, base: number, tip: number, lines: { { number } }?): { { Vector3 } }
	local ends = {}
	for _, l in lines or {} do
		table.insert(ends, { sword * Vector3.new(0, l[1], -base), sword * Vector3.new(0, l[2], -tip) })
	end
	return ends
end

-- Drawing -----------------------------------------------------------------------
-- One Channel per overlay, each with its own folder and pools. Frame items
-- live for one frame; fading items fade out over their lifetime.
local rootFolder: Folder? = nil
local function drawRoot(): Folder
	if not rootFolder or not rootFolder.Parent then
		local f = Instance.new("Folder")
		f.Name = "BladesDebug"
		f.Parent = workspace
		rootFolder = f
	end
	return rootFolder :: Folder
end

local Channel = {}
Channel.__index = Channel
local channels = {}

function Channel.new(id: string)
	local self = setmetatable({ id = id, folder = nil, free = {}, frame = {}, fading = {} }, Channel)
	channels[id] = self
	return self
end

function Channel:holder(): Folder
	local f = self.folder
	if not f or not f.Parent then
		f = Instance.new("Folder")
		f.Name = self.id
		f.Parent = drawRoot()
		self.folder = f
		self.free = {}
	end
	return f
end

function Channel:acquire(className: string)
	local free = self.free[className]
	local inst = free and table.remove(free)
	if not inst then
		inst = Instance.new(className)
		if inst:IsA("HandleAdornment") then
			inst.Adornee = workspace.Terrain -- terrain sits at the origin: CFrames are world space
		end
		inst.Parent = self:holder()
	end
	inst.Visible = true
	return inst
end

function Channel:release(inst)
	inst.Visible = false
	local list = self.free[inst.ClassName]
	if not list then
		list = {}
		self.free[inst.ClassName] = list
	end
	table.insert(list, inst)
end

function Channel:frameItem(className: string)
	local inst = self:acquire(className)
	table.insert(self.frame, inst)
	return inst
end

function Channel:fadeItem(className: string, life: number, alpha: number)
	local inst = self:acquire(className)
	inst.Transparency = alpha
	local list = self.fading
	table.insert(list, { inst = inst, born = os.clock(), life = life, alpha = alpha })
	local n = #list
	if n > MAX_FADING then
		local drop = math.floor(MAX_FADING / 10)
		for i = 1, drop do
			self:release(list[i].inst)
		end
		table.move(list, drop + 1, n, 1)
		for i = n - drop + 1, n do
			list[i] = nil
		end
	end
	return inst
end

function Channel:beginFrame()
	for _, inst in self.frame do
		self:release(inst)
	end
	table.clear(self.frame)
end

function Channel:fade(now: number)
	local list = self.fading
	local n, w = #list, 0
	for i = 1, n do
		local e = list[i]
		local u = (now - e.born) / e.life
		if u >= 1 then
			self:release(e.inst)
		else
			e.inst.Transparency = e.alpha + (1 - e.alpha) * u * u -- holds, then fades
			w += 1
			list[w] = e
		end
	end
	for i = w + 1, n do
		list[i] = nil
	end
end

function Channel:clear()
	if self.folder then
		self.folder:Destroy()
	end
	self.folder = nil
	self.free, self.frame, self.fading = {}, {}, {}
end

local bladeCh = Channel.new("Blade")
local hurtCh = Channel.new("Hurt")
local markerCh = Channel.new("Markers")
local arcCh = Channel.new("Arcs")

-- life nil: this frame only
local function line(ch, a: Vector3, b: Vector3, colour: Color3, thickness: number, life: number?, alpha: number, onTop: boolean)
	local len = (b - a).Magnitude
	if len < 1e-3 then
		return
	end
	local l = if life then ch:fadeItem("LineHandleAdornment", life, alpha) else ch:frameItem("LineHandleAdornment")
	if not life then
		l.Transparency = alpha
	end
	l.CFrame = CFrame.lookAt(a, b)
	l.Length = len
	l.Thickness = thickness
	l.Color3 = colour
	l.AlwaysOnTop = onTop -- leave ZIndex at its default: on-top adornments with ZIndex >= 0 did not draw
end

local function dot(ch, p: Vector3, radius: number, colour: Color3, life: number?, alpha: number, onTop: boolean)
	local s = if life then ch:fadeItem("SphereHandleAdornment", life, alpha) else ch:frameItem("SphereHandleAdornment")
	if not life then
		s.Transparency = alpha
	end
	s.CFrame = CFrame.new(p)
	s.Radius = radius
	s.Color3 = colour
	s.AlwaysOnTop = onTop
end

-- flat ring (inner > 0) or pie sector on the ground, centred on `facing`
local function disc(ch, centre: Vector3, facing: Vector3, radius: number, inner: number, angle: number, colour: Color3, alpha: number)
	local c = ch:frameItem("CylinderHandleAdornment")
	local flat = Vector3.new(facing.X, 0, facing.Z)
	if flat.Magnitude < 1e-3 then
		flat = Vector3.new(0, 0, -1)
	end
	-- the cylinder's axis is its Z; tip it upright, then turn the sector's
	-- middle (its local +Y) to face `facing`
	local yaw = math.atan2(-flat.X, -flat.Z)
	c.CFrame = CFrame.new(centre) * CFrame.Angles(0, yaw, 0) * CFrame.Angles(math.pi / 2, 0, 0) * CFrame.Angles(0, 0, math.rad(angle) / 2 + math.pi / 2)
	c.Radius = radius
	c.InnerRadius = inner
	c.Height = 0.03
	c.Angle = angle
	c.Color3 = colour
	c.Transparency = alpha
	c.AlwaysOnTop = false -- on-top cylinders did not draw; drawn a little above the ground instead
end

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
local spectating = false -- the bot-duel spectator camera has the view (Spectator camera, below)
local getDuelFighters -- () -> (Model?, Model?), defined with the Bot duel tools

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
end

-- Hurtboxes ----------------------------------------------------------------------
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

local multLo, multHi = Config.LimbMultiplier, Config.LimbMultiplier
for _, m in Config.ZoneMultiplier do
	multLo, multHi = math.min(multLo, m), math.max(multHi, m)
end
local function multiplierColour(m: number): Color3
	local u = if multHi > multLo then math.clamp((m - multLo) / (multHi - multLo), 0, 1) else 0.5
	return Color3.fromHSV((1 - u) * 0.33, 0.85, 1) -- green (low) to red (high)
end

local function flashPart(part: Instance?)
	if part then
		flashUntil[part] = os.clock() + 0.35
	end
end

local function flashNearest(model: Model, pos: Vector3)
	local best, bestD = nil, math.huge
	for _, p in hitParts(model) do
		local d = (p.Position - pos).Magnitude
		if d < bestD then
			best, bestD = p, d
		end
	end
	flashPart(best)
end

local function drawHurtboxes(now: number)
	local me = player.Character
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
			local colour = if flash then WHITE else multiplierColour(multiplierOf(part))
			box.Color3 = colour
			box.SurfaceColor3 = colour
			box.LineThickness = if flash then 0.06 else 0.025
			box.SurfaceTransparency = if flash then 0.35 else 0.88
			box.Transparency = 0
		end
	end
end

-- Blades -------------------------------------------------------------------------
local bladeMem = setmetatable({}, { __mode = "k" }) -- [model] = { start, t, prev }
local timeAction: string? = nil -- the frozen viewmodel action (Time tools)
local timeT = 0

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

local function drawRemoteBlade(model: Model, serverNow: number)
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
	local pts = bladePoints(eye * pose, g.base, g.tip, SAMPLES, g.edge)
	local colour = phaseColour(phase)
	line(bladeCh, pts[1], pts[SAMPLES], colour, 3, nil, 0, true)
	for _, ends in outlineEnds(eye * pose, g.base, g.tip, Sweep.outline(g.edge, g.span, g.tipSpan)) do
		line(bladeCh, ends[1], ends[2], colour, 1, nil, 0.2, true)
	end
	for k = 1, SAMPLES do
		dot(bladeCh, pts[k], 0.05, colour, nil, 0.2, true)
	end
	-- the steps an attacker's sweep would take between last frame and this one
	local mem = bladeMem[model]
	if mem and mem.start == start and phase ~= "Idle" and t > mem.t then
		local steps = math.clamp(math.ceil((t - mem.t) * Config.SubstepHz), 1, Config.MaxSubsteps)
		local prev = mem.prev
		for i = 1, steps do
			local ti = mem.t + (t - mem.t) * (i / steps)
			local p, ph = SwingMath.poseAt(action, ti, weapon)
			local cur = if i == steps then pts else bladePoints(eye * p, g.base, g.tip, SAMPLES, g.edge)
			local c = phaseColour(ph)
			local release = ph == "Release"
			line(bladeCh, cur[1], cur[SAMPLES], c, if release then 2 else 1, FAN_LIFE, if release then 0.25 else 0.6, false)
			if release and prev then
				for k = 1, SAMPLES do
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

local function drawBlades(serverNow: number)
	drawLocalSteps()
	local me = player.Character
	for _, model in CollectionService:GetTagged("Combatant") do
		if model ~= me and model:IsA("Model") then
			drawRemoteBlade(model, serverNow)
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
	local pts = bladePoints(camera.CFrame * pose, geom.base, geom.tip, SAMPLES, geom.edge)
	line(bladeCh, pts[1], pts[SAMPLES], phaseColour(phase), 1.5, nil, 0.3, true)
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
		local f = bladePoints(eye * p, geom.base, geom.tip, SAMPLES, geom.edge)
		line(bladeCh, f[1], f[SAMPLES], phaseColour(ph), 4, nil, 0, true)
		for k = 1, SAMPLES do
			dot(bladeCh, f[k], 0.04, WHITE, nil, 0, true)
		end
	end
end

-- Hit markers ----------------------------------------------------------------------
-- One record per hit claim (ours) or server result (anyone's). Ours are
-- filled in as the server's report and the Feedback event arrive.
local records = {}
local reportsLive = false -- the server is sending validation reports

local function stepOf(result)
	for i = #pendingSteps, 1, -1 do
		local e = pendingSteps[i]
		if table.find(e.results, result, e.first + 1) then
			return e
		end
	end
	return nil
end

local function onHitSent(seq, target, result)
	perf.sent += 1
	local part = result and result.Instance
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

local function onReport(r)
	if not on.markers or type(r) ~= "table" then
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

local function onFeedback(kind, a, b, c, d, ...)
	if type(kind) ~= "string" then
		return
	end
	local me = player.Character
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

local function drawRecords(now: number)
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
				local s, c = recordText(rec)
				text.Text = s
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

local function clearRecords()
	for _, rec in records do
		if rec.label then
			rec.label:Destroy()
		end
	end
	table.clear(records)
end

-- Reach and parry arcs ---------------------------------------------------------------
local PARRY_FACING = Config.ParryFacingDot
local PARRY_CONE = Config.Parry and Config.Parry.ConeDeg

local function isParryAction(action): boolean
	local cfg = type(action) == "string" and Config.Actions[action]
	return cfg and cfg.kind == "Parry" or false
end

local function drawArcs()
	for _, model in CollectionService:GetTagged("Combatant") do
		local root = model:FindFirstChild("HumanoidRootPart")
		if not root or not root:IsA("BasePart") then
			continue
		end
		local ground = root.Position - Vector3.new(0, root.Size.Y / 2 + 1.8, 0) -- R6 legs are 2 studs; sit 0.2 above the feet
		local look = root.CFrame.LookVector
		-- this fighter's weapon's reach, and the server's limit on it
		local reach = Weapons.geometry(Weapons.of(model)).reach
		local limit = reach + ((Config.Validation and Config.Validation.RangeTolerance) or 0)
		disc(arcCh, ground, look, reach, reach - 0.12, 360, Color3.fromRGB(60, 210, 255), 0.15)
		disc(arcCh, ground, look, limit, limit - 0.06, 360, Color3.fromRGB(255, 150, 40), 0.45)
		local parrying = isParryAction(model:GetAttribute("BladeAction"))
		if type(PARRY_FACING) == "number" then
			-- where the attacker must stand for this defender's parry to count
			local half = math.deg(math.acos(math.clamp(PARRY_FACING, -1, 1)))
			disc(arcCh, ground + Vector3.new(0, 0.02, 0), look, reach, 0, half * 2, Color3.fromRGB(110, 170, 255), if parrying then 0.45 else 0.8)
		end
		if type(PARRY_CONE) == "number" then
			-- the angle the blade must come from, relative to the view
			disc(arcCh, ground + Vector3.new(0, 0.04, 0), look, reach * 0.6, reach * 0.6 - 0.1, PARRY_CONE * 2, Color3.fromRGB(200, 120, 255), if parrying then 0.1 else 0.5)
		end
	end
end

-- State readout ----------------------------------------------------------------------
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

local function phaseText(action, phase, progress, weapon: string?): string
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

local function stateText(serverNow: number): string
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
	if spectating then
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

-- Net / perf ------------------------------------------------------------------------
local KNOWN_KINDS = { "Hit", "Kill", "Parried", "Rejected" }

local function perfText(now: number): string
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
local function watchStart(character: Model)
	for _, c in startConns do
		c:Disconnect()
	end
	table.clear(startConns)
	table.insert(startConns, character:GetAttributeChangedSignal("BladeStart"):Connect(function()
		local s = character:GetAttribute("BladeStart")
		if typeof(s) == "number" and s > 0 and clientStart then
			perf.offset = (s - clientStart) * 1000
		end
	end))
end

-- UI ------------------------------------------------------------------------------------
local THEME = {
	bg = Color3.fromRGB(16, 18, 24),
	item = Color3.fromRGB(40, 44, 56),
	itemOn = Color3.fromRGB(36, 86, 112),
	text = Color3.fromRGB(230, 233, 240),
	dim = Color3.fromRGB(150, 156, 172),
	accent = Color3.fromRGB(60, 210, 255),
}
local FONT = Enum.Font.GothamMedium
local MONO = Enum.Font.Code

local function make(className: string, props, parent: Instance?)
	local inst = Instance.new(className)
	for k, v in props do
		inst[k] = v
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end
local function rounded(parent: Instance, r: number?)
	make("UICorner", { CornerRadius = UDim.new(0, r or 4) }, parent)
end
local function pad(parent: Instance, p: number)
	make("UIPadding", {
		PaddingTop = UDim.new(0, p),
		PaddingBottom = UDim.new(0, p),
		PaddingLeft = UDim.new(0, p),
		PaddingRight = UDim.new(0, p),
	}, parent)
end
local function button(parent: Instance, text: string, order: number?)
	local b = make("TextButton", {
		LayoutOrder = order or 0,
		BackgroundColor3 = THEME.item,
		BorderSizePixel = 0,
		AutoButtonColor = true,
		Font = FONT,
		TextSize = 12,
		TextColor3 = THEME.text,
		Text = text,
	}, parent)
	rounded(b)
	return b
end

local gui = make("ScreenGui", { Name = "BladesDebug", ResetOnSpawn = false, DisplayOrder = 50, ZIndexBehavior = Enum.ZIndexBehavior.Sibling })

local openButton = make("TextButton", {
	Name = "Open",
	AnchorPoint = Vector2.new(1, 0),
	Position = UDim2.new(1, -10, 0, 6),
	Size = UDim2.fromOffset(46, 22),
	BackgroundColor3 = THEME.bg,
	BackgroundTransparency = 0.2,
	BorderSizePixel = 0,
	Font = Enum.Font.GothamBold,
	TextSize = 12,
	TextColor3 = THEME.accent,
	Text = "DBG",
}, gui)
rounded(openButton)

-- a visible Modal button frees the mouse from first-person lock
local mouseUnlock = make("TextButton", { Name = "MouseUnlock", Modal = true, Visible = false, BackgroundTransparency = 1, Size = UDim2.fromOffset(1, 1), Text = "" }, gui)

-- The box (panelFrame) grows with its contents up to the screen's height,
-- then the list inside it (panel, where every section is built) scrolls.
local PANEL_TOP = 34
local PANEL_WIDTH = 320 -- 300 of content, 4 of scroll bar, 8 + 8 of padding
local panelFrame = make("Frame", {
	Name = "Panel",
	AnchorPoint = Vector2.new(1, 0),
	Position = UDim2.new(1, -10, 0, PANEL_TOP),
	Size = UDim2.fromOffset(PANEL_WIDTH, 200),
	BackgroundColor3 = THEME.bg,
	BackgroundTransparency = 0.08,
	BorderSizePixel = 0,
	Visible = false,
}, gui)
rounded(panelFrame, 6)
pad(panelFrame, 8)
local panel = make("ScrollingFrame", {
	Name = "List",
	Size = UDim2.fromScale(1, 1),
	BackgroundTransparency = 1,
	BorderSizePixel = 0,
	ScrollingDirection = Enum.ScrollingDirection.Y,
	ScrollBarThickness = 4,
	ScrollBarImageColor3 = THEME.dim,
	VerticalScrollBarInset = Enum.ScrollBarInset.Always,
	CanvasSize = UDim2.new(),
}, panelFrame)
local panelLayout = make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, panel)
local function fitPanel()
	local content = panelLayout.AbsoluteContentSize.Y
	panel.CanvasSize = UDim2.fromOffset(0, content)
	local room = gui.AbsoluteSize.Y - PANEL_TOP - 10
	panelFrame.Size = UDim2.fromOffset(PANEL_WIDTH, math.max(math.min(content + 16, room), 80))
end
panelLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(fitPanel)
gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitPanel)

local order = 0
local function nextOrder(): number
	order += 1
	return order
end

local function heading(text: string, size: number?)
	return make("TextLabel", {
		LayoutOrder = nextOrder(),
		Size = UDim2.new(1, 0, 0, size or 16),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamBold,
		TextSize = 12,
		TextColor3 = THEME.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = text,
	}, panel)
end

local title = heading("BLADES DEBUG", 18)
title.TextSize = 14
title.TextColor3 = THEME.text
make("TextLabel", {
	AnchorPoint = Vector2.new(1, 0),
	Position = UDim2.fromScale(1, 0),
	Size = UDim2.fromScale(0.6, 1),
	BackgroundTransparency = 1,
	Font = FONT,
	TextSize = 11,
	TextColor3 = THEME.dim,
	TextXAlignment = Enum.TextXAlignment.Right,
	Text = "K / F2 / DBG to close",
}, title)

local function grid(cellWidthScale: number, cellHeight: number)
	local f = make("Frame", { LayoutOrder = nextOrder(), Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1 }, panel)
	make("UIGridLayout", {
		CellSize = UDim2.new(cellWidthScale, -4, 0, cellHeight),
		CellPadding = UDim2.fromOffset(4, 4),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, f)
	return f
end

local TOGGLES = {
	{ id = "blade", label = "Blade hitbox" },
	{ id = "hurt", label = "Hurtboxes" },
	{ id = "markers", label = "Hit markers" },
	{ id = "state", label = "State readout" },
	{ id = "arcs", label = "Reach & parry" },
	{ id = "perf", label = "Net / perf" },
}
local toggleButtons = {}
local setToggle -- defined below

local toggleGrid = grid(0.5, 24)
for i, t in TOGGLES do
	local b = button(toggleGrid, "", i)
	local box = make("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 7, 0.5, 0),
		Size = UDim2.fromOffset(12, 12),
		BackgroundColor3 = THEME.bg,
		BorderSizePixel = 0,
	}, b)
	rounded(box, 3)
	make("UIStroke", { Color = THEME.dim, Thickness = 1 }, box)
	make("TextLabel", {
		Position = UDim2.new(0, 26, 0, 0),
		Size = UDim2.new(1, -30, 1, 0),
		BackgroundTransparency = 1,
		Font = FONT,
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

-- legend built from the live config
do
	local function swatch(c: Color3, text: string): string
		return string.format('<font color="#%s">%s</font>', c:ToHex(), text)
	end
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
	make("TextLabel", {
		LayoutOrder = nextOrder(),
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Font = FONT,
		TextSize = 12,
		TextWrapped = true,
		RichText = true,
		TextColor3 = THEME.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "blade  "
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
			.. (if PARRY_CONE then "  " .. swatch(Color3.fromRGB(200, 120, 255), "parry cone") else ""),
	}, panel)
end

-- Time tools -------------------------------------------------------------------------
heading("TIME  (freezes the viewmodel)")

local actionNames = {}
for name in Config.Actions do
	table.insert(actionNames, name)
end
table.sort(actionNames)

local playSpeed: number? = nil
local timeLabel, sliderFill, sliderKnob, phaseBar
local actionButtons = {}
local refresh -- defined below

local function rebuildPhaseBar()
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
			make("Frame", {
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

local function updateTimeUI()
	for name, b in actionButtons do
		local active = (name == "" and timeAction == nil) or name == timeAction
		b.BackgroundColor3 = if active then THEME.itemOn else THEME.item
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
		rebuildPhaseBar()
		refresh()
	end
	updateTimeUI()
end

local actionGrid = grid(0.25, 20)
do
	local off = button(actionGrid, "Off", 0)
	actionButtons[""] = off
	off.Activated:Connect(function()
		setFreeze(nil, 0)
	end)
	for i, name in actionNames do
		local b = button(actionGrid, name, i)
		actionButtons[name] = b
		b.Activated:Connect(function()
			setFreeze(name, if timeAction then timeT else 0)
		end)
	end
end

local slider = make("Frame", {
	LayoutOrder = nextOrder(),
	Size = UDim2.new(1, 0, 0, 16),
	BackgroundColor3 = THEME.item,
	BorderSizePixel = 0,
}, panel)
rounded(slider, 3)
phaseBar = make("Frame", { Size = UDim2.new(1, 0, 0, 4), Position = UDim2.new(0, 0, 1, -4), BackgroundTransparency = 1, ClipsDescendants = true }, slider)
sliderFill = make("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = THEME.accent, BackgroundTransparency = 0.6, BorderSizePixel = 0 }, slider)
rounded(sliderFill, 3)
sliderKnob = make("Frame", {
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

local controls = grid(1 / 6, 20)
local function control(text: string, i: number, fn)
	button(controls, text, i).Activated:Connect(fn)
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
	updateTimeUI()
end)

timeLabel = make("TextLabel", {
	LayoutOrder = nextOrder(),
	Size = UDim2.new(1, 0, 0, 16),
	BackgroundTransparency = 1,
	Font = MONO,
	TextSize = 12,
	TextColor3 = THEME.text,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextTruncate = Enum.TextTruncate.AtEnd,
	Text = "",
}, panel)

-- Dummy controls ----------------------------------------------------------------------
heading("DUMMIES  (server)")

local dummyList = make("Frame", { LayoutOrder = nextOrder(), Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1 }, panel)
make("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, dummyList)
local dummyStatus = make("TextLabel", {
	LayoutOrder = nextOrder(),
	Size = UDim2.new(1, 0, 0, 14),
	BackgroundTransparency = 1,
	Font = FONT,
	TextSize = 11,
	TextColor3 = THEME.dim,
	TextXAlignment = Enum.TextXAlignment.Left,
	Text = "",
}, panel)
local healAll = button(panel, "Heal all dummies", nextOrder())
healAll.Size = UDim2.new(1, 0, 0, 20)

local debugRemotes = nil
local repeatChoices = { "" } -- "" = off, then every action that is not a parry
for _, name in actionNames do
	if Config.Actions[name].kind ~= "Parry" then
		table.insert(repeatChoices, name)
	end
end

local function dummyCommand(command: string, dummy: Model?, value)
	local r = debugRemotes and debugRemotes:FindFirstChild("Dummy")
	if r then
		r:FireServer(command, dummy, value)
	end
end
healAll.Activated:Connect(function()
	dummyCommand("HealAll")
end)

local dummyRows = {} -- [model] = row
local function dummyRow(model: Model, i: number)
	local row = dummyRows[model]
	if row then
		row.frame.LayoutOrder = i
		return row
	end
	local f = make("Frame", { LayoutOrder = i, Size = UDim2.new(1, 0, 0, 20), BackgroundTransparency = 1 }, dummyList)
	make("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, f)
	local name = make("TextLabel", {
		LayoutOrder = 1,
		Size = UDim2.new(0, 80, 1, 0),
		BackgroundTransparency = 1,
		Font = FONT,
		TextSize = 12,
		TextColor3 = THEME.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = model.Name,
	}, f)
	local auto = button(f, "", 2)
	auto.Size = UDim2.new(0, 58, 1, 0)
	local rep = button(f, "", 3)
	rep.Size = UDim2.new(0, 98, 1, 0)
	local heal = button(f, "Heal", 4)
	heal.Size = UDim2.new(0, 48, 1, 0)
	auto.Activated:Connect(function()
		dummyCommand("AutoAttack", model, not model:GetAttribute("AutoAttack"))
	end)
	rep.Activated:Connect(function()
		local current = model:GetAttribute("DebugRepeat") or ""
		local i = table.find(repeatChoices, current) or 1
		dummyCommand("Repeat", model, repeatChoices[i % #repeatChoices + 1])
	end)
	heal.Activated:Connect(function()
		dummyCommand("Heal", model)
	end)
	row = { frame = f, name = name, auto = auto, rep = rep }
	dummyRows[model] = row
	return row
end

local function refreshDummies()
	local dummies = {}
	for _, model in CollectionService:GetTagged("Combatant") do
		if model:IsA("Model") and model:GetAttribute("IsDummy") then
			table.insert(dummies, model)
		end
	end
	table.sort(dummies, function(a, b)
		return a.Name < b.Name
	end)
	local keep = {}
	for i, model in dummies do
		local row = dummyRow(model, i)
		keep[model] = true
		local autoOn = model:GetAttribute("AutoAttack") == true
		row.auto.Text = if autoOn then "attacks" else "idle"
		row.auto.BackgroundColor3 = if autoOn then THEME.itemOn else THEME.item
		local rep = model:GetAttribute("DebugRepeat")
		row.rep.Text = if typeof(rep) == "string" then "repeat " .. rep else "random"
		row.rep.BackgroundColor3 = if typeof(rep) == "string" then THEME.itemOn else THEME.item
		local hum = model:FindFirstChildOfClass("Humanoid")
		row.name.Text = if hum then string.format("%s %d", model.Name, math.floor(hum.Health + 0.5)) else model.Name
	end
	for model, row in dummyRows do
		if not keep[model] then
			row.frame:Destroy()
			dummyRows[model] = nil
		end
	end
	dummyStatus.Text = if debugRemotes
		then "click to toggle attacking / cycle the forced attack"
		else "waiting for BladesDebugServer..."
end

-- Armour ----------------------------------------------------------------------------
-- One row for your own character and one per dummy: None / each Config.Armor
-- set. The server (BladesDebugServer -> BladesArmor) sets the Armor attribute
-- and the pieces; the lit button is the attribute as it replicated back.
local refreshArmor
do
	heading("ARMOUR  (server)")
	local choices = { "" } -- "" = none, then Config.ArmorOrder, then any other set by name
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
	local list = make("Frame", { LayoutOrder = nextOrder(), Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1 }, panel)
	make("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, list)
	local rows = {} -- [key] = row; key = "self" or the dummy model
	local NAME_WIDTH = 72
	local cellWidth = math.floor((300 - NAME_WIDTH - 4 * #choices) / #choices)

	local function armourRow(key, i: number)
		local row = rows[key]
		if row then
			row.frame.LayoutOrder = i
			return row
		end
		local f = make("Frame", { LayoutOrder = i, Size = UDim2.new(1, 0, 0, 20), BackgroundTransparency = 1 }, list)
		make("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, f)
		local name = make("TextLabel", {
			LayoutOrder = 0,
			Size = UDim2.new(0, NAME_WIDTH, 1, 0),
			BackgroundTransparency = 1,
			Font = FONT,
			TextSize = 12,
			TextColor3 = THEME.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = "",
		}, f)
		local buttons = {}
		for j, choice in choices do
			local b = button(f, if choice == "" then "None" else choice, j)
			b.Size = UDim2.new(0, cellWidth, 1, 0)
			b.Activated:Connect(function()
				local target = if key == "self" then player.Character else key
				if target then
					dummyCommand("Armor", target, choice)
				end
			end)
			buttons[choice] = b
		end
		row = { frame = f, name = name, buttons = buttons }
		rows[key] = row
		return row
	end

	local function show(row, model: Model?, label: string)
		row.name.Text = label
		local worn = model and model:GetAttribute("Armor")
		local current = if type(worn) == "string" then worn else ""
		for choice, b in row.buttons do
			b.BackgroundColor3 = if choice == current then THEME.itemOn else THEME.item
		end
	end

	function refreshArmor()
		local keep = { self = true }
		show(armourRow("self", 0), player.Character, "you")
		local dummies = {}
		for _, model in CollectionService:GetTagged("Combatant") do
			if model:IsA("Model") and model:GetAttribute("IsDummy") then
				table.insert(dummies, model)
			end
		end
		table.sort(dummies, function(a, b)
			return a.Name < b.Name
		end)
		for i, model in dummies do
			keep[model] = true
			show(armourRow(model, i), model, model.Name)
		end
		for key, row in rows do
			if not keep[key] then
				row.frame:Destroy()
				rows[key] = nil
			end
		end
	end
end

-- Weapon ------------------------------------------------------------------------------
-- One row for your own character and one per dummy: a button per weapon
-- (Config.WeaponOrder). The server (BladesDebugServer) sets the Weapon
-- attribute, which resets that fighter's combat state; the lit button is the
-- attribute as it replicated back (absent = the default weapon).
local refreshWeapons
do
	heading("WEAPON  (server)")
	local choices = require(script.Parent:WaitForChild("WeaponView")).choices()
	local list = make("Frame", { LayoutOrder = nextOrder(), Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1 }, panel)
	make("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, list)
	local rows = {} -- [key] = row; key = "self" or the dummy model
	local NAME_WIDTH = 72
	local cellWidth = math.floor((300 - NAME_WIDTH - 4 * #choices) / math.max(#choices, 1))

	local function weaponRow(key, i: number)
		local row = rows[key]
		if row then
			row.frame.LayoutOrder = i
			return row
		end
		local f = make("Frame", { LayoutOrder = i, Size = UDim2.new(1, 0, 0, 20), BackgroundTransparency = 1 }, list)
		make("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, f)
		local name = make("TextLabel", {
			LayoutOrder = 0,
			Size = UDim2.new(0, NAME_WIDTH, 1, 0),
			BackgroundTransparency = 1,
			Font = FONT,
			TextSize = 12,
			TextColor3 = THEME.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = "",
		}, f)
		local buttons = {}
		for j, choice in choices do
			local b = button(f, choice, j)
			b.Size = UDim2.new(0, cellWidth, 1, 0)
			b.Activated:Connect(function()
				local target = if key == "self" then player.Character else key
				if target then
					dummyCommand("Weapon", target, choice)
				end
			end)
			buttons[choice] = b
		end
		row = { frame = f, name = name, buttons = buttons }
		rows[key] = row
		return row
	end

	local function show(row, model: Model?, label: string)
		row.name.Text = label
		local current = Weapons.of(model)
		for choice, b in row.buttons do
			b.BackgroundColor3 = if choice == current then THEME.itemOn else THEME.item
		end
	end

	function refreshWeapons()
		local keep = { self = true }
		show(weaponRow("self", 0), player.Character, "you")
		local dummies = {}
		for _, model in CollectionService:GetTagged("Combatant") do
			if model:IsA("Model") and model:GetAttribute("IsDummy") then
				table.insert(dummies, model)
			end
		end
		table.sort(dummies, function(a, b)
			return a.Name < b.Name
		end)
		for i, model in dummies do
			keep[model] = true
			show(weaponRow(model, i), model, model.Name)
		end
		for key, row in rows do
			if not keep[key] then
				row.frame:Destroy()
				rows[key] = nil
			end
		end
	end
end

-- Bot duel and spectator camera are built inside one block so their many
-- helpers stay off the script's top level (Luau allows 200 locals there);
-- the rest of the script uses only these four.
local refreshBots, pollBots, setSpectate, updateCursor
do
	-- Bot duel ------------------------------------------------------------------------------
	-- Start / Stop / Status go through DebugRemotes.Bots to the server bot AI.
	-- The score comes from TrainingGround's BotDuelScore attribute, who is
	-- fighting whom from the dummies' BotOpponent attributes (and Status), health
	-- and stamina from each dummy's Humanoid and Blade* attributes.
	heading("BOT DUEL  (server AI)")

	local pickA, pickB = "Dummy2", "Dummy3"
	local duel = { running = false, a = nil, b = nil, score = nil } -- the last Status the server sent
	local botNote = "" -- what the last Start / Stop did
	local botError: string? = nil -- why the last relay call failed
	local botBusy = false

	local function dummyModels(): { Model }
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
		for _, model in dummyModels() do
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
		for _, model in dummyModels() do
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

	local pickRow = make("Frame", { LayoutOrder = nextOrder(), Size = UDim2.new(1, 0, 0, 20), BackgroundTransparency = 1 }, panel)
	make("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, pickRow)
	local pickAButton = button(pickRow, "", 1)
	pickAButton.Size = UDim2.new(0, 136, 1, 0)
	make("TextLabel", {
		LayoutOrder = 2,
		Size = UDim2.new(0, 20, 1, 0),
		BackgroundTransparency = 1,
		Font = FONT,
		TextSize = 12,
		TextColor3 = THEME.dim,
		Text = "vs",
	}, pickRow)
	local pickBButton = button(pickRow, "", 3)
	pickBButton.Size = UDim2.new(0, 136, 1, 0)

	local duelGrid = grid(0.25, 20)
	local startButton = button(duelGrid, "Start", 1)
	local stopButton = button(duelGrid, "Stop", 2)
	local spectateButton = button(duelGrid, "Spectate", 3)
	local viewButton = button(duelGrid, "", 4)
	-- difficulty of bot A and bot B (Config.Dummy.Levels); A's is also the
	-- level of the bot that duels you
	local meGrid = grid(1 / 3, 20)
	local LEVELS = (Config.Dummy.LevelOrder or { "Normal" }) :: { string }
	local levelA = math.max(1, table.find(LEVELS, Config.Dummy.ChallengeLevel) or 1)
	local levelB = levelA
	local levelAButton = button(meGrid, "A: " .. LEVELS[levelA], 1)
	local levelBButton = button(meGrid, "B: " .. LEVELS[levelB], 2)
	local meButton = button(meGrid, "Fight me (A)", 3)

	local function monoLine(): TextLabel
		return make("TextLabel", {
			LayoutOrder = nextOrder(),
			Size = UDim2.new(1, 0, 0, 14),
			BackgroundTransparency = 1,
			Font = MONO,
			TextSize = 12,
			TextColor3 = THEME.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = "",
		}, panel)
	end
	local scoreLabel = monoLine()

	local HEALTH_GREEN = Color3.fromRGB(90, 220, 120)
	local STAMINA_MAX = (Config.Stamina and Config.Stamina.Max) or 100
	local function fighterRow()
		local f = make("Frame", { LayoutOrder = nextOrder(), Size = UDim2.new(1, 0, 0, 21), BackgroundTransparency = 1 }, panel)
		local label = make("TextLabel", {
			Size = UDim2.new(1, 0, 0, 14),
			BackgroundTransparency = 1,
			Font = MONO,
			TextSize = 12,
			TextColor3 = THEME.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = "",
		}, f)
		local function bar(x: number, colour: Color3): Frame
			local back = make("Frame", {
				Position = UDim2.new(x, if x > 0 then 2 else 0, 0, 16),
				Size = UDim2.new(0.5, -2, 0, 4),
				BackgroundColor3 = THEME.item,
				BorderSizePixel = 0,
			}, f)
			return make("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = colour, BorderSizePixel = 0 }, back)
		end
		return { label = label, health = bar(0, HEALTH_GREEN), stamina = bar(0.5, YELLOW) }
	end
	local rowA, rowB = fighterRow(), fighterRow()

	local botStatus = make("TextLabel", {
		LayoutOrder = nextOrder(),
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Font = FONT,
		TextSize = 11,
		TextWrapped = true,
		TextColor3 = THEME.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "",
	}, panel)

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
		row.stamina.Size = UDim2.fromScale(if st then math.clamp(st / STAMINA_MAX, 0, 1) else 0, 1)
	end

	local function botsRemote(): RemoteFunction?
		local r = debugRemotes and debugRemotes:FindFirstChild("Bots")
		return if r and r:IsA("RemoteFunction") then r else nil
	end

	-- calls the relay (yields); returns its reply table
	local function botsCall(command: string, a: string?, b: string?, la: string?, lb: string?)
		local r = botsRemote()
		if not r then
			return { ok = false, error = if debugRemotes then "the server has no DebugRemotes.Bots relay" else "waiting for BladesDebugServer..." }
		end
		local ok, reply = pcall(r.InvokeServer, r, command, a, b, la, lb)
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
			for _, model in dummyModels() do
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
	-- A Scriptable camera orbiting the duel, bound after BladesClient's
	-- viewmodel step (Camera+1) so it has the last word on the view: that step's
	-- turn cap only acts in first person on a Custom camera, and any kick or
	-- shake it adds is overwritten here. The first-person viewmodel (the Model
	-- "Viewmodel" under the camera) is unparented while spectating and put back
	-- after. A sink context blocks the local attacks and movement; the
	-- character stays where it is and does not turn with the view.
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

	local specSink = make("InputContext", { Name = "BladesSpectateSink", Priority = 3000, Sink = true, Enabled = false })
	do
		local function block(name: string, actionType: Enum.InputActionType, keys: { Enum.KeyCode })
			local a = make("InputAction", { Name = name, Type = actionType }, specSink)
			for i, key in keys do
				make("InputBinding", { Name = name .. i, KeyCode = key }, a)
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

	local function spectateStep(cam: Camera, dt: number)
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

	-- Free cursor ----------------------------------------------------------------------------
	-- While the panel is open or spectating: camera mode Classic (zoom held at
	-- first person, so the view does not move) and MouseBehavior Default, set
	-- every frame after the default camera, on top of the Modal button. Closing
	-- puts the saved mode back (LockFirstPerson) and locks the mouse again.
	local cursorSaved: { mode: Enum.CameraMode, maxZoom: number }? = nil

	local function cameraStep(dt: number)
		local cam = workspace.CurrentCamera
		if not cam then
			return
		end
		if spectating then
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
		local models = dummyModels()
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
		startButton.BackgroundColor3 = if duel.running then THEME.itemOn else THEME.item
		startButton.Text = if botBusy then "..." else "Start"
		spectateButton.BackgroundColor3 = if spectating then THEME.itemOn else THEME.item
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
			botStatus.Text = if debugRemotes then "the server has no DebugRemotes.Bots relay" else "waiting for BladesDebugServer..."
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
end

-- Readout labels ----------------------------------------------------------------------
local stateLabel = make("TextLabel", {
	Name = "State",
	Position = UDim2.fromOffset(10, 8),
	Size = UDim2.fromOffset(0, 0),
	AutomaticSize = Enum.AutomaticSize.XY,
	BackgroundColor3 = THEME.bg,
	BackgroundTransparency = 0.3,
	BorderSizePixel = 0,
	Font = MONO,
	TextSize = 13,
	TextColor3 = THEME.text,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextYAlignment = Enum.TextYAlignment.Top,
	Visible = false,
	Text = "",
}, gui)
pad(stateLabel, 6)
rounded(stateLabel)

local perfLabel = make("TextLabel", {
	Name = "Perf",
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.new(0.5, 0, 0, 6),
	Size = UDim2.fromOffset(0, 0),
	AutomaticSize = Enum.AutomaticSize.XY,
	BackgroundColor3 = THEME.bg,
	BackgroundTransparency = 0.3,
	BorderSizePixel = 0,
	Font = MONO,
	TextSize = 13,
	TextColor3 = THEME.text,
	Visible = false,
	Text = "",
}, gui)
pad(perfLabel, 4)
rounded(perfLabel)

-- Input -----------------------------------------------------------------------------------
-- While the panel is open, a higher-priority context sinks the mouse buttons
-- so clicking the panel does not also swing the sword.
local sink = make("InputContext", { Name = "BladesDebugSink", Priority = 3000, Sink = true, Enabled = false })
do
	local block = make("InputAction", { Name = "Block", Type = Enum.InputActionType.Bool }, sink)
	for i, key in { Enum.KeyCode.MouseLeftButton, Enum.KeyCode.MouseRightButton, Enum.KeyCode.MouseMiddleButton } do
		make("InputBinding", { Name = "Mouse" .. i, KeyCode = key }, block)
	end
end
sink.Parent = script

local dummyLoop = false
local botPoll = false
local function setPanel(open: boolean)
	panelFrame.Visible = open
	mouseUnlock.Visible = open
	sink.Enabled = open
	openButton.TextColor3 = if open then THEME.text else THEME.accent
	if not open then
		setSpectate(false) -- closing the panel always hands the view back
	end
	updateCursor()
	if open then
		fitPanel()
	end
	if open and not dummyLoop then
		dummyLoop = true
		task.spawn(function()
			while panelFrame.Visible do
				refreshDummies()
				refreshArmor()
				refreshWeapons()
				refreshBots()
				task.wait(0.25)
			end
			dummyLoop = false
		end)
	end
	if open and not botPoll then
		-- the duel's Status, every couple of seconds while the panel is open
		botPoll = true
		task.spawn(function()
			while panelFrame.Visible do
				pollBots()
				task.wait(2)
			end
			botPoll = false
		end)
	end
end
openButton.Activated:Connect(function()
	setPanel(not panelFrame.Visible)
end)

-- Wiring ------------------------------------------------------------------------------------
local feedbackConn: RBXScriptConnection? = nil
local reportConn: RBXScriptConnection? = nil
local charConn: RBXScriptConnection? = nil
local subscribed = false
local bound = false

local function subscribe(want: boolean)
	if want == subscribed then
		return
	end
	local r = debugRemotes and debugRemotes:FindFirstChild("Subscribe")
	if r then
		subscribed = want
		pcall(r.FireServer, r, want)
	end
	if not want then
		reportsLive = false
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

	for id, ch in channels do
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
	for _, ch in channels do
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

function refresh()
	local hooks = {
		sweep = (on.blade or on.markers or on.perf) and onSweep,
		localState = (on.blade or on.state or on.perf) and onLocalState,
		hitSent = (on.markers or on.hurt or on.perf) and onHitSent,
	}
	for name, fn in hooks do
		DebugBus[name] = fn or DebugBus.noop
	end
	if not hooks.sweep then
		table.clear(pendingSteps)
	end

	local wantFeedback = on.markers or on.hurt or on.perf
	if wantFeedback and not feedbackConn then
		local ok, conn = pcall(function()
			return FeedbackRemote.OnClientEvent:Connect(onFeedback)
		end)
		feedbackConn = ok and conn or nil
	elseif not wantFeedback and feedbackConn then
		feedbackConn:Disconnect()
		feedbackConn = nil
	end
	subscribe(on.markers == true)

	if on.perf then
		if not charConn then
			charConn = player.CharacterAdded:Connect(watchStart)
			if player.Character then
				watchStart(player.Character)
			end
		end
	else
		if charConn then
			charConn:Disconnect()
			charConn = nil
		end
		for _, c in startConns do
			c:Disconnect()
		end
		table.clear(startConns)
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

	local anyChannel = false
	for _, ch in channels do
		if ch.folder then
			anyChannel = true
		end
	end
	if not anyChannel and rootFolder then
		rootFolder:Destroy()
		rootFolder = nil
	end

	local wantLoop = next(on) ~= nil or (playSpeed ~= nil and timeAction ~= nil)
	if wantLoop and not bound then
		RunService:BindToRenderStep("BladesDebug", Enum.RenderPriority.Camera.Value + 3, step) -- after BladesDebugCamera
		bound = true
	elseif not wantLoop and bound then
		RunService:UnbindFromRenderStep("BladesDebug")
		bound = false
	end
end

function setToggle(id: string, value: boolean)
	on[id] = if value then true else nil
	local tb = toggleButtons[id]
	if tb then
		tb.box.BackgroundColor3 = if value then THEME.accent else THEME.bg
		tb.button.BackgroundColor3 = if value then THEME.itemOn else THEME.item
	end
	refresh()
end

task.spawn(function()
	debugRemotes = Blades:WaitForChild("DebugRemotes", 30)
	if debugRemotes then
		local report = debugRemotes:WaitForChild("Report", 10)
		if report then
			pcall(function()
				reportConn = report.OnClientEvent:Connect(onReport)
			end)
		end
		subscribed = false
		subscribe(on.markers == true)
	end
end)

task.spawn(function()
	local inputs = ReplicatedStorage:WaitForChild("Inputs", 30)
	local context = inputs and inputs:WaitForChild("CombatContext", 30)
	local action = context and context:WaitForChild("DebugMenu", 30)
	if action and action:IsA("InputAction") then
		action.Pressed:Connect(function()
			setPanel(not panelFrame.Visible)
		end)
	end
end)

-- pick up a freeze someone set before this script started
do
	local action = Blades:GetAttribute("DebugAction")
	if type(action) == "string" and Config.Actions[action] then
		timeAction = action
		local t = Blades:GetAttribute("DebugTime")
		timeT = if type(t) == "number" then t else 0
		rebuildPhaseBar()
		refresh()
	end
	updateTimeUI()
end

local startWith = script:GetAttribute("StartWith")
if type(startWith) == "string" then
	for _, id in string.split(startWith, ",") do
		id = string.gsub(id, "%s", "")
		if toggleButtons[id] then
			setToggle(id, true)
		end
	end
end

gui.Parent = player:WaitForChild("PlayerGui")
fitPanel()

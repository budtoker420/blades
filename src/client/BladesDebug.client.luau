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
-- Overlays are adornments, plus invisible anchor parts for the hit labels
-- (CanCollide / CanQuery / CanTouch off, so the sweep never sees them), all
-- under one local workspace folder, BladesDebug.
--
-- Attribute StartWith on this script (comma-separated toggle ids: blade,
-- hurt, markers, state, arcs, perf) switches overlays on at start.

local CollectionService = game:GetService("CollectionService")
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
local FeedbackRemote = Blades:WaitForChild("Remotes"):WaitForChild("Feedback")

local swordAsset = ReplicatedStorage:WaitForChild("Assets"):WaitForChild("Longsword")
local BLADE_BASE = swordAsset:GetAttribute("BladeBase")
local BLADE_TIP = swordAsset:GetAttribute("BladeTip")
local SAMPLES = Config.BladeSamples
local MAX_REACH = SwingMath.maxReach(BLADE_TIP)
local SERVER_REACH = MAX_REACH + ((Config.Validation and Config.Validation.RangeTolerance) or 0)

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

local function bladePoints(sword: CFrame, base: number, tip: number, n: number): { Vector3 }
	local pts = table.create(n)
	for i = 1, n do
		local along = base + (tip - base) * ((i - 1) / (n - 1))
		pts[i] = sword * Vector3.new(0, 0, -along)
	end
	return pts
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
		local cur = bladePoints(e.cf, sw.base, sw.tip, n)
		local phase = if type(e.action) == "string" and type(e.t) == "number"
			then select(2, SwingMath.poseAt(e.action, e.t))
			else "Release"
		local colour = if hit then RED else phaseColour(phase)
		-- the guard-to-tip ray (and its reverse) ...
		line(bladeCh, cur[1], cur[n], colour, if hit then 3 else 2, FAN_LIFE, 0.25, false)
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
	local pose, phase = SwingMath.poseAt(action, t)
	local pts = bladePoints(eye * pose, BLADE_BASE, BLADE_TIP, SAMPLES)
	local colour = phaseColour(phase)
	line(bladeCh, pts[1], pts[SAMPLES], colour, 3, nil, 0, true)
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
			local p, ph = SwingMath.poseAt(action, ti)
			local cur = if i == steps then pts else bladePoints(eye * p, BLADE_BASE, BLADE_TIP, SAMPLES)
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
	-- the local blade where the sweep would test it right now
	local swing = localSwing
	local action = if type(swing) == "table" and type(swing.action) == "string" then swing.action else ""
	local elapsed = if type(swing) == "table" and type(swing.elapsed) == "number" then swing.elapsed else 0
	local pose, phase = SwingMath.poseAt(action, elapsed)
	local pts = bladePoints(camera.CFrame * pose, BLADE_BASE, BLADE_TIP, SAMPLES)
	line(bladeCh, pts[1], pts[SAMPLES], phaseColour(phase), 1.5, nil, 0.3, true)
	-- the frozen action's whole path, and the frozen pose
	if timeAction then
		local eye = camera.CFrame
		local duration = SwingMath.duration(timeAction)
		local n = math.clamp(math.floor(duration * 30), 2, 90)
		for i = 0, n do
			local p, ph = SwingMath.poseAt(timeAction, duration * i / n)
			local g = bladePoints(eye * p, BLADE_BASE, BLADE_TIP, 2)
			line(bladeCh, g[1], g[2], phaseColour(ph), 1.5, nil, 0.4, false)
		end
		local p, ph = SwingMath.poseAt(timeAction, timeT)
		local f = bladePoints(eye * p, BLADE_BASE, BLADE_TIP, SAMPLES)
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
		local pts = bladePoints(e.cf, e.sweep.base, e.sweep.tip, 2)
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
		disc(arcCh, ground, look, MAX_REACH, MAX_REACH - 0.12, 360, Color3.fromRGB(60, 210, 255), 0.15)
		disc(arcCh, ground, look, SERVER_REACH, SERVER_REACH - 0.06, 360, Color3.fromRGB(255, 150, 40), 0.45)
		local parrying = isParryAction(model:GetAttribute("BladeAction"))
		if type(PARRY_FACING) == "number" then
			-- where the attacker must stand for this defender's parry to count
			local half = math.deg(math.acos(math.clamp(PARRY_FACING, -1, 1)))
			disc(arcCh, ground + Vector3.new(0, 0.02, 0), look, MAX_REACH, 0, half * 2, Color3.fromRGB(110, 170, 255), if parrying then 0.45 else 0.8)
		end
		if type(PARRY_CONE) == "number" then
			-- the angle the blade must come from, relative to the view
			disc(arcCh, ground + Vector3.new(0, 0.04, 0), look, MAX_REACH * 0.6, MAX_REACH * 0.6 - 0.1, PARRY_CONE * 2, Color3.fromRGB(200, 120, 255), if parrying then 0.1 else 0.5)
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

local function phaseText(action, phase, progress): string
	if type(phase) ~= "string" then
		return "-"
	end
	progress = if type(progress) == "number" then progress else 0
	local cfg = type(action) == "string" and Config.Actions[action]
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
	table.insert(lines, string.format("LOCAL   %s   %s", tostring(action or "-"), phaseText(action, localPhase, localProgress)))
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
	local target = crosshairTarget()
	if target then
		table.insert(lines, "")
		local tAction = target:GetAttribute("BladeAction")
		local tStart = target:GetAttribute("BladeStart")
		local phase, progress = "Idle", 0
		if type(tAction) == "string" and type(tStart) == "number" then
			local _
			_, phase, progress = SwingMath.poseAt(tAction, serverNow - tStart)
		end
		local hum = target:FindFirstChildOfClass("Humanoid")
		local root = target:FindFirstChild("HumanoidRootPart")
		local myRoot = me and me:FindFirstChild("HumanoidRootPart")
		local dist = if root and myRoot then (root.Position - myRoot.Position).Magnitude else nil
		table.insert(lines, string.format("TARGET  %s   %s   %s", target.Name, tostring(if tAction == "" then "-" else tAction), phaseText(tAction, phase, progress)))
		table.insert(lines, string.format("health  %s   dist %s", if hum then string.format("%d/%d", math.floor(hum.Health + 0.5), math.floor(hum.MaxHealth + 0.5)) else "-", if dist then string.format("%.1f", dist) else "-"))
		table.insert(lines, "attrs   " .. fields(target:GetAttributes(), serverNow))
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

local panel = make("Frame", {
	Name = "Panel",
	AnchorPoint = Vector2.new(1, 0),
	Position = UDim2.new(1, -10, 0, 34),
	Size = UDim2.fromOffset(316, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundColor3 = THEME.bg,
	BackgroundTransparency = 0.08,
	BorderSizePixel = 0,
	Visible = false,
}, gui)
rounded(panel, 6)
pad(panel, 8)
make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, panel)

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
			.. swatch(Color3.fromRGB(60, 210, 255), string.format("reach %.1f", MAX_REACH))
			.. "  "
			.. swatch(Color3.fromRGB(255, 150, 40), string.format("server limit %.1f", SERVER_REACH))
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
	-- colour runs of the same phase, sampled through the action
	local duration = SwingMath.duration(timeAction)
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
		local _, phase = SwingMath.poseAt(timeAction, math.min(u * duration, duration - 1e-4))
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
	local duration = SwingMath.duration(timeAction)
	local u = if duration > 0 then math.clamp(timeT / duration, 0, 1) else 0
	sliderFill.Size = UDim2.fromScale(u, 1)
	sliderKnob.Position = UDim2.fromScale(u, 0.5)
	local _, phase, progress = SwingMath.poseAt(timeAction, timeT)
	timeLabel.Text = string.format(
		"%s  t=%d/%d ms  %s%s",
		timeAction,
		ms(timeT),
		ms(duration),
		phaseText(timeAction, phase, progress),
		if playSpeed then string.format("  playing x%g", playSpeed) else ""
	)
end

local function setFreeze(action: string?, t: number)
	local changed = action ~= timeAction
	timeAction = action
	if action then
		local duration = SwingMath.duration(action)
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
	setFreeze(action, u * SwingMath.duration(action))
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
local function setPanel(open: boolean)
	panel.Visible = open
	mouseUnlock.Visible = open
	sink.Enabled = open
	openButton.TextColor3 = if open then THEME.text else THEME.accent
	if open and not dummyLoop then
		dummyLoop = true
		task.spawn(function()
			while panel.Visible do
				refreshDummies()
				task.wait(0.5)
			end
			dummyLoop = false
		end)
	end
end
openButton.Activated:Connect(function()
	setPanel(not panel.Visible)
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
		local duration = SwingMath.duration(timeAction)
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
		RunService:BindToRenderStep("BladesDebug", Enum.RenderPriority.Camera.Value + 2, step)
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
			setPanel(not panel.Visible)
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

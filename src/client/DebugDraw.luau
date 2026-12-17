--!nonstrict
-- Drawing for the debug overlays (StarterPlayerScripts.DebugDraw): one
-- Channel per overlay, each with its own folder and pools of adornments
-- under one local workspace folder, BladesDebug. Frame items live for one
-- frame; fading items fade out over their lifetime. Plus the line / dot /
-- disc helpers that draw with them and the blade geometry they draw.
--   Draw.new(id) -> Channel          registered in Draw.channels[id]
--   ch:holder() ch:frameItem(class) ch:fadeItem(class, life, alpha)
--   ch:beginFrame() ch:fade(now) ch:clear()
--   Draw.line / Draw.dot / Draw.disc (life nil: this frame only)
--   Draw.tidy()                      drops the root folder once no channel uses it
--   Draw.bladePoints / Draw.outlineEnds  points along a blade as Sweep samples it

local Draw = {}

Draw.MAX_FADING = 2500 -- per channel; the oldest go first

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
Draw.Channel = Channel
Draw.channels = {} -- [id] = Channel

function Draw.new(id: string)
	local self = setmetatable({ id = id, folder = nil, free = {}, frame = {}, fading = {} }, Channel)
	Draw.channels[id] = self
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
	local max = Draw.MAX_FADING
	if n > max then
		local drop = math.floor(max / 10)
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

-- the root folder goes once no channel has a folder in it
function Draw.tidy()
	for _, ch in Draw.channels do
		if ch.folder then
			return
		end
	end
	if rootFolder then
		rootFolder:Destroy()
		rootFolder = nil
	end
end

-- life nil: this frame only
function Draw.line(ch, a: Vector3, b: Vector3, colour: Color3, thickness: number, life: number?, alpha: number, onTop: boolean)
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

function Draw.dot(ch, p: Vector3, radius: number, colour: Color3, life: number?, alpha: number, onTop: boolean)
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
function Draw.disc(ch, centre: Vector3, facing: Vector3, radius: number, inner: number, angle: number, colour: Color3, alpha: number)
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

-- n points along the hitting part, `edge` off the axis (an axe), as Sweep samples it
function Draw.bladePoints(sword: CFrame, base: number, tip: number, n: number, edge: number?): { Vector3 }
	local pts = table.create(n)
	for i = 1, n do
		local along = base + (tip - base) * ((i - 1) / (n - 1))
		pts[i] = sword * Vector3.new(0, edge or 0, -along)
	end
	return pts
end

-- the ends of each line Sweep casts down the blade's outline besides the edge
-- line (Sweep.outline: { up at base, up at tip } per line)
function Draw.outlineEnds(sword: CFrame, base: number, tip: number, lines: { { number } }?): { { Vector3 } }
	local ends = {}
	for _, l in lines or {} do
		table.insert(ends, { sword * Vector3.new(0, l[1], -base), sword * Vector3.new(0, l[2], -tip) })
	end
	return ends
end

return Draw

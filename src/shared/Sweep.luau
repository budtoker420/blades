--!strict
-- Swept blade test. Each step raycasts every sample point on the blade from
-- where it was last step to where it is now, plus one ray down the blade
-- itself, so a fast swing cannot tunnel through a target between steps.
--
-- Rays have no width, and a thrust moves the blade along its own length, so
-- on its own the edge line sweeps out just a line. A blade given its outline
-- (how far the drawn hitting part reaches either side of the edge line, along
-- UpVector) is also cast down that outline's sides each step, so what is
-- drawn touching a target counts.

local Sweep = {}
Sweep.__index = Sweep

-- Outline lines are spread so no two are further apart than this (studs).
-- The thinnest target is a limb a stud thick, so this only matters for a
-- target's corner poking into a wide head (the axe's) between lines.
Sweep.MaxGap = 0.5

export type Span = { number } -- { lo, hi }: studs along UpVector from the weapon's axis

export type Sweep = typeof(setmetatable(
	{} :: {
		params: RaycastParams,
		base: number,
		tip: number,
		samples: number,
		edge: number,
		span: Span?,
		tipSpan: Span?,
		lines: { { number } },
		prev: { Vector3 }?,
	},
	Sweep
))

-- The lines besides the edge line that a blade of this outline is swept along:
-- each { up at base, up at tip }, studs along UpVector from the weapon's axis.
-- span is the outline at the base, tipSpan at the tip (default: span); the
-- sides run straight between them. Empty without a span.
function Sweep.outline(edge: number, span: Span?, tipSpan: Span?): { { number } }
	local lines = {}
	if not span then
		return lines
	end
	local atTip = tipSpan or span
	for k = 1, 2 do
		local b, t = span[k] - edge, atTip[k] - edge
		local far = math.max(math.abs(b), math.abs(t))
		if far > 1e-4 then
			local n = math.ceil(far / Sweep.MaxGap - 1e-6)
			for j = 1, n do
				table.insert(lines, { edge + b * j / n, edge + t * j / n })
			end
		end
	end
	return lines
end

-- base .. tip: the hitting part, studs from the pivot along the weapon.
-- edge: how far the cutting edge stands off that axis along the pivot's
-- UpVector (0 for a sword; an axe's edge runs beside its haft).
-- span / tipSpan (optional): the drawn hitting part's extent along UpVector
-- from the axis, { lo, hi }, at base and at tip (Sweep.outline). Without them
-- only the edge line is swept.
function Sweep.new(
	params: RaycastParams,
	base: number,
	tip: number,
	samples: number,
	edge: number?,
	span: Span?,
	tipSpan: Span?
): Sweep
	local e = edge or 0
	return setmetatable({
		params = params,
		base = base,
		tip = tip,
		samples = samples,
		edge = e,
		span = span,
		tipSpan = tipSpan,
		lines = Sweep.outline(e, span, tipSpan),
		prev = nil,
	}, Sweep)
end

function Sweep.reset(self: Sweep)
	self.prev = nil
end

-- swordCFrame is the sword pivot in world space. Appends hits to `out`.
function Sweep.step(self: Sweep, swordCFrame: CFrame, out: { RaycastResult })
	local n = self.samples
	local cur = table.create(n)
	for i = 1, n do
		local along = self.base + (self.tip - self.base) * ((i - 1) / (n - 1))
		cur[i] = swordCFrame * Vector3.new(0, self.edge, -along)
	end

	local line = workspace:Raycast(cur[1], cur[n] - cur[1], self.params)
	if line then
		table.insert(out, line)
	end
	-- and tip to guard: a ray that starts inside a part never reports that part
	local back = workspace:Raycast(cur[n], cur[1] - cur[n], self.params)
	if back then
		table.insert(out, back)
	end

	local prev = self.prev
	if prev then
		for i = 1, n do
			local d = cur[i] - prev[i]
			if d.Magnitude > 1e-4 then
				-- forwards, then backwards so a sample leaving a part still reports it
				local hit = workspace:Raycast(prev[i], d, self.params) or workspace:Raycast(cur[i], -d, self.params)
				if hit then
					table.insert(out, hit)
				end
			end
		end
	end
	self.prev = cur

	-- the outline's sides, both ways like the edge line; after the edge's own
	-- rays, so a step the edge line hits reports what it hit first
	for _, l in self.lines do
		local a = swordCFrame * Vector3.new(0, l[1], -self.base)
		local z = swordCFrame * Vector3.new(0, l[2], -self.tip)
		local hit = workspace:Raycast(a, z - a, self.params)
		if hit then
			table.insert(out, hit)
		end
		hit = workspace:Raycast(z, a - z, self.params)
		if hit then
			table.insert(out, hit)
		end
	end
end

-- Walks up from a hit part to the character model that owns it.
function Sweep.findCombatant(part: Instance): Model?
	local model = part:FindFirstAncestorOfClass("Model")
	while model do
		if model:FindFirstChildOfClass("Humanoid") then
			return model
		end
		model = model:FindFirstAncestorOfClass("Model")
	end
	return nil
end

return Sweep

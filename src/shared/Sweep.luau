--!strict
-- Swept blade test. Each step raycasts every sample point on the blade from
-- where it was last step to where it is now, plus one ray down the blade
-- itself, so a fast swing cannot tunnel through a target between steps.

local Sweep = {}
Sweep.__index = Sweep

export type Sweep = typeof(setmetatable(
	{} :: { params: RaycastParams, base: number, tip: number, samples: number, edge: number, prev: { Vector3 }? },
	Sweep
))

-- base .. tip: the hitting part, studs from the pivot along the weapon.
-- edge: how far the cutting edge stands off that axis along the pivot's
-- UpVector (0 for a sword; an axe's edge runs beside its haft).
function Sweep.new(params: RaycastParams, base: number, tip: number, samples: number, edge: number?): Sweep
	return setmetatable({ params = params, base = base, tip = tip, samples = samples, edge = edge or 0, prev = nil }, Sweep)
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

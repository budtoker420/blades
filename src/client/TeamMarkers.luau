--!strict
-- Team markers for the team battle (Config.Battle): a small diamond in the
-- team's colour over every battle fighter, so the sides can be told apart in
-- a crowd. No names and no health bars (the game has none on dummies either).
--   * allies (the local character's BattleTeam): drawn on top of everything,
--     so your side can be found through the crowd and behind walls;
--   * enemies: a little smaller and hidden behind walls like the bodies;
--   * not in the battle yourself: every fighter gets its plain team marker,
--     hidden behind walls;
--   * nothing while a fighter is down (BladesRagdoll's Down attribute) or
--     dead, and never over your own character.
-- What each marker looks like is decided by TeamMarkers.style (pure, tested
-- in tests/TeamMarkers.luau). Everything else is event-driven: a marker is
-- restyled only when its fighter's BattleTeam, Down or health changes, or
-- when your own character or team does. Nothing runs per frame.
-- Started once from BladesEffects (TeamMarkers.start()).

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local TeamMarkers = {}

local config: any = nil
local function colors(): { [string]: Color3 }
	if not config then
		config = require(ReplicatedStorage:WaitForChild("Blades"):WaitForChild("Config")) :: any
	end
	return config.Battle.Colors
end

-- Tests hand in a fresh clone of Config.
function TeamMarkers.use(cfg: any)
	config = cfg
end

TeamMarkers.Tuning = {
	Lift = 3.4, -- studs above the root part's centre (the head's top is 2)
	AllySize = 16, -- pixels: the marker keeps its size on screen at any distance
	EnemySize = 12,
	PlainSize = 14, -- when you are not in the battle
	Outline = Color3.fromRGB(20, 20, 20),
	OutlineTransparency = 0.25,
}

local T = TeamMarkers.Tuning

export type Style = {
	visible: boolean,
	color: Color3,
	onTop: boolean, -- AlwaysOnTop: seen through walls and bodies
	size: number, -- pixels
	ally: boolean,
}

local HIDDEN: Style = { visible = false, color = Color3.new(1, 1, 1), onTop = false, size = 0, ally = false }

-- How a fighter on `theirTeam` is marked for a viewer on `myTeam` (nil: the
-- viewer is not in the battle). `down` is true while the fighter is down or
-- dead. A fighter with no team, or a team Config.Battle has no colour for,
-- gets no marker.
function TeamMarkers.style(myTeam: string?, theirTeam: string?, down: boolean): Style
	local color = if theirTeam then colors()[theirTeam] else nil
	if down or not color then
		return HIDDEN
	end
	if myTeam == nil or colors()[myTeam] == nil then
		return { visible = true, color = color, onTop = false, size = T.PlainSize, ally = false }
	end
	if myTeam == theirTeam then
		return { visible = true, color = color, onTop = true, size = T.AllySize, ally = true }
	end
	return { visible = true, color = color, onTop = false, size = T.EnemySize, ally = false }
end

-- Runtime ---------------------------------------------------------------------

type Entry = {
	conns: { RBXScriptConnection },
	humConn: RBXScriptConnection?,
	gui: BillboardGui?,
	diamond: Frame?,
}

local started = false

local function teamOf(model: Instance?): string?
	local team = if model then model:GetAttribute("BattleTeam") else nil
	return if typeof(team) == "string" and team ~= "" then team else nil
end

local function newMarker(parent: Instance): (BillboardGui, Frame)
	local gui = Instance.new("BillboardGui")
	gui.Name = "TeamMarker"
	gui.ResetOnSpawn = false
	gui.LightInfluence = 0
	gui.StudsOffsetWorldSpace = Vector3.new(0, T.Lift, 0)
	gui.Size = UDim2.fromOffset(T.AllySize, T.AllySize)
	gui.Enabled = false
	-- a square turned 45 degrees: 0.7 of the box so its corners stay inside
	local diamond = Instance.new("Frame")
	diamond.Name = "Diamond"
	diamond.AnchorPoint = Vector2.new(0.5, 0.5)
	diamond.Position = UDim2.fromScale(0.5, 0.5)
	diamond.Size = UDim2.fromScale(0.7, 0.7)
	diamond.Rotation = 45
	diamond.BorderSizePixel = 0
	local stroke = Instance.new("UIStroke")
	stroke.Color = T.Outline
	stroke.Transparency = T.OutlineTransparency
	stroke.Thickness = 1.5
	stroke.Parent = diamond
	diamond.Parent = gui
	gui.Parent = parent
	return gui, diamond
end

-- Starts the markers for the local player. Call once; later calls do nothing.
function TeamMarkers.start()
	if started then
		return
	end
	started = true
	local player = Players.LocalPlayer
	task.spawn(function()
		local playerGui = player:WaitForChild("PlayerGui")
		local entries: { [Model]: Entry } = {}

		local function refresh(model: Model)
			local entry = entries[model]
			if not entry then
				return
			end
			local root = model:FindFirstChild("HumanoidRootPart")
			local hum = model:FindFirstChildOfClass("Humanoid")
			local down = model:GetAttribute("Down") == true or (hum ~= nil and hum.Health <= 0)
			local style = if model == player.Character or not (root and root:IsA("BasePart"))
				then HIDDEN
				else TeamMarkers.style(teamOf(player.Character), teamOf(model), down)
			if not style.visible then
				if entry.gui then
					entry.gui.Enabled = false
				end
				return
			end
			local gui, diamond = entry.gui, entry.diamond
			if not gui or not diamond then
				gui, diamond = newMarker(playerGui)
				entry.gui, entry.diamond = gui, diamond
			end
			assert(gui and diamond)
			gui.Adornee = root :: BasePart
			gui.AlwaysOnTop = style.onTop
			gui.Size = UDim2.fromOffset(style.size, style.size)
			diamond.BackgroundColor3 = style.color
			gui.Enabled = true
		end

		local function refreshAll()
			for model in entries do
				refresh(model)
			end
		end

		-- the fighter's health: dead hides the marker, a revive shows it again
		local function watchHumanoid(model: Model, entry: Entry)
			if entry.humConn then
				entry.humConn:Disconnect()
				entry.humConn = nil
			end
			local hum = model:FindFirstChildOfClass("Humanoid")
			if hum then
				entry.humConn = hum.HealthChanged:Connect(function()
					refresh(model)
				end)
			end
		end

		local function untrack(inst: Instance)
			local model = inst :: Model
			local entry = entries[model]
			if not entry then
				return
			end
			entries[model] = nil
			for _, conn in entry.conns do
				conn:Disconnect()
			end
			if entry.humConn then
				entry.humConn:Disconnect()
			end
			if entry.gui then
				entry.gui:Destroy()
			end
		end

		local function track(inst: Instance)
			if not inst:IsA("Model") then
				return
			end
			local model = inst :: Model
			if entries[model] then
				return
			end
			local entry: Entry = { conns = {}, humConn = nil, gui = nil, diamond = nil }
			entries[model] = entry
			table.insert(
				entry.conns,
				model.AttributeChanged:Connect(function(name)
					if name == "BattleTeam" or name == "Down" then
						refresh(model)
					end
				end)
			)
			-- a root or humanoid arriving late (or replaced)
			local function onChild(child: Instance)
				if child.Name == "HumanoidRootPart" then
					refresh(model)
				elseif child:IsA("Humanoid") then
					watchHumanoid(model, entry)
					refresh(model)
				end
			end
			table.insert(entry.conns, model.ChildAdded:Connect(onChild))
			table.insert(entry.conns, model.ChildRemoved:Connect(onChild))
			table.insert(
				entry.conns,
				model.Destroying:Connect(function()
					untrack(model)
				end)
			)
			watchHumanoid(model, entry)
			refresh(model)
		end

		-- your own team: every marker is restyled when it (or your character) changes
		local charConn: RBXScriptConnection? = nil
		local function onCharacter(character: Model?)
			if charConn then
				charConn:Disconnect()
				charConn = nil
			end
			if character then
				charConn = character:GetAttributeChangedSignal("BattleTeam"):Connect(refreshAll)
			end
			refreshAll()
		end
		player.CharacterAdded:Connect(onCharacter)
		player.CharacterRemoving:Connect(function()
			onCharacter(nil)
		end)

		CollectionService:GetInstanceAddedSignal("Combatant"):Connect(track)
		CollectionService:GetInstanceRemovedSignal("Combatant"):Connect(untrack)
		for _, model in CollectionService:GetTagged("Combatant") do
			track(model)
		end
		onCharacter(player.Character)
	end)
end

return TeamMarkers

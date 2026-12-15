-- Run once in Edit mode. Creates the input actions and remotes the combat
-- scripts expect. Safe to run again: it rebuilds what it owns.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local function fresh(parent, className, name)
	local old = parent:FindFirstChild(name)
	if old then
		old:Destroy()
	end
	local inst = Instance.new(className)
	inst.Name = name
	inst.Parent = parent
	return inst
end

local function ensure(parent, className, name)
	local inst = parent:FindFirstChild(name)
	if not inst then
		inst = Instance.new(className)
		inst.Name = name
		inst.Parent = parent
	end
	return inst
end

local inputs = ensure(ReplicatedStorage, "Folder", "Inputs")
local context = fresh(inputs, "InputContext", "CombatContext")
context.Priority = 2000

local function action(name, actionType, bindings)
	local a = Instance.new("InputAction")
	a.Name = name
	a.Type = actionType
	for bindingName, props in bindings do
		local b = Instance.new("InputBinding")
		b.Name = bindingName
		for key, value in props do
			b[key] = value
		end
		b.Parent = a
	end
	a.Parent = context
end

action("Attack", Enum.InputActionType.Bool, {
	Mouse = { KeyCode = Enum.KeyCode.MouseLeftButton },
	Gamepad = { KeyCode = Enum.KeyCode.ButtonR2 },
})
action("Parry", Enum.InputActionType.Bool, {
	Mouse = { KeyCode = Enum.KeyCode.MouseRightButton },
	Gamepad = { KeyCode = Enum.KeyCode.ButtonL2 },
})
action("Stab", Enum.InputActionType.Bool, {
	Mouse = { KeyCode = Enum.KeyCode.MouseMiddleButton },
	Keyboard = { KeyCode = Enum.KeyCode.F },
	Gamepad = { KeyCode = Enum.KeyCode.ButtonR1 },
})
action("SwingDirection", Enum.InputActionType.Direction2D, {
	Mouse = { KeyCode = Enum.KeyCode.MouseDelta, Scale = 1 },
	Gamepad = { KeyCode = Enum.KeyCode.Thumbstick2, Scale = 20 },
})

local blades = ensure(ReplicatedStorage, "Folder", "Blades")
local remotes = fresh(blades, "Folder", "Remotes")
for name, className in { Action = "RemoteEvent", Hit = "RemoteEvent", Feedback = "RemoteEvent", Look = "UnreliableRemoteEvent" } do
	local r = Instance.new(className)
	r.Name = name
	r.Parent = remotes
end

return "setup done"

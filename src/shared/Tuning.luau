--!strict
-- Live tuning of Config: changes its numbers and switches while the game
-- runs, on the server and on every client alike, so a constant can be tried
-- without stopping the session. Built for the debug menu's Tune tab
-- (DebugTune on the client, BladesDebugServer on the server); nothing is
-- changed until someone allowed to asks.
--
-- A value is named by a scope and a path:
--   scope  Tuning.Base ("Base") for Config itself, or a weapon's name for
--          what that weapon has differently (Config.Weapons[name], the
--          "longsword, except" table)
--   path   the keys from there down, joined by dots: "Stamina.RegenRate",
--          "Actions.Stab.windup", "Dummy.AttackInterval.1", "Blade.Tip"
-- Only numbers and booleans that Config had when it loaded can be tuned (a
-- weapon may also take any of Config's own, as a new exception); names,
-- colours and lists of names cannot. The guards' actions follow Parry and
-- are not listed.
--
-- The server owns the list of changes ("overrides"). It keeps them, as JSON,
-- in the attribute "Tuning" of ReplicatedStorage.Blades, which every client
-- follows (Tuning.follow, called by BladesClient): client prediction and the
-- server rules always run on the same numbers, and a late joiner gets them
-- too. Nothing is saved: a new server starts from Config.luau again, and
-- Tuning.export() writes the changes out as lines to paste into it.
--
-- After every change Config.rebuild() re-merges the weapons' parameters and
-- the caches built from Config (SwingMath's tracks, Weapons' geometry) are
-- dropped. A weapon model's own BladeBase / BladeTip / EdgeOffset attributes
-- still win over Config's Blade numbers (Weapons.geometry), so tuning those
-- three shows only on a weapon without a model.
--
-- Remote (created by Tuning.serve in the DebugRemotes folder):
--   Tune  client -> server  ("Set", scope, path, value) / ("Reset", scope, path)
--                           / ("ResetAll")
--         server -> client  ("Refused", reason) to the sender when a request
--                           was not applied

local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")

local Config = require(script.Parent.Config) :: any

local Tuning = {}

Tuning.Base = "Base"
Tuning.Attribute = "Tuning"

type Key = string | number
export type Entry = {
	path: string,
	group: string, -- the path's first key, or "General" for Config's top-level values
	name: string, -- the path without its group
	kind: string, -- "number" or "boolean"
}
type Overrides = { [string]: { [string]: any } }

local BASE = Tuning.Base
local LIMIT = 1e6 -- no number may be set past this, either way

-- Config's top-level tables that belong to the game as a whole: a weapon
-- cannot have its own.
local GLOBAL_ONLY: { [string]: boolean } = {
	Battle = true,
	Dummy = true,
	Options = true,
	Loadout = true,
	Armor = true,
	Ragdoll = true,
	Dismember = true,
	Validation = true,
	ZoneMultiplier = true,
}

local function deepCopy(value: any): any
	if type(value) ~= "table" then
		return if type(value) == "function" then nil else value
	end
	local out = {}
	for k, v in value do
		out[k] = deepCopy(v)
	end
	return out
end

-- Config as it loaded: what a reset goes back to, and what may be tuned
local defaults = deepCopy(Config)
local overrides: Overrides = {}
local listeners: { () -> () } = {}

local function keysOf(path: string): { Key }
	local keys: { Key } = {}
	for seg in string.gmatch(path, "[^%.]+") do
		table.insert(keys, if string.match(seg, "^%d+$") then tonumber(seg) :: number else seg)
	end
	return keys
end

local function read(root: any, keys: { Key }): any
	local at = root
	for _, key in keys do
		if type(at) ~= "table" then
			return nil
		end
		at = at[key]
	end
	return at
end

-- writes root[...keys] = value, making the tables on the way when `create`
local function write(root: any, keys: { Key }, value: any, create: boolean): boolean
	local at = root
	for i = 1, #keys - 1 do
		local nxt = at[keys[i]]
		if type(nxt) ~= "table" then
			if not create or nxt ~= nil then
				return false
			end
			nxt = {}
			at[keys[i]] = nxt
		end
		at = nxt
	end
	at[keys[#keys]] = value
	return true
end

-- keys of Config that are not its own to tune: the weapons (they are scopes)
-- and the default weapon's values lifted onto it
local function notBase(key: Key): boolean
	return key == "Weapons" or key == "Weapon" or key == "DefaultWeapon" or defaults.Weapons[defaults.DefaultWeapon][key] ~= nil
end

local function isGuardAction(keys: { Key }): boolean
	return keys[1] == "Actions" and defaults.Parry.Guards[keys[2]] ~= nil
end

-- the loaded value a path of a scope stands for (nil: not tunable there),
-- and whether that value is the scope's own (false: a weapon inheriting Config's)
local function pristine(scope: string, keys: { Key }): (any, boolean)
	if #keys == 0 or isGuardAction(keys) then
		return nil, false
	end
	if scope == BASE then
		if notBase(keys[1]) then
			return nil, false
		end
		return read(defaults, keys), true
	end
	local def = defaults.Weapons[scope]
	if not def then
		return nil, false
	end
	local own = read(def, keys)
	if own ~= nil then
		return own, true
	end
	if scope == defaults.DefaultWeapon or GLOBAL_ONLY[keys[1] :: any] or notBase(keys[1]) then
		return nil, false
	end
	return read(defaults, keys), false
end

local function tunable(value: any): boolean
	return type(value) == "number" or type(value) == "boolean"
end

-- Listing -------------------------------------------------------------------------
local lists: { [string]: { Entry } } = {}

local function collect(root: any, prefix: string, into: { [string]: boolean })
	for key, value in root do
		if type(key) ~= "string" and type(key) ~= "number" then
			continue
		end
		local path = if prefix == "" then tostring(key) else prefix .. "." .. tostring(key)
		if type(value) == "table" then
			collect(value, path, into)
		elseif tunable(value) then
			into[path] = true
		end
	end
end

-- Base, then the weapons in Config.WeaponOrder (then any other, by name).
function Tuning.scopes(): { string }
	local out, seen = { BASE }, {}
	for _, name in defaults.WeaponOrder or {} do
		if defaults.Weapons[name] and not seen[name] then
			seen[name] = true
			table.insert(out, name)
		end
	end
	local rest = {}
	for name in defaults.Weapons do
		if not seen[name] then
			table.insert(rest, name)
		end
	end
	table.sort(rest)
	table.move(rest, 1, #rest, #out + 1, out)
	return out
end

-- Everything that can be tuned in a scope, sorted by path. The list never
-- changes while the game runs.
function Tuning.list(scope: string): { Entry }
	local cached = lists[scope]
	if cached then
		return cached
	end
	local paths: { [string]: boolean } = {}
	if scope == BASE then
		collect(defaults, "", paths)
	elseif defaults.Weapons[scope] then
		collect(defaults.Weapons[scope], "", paths)
		if scope ~= defaults.DefaultWeapon then
			collect(defaults, "", paths)
		end
	end
	local out: { Entry } = {}
	for path in paths do
		local keys = keysOf(path)
		local value = pristine(scope, keys)
		if tunable(value) then
			local first = tostring(keys[1])
			local group = if #keys == 1 then "General" else first
			table.insert(out, {
				path = path,
				group = group,
				name = if #keys == 1 then path else string.sub(path, #first + 2),
				kind = type(value),
			})
		end
	end
	table.sort(out, function(a, b)
		return a.path < b.path
	end)
	lists[scope] = out
	return out
end

-- Reading -------------------------------------------------------------------------
-- The value in force right now (a weapon's: its merged parameters).
function Tuning.get(scope: string, path: string): any
	local keys = keysOf(path)
	if scope == BASE then
		return read(Config, keys)
	end
	if not defaults.Weapons[scope] then
		return nil
	end
	return read(Config.forWeapon(scope), keys)
end

-- What a reset gives: the loaded value; for a weapon that only inherits the
-- path, whatever Config has there now.
function Tuning.default(scope: string, path: string): any
	local keys = keysOf(path)
	local value, own = pristine(scope, keys)
	if value == nil or own then
		return value
	end
	return read(Config, keys)
end

function Tuning.isSet(scope: string, path: string): boolean
	local set = overrides[scope]
	return set ~= nil and set[path] ~= nil
end

-- A copy of the changes in force: { [scope] = { [path] = value } }.
function Tuning.overrides(): Overrides
	return deepCopy(overrides)
end

function Tuning.count(): number
	local n = 0
	for _, set in overrides do
		for _ in set do
			n += 1
		end
	end
	return n
end

-- May `value` be set there? (true) or (false, why not).
function Tuning.check(scope: any, path: any, value: any): (boolean, string?)
	if type(scope) ~= "string" or type(path) ~= "string" or #path > 120 then
		return false, "bad scope or path"
	end
	if scope ~= BASE and not defaults.Weapons[scope] then
		return false, "no such scope: " .. scope
	end
	local was = pristine(scope, keysOf(path))
	if not tunable(was) then
		return false, string.format("%s has no tunable %s", scope, path)
	end
	if type(value) ~= type(was) then
		return false, string.format("%s is a %s", path, type(was))
	end
	if type(value) == "number" and (value ~= value or math.abs(value) > LIMIT) then
		return false, "number out of range"
	end
	return true, nil
end

-- A sensible amount to nudge a number by: a tenth of its size's power of ten
-- (0.42 -> 0.01, 9 -> 0.1, 40 -> 1, 190 -> 10); 0.05 for zero.
function Tuning.step(value: number): number
	local size = math.abs(value)
	if size < 1e-9 then
		return 0.05
	end
	return 10 ^ (math.floor(math.log10(size) + 1e-9) - 1)
end

-- `value` without the noise that adding steps leaves (0.30000000000000004).
function Tuning.round(value: number): number
	return math.round(value * 1e6) / 1e6
end

-- Writing -------------------------------------------------------------------------
-- puts one value in place (no rebuild); nil = back to what was loaded
local function place(scope: string, path: string, value: any)
	local keys = keysOf(path)
	local set = overrides[scope]
	if scope == BASE then
		local was = read(defaults, keys)
		if value == nil or value == was then
			write(Config, keys, was, false)
			value = nil
		else
			write(Config, keys, value, false)
		end
	else
		local was = read(defaults.Weapons[scope], keys)
		if value == nil or value == was then
			-- a path the weapon never had goes back to nil: it inherits again
			write(Config.Weapons[scope], keys, was, was ~= nil)
			value = nil
		else
			write(Config.Weapons[scope], keys, value, true)
		end
	end
	if value == nil then
		if set then
			set[path] = nil
			if next(set) == nil then
				overrides[scope] = nil
			end
		end
	else
		if not set then
			set = {}
			overrides[scope] = set
		end
		set[path] = value
	end
end

-- brings what is derived from Config in line and tells whoever listens
local function settle()
	Config.rebuild()
	for _, name in { "SwingMath", "Weapons" } do
		local module = script.Parent:FindFirstChild(name)
		if module and module:IsA("ModuleScript") then
			local ok, m = pcall(require, module)
			if ok and type(m) == "table" and type((m :: any).refresh) == "function" then
				(m :: any).refresh()
			end
		end
	end
	for _, fn in table.clone(listeners) do
		task.spawn(fn)
	end
end

-- Sets one value here (this machine's Config only: the server's, or a
-- client's when following). (true) or (false, why not).
function Tuning.set(scope: any, path: any, value: any): (boolean, string?)
	local ok, why = Tuning.check(scope, path, value)
	if not ok then
		return false, why
	end
	place(scope, path, value)
	settle()
	return true, nil
end

function Tuning.reset(scope: any, path: any): (boolean, string?)
	if type(scope) ~= "string" or type(path) ~= "string" or not Tuning.isSet(scope, path) then
		return false, "not changed"
	end
	place(scope, path, nil)
	settle()
	return true, nil
end

-- Makes the changes in force exactly `wanted` ({ [scope] = { [path] = value } });
-- entries that do not pass Tuning.check are left out. Returns how many are
-- in force afterwards.
function Tuning.apply(wanted: any): number
	local changed = false
	for scope, set in deepCopy(overrides) :: Overrides do
		for path in set do
			local keep = type(wanted) == "table" and type(wanted[scope]) == "table" and wanted[scope][path] ~= nil
			if not keep then
				place(scope, path, nil)
				changed = true
			end
		end
	end
	if type(wanted) == "table" then
		for scope, set in wanted do
			if type(set) ~= "table" then
				continue
			end
			for path, value in set do
				if Tuning.check(scope, path, value) and (overrides[scope] == nil or overrides[scope][path] ~= value) then
					place(scope, path, value)
					changed = true
				end
			end
		end
	end
	if changed then
		settle()
	end
	return Tuning.count()
end

function Tuning.resetAll(): number
	return Tuning.apply(nil)
end

-- Calls fn after every change; returns a function that stops it.
function Tuning.onChange(fn: () -> ()): () -> ()
	table.insert(listeners, fn)
	return function()
		local i = table.find(listeners, fn)
		if i then
			table.remove(listeners, i)
		end
	end
end

-- Export --------------------------------------------------------------------------
local function show(value: any): string
	if type(value) == "number" then
		return string.format("%.6g", value)
	end
	return tostring(value)
end

local function luaPath(root: string, path: string): string
	local out = root
	for _, key in keysOf(path) do
		out ..= if type(key) == "number" then "[" .. key .. "]" else "." .. key
	end
	return out
end

-- The changes in force as lines of Luau, each with the value it replaces,
-- to carry over into Config.luau by hand. "" when nothing is changed.
function Tuning.export(): string
	local lines = {}
	for _, scope in Tuning.scopes() do
		local set = overrides[scope]
		if not set then
			continue
		end
		local paths = {}
		for path in set do
			table.insert(paths, path)
		end
		table.sort(paths)
		for _, path in paths do
			local root = if scope == BASE then "Config" else "Config.Weapons." .. scope
			local was, own = pristine(scope, keysOf(path))
			table.insert(lines, string.format("%s = %s -- was %s%s", luaPath(root, path), show(set[path]), show(was), if own then "" else " (Config's own)"))
		end
	end
	return table.concat(lines, "\n")
end

-- Replication ---------------------------------------------------------------------
function Tuning.encode(): string?
	if next(overrides) == nil then
		return nil
	end
	return HttpService:JSONEncode(overrides)
end

function Tuning.decode(text: any): Overrides?
	if type(text) ~= "string" or text == "" then
		return nil
	end
	local ok, data = pcall(HttpService.JSONDecode, HttpService, text)
	return if ok and type(data) == "table" then data else nil
end

local following = false

-- Client: keeps this machine's Config on the server's changes, from now on.
-- Safe to call more than once.
function Tuning.follow()
	if following or RunService:IsServer() then
		return
	end
	following = true
	local holder = script.Parent :: Instance
	local function take()
		Tuning.apply(Tuning.decode(holder:GetAttribute(Tuning.Attribute)))
	end
	holder:GetAttributeChangedSignal(Tuning.Attribute):Connect(take)
	take()
end

local serving = false

-- Server: creates the Tune remote in `folder` (DebugRemotes) and applies the
-- requests of players `isAllowed` passes, publishing the result to all
-- clients. Safe to call more than once.
function Tuning.serve(folder: Instance, isAllowed: (Player) -> boolean)
	if serving or not RunService:IsServer() then
		return
	end
	serving = true
	local holder = script.Parent :: Instance
	local remote = folder:FindFirstChild("Tune")
	if not remote or not remote:IsA("RemoteEvent") then
		if remote then
			remote:Destroy()
		end
		remote = Instance.new("RemoteEvent")
		remote.Name = "Tune"
		remote.Parent = folder
	end
	local tune = remote :: RemoteEvent
	tune.OnServerEvent:Connect(function(player, command, scope, path, value)
		if not isAllowed(player) then
			return
		end
		local ok: boolean, why: string? = false, "unknown command"
		if command == "Set" then
			ok, why = Tuning.set(scope, path, value)
		elseif command == "Reset" then
			ok, why = Tuning.reset(scope, path)
		elseif command == "ResetAll" then
			Tuning.resetAll()
			ok = true
		end
		if ok then
			holder:SetAttribute(Tuning.Attribute, Tuning.encode())
		else
			tune:FireClient(player, "Refused", why or "refused")
		end
	end)
end

return Tuning

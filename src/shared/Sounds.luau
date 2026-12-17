--!strict
-- Every sound the combat audio plays, in one place (ReplicatedStorage.Blades.Sounds).
-- BladesEffects builds its voices from Sounds.Cues and decides which cues an
-- event layers together; to change how something sounds, swap ids here.
--
-- Every id is a Pro Sound Effects library sound, published free on the
-- Creator Store by the ProSoundEffects account (Roblox's licensed library).
-- Each entry's comment is the asset's title there.
--
-- Per cue:
--   ids     the variants; a play picks one at random, never the one before
--   volume  AudioPlayer.Volume. Variants are levelled against each other at
--           run time (Sounds.envelope), so this sets the cue as a whole
--   pitch   random PlaybackSpeed range per play
--   range   studs from full volume to silence (InverseTapered roll-off)
--   voices  players per variant (how many of one variant may overlap)
--   trim    true: start at the sample's first transient, skipping the
--           silence some samples open with, so an impact lands on its frame
--   lead    seconds kept before that transient (default 0.01). A whoosh
--           swells from nothing, so it keeps more than an impact does
--   gore    true: only built when BladesEffects' GORE switch is on
--   scatter true: each play starts at a random transient inside the sample
--           (long armour-rattle and creak takes give many short variations)
--   clip    seconds of the sample a play lasts (faded out at the end); for
--           slicing long takes (with scatter) or dropping a long tail
-- Leave a cue's ids empty to keep it silent.
--
-- What plays for which armour is in Sounds.Material, below the cues.

export type Cue = {
	ids: { number },
	volume: number,
	pitch: NumberRange,
	range: NumberRange,
	voices: number,
	trim: boolean?,
	lead: number?,
	gore: boolean?,
	scatter: boolean?,
	clip: number?,
}

local Sounds = {}

Sounds.Cues = {
	-- Swings: one whoosh per attack, timed so its loudest moment meets the
	-- middle of the release. Airy, full-range passes: each is one smooth rise
	-- and fall with air up to 12 kHz and more, and no low thump under it ----------

	-- Right / Left / Under strikes
	WhooshStrike = {
		ids = {
			9120705428, -- Whooshes Wipes Airy Slices 5
			9120705420, -- Whooshes Wipes Airy Slices 4
			9120705959, -- Whooshes Wipes Airy Slices 4 (second take)
			9120704978, -- Whooshes Fast Wipes Quick Airy Slices 3
			9120705702, -- Whooshes Wipes Airy Slices 1
		},
		volume = 1.6,
		pitch = NumberRange.new(0.95, 1.05),
		range = NumberRange.new(6, 80),
		voices = 2,
		trim = true,
		lead = 0.06,
	},
	-- Overhead: bigger and lower, a longer rush with body under the air. The
	-- weight is in the recording, so it is barely pitched down. These takes
	-- open with up to a second of silence (trim) and trail off long (clip)
	WhooshHeavy = {
		ids = {
			9126231187, -- Whoosh Bys Fast Passing Swooshes Airy Rush Hiss 1
			9126231410, -- Whoosh Bys Fast Passing Swooshes Airy Rush Hiss 1 (second take)
			9126231485, -- Whoosh Bys Fast Passing Swooshes Airy Rush Hiss 2
			9126231696, -- Whoosh Bys Fast Passing Swooshes Airy Rush Hiss 2 (second take)
			9126231508, -- Whoosh Bys Fast Passing Swooshes Airy Rush Hiss 1 (third take)
		},
		volume = 0.95,
		pitch = NumberRange.new(0.92, 1.02),
		range = NumberRange.new(6, 90),
		voices = 2,
		trim = true,
		lead = 0.1,
		clip = 0.95,
	},
	-- Stab: the strike's sister takes, shorter, thinner and brighter
	WhooshStab = {
		ids = {
			9120704715, -- Whooshes Fast Wipes Quick Airy Slices 4
			9120704525, -- Whooshes Fast Wipes Quick Airy Slices 2
			9120705181, -- Whooshes Fast Wipes Quick Airy Slices 5
			9120704519, -- Whooshes Fast Wipes Quick Airy Slices 1
			9120704522, -- Whooshes Fast Wipes Quick Airy Slices 3 (second take)
			9120704709, -- Whooshes Fast Wipes Quick Airy Slices 2 (second take)
		},
		volume = 1.5,
		pitch = NumberRange.new(0.98, 1.08),
		range = NumberRange.new(6, 70),
		voices = 2,
		trim = true,
		lead = 0.05,
	},

	-- Hits on a body ---------------------------------------------------------------

	-- the weight of a cut: every strike hit, under the armour layer if any
	FleshChop = {
		ids = {
			9116483131, -- Meat Chop Big Meaty Impacts 6
			9116481644, -- Meat Chop Big Meaty Impacts
			9116481214, -- Meat Chop Big Meaty Impacts 2
			9116484665, -- Meat Chop Big Meaty Impacts 9
			9116481543, -- Meat Chop Big Meaty Impacts 3
			9116484222, -- Meat Chop Big Meaty Impacts 5
		},
		volume = 1.0,
		pitch = NumberRange.new(0.92, 1.06),
		range = NumberRange.new(8, 140),
		voices = 2,
		trim = true,
	},
	-- the edge: a wet slice layered on strike hits on flesh
	FleshSlash = {
		ids = {
			9114485429, -- Flesh Slash 5
			9114485291, -- Flesh Slash 11
			9114484099, -- Flesh Slash 2
		},
		volume = 0.9,
		pitch = NumberRange.new(0.95, 1.08),
		range = NumberRange.new(8, 110),
		voices = 2,
		trim = true,
	},
	-- a thrust going in: stab hits (with a little FleshChop for weight)
	FleshStab = {
		ids = {
			9116197790, -- Knife Stab 3
			9116197517, -- Knife Stab 2
			9114487004, -- Flesh Stab 5
			9114487369, -- Flesh Stab 11
			9114487427, -- Flesh Stab 12
		},
		volume = 1.6,
		pitch = NumberRange.new(0.88, 1.0),
		range = NumberRange.new(8, 130),
		voices = 2,
		trim = true,
	},
	-- blade on plate armour (target's Armor attribute = "Plate"): a dry, hard
	-- clank in the middle of the range, under a parry's bright ring. Each take
	-- is one clean hit that dies away within about 0.15 s and does not hold a
	-- note, so it reads as steel worn on a body, not a gong; clip drops the
	-- last of its tail
	ArmorPlate = {
		ids = {
			9116541944, -- Metal Clanks 2
			9116542304, -- Metal Clanks 6
			9116542403, -- Metal Clanks 7
			9116542556, -- Metal Clanks 8
			9116542599, -- Metal Clanks 9
			9116542897, -- Metal Clanks 11
			9119028721, -- Sever Metal Hit 2
		},
		volume = 0.8,
		pitch = NumberRange.new(0.92, 1.04),
		range = NumberRange.new(10, 170),
		voices = 2,
		trim = true,
		clip = 0.5,
	},
	-- the wearer behind the plate: the low thump of metal driven into a body,
	-- under every ArmorPlate clank (plate's weight, in place of the meat chop)
	PlateThud = {
		ids = {
			9113500268, -- Body Hit Metal Impact 10
			9113500330, -- Body Hit Metal Impact 11
			9113500001, -- Body Hit Metal Impact 5
			9113500166, -- Body Hit Metal Impact 8
			9113500221, -- Body Hit Metal Impact 9
			9113500009, -- Body Hit Metal Impact 4
		},
		volume = 1.8,
		pitch = NumberRange.new(0.9, 1.02),
		range = NumberRange.new(8, 140),
		voices = 2,
		trim = true,
	},
	-- blade on leather armour (Armor = "Leather"): a dull, padded thud
	ArmorLeather = {
		ids = {
			9113513537, -- Body Hits Leather Baseball Glove 3
			9113513576, -- Body Hits Leather Baseball Glove 4
			9113513536, -- Body Hits Leather Baseball Glove 2
			9113513701, -- Body Hits Leather Baseball Glove 5
		},
		volume = 1.2,
		pitch = NumberRange.new(0.85, 0.98),
		range = NumberRange.new(8, 130),
		voices = 2,
		trim = true,
	},

	-- Blade on blade -------------------------------------------------------------------

	-- the strike of a parry (a chamber plays it lower and harder)
	ParryClash = {
		ids = {
			9119747120, -- Sword Impact 102
			9119742980, -- Sword Draw Clang Unsheathing Two Sabers 8
			9119743888, -- Sword Draw Clang Unsheathing Two Sabers 20
			9119743250, -- Sword Draw Clang Unsheathing Two Sabers 11
			9119743392, -- Sword Draw Clang Unsheathing Two Sabers 12
			9119744718, -- Sword Draw Clang Unsheathing Two Sabers 30
		},
		volume = 1.3,
		pitch = NumberRange.new(0.94, 1.08),
		range = NumberRange.new(10, 180),
		voices = 2,
		trim = true,
	},
	-- the ring-out under a parry, quiet
	ParryRing = {
		ids = {
			9119076918, -- Shing Ringy 4
			9119076917, -- Shing Ringy 3
		},
		volume = 0.3,
		pitch = NumberRange.new(1.0, 1.12),
		range = NumberRange.new(10, 150),
		voices = 2,
		trim = true,
	},
	-- a chamber: both blades meet head on and grind along each other
	ChamberScrape = {
		ids = {
			9119076600, -- Shing Ringy 2
			9119076916, -- Shing Ringy 5
		},
		volume = 0.55,
		pitch = NumberRange.new(0.9, 1.0),
		range = NumberRange.new(10, 170),
		voices = 2,
		trim = true,
	},
	-- out of stamina, guard broken (layered on the parry that caused it)
	Disarm = {
		ids = {
			9119746751, -- Sword Hit 4
			9119746598, -- Sword Hit 1
		},
		volume = 0.5,
		pitch = NumberRange.new(0.8, 0.88),
		range = NumberRange.new(10, 150),
		voices = 1,
		trim = true,
	},
	-- a feint: the attack pulled back. Quiet and short-range, mostly for the
	-- duellists themselves
	FeintCloth = {
		ids = {
			9113822732, -- Cloth Movement 1
			9113823112, -- Cloth Movement 6
		},
		volume = 0.8,
		pitch = NumberRange.new(0.95, 1.1),
		range = NumberRange.new(4, 40),
		voices = 1,
		trim = true,
	},
	FeintShing = {
		ids = {
			9116196826, -- Knife Shing 101
			9116197039, -- Knife Shing 4
		},
		volume = 0.3,
		pitch = NumberRange.new(0.75, 0.85),
		range = NumberRange.new(4, 40),
		voices = 1,
		trim = true,
	},

	-- Deaths -----------------------------------------------------------------------------

	-- blood on a killing blow (layered on FleshChop played low and loud)
	KillSpurt = {
		ids = {
			9113464462, -- Blood Spurt 1
		},
		volume = 0.9,
		pitch = NumberRange.new(0.92, 1.05),
		range = NumberRange.new(8, 120),
		voices = 2,
		trim = true,
	},
	-- the body landing, a moment after a (non-dummy) kill
	BodyFall = {
		ids = {
			9113480917, -- Body Fall Thud 1
			9113480915, -- Body Fall Thud 2
		},
		volume = 0.9,
		pitch = NumberRange.new(0.9, 1.0),
		range = NumberRange.new(6, 100),
		voices = 1,
		trim = true,
	},
	-- ...with plate armour clattering on top when the body wore Plate
	ArmorFall = {
		ids = {
			9113157625, -- Armor Metal Clanks To Ground 2
			9113157481, -- Armor Metal Clanks To Ground 1
		},
		volume = 0.45,
		pitch = NumberRange.new(0.95, 1.05),
		range = NumberRange.new(8, 120),
		voices = 1,
		trim = true,
	},

	-- The wearer's body and armour ----------------------------------------------------

	-- a footfall (base of every armoured step; bots' plain step)
	Footstep = {
		ids = {
			9114523161, -- Foot Stomp 1
			9114523345, -- Foot Stomp 3
			9114523358, -- Foot Stomp 4
			9114523629, -- Foot Stomp 7
		},
		volume = 1.4,
		pitch = NumberRange.new(0.95, 1.05),
		range = NumberRange.new(4, 55),
		voices = 2,
		trim = true,
	},
	-- plate moving: steps, jumps, landings, a hit taken, the windup
	PlateRattle = {
		ids = {
			9113154271, -- Armor Clink 7
			9113759325, -- Chain Mail 5
			9113759193, -- Chain Mail 2
			9113759326, -- Chain Mail 6
		},
		volume = 0.6,
		pitch = NumberRange.new(0.95, 1.1),
		range = NumberRange.new(4, 60),
		voices = 3,
		scatter = true,
		clip = 0.4,
	},
	-- leather moving: soft creaks
	LeatherCreak = {
		ids = {
			9116257572, -- Leather Strap 1
			9116257799, -- Leather Strap 2
			9116254990, -- Leather Chair 8
		},
		volume = 1.6,
		pitch = NumberRange.new(0.95, 1.1),
		range = NumberRange.new(4, 45),
		voices = 2,
		scatter = true,
		clip = 0.35,
	},
	-- cloth: an unarmoured body taking a hit
	ClothRustle = {
		ids = {
			9113482967, -- Body Grabs 8
			9113482848, -- Body Grabs 4
			9113823418, -- Cloth Movement 13
		},
		volume = 0.5,
		pitch = NumberRange.new(0.95, 1.1),
		range = NumberRange.new(4, 45),
		voices = 2,
		scatter = true,
		clip = 0.35,
	},

	-- Gore ------------------------------------------------------------------------------

	-- a limb coming off (with FleshSlash) at the limb
	Sever = {
		ids = {
			9113542363, -- Bone Cracks 10
			9113542208, -- Bone Cracks 8
		},
		volume = 1.0,
		pitch = NumberRange.new(0.85, 1.0),
		range = NumberRange.new(8, 140),
		voices = 2,
		trim = true,
		gore = true,
	},
	-- a severed limb hitting the ground: a small body fall
	LimbThud = {
		ids = {
			9113480917, -- Body Fall Thud 1
			9113480915, -- Body Fall Thud 2
		},
		volume = 0.6,
		pitch = NumberRange.new(1.15, 1.3),
		range = NumberRange.new(6, 90),
		voices = 2,
		trim = true,
		gore = true,
	},
} :: { [string]: Cue }

-- Armour --------------------------------------------------------------------------
-- What each armour set sounds like, keyed by the character attribute Armor
-- ("Leather" / "Hunter" / "Plate"; absent, "" or a set not listed here =
-- None). Each event is a list of layers played together: a cue from
-- Sounds.Cues, with an optional volume and pitch multiplier. Read at the
-- moment of the event, so a set changed at run time is heard at once. A new
-- set is one entry here; one that only looks different shares an entry
-- (Hunter is Leather's).
--   Hit     a blade landing on the wearer, per attack kind (Strike / Stab)
--   React   the wearer's body taking that hit, just after it
--   Step    each footstep (players also keep Roblox's default footstep sound)
--   Jump    leaving the ground; Land  touching down
--   Fall    the wearer's body landing after a kill
--   Windup  the wearer starting an attack (kept quiet)

export type Layer = { cue: string, volume: number?, pitch: number? }
export type MaterialSounds = {
	Hit: { [string]: { Layer } },
	React: { Layer },
	Step: { Layer },
	Jump: { Layer },
	Land: { Layer },
	Fall: { Layer },
	Windup: { Layer },
}

Sounds.Material = {
	None = {
		Hit = {
			Strike = { { cue = "FleshChop" }, { cue = "FleshSlash" } },
			Stab = { { cue = "FleshStab" }, { cue = "FleshChop", volume = 0.45 } },
		},
		React = { { cue = "ClothRustle" } },
		Step = {}, -- Roblox's default footstep sound is the plain step
		Jump = {},
		Land = {},
		Fall = { { cue = "BodyFall" } },
		Windup = {},
	},
	Leather = {
		Hit = {
			-- a dull padded thud, the cut muffled under it
			Strike = { { cue = "ArmorLeather" }, { cue = "FleshChop", volume = 0.55 }, { cue = "FleshSlash", volume = 0.35 } },
			Stab = { { cue = "ArmorLeather", volume = 0.8 }, { cue = "FleshStab", volume = 0.7 }, { cue = "FleshChop", volume = 0.3 } },
		},
		React = { { cue = "LeatherCreak" } },
		Step = { { cue = "LeatherCreak", volume = 0.35 } },
		Jump = { { cue = "LeatherCreak", volume = 0.6 } },
		Land = { { cue = "LeatherCreak", volume = 0.8 }, { cue = "Footstep", volume = 0.6, pitch = 0.9 } },
		Fall = { { cue = "BodyFall" }, { cue = "LeatherCreak", volume = 0.8 } },
		Windup = {},
	},
	Plate = {
		Hit = {
			-- steel on steel plate, the body thumping behind it; a thrust finds
			-- the gaps, so a thinner clank and some flesh
			Strike = { { cue = "ArmorPlate" }, { cue = "PlateThud" } },
			Stab = { { cue = "ArmorPlate", volume = 0.75, pitch = 1.08 }, { cue = "FleshStab", volume = 0.6 }, { cue = "PlateThud", volume = 0.5 } },
		},
		React = { { cue = "PlateRattle" } },
		Step = { { cue = "Footstep", volume = 1.2, pitch = 0.82 }, { cue = "PlateRattle", volume = 0.6 } },
		Jump = { { cue = "PlateRattle", volume = 0.8 } },
		Land = { { cue = "Footstep", volume = 1.4, pitch = 0.75 }, { cue = "PlateRattle", volume = 1.0 } },
		Fall = { { cue = "BodyFall" }, { cue = "ArmorFall" } },
		Windup = { { cue = "PlateRattle", volume = 0.3 } },
	},
} :: { [string]: MaterialSounds }
-- Hunter is leather of another cut: it sounds exactly like Leather.
Sounds.Material.Hunter = Sounds.Material.Leather

-- Layered on top of the target's Hit layers when the blow kills (any armour).
Sounds.Kill = {
	{ cue = "FleshChop", volume = 0.9, pitch = 0.8 },
	{ cue = "KillSpurt" },
} :: { Layer }

-- Footsteps of combatants that are not players (bots, dummies), which get no
-- Roblox default footstep sound; the Step layers of their armour go on top.
Sounds.BotStep = {
	{ cue = "Footstep", volume = 0.6, pitch = 1.05 },
} :: { Layer }

-- Weapons ---------------------------------------------------------------------------
-- How each weapon colours the shared cues, keyed by weapon name (the
-- character attribute Weapon; absent or not listed = neutral, the
-- longsword's sound). A heavier weapon swings a lower, slightly louder
-- whoosh and lands a deeper, harder hit; an axe's strike adds a low chop. A
-- lighter one (the messer, a short one-handed cleaver) swings a higher,
-- quieter whoosh, bites with a higher hit and rings higher off a parry. A
-- parry rings with both blades: the clash's pitch is the mean of the two
-- weapons' Parry pitch. volume / pitch multiply each play's own.
--   Whoosh  the swing
--   Hit     the blade landing (every Hit and Kill layer)
--   Chop    extra layers on a strike hit (not a stab)
--   Parry   the clash and ring of a parry or chamber
export type Tint = { volume: number, pitch: number }
export type WeaponSounds = { Whoosh: Tint, Hit: Tint, Parry: Tint, Chop: { Layer } }

Sounds.Weapon = {
	Longsword = {},
	Greatsword = {
		Whoosh = { volume = 1.12, pitch = 0.9 },
		Hit = { volume = 1.08, pitch = 0.93 },
		Parry = { volume = 1.08, pitch = 0.92 },
	},
	Battleaxe = {
		Whoosh = { volume = 1.15, pitch = 0.82 },
		Hit = { volume = 1.12, pitch = 0.88 },
		Chop = { { cue = "FleshChop", volume = 0.5, pitch = 0.78 } },
		Parry = { volume = 1.0, pitch = 0.85 },
	},
	Messer = {
		Whoosh = { volume = 0.88, pitch = 1.12 },
		Hit = { volume = 0.94, pitch = 1.07 },
		Parry = { volume = 0.92, pitch = 1.1 },
	},
} :: { [string]: any }

local NEUTRAL = { volume = 1, pitch = 1 }

-- What a weapon's sounds are, every field filled (neutral where not listed).
function Sounds.weaponOf(name: any): WeaponSounds
	local def = if typeof(name) == "string" then Sounds.Weapon[name] else nil
	def = def or {}
	local function tint(t: any): Tint
		if type(t) ~= "table" then
			return NEUTRAL
		end
		return { volume = t.volume or 1, pitch = t.pitch or 1 }
	end
	return { Whoosh = tint(def.Whoosh), Hit = tint(def.Hit), Parry = tint(def.Parry), Chop = def.Chop or {} }
end

-- The armour set a character wears, as a Sounds.Material key: its Armor
-- attribute when that set is listed, else "None".
function Sounds.materialOf(character: Instance?): string
	local armor = if character then character:GetAttribute("Armor") else nil
	if typeof(armor) == "string" and armor ~= "None" and Sounds.Material[armor] then
		return armor
	end
	return "None"
end

-- Pure helpers (no Instances; unit-tested in tests/Sounds.luau) ------------------

-- A random variant index in 1..n that is never `last` (when n > 1).
-- `roll` returns a float in [0, 1); defaults to math.random.
function Sounds.pick(n: number, last: number?, roll: (() -> number)?): number
	local r = (roll or math.random)()
	if n <= 1 then
		return 1
	end
	if last and last >= 1 and last <= n then
		local i = 1 + math.floor(r * (n - 1)) -- one of the other n - 1
		i = math.min(i, n - 1)
		return if i >= last then i + 1 else i
	end
	return math.min(1 + math.floor(r * n), n)
end

export type Envelope = {
	onset: number, -- seconds to the first transient (window over 20 % of peak)
	peakAt: number, -- seconds to the loudest window
	loudness: number, -- RMS of the loudest 100 ms (0..1)
	hits: { number }, -- seconds to each separate transient (over 35 % of peak
	-- after falling under 15 %), for scatter cues
}

-- Measures a waveform (AudioPlayer:GetWaveformAsync samples, -1..1, spread
-- evenly over `length` seconds) in 10 ms windows. nil if it is silent.
function Sounds.envelope(wave: { number }, length: number): Envelope?
	local count = #wave
	if count == 0 or length <= 0 then
		return nil
	end
	local per = length / count
	local width = math.max(1, math.floor(0.01 / per + 0.5))
	local peaks: { number } = {}
	local powers: { number } = {}
	local i = 1
	while i <= count do
		local pk, sum, c = 0, 0, 0
		for j = i, math.min(i + width - 1, count) do
			local v = math.abs(wave[j])
			if v > pk then
				pk = v
			end
			sum += v * v
			c += 1
		end
		table.insert(peaks, pk)
		table.insert(powers, sum / c)
		i += width
	end
	local step = width * per
	local peak, peakIndex = 0, 1
	for k, v in peaks do
		if v > peak then
			peak, peakIndex = v, k
		end
	end
	if peak < 1e-4 then
		return nil
	end
	local onsetIndex = peakIndex
	for k, v in peaks do
		if v > 0.2 * peak then
			onsetIndex = k
			break
		end
	end
	local span = math.max(1, math.floor(0.1 / step + 0.5))
	local best = 0
	for k = 1, #powers do
		local sum, c = 0, 0
		for j = k, math.min(k + span - 1, #powers) do
			sum += powers[j]
			c += 1
		end
		best = math.max(best, sum / c)
	end
	local hits: { number } = {}
	local armed = true
	for k, v in peaks do
		if armed and v > 0.35 * peak then
			table.insert(hits, (k - 1) * step)
			armed = false
		elseif not armed and v < 0.15 * peak then
			armed = true
		end
	end
	return {
		onset = (onsetIndex - 1) * step,
		peakAt = (peakIndex - 1) * step,
		loudness = math.sqrt(best),
		hits = hits,
	}
end

-- Gain that brings a variant of `loudness` to the cue's reference loudness,
-- held within [0.6, 1.7] so one odd measurement cannot blow a variant up.
function Sounds.levelGain(loudness: number, reference: number): number
	if loudness <= 0 or reference <= 0 then
		return 1
	end
	return math.clamp(reference / loudness, 0.6, 1.7)
end

-- Median of a list of numbers (nil when empty).
function Sounds.median(values: { number }): number?
	local n = #values
	if n == 0 then
		return nil
	end
	local sorted = table.clone(values)
	table.sort(sorted)
	if n % 2 == 1 then
		return sorted[(n + 1) // 2]
	end
	return (sorted[n // 2] + sorted[n // 2 + 1]) * 0.5
end

return Sounds

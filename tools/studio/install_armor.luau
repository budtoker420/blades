-- Run in Edit mode after importing assets/armor/plate.glb, leather.glb and
-- hunter.glb (File > Import 3D, into Workspace, any position or scale).
-- Rebuilds ReplicatedStorage.Blades.Armor.<Set>.<Limb> from the imported
-- MeshParts: each limb is a Model whose pivot is the limb's centre, so
-- BladesArmor can pivot it onto the limb and weld. Safe to run again. A set
-- with no imported parts in Workspace keeps what is already installed, so one
-- set can be re-imported on its own; set ONLY below to rebuild just some sets
-- while the others' imports are still in Workspace. The imported models in
-- Workspace are left alone; delete them once this reports success.
-- PIECES is generated from assets/armor/manifest.json (tools/blender/build_armor.py):
-- after a build, run `python tools/blender/gen_install.py` from the repo root to
-- rewrite it, then re-import the rebuilt .glb files and run this again.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ONLY = nil -- e.g. { Hunter = true }: rebuild just these sets

local PIECES = {
	{ set = "Plate", name = "Plate_Head_Brass", limb = "Head", material = "Metal", color = {176, 138, 62}, offset = {0.0, 0.059, -0.0066}, size = {1.578, 0.7235, 1.5267} },
	{ set = "Plate", name = "Plate_Head_Etched", limb = "Head", material = "Metal", color = {92, 96, 104}, offset = {0.0009, 0.0569, -0.0528}, size = {1.5797, 0.9205, 1.7254} },
	{ set = "Plate", name = "Plate_Head_Steel", limb = "Head", material = "Metal", color = {176, 181, 189}, offset = {0.0, 0.1327, -0.1831}, size = {1.56, 1.5654, 2.0778} },
	{ set = "Plate", name = "Plate_Head_Void", limb = "Head", material = "SmoothPlastic", color = {8, 8, 10}, offset = {0.0, 0.274, -0.6358}, size = {1.3487, 0.4718, 0.637} },
	{ set = "Plate", name = "Plate_LeftArm_Brass", limb = "Left Arm", material = "Metal", color = {176, 138, 62}, offset = {-0.0697, 0.191, -0.0}, size = {1.4706, 2.09, 1.4567} },
	{ set = "Plate", name = "Plate_LeftArm_Etched", limb = "Left Arm", material = "Metal", color = {92, 96, 104}, offset = {-0.0, 0.2082, -0.0}, size = {1.4192, 2.0199, 1.4288} },
	{ set = "Plate", name = "Plate_LeftArm_Mail", limb = "Left Arm", material = "Metal", color = {104, 108, 114}, offset = {0.0, 0.195, -0.0}, size = {1.0717, 1.63, 1.0717} },
	{ set = "Plate", name = "Plate_LeftArm_Steel", limb = "Left Arm", material = "Metal", color = {176, 181, 189}, offset = {-0.0375, 0.213, -0.0}, size = {1.475, 2.5059, 1.6385} },
	{ set = "Plate", name = "Plate_LeftLeg_Brass", limb = "Left Leg", material = "Metal", color = {176, 138, 62}, offset = {-0.0993, -0.1142, -0.3148}, size = {1.3214, 1.2336, 0.7297} },
	{ set = "Plate", name = "Plate_LeftLeg_Etched", limb = "Left Leg", material = "Metal", color = {92, 96, 104}, offset = {0.0, -0.0156, -0.1933}, size = {1.237, 1.7539, 1.6274} },
	{ set = "Plate", name = "Plate_LeftLeg_Mail", limb = "Left Leg", material = "Metal", color = {104, 108, 114}, offset = {0.0, 0.36, -0.0}, size = {1.072, 1.32, 1.072} },
	{ set = "Plate", name = "Plate_LeftLeg_Steel", limb = "Left Leg", material = "Metal", color = {176, 181, 189}, offset = {-0.0451, -0.0773, -0.19}, size = {1.3698, 1.9176, 1.68} },
	{ set = "Plate", name = "Plate_RightArm_Brass", limb = "Right Arm", material = "Metal", color = {176, 138, 62}, offset = {0.0697, 0.191, -0.0}, size = {1.4706, 2.09, 1.4567} },
	{ set = "Plate", name = "Plate_RightArm_Etched", limb = "Right Arm", material = "Metal", color = {92, 96, 104}, offset = {0.0, 0.2082, -0.0}, size = {1.4192, 2.0199, 1.4288} },
	{ set = "Plate", name = "Plate_RightArm_Mail", limb = "Right Arm", material = "Metal", color = {104, 108, 114}, offset = {0.0, 0.195, -0.0}, size = {1.0717, 1.63, 1.0717} },
	{ set = "Plate", name = "Plate_RightArm_Steel", limb = "Right Arm", material = "Metal", color = {176, 181, 189}, offset = {0.0375, 0.213, -0.0}, size = {1.475, 2.5059, 1.6385} },
	{ set = "Plate", name = "Plate_RightLeg_Brass", limb = "Right Leg", material = "Metal", color = {176, 138, 62}, offset = {0.0993, -0.1142, -0.3148}, size = {1.3214, 1.2336, 0.7297} },
	{ set = "Plate", name = "Plate_RightLeg_Etched", limb = "Right Leg", material = "Metal", color = {92, 96, 104}, offset = {0.0, -0.0156, -0.1933}, size = {1.237, 1.7539, 1.6274} },
	{ set = "Plate", name = "Plate_RightLeg_Mail", limb = "Right Leg", material = "Metal", color = {104, 108, 114}, offset = {0.0, 0.36, -0.0}, size = {1.072, 1.32, 1.072} },
	{ set = "Plate", name = "Plate_RightLeg_Steel", limb = "Right Leg", material = "Metal", color = {176, 181, 189}, offset = {0.0451, -0.0773, -0.19}, size = {1.3698, 1.9176, 1.68} },
	{ set = "Plate", name = "Plate_Torso_Brass", limb = "Torso", material = "Metal", color = {176, 138, 62}, offset = {0.0, -0.1857, -0.0146}, size = {2.4062, 2.4147, 1.5215} },
	{ set = "Plate", name = "Plate_Torso_Etched", limb = "Torso", material = "Metal", color = {92, 96, 104}, offset = {0.0, -0.1982, -0.0461}, size = {2.1578, 2.4627, 1.6067} },
	{ set = "Plate", name = "Plate_Torso_Mail", limb = "Torso", material = "Metal", color = {104, 108, 114}, offset = {0.0, -0.2054, -0.0}, size = {2.126, 2.4708, 1.42} },
	{ set = "Plate", name = "Plate_Torso_Steel", limb = "Torso", material = "Metal", color = {176, 181, 189}, offset = {0.0, -0.1632, -0.0651}, size = {2.382, 2.5664, 1.6102} },
	{ set = "Plate", name = "Plate_Torso_Strap", limb = "Torso", material = "Leather", color = {70, 44, 26}, offset = {0.0, -0.6562, -0.0084}, size = {2.2866, 0.1106, 1.3237} },
	{ set = "Leather", name = "Leather_Head_Leather", limb = "Head", material = "Leather", color = {30, 27, 28}, offset = {0.0, 0.2582, 0.0094}, size = {1.478, 1.0836, 1.5211} },
	{ set = "Leather", name = "Leather_Head_Red", limb = "Head", material = "Fabric", color = {128, 22, 24}, offset = {0.0, 0.243, 0.008}, size = {1.509, 1.0492, 1.5549} },
	{ set = "Leather", name = "Leather_Head_Steel", limb = "Head", material = "Metal", color = {176, 181, 189}, offset = {0.0, 0.0811, -0.0}, size = {1.4979, 0.4946, 1.5577} },
	{ set = "Leather", name = "Leather_Head_Strap", limb = "Head", material = "Leather", color = {70, 44, 26}, offset = {0.0008, 0.301, -0.0}, size = {1.4531, 0.1101, 1.5384} },
	{ set = "Leather", name = "Leather_LeftArm_Brass", limb = "Left Arm", material = "Metal", color = {176, 138, 62}, offset = {-0.0, 0.1496, -0.0}, size = {1.1497, 0.0601, 1.1497} },
	{ set = "Leather", name = "Leather_LeftArm_Leather", limb = "Left Arm", material = "Leather", color = {30, 27, 28}, offset = {-0.0576, 0.1325, -0.0}, size = {1.4153, 2.345, 1.418} },
	{ set = "Leather", name = "Leather_LeftArm_Mail", limb = "Left Arm", material = "Metal", color = {104, 108, 114}, offset = {-0.5817, -0.68, -0.0}, size = {0.0349, 0.3806, 0.52} },
	{ set = "Leather", name = "Leather_LeftArm_Red", limb = "Left Arm", material = "Fabric", color = {128, 22, 24}, offset = {-0.1034, 0.1447, -0.0}, size = {1.3167, 2.0937, 1.4516} },
	{ set = "Leather", name = "Leather_LeftArm_Steel", limb = "Left Arm", material = "Metal", color = {176, 181, 189}, offset = {0.0, 0.2545, -0.0}, size = {1.3378, 1.9232, 1.4309} },
	{ set = "Leather", name = "Leather_LeftArm_Strap", limb = "Left Arm", material = "Leather", color = {70, 44, 26}, offset = {0.1307, -0.8003, -0.0}, size = {0.9255, 0.0602, 1.1869} },
	{ set = "Leather", name = "Leather_LeftLeg_Fur", limb = "Left Leg", material = "Fabric", color = {52, 48, 46}, offset = {-0.003, -0.325, 0.0047}, size = {1.3811, 0.23, 1.3859} },
	{ set = "Leather", name = "Leather_LeftLeg_Leather", limb = "Left Leg", material = "Leather", color = {30, 27, 28}, offset = {0.0, -0.665, -0.14}, size = {1.2, 0.73, 1.48} },
	{ set = "Leather", name = "Leather_LeftLeg_Patch", limb = "Left Leg", material = "Fabric", color = {98, 98, 104}, offset = {0.0, 0.2965, -0.0001}, size = {1.1916, 0.8945, 1.1924} },
	{ set = "Leather", name = "Leather_LeftLeg_Red", limb = "Left Leg", material = "Fabric", color = {128, 22, 24}, offset = {0.0, 0.325, -0.0}, size = {1.18, 1.41, 1.18} },
	{ set = "Leather", name = "Leather_LeftLeg_Steel", limb = "Left Leg", material = "Metal", color = {176, 181, 189}, offset = {-0.1322, -0.6699, -0.27}, size = {0.9928, 0.3513, 0.6799} },
	{ set = "Leather", name = "Leather_LeftLeg_Strap", limb = "Left Leg", material = "Leather", color = {70, 44, 26}, offset = {-0.0, -0.6702, -0.0196}, size = {1.2284, 0.3013, 1.2675} },
	{ set = "Leather", name = "Leather_RightArm_Brass", limb = "Right Arm", material = "Metal", color = {176, 138, 62}, offset = {0.0, 0.1496, -0.0}, size = {1.1497, 0.0601, 1.1497} },
	{ set = "Leather", name = "Leather_RightArm_Leather", limb = "Right Arm", material = "Leather", color = {30, 27, 28}, offset = {0.0576, 0.1325, -0.0}, size = {1.4153, 2.345, 1.418} },
	{ set = "Leather", name = "Leather_RightArm_Mail", limb = "Right Arm", material = "Metal", color = {104, 108, 114}, offset = {0.5817, -0.68, -0.0}, size = {0.0349, 0.3806, 0.52} },
	{ set = "Leather", name = "Leather_RightArm_Red", limb = "Right Arm", material = "Fabric", color = {128, 22, 24}, offset = {0.1034, 0.1447, -0.0}, size = {1.3167, 2.0937, 1.4516} },
	{ set = "Leather", name = "Leather_RightArm_Steel", limb = "Right Arm", material = "Metal", color = {176, 181, 189}, offset = {0.0, 0.2545, -0.0}, size = {1.3378, 1.9232, 1.4309} },
	{ set = "Leather", name = "Leather_RightArm_Strap", limb = "Right Arm", material = "Leather", color = {70, 44, 26}, offset = {-0.1307, -0.8003, -0.0}, size = {0.9255, 0.0602, 1.1869} },
	{ set = "Leather", name = "Leather_RightLeg_Fur", limb = "Right Leg", material = "Fabric", color = {52, 48, 46}, offset = {0.003, -0.325, 0.0047}, size = {1.3811, 0.23, 1.3859} },
	{ set = "Leather", name = "Leather_RightLeg_Leather", limb = "Right Leg", material = "Leather", color = {30, 27, 28}, offset = {0.0, -0.665, -0.14}, size = {1.2, 0.73, 1.48} },
	{ set = "Leather", name = "Leather_RightLeg_Patch", limb = "Right Leg", material = "Fabric", color = {98, 98, 104}, offset = {0.0, 0.2965, -0.0001}, size = {1.1916, 0.8945, 1.1924} },
	{ set = "Leather", name = "Leather_RightLeg_Red", limb = "Right Leg", material = "Fabric", color = {128, 22, 24}, offset = {-0.0, 0.325, -0.0}, size = {1.18, 1.41, 1.18} },
	{ set = "Leather", name = "Leather_RightLeg_Steel", limb = "Right Leg", material = "Metal", color = {176, 181, 189}, offset = {0.1322, -0.6699, -0.27}, size = {0.9928, 0.3513, 0.6799} },
	{ set = "Leather", name = "Leather_RightLeg_Strap", limb = "Right Leg", material = "Leather", color = {70, 44, 26}, offset = {0.0, -0.6702, -0.0196}, size = {1.2284, 0.3013, 1.2675} },
	{ set = "Leather", name = "Leather_Torso_Brass", limb = "Torso", material = "Metal", color = {176, 138, 62}, offset = {0.0, -0.7198, -0.0904}, size = {2.12, 1.2996, 1.4408} },
	{ set = "Leather", name = "Leather_Torso_Leather", limb = "Torso", material = "Leather", color = {30, 27, 28}, offset = {0.0, -0.1616, -0.0296}, size = {2.13, 2.5231, 1.4791} },
	{ set = "Leather", name = "Leather_Torso_Mail", limb = "Torso", material = "Metal", color = {104, 108, 114}, offset = {0.0, -0.69, -0.0}, size = {2.066, 1.3004, 1.156} },
	{ set = "Leather", name = "Leather_Torso_Red", limb = "Torso", material = "Fabric", color = {128, 22, 24}, offset = {0.0, -0.1554, -0.0379}, size = {2.1631, 2.5415, 1.5333} },
	{ set = "Leather", name = "Leather_Torso_Steel", limb = "Torso", material = "Metal", color = {176, 181, 189}, offset = {0.0, -0.1596, -0.0471}, size = {2.1648, 2.1704, 1.5245} },
	{ set = "Leather", name = "Leather_Torso_Strap", limb = "Torso", material = "Leather", color = {70, 44, 26}, offset = {0.0, -0.63, -0.0}, size = {2.12, 0.26, 1.27} },
	{ set = "Hunter", name = "Hunter_Head_Cowl", limb = "Head", material = "Fabric", color = {62, 96, 138}, offset = {0.0007, -0.29, 0.0007}, size = {1.4767, 0.58, 1.5385} },
	{ set = "Hunter", name = "Hunter_Head_CowlShade", limb = "Head", material = "Fabric", color = {40, 66, 100}, offset = {0.0007, -0.1652, 0.0003}, size = {1.4523, 0.3373, 1.5141} },
	{ set = "Hunter", name = "Hunter_LeftArm_Cowl", limb = "Left Arm", material = "Fabric", color = {62, 96, 138}, offset = {-0.08, 0.7169, -0.0}, size = {1.22, 0.7679, 1.3402} },
	{ set = "Hunter", name = "Hunter_LeftArm_CowlShade", limb = "Left Arm", material = "Fabric", color = {40, 66, 100}, offset = {-0.0285, 0.7185, -0.0}, size = {1.0573, 0.7841, 1.3683} },
	{ set = "Hunter", name = "Hunter_LeftArm_Leather", limb = "Left Arm", material = "Leather", color = {30, 27, 28}, offset = {-0.0, -0.6137, -0.0}, size = {1.22, 0.6426, 1.22} },
	{ set = "Hunter", name = "Hunter_LeftArm_Steel", limb = "Left Arm", material = "Metal", color = {176, 181, 189}, offset = {0.0, -0.6162, -0.0}, size = {1.2578, 0.6274, 1.2578} },
	{ set = "Hunter", name = "Hunter_LeftLeg_Boot", limb = "Left Leg", material = "Leather", color = {128, 104, 70}, offset = {0.0, -0.6225, -0.115}, size = {1.3, 0.815, 1.53} },
	{ set = "Hunter", name = "Hunter_LeftLeg_Buckskin", limb = "Left Leg", material = "Leather", color = {164, 120, 72}, offset = {-0.5962, -0.7, -0.0}, size = {0.0425, 0.3386, 0.2459} },
	{ set = "Hunter", name = "Hunter_LeftLeg_Hose", limb = "Left Leg", material = "Fabric", color = {100, 72, 48}, offset = {-0.0, 0.365, -0.0}, size = {1.11, 1.33, 1.11} },
	{ set = "Hunter", name = "Hunter_LeftLeg_HoseBand", limb = "Left Leg", material = "Fabric", color = {158, 130, 92}, offset = {-0.0, 0.39, -0.0}, size = {1.138, 1.105, 1.138} },
	{ set = "Hunter", name = "Hunter_LeftLeg_Strap", limb = "Left Leg", material = "Leather", color = {70, 44, 26}, offset = {0.0, -0.6865, -0.0}, size = {1.2818, 0.5763, 1.2818} },
	{ set = "Hunter", name = "Hunter_RightArm_Cowl", limb = "Right Arm", material = "Fabric", color = {62, 96, 138}, offset = {0.08, 0.7169, -0.0}, size = {1.22, 0.7679, 1.3402} },
	{ set = "Hunter", name = "Hunter_RightArm_CowlShade", limb = "Right Arm", material = "Fabric", color = {40, 66, 100}, offset = {0.0285, 0.7185, -0.0}, size = {1.0573, 0.7841, 1.3683} },
	{ set = "Hunter", name = "Hunter_RightArm_Leather", limb = "Right Arm", material = "Leather", color = {30, 27, 28}, offset = {0.0, -0.6137, -0.0}, size = {1.22, 0.6426, 1.22} },
	{ set = "Hunter", name = "Hunter_RightArm_Steel", limb = "Right Arm", material = "Metal", color = {176, 181, 189}, offset = {0.0, -0.6162, -0.0}, size = {1.2578, 0.6274, 1.2578} },
	{ set = "Hunter", name = "Hunter_RightLeg_Boot", limb = "Right Leg", material = "Leather", color = {128, 104, 70}, offset = {0.0, -0.6225, -0.115}, size = {1.3, 0.815, 1.53} },
	{ set = "Hunter", name = "Hunter_RightLeg_Buckskin", limb = "Right Leg", material = "Leather", color = {164, 120, 72}, offset = {0.5962, -0.7, -0.0}, size = {0.0425, 0.3386, 0.2459} },
	{ set = "Hunter", name = "Hunter_RightLeg_Hose", limb = "Right Leg", material = "Fabric", color = {100, 72, 48}, offset = {0.0, 0.365, -0.0}, size = {1.11, 1.33, 1.11} },
	{ set = "Hunter", name = "Hunter_RightLeg_HoseBand", limb = "Right Leg", material = "Fabric", color = {158, 130, 92}, offset = {0.0, 0.39, -0.0}, size = {1.138, 1.105, 1.138} },
	{ set = "Hunter", name = "Hunter_RightLeg_Strap", limb = "Right Leg", material = "Leather", color = {70, 44, 26}, offset = {0.0, -0.6865, -0.0}, size = {1.2818, 0.5763, 1.2818} },
	{ set = "Hunter", name = "Hunter_Torso_Buckskin", limb = "Torso", material = "Leather", color = {164, 120, 72}, offset = {0.3856, -0.3832, -0.8786}, size = {1.0289, 2.1136, 0.3829} },
	{ set = "Hunter", name = "Hunter_Torso_Cowl", limb = "Torso", material = "Fabric", color = {62, 96, 138}, offset = {0.0093, 0.7446, -0.0}, size = {2.0317, 1.0908, 1.66} },
	{ set = "Hunter", name = "Hunter_Torso_CowlShade", limb = "Torso", material = "Fabric", color = {40, 66, 100}, offset = {-0.0012, 0.7468, -0.0}, size = {2.0495, 1.0936, 1.6824} },
	{ set = "Hunter", name = "Hunter_Torso_Hide", limb = "Torso", material = "Leather", color = {38, 28, 22}, offset = {0.0, 0.0167, -0.0375}, size = {2.24, 1.5734, 1.405} },
	{ set = "Hunter", name = "Hunter_Torso_Pelt", limb = "Torso", material = "Fabric", color = {46, 43, 42}, offset = {0.0061, -0.2146, -0.0064}, size = {2.4189, 2.6092, 1.5349} },
	{ set = "Hunter", name = "Hunter_Torso_PeltLight", limb = "Torso", material = "Fabric", color = {126, 120, 112}, offset = {0.0004, -0.5514, -0.0033}, size = {2.422, 1.7395, 1.5344} },
	{ set = "Hunter", name = "Hunter_Torso_Steel", limb = "Torso", material = "Metal", color = {176, 181, 189}, offset = {0.1531, -0.3557, -0.1922}, size = {0.9637, 1.6785, 1.8356} },
	{ set = "Hunter", name = "Hunter_Torso_Strap", limb = "Torso", material = "Leather", color = {70, 44, 26}, offset = {0.0, -0.1565, -0.195}, size = {2.22, 2.0871, 1.8101} },
}

local LIMB = {
	Head = Vector3.new(0, 1.5, 0),
	Torso = Vector3.new(0, 0, 0),
	["Right Arm"] = Vector3.new(1.5, 0, 0),
	["Left Arm"] = Vector3.new(-1.5, 0, 0),
	["Right Leg"] = Vector3.new(0.5, -2, 0),
	["Left Leg"] = Vector3.new(-0.5, -2, 0),
}

-- imported MeshParts by name; the importer may add a suffix such as _mesh
local found = {}
for _, d in workspace:GetDescendants() do
	if d:IsA("MeshPart") then
		for _, piece in PIECES do
			if d.Name == piece.name or string.sub(d.Name, 1, #piece.name + 1) == piece.name .. "_" then
				found[piece.name] = d
			end
		end
	end
end

local report, missing = {}, {}
local root = ReplicatedStorage.Blades:FindFirstChild("Armor")
if not root then
	root = Instance.new("Folder")
	root.Name = "Armor"
	root.Parent = ReplicatedStorage.Blades
end

local sets = {}
for _, piece in PIECES do
	if not ONLY or ONLY[piece.set] then
		sets[piece.set] = sets[piece.set] or {}
		table.insert(sets[piece.set], piece)
	end
end

for setName, pieces in sets do
	-- the import's own frame, from the Torso and Right Arm steel/leather shells
	local anchorPiece, anchor
	for _, piece in pieces do
		if found[piece.name] and piece.limb == "Torso" and not anchor then
			anchorPiece, anchor = piece, found[piece.name]
		end
	end
	if not anchor then
		table.insert(missing, setName .. " (no imported parts found" .. (if root:FindFirstChild(setName) then "; installed set kept)" else ")"))
		continue
	end
	local want = Vector3.new(table.unpack(anchorPiece.size))
	local scale = want.Magnitude / anchor.Size.Magnitude
	local folder = Instance.new("Folder")
	folder.Name = setName
	-- the importer may bake a half turn about the vertical axis into the
	-- meshes (seen with GLB: x and z negated); try both and keep the one
	-- that puts the pieces where the manifest says, then turn each part back
	local function fit(sign)
		-- torso centre in imported space, then the worst piece position error
		local frame = anchor.CFrame * CFrame.new(-Vector3.new(table.unpack(anchorPiece.offset)) * sign / scale)
		local err = 0
		for _, piece in pieces do
			local src = found[piece.name]
			if src then
				local home = LIMB[piece.limb] + Vector3.new(table.unpack(piece.offset))
				err = math.max(err, (frame:ToObjectSpace(src.CFrame).Position * scale * sign - home).Magnitude)
			end
		end
		return err, frame
	end
	local straight, frameStraight = fit(Vector3.one)
	local turned, frameTurned = fit(Vector3.new(-1, 1, -1))
	local flip = turned < straight
	local frame = if flip then frameTurned else frameStraight
	local turn = if flip then CFrame.Angles(0, math.pi, 0) else CFrame.identity
	local limbs, worst, count = {}, 0, 0
	for _, piece in pieces do
		local src = found[piece.name]
		if not src then
			table.insert(missing, piece.name)
			continue
		end
		local size = Vector3.new(table.unpack(piece.size))
		local home = LIMB[piece.limb] + Vector3.new(table.unpack(piece.offset))
		-- where the import put it, in studs relative to the torso centre
		local rel = frame:ToObjectSpace(src.CFrame)
		local drift = (rel.Position * scale * (if flip then Vector3.new(-1, 1, -1) else Vector3.one) - home).Magnitude
		local sizeErr = (src.Size * scale - size).Magnitude
		local _, angle = rel:ToAxisAngle()
		worst = math.max(worst, drift, sizeErr, math.abs(angle))
		local part = src:Clone()
		for _, child in part:GetChildren() do
			if not child:IsA("SurfaceAppearance") then
				child:Destroy()
			end
		end
		part.Name = piece.name
		part.Size = size
		part.CFrame = CFrame.new(home) * turn
		part.Color = Color3.fromRGB(table.unpack(piece.color))
		part.Material = Enum.Material[piece.material]
		part.Anchored = true
		part.CanCollide = false
		part.CanTouch = false
		part.CanQuery = false
		part.Massless = true
		part.CastShadow = true
		local limb = limbs[piece.limb]
		if not limb then
			limb = Instance.new("Model")
			limb.Name = piece.limb
			limb.WorldPivot = CFrame.new(LIMB[piece.limb])
			limb.Parent = folder
			limbs[piece.limb] = limb
		end
		part.Parent = limb
		count += 1
	end
	for name, limb in limbs do
		limb.WorldPivot = CFrame.new(LIMB[name])
	end
	local old = root:FindFirstChild(setName)
	if old then
		old:Destroy()
	end
	folder.Parent = root
	table.insert(report, string.format("%s: %d/%d parts, import scale x%.3f, half turn %s, worst mismatch %.3f (want < 0.05)", setName, count, #pieces, scale, tostring(flip), worst))
end
game:GetService("ChangeHistoryService"):SetWaypoint("Install armour sets")
if #missing > 0 then
	table.insert(report, "MISSING: " .. table.concat(missing, ", "))
end
return table.concat(report, "\n")

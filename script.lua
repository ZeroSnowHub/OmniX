-- d:\OmniX_Project\OmniX_Hub.lua
-- Language: Luau | Target: OmniX (OmniX - Copy.rbxl) | Runtime: DeltaX Mobile, PC Executors & Roblox Studio Client
-- UI Library: WindUI v1.6.65/v1.6.66 (https://footagesus.github.io/treehub-web/docs/windui)

if not game:IsLoaded() then
	game.Loaded:Wait()
end

--------------------------------------------------------------------------------
-- Module 1: Combat (Fast Attack, Multi-Hit Burst, Kill Aura, Auto Skill)
--------------------------------------------------------------------------------
local Combat = (function()
--[[
	OmniX Client Instrumentation & QA Module: Combat
	Covers:
	  1. Fast Attack (M1 Punch / Sword S1 / Gun / Auto-detect basic attacks + client debounce/cooldown state)
	  2. Multi-Hit / Multi-Damage Burst & Multi-Target AoE Dispatch (server vs client authority annotated)
	  3. Kill Aura (Workspace.Enemys + optional Players acquisition, Alive/SafeZone/Team/Party/CanDamaged filters,
	     TargetLock, M1_Magnet, optional face & hover CFrame)
	  4. Auto Skill / Combo Runner (Z/X/C/V/F Alien, Sword Special, Grimoire skills via Balanceamento & Remotes)

	Self-contained table, zero global leaks, Roblox Studio & DeltaX Mobile/PC compatible.
]]

local Combat = {}

--------------------------------------------------------------------------------
-- Services (cloneref-safe for executor compatibility)
--------------------------------------------------------------------------------
local safeCloneRef = (typeof(cloneref) == "function" and cloneref) or function(inst)
	return inst
end

local Players = safeCloneRef(game:GetService("Players"))
local ReplicatedStorage = safeCloneRef(game:GetService("ReplicatedStorage"))
local RunService = safeCloneRef(game:GetService("RunService"))
local Workspace = safeCloneRef(game:GetService("Workspace"))

--------------------------------------------------------------------------------
-- Default Configuration
--------------------------------------------------------------------------------
local DEFAULT_CONFIG = {
	FastAttack = {
		Enabled = false,
		Mode = "Auto", -- "Auto" | "Punch" | "Sword" | "Gun" | "All"
		Interval = 0.08, -- seconds between swings
		PunchArgMode = "auto", -- "auto" | "step" | "none" | "target" | "target_step"
		MaxComboStep = 4, -- cycles 1..MaxComboStep
		BypassClientDebounce = true, -- resets client CanAttack/Attacking/CanUseHability before dispatch
		ClientNoCooldowns = false, -- toggles LocalPlayer attribute "NoCooldowns" (UI gate in Attacks_UI/Extras)
		ClearCooldownService = false, -- clears ReplicatedStorage.Modules.CooldownService.Data table
		FireBindables = false, -- optionally fires PlayerScripts.BindableEvents.Combat_System VFX bindables
	},

	MultiHit = {
		Enabled = false,
		HitsPerAttack = 3, -- number of remote dispatches per swing burst
		AoEMaxTargets = 3, -- max distinct targets swept per burst
		BurstDelay = 0, -- seconds between burst packets (0 = same-frame fan-out)
		IncludeSkills = false, -- also fan MultiHit across AutoSkill invocations
		UseAimTargetPos = true, -- passes target position for Aim-capable skills
		PassTargetOnBasic = false, -- passes (targetModel, step) to Punch/Sword_Attack when target exists
	},

	KillAura = {
		Enabled = false,
		Range = 45, -- studs
		Interval = 0.12, -- acquisition & positioning tick interval
		MaxTargets = 5,
		TargetEnemies = true,
		TargetDummy = true,
		TargetBosses = true,
		TargetPlayers = false,
		RespectSafeZones = true,
		RespectTeamsAndParty = true,
		RespectCanDamaged = true,
		UseGameMagnetFilter = false, -- optionally validates candidates via M1_Magnet.AlvoValido
		AutoLockTarget = false, -- syncs ReplicatedStorage.Modules.TargetLock / attribute
		UseMagnetDash = false, -- invokes M1_Magnet.BaseServidor if available
		MagnetStopDistance = 4,
		FaceTarget = false, -- planar lookAt toward primary target
		HoverTarget = false, -- positions HumanoidRootPart relative to primary target
		HoverOffset = Vector3.new(0, 0, 4), -- offset in target local space when HoverTarget = true
		Priority = "Closest", -- "Closest" | "LowestHealth" | "BossFirst"
		TriggerFastAttack = true, -- dispatches basic attacks against acquired targets
		TriggerAutoSkill = false, -- dispatches AutoSkill against acquired targets
	},

	AutoSkill = {
		Enabled = false,
		Interval = 0.25,
		UseAlienSkills = true,
		UseSwordSpecial = true,
		UseGrimoireSkills = true,
		Slots = {
			Z = true, -- Attack1 / Grimoire skill 1
			X = true, -- Attack2
			C = true, -- Attack3
			V = true, -- Attack4
			F = true, -- Attack5 / Sword Special_Attack
		},
		HoldChargeAlpha = 1.0, -- normalized charge [0..1] passed to Holding skills
		ChannelDuration = 0.15, -- delay between Channel Start and Stop invoke
		IgnoreClientCooldown = false, -- skips client cooldown tracking
		RequireTarget = true, -- only casts when a valid target exists within Range
		Range = 65,
	},

	InFlightLimit = 24, -- max concurrent yielded InvokeServer coroutines (prevents ping stall)
	ChannelSafeFallbackTimeout = 2.0,
}

local SLOT_ORDER = { "Z", "X", "C", "V", "F" }
local SLOT_TO_ATTACK_INDEX = {
	Z = "Attack1",
	X = "Attack2",
	C = "Attack3",
	V = "Attack4",
	F = "Attack5",
}

--------------------------------------------------------------------------------
-- Internal Module State
--------------------------------------------------------------------------------
local state = {
	Initialized = false,
	Running = false,
	Config = {},
	ComboStep = 1,
	InFlight = 0,
	TotalDispatched = 0,
	TotalSkillCasts = 0,
	LastAttackTime = 0,
	LastAuraTime = 0,
	LastSkillTime = 0,
	SkillCooldowns = {}, -- [remoteFullName] = readyClock
	SavedNoCooldowns = nil,
	HadSavedNoCooldowns = false,
	CachedModules = {},
	CachedTargets = {},
	PrimaryTarget = nil,
	Connections = {},
	Threads = {},
	Destroyed = false,
}

--------------------------------------------------------------------------------
-- Table, Thread & Utility Helpers
--------------------------------------------------------------------------------
local function deepCopy(orig)
	if type(orig) ~= "table" then
		return orig
	end
	local copy = {}
	for k, v in pairs(orig) do
		copy[k] = deepCopy(v)
	end
	return copy
end

local function mergePatch(dst, patch)
	for k, v in pairs(patch) do
		if type(v) == "table" and type(dst[k]) == "table" then
			mergePatch(dst[k], v)
		else
			dst[k] = deepCopy(v)
		end
	end
end

local function trackThread(fn)
	local threadRef = task.spawn(function()
		local me = coroutine.running()
		fn()
		state.Threads[me] = nil
	end)
	if coroutine.status(threadRef) ~= "dead" then
		state.Threads[threadRef] = true
	end
	return threadRef
end

local function trackDelay(delaySec, fn)
	local threadRef = task.delay(delaySec, function()
		local me = coroutine.running()
		state.Threads[me] = nil
		fn()
	end)
	if coroutine.status(threadRef) ~= "dead" then
		state.Threads[threadRef] = true
	end
	return threadRef
end

local function getLocalPlayer()
	return Players.LocalPlayer
end

local function getCharacterParts(player)
	local targetPlayer = player or getLocalPlayer()
	if not targetPlayer then
		return nil, nil, nil
	end
	local char = targetPlayer.Character
	if not char or not char.Parent then
		return nil, nil, nil
	end
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart
	if not root or not root:IsA("BasePart") then
		return char, hum, nil
	end
	return char, hum, root
end

local function findChildCaseInsensitive(parent, name)
	if not parent or type(name) ~= "string" or name == "" then
		return nil
	end
	local direct = parent:FindFirstChild(name)
	if direct then
		return direct
	end
	local lowerTarget = string.lower(name)
	for _, child in ipairs(parent:GetChildren()) do
		if string.lower(child.Name) == lowerTarget then
			return child
		end
	end
	return nil
end

local function safeRequireModule(cacheKey, locator)
	if state.CachedModules[cacheKey] ~= nil then
		if state.CachedModules[cacheKey] == false then
			return nil
		end
		return state.CachedModules[cacheKey]
	end
	local okInst, inst = pcall(locator)
	if not okInst or not inst or not inst:IsA("ModuleScript") then
		state.CachedModules[cacheKey] = false
		return nil
	end
	local okReq, mod = pcall(require, inst)
	if okReq and mod ~= nil then
		state.CachedModules[cacheKey] = mod
		return mod
	end
	state.CachedModules[cacheKey] = false
	return nil
end

local function resolveRemoteFromPath(root, ...)
	local current = root
	for i = 1, select("#", ...) do
		local segment = select(i, ...)
		current = findChildCaseInsensitive(current, segment)
		if not current then
			return nil
		end
	end
	if current and (current:IsA("RemoteEvent") or current:IsA("RemoteFunction")) then
		return current
	end
	return nil
end

--------------------------------------------------------------------------------
-- Game Module & Attribute Resolvers
--------------------------------------------------------------------------------
local function getModulesFolder()
	return ReplicatedStorage:FindFirstChild("Modules")
end

local function getCooldownService()
	return safeRequireModule("CooldownService", function()
		local modules = getModulesFolder()
		return modules and modules:FindFirstChild("CooldownService") or nil
	end)
end

local function getStatusEffect()
	return safeRequireModule("StatusEffect", function()
		local modules = getModulesFolder()
		return modules and modules:FindFirstChild("StatusEffect") or nil
	end)
end

local function getBalanceamento()
	return safeRequireModule("Balanceamento", function()
		local modules = getModulesFolder()
		return modules and modules:FindFirstChild("Balanceamento") or nil
	end)
end

local function getAttackLoadout()
	return safeRequireModule("AttackLoadout", function()
		local modules = getModulesFolder()
		local omni = modules and modules:FindFirstChild("Omnitrix")
		local lab = omni and omni:FindFirstChild("AlienLab")
		return lab and lab:FindFirstChild("AttackLoadout") or nil
	end)
end

local function getAuroraModules()
	local aurora = safeRequireModule("AuroraV4_5", function()
		local modules = getModulesFolder()
		return modules and (modules:FindFirstChild("AuroraV4.5") or modules:FindFirstChild("AuroraV4_5")) or nil
	end)
	local safeZones = safeRequireModule("SafeZones", function()
		local modules = getModulesFolder()
		local parent = modules and (modules:FindFirstChild("AuroraV4.5") or modules:FindFirstChild("AuroraV4_5"))
		return parent and parent:FindFirstChild("SafeZones") or nil
	end)
	local safeUsers = safeRequireModule("SafeUsers", function()
		local modules = getModulesFolder()
		local parent = modules and (modules:FindFirstChild("AuroraV4.5") or modules:FindFirstChild("AuroraV4_5"))
		return parent and parent:FindFirstChild("SafeUsers") or nil
	end)
	return aurora, safeZones, safeUsers
end

local function getM1Magnet()
	return safeRequireModule("M1_Magnet", function()
		local modules = getModulesFolder()
		return modules and modules:FindFirstChild("M1_Magnet") or nil
	end)
end

local function getTargetLock()
	return safeRequireModule("TargetLock", function()
		local modules = getModulesFolder()
		return modules and modules:FindFirstChild("TargetLock") or nil
	end)
end

local function getClassUtilites()
	return safeRequireModule("ClassUtilites", function()
		local modules = getModulesFolder()
		local misc = modules and modules:FindFirstChild("Misc")
		return (misc and misc:FindFirstChild("ClassUtilites")) or (modules and modules:FindFirstChild("ClassUtilites"))
	end)
end

local function readStringValueOrAttr(root, name)
	if not root then
		return nil
	end
	local attr = root:GetAttribute(name)
	if type(attr) == "string" and attr ~= "" then
		return attr
	end
	local obj = root:FindFirstChild(name)
	if obj and obj:IsA("StringValue") and obj.Value ~= "" then
		return obj.Value
	end
	return nil
end

--- Resolves equipped combat style, active Alien (including Osmosian absorption), Sword, and Grimoire.
function Combat.GetEquippedCombatInfo()
	local lp = getLocalPlayer()
	local info = {
		CombatType = "Punch",
		CombatStyle = "Default",
		ActualAlien = "Human",
		AbsorbedAlien = nil,
		ActualSword = "None",
		ActualGrimoire = "None",
		SwordEquipped = false,
		GrimoireEquipped = false,
	}
	if not lp then
		return info
	end

	-- Query Get_Actual_Combat_Type_Bindable safely
	local ps = lp:FindFirstChildOfClass("PlayerScripts")
	local bindables = ps and ps:FindFirstChild("BindableEvents")
	local combatBindables = bindables and bindables:FindFirstChild("Combat_System")
	local getTypeBindable = (bindables and bindables:FindFirstChild("Get_Actual_Combat_Type_Bindable"))
		or (combatBindables and combatBindables:FindFirstChild("Get_Actual_Combat_Type_Bindable"))
	if not getTypeBindable then
		local rsBindables = ReplicatedStorage:FindFirstChild("Bindables")
		getTypeBindable = rsBindables and rsBindables:FindFirstChild("Get_Actual_Combat_Type_Bindable")
	end
	if getTypeBindable and getTypeBindable:IsA("BindableFunction") then
		local ok, res = pcall(getTypeBindable.Invoke, getTypeBindable)
		if ok and type(res) == "string" and res ~= "" then
			info.CombatType = res
		end
	end

	local statusEffect = getStatusEffect()
	if statusEffect and type(statusEffect.Conferir) == "table" then
		local conferir = statusEffect.Conferir
		if type(conferir.Actual_Sword) == "function" then
			local ok, s = pcall(conferir.Actual_Sword, lp)
			if ok and type(s) == "string" and s ~= "" then
				info.ActualSword = s
			end
		end
		if type(conferir.Actual_Grimoire) == "function" then
			local ok, g = pcall(conferir.Actual_Grimoire, lp)
			if ok and type(g) == "string" and g ~= "" then
				info.ActualGrimoire = g
			end
		end
		if type(conferir.Actual_Combat_Style) == "function" then
			local ok, c = pcall(conferir.Actual_Combat_Style, lp)
			if ok and type(c) == "string" and c ~= "" then
				info.CombatStyle = c
			end
		end
	end

	local attrs = lp:FindFirstChild("atributos")
	if attrs then
		local general = attrs:FindFirstChild("General")
		if general then
			info.ActualSword = readStringValueOrAttr(general, "Actual_Sword") or info.ActualSword
			info.ActualGrimoire = readStringValueOrAttr(general, "Actual_Grimoire") or info.ActualGrimoire
			info.CombatStyle = readStringValueOrAttr(general, "Actual_Combat_Style") or info.CombatStyle
		end
		local temp = attrs:FindFirstChild("Temporary")
		local omniTemp = temp and temp:FindFirstChild("Ominitrix_Properties_Temporary")
		if omniTemp then
			info.ActualAlien = readStringValueOrAttr(omniTemp, "ActualAlien") or info.ActualAlien
			local stageVal = omniTemp:FindFirstChild("Stage")
			if stageVal and stageVal:IsA("ValueBase") and string.lower(info.ActualAlien) == "xrl8" then
				info.CombatType = "Alien"
			end
		end
	end

	local char = lp.Character
	if char then
		if char:GetAttribute("SwordEquipped") == true or char:FindFirstChild("Sword") then
			info.SwordEquipped = true
		end
		if char:GetAttribute("GrimoireEquipped") == true or char:FindFirstChild("Grimoire") then
			info.GrimoireEquipped = true
		end
		for _, child in ipairs(char:GetChildren()) do
			if child:IsA("Tool") then
				local lowerName = string.lower(child.Name)
				if string.find(lowerName, "sword") or child.Name == info.ActualSword then
					info.SwordEquipped = true
				elseif string.find(lowerName, "grimoire") or child.Name == info.ActualGrimoire then
					info.GrimoireEquipped = true
				end
			end
		end
	end
	if lp:GetAttribute("SwordEquipped") == true then
		info.SwordEquipped = true
	end
	if lp:GetAttribute("GrimoireEquipped") == true then
		info.GrimoireEquipped = true
	end

	local classUtils = getClassUtilites()
	if classUtils and type(classUtils.Osmosian) == "table" and type(classUtils.Osmosian.GetAbsorbedAlien) == "function" then
		local ok, absorbed = pcall(classUtils.Osmosian.GetAbsorbedAlien, lp)
		if ok and type(absorbed) == "string" and absorbed ~= "" and absorbed ~= "None" and absorbed ~= "Human" then
			info.AbsorbedAlien = absorbed
		end
	end

	return info
end

--------------------------------------------------------------------------------
-- Client Debounce / Cooldown & Equip Helpers
--------------------------------------------------------------------------------
local function applyNoCooldownsAttribute(enable)
	local lp = getLocalPlayer()
	if not lp then
		return
	end
	if enable then
		if not state.HadSavedNoCooldowns then
			state.SavedNoCooldowns = lp:GetAttribute("NoCooldowns")
			state.HadSavedNoCooldowns = true
		end
		pcall(lp.SetAttribute, lp, "NoCooldowns", true)
	elseif state.HadSavedNoCooldowns then
		pcall(lp.SetAttribute, lp, "NoCooldowns", state.SavedNoCooldowns)
		state.HadSavedNoCooldowns = false
		state.SavedNoCooldowns = nil
	end
end

--- Resets client-side combat lock attributes (Attacks_UI / StatusEffect client state).
-- Server authority note: Server scripts independently enforce true cooldowns, stun locks, and stamina costs.
function Combat.ResetClientCombatLocks()
	local lp = getLocalPlayer()
	if not lp then
		return
	end
	pcall(lp.SetAttribute, lp, "CanAttack", true)
	pcall(lp.SetAttribute, lp, "Attacking", false)
	pcall(lp.SetAttribute, lp, "CanUseHability", true)
	local char = lp.Character
	if char then
		pcall(char.SetAttribute, char, "CanAttack", true)
		pcall(char.SetAttribute, char, "Attacking", false)
		pcall(char.SetAttribute, char, "CanUseHability", true)
	end
	if state.Config.FastAttack and state.Config.FastAttack.ClearCooldownService then
		local cdService = getCooldownService()
		if cdService and type(cdService.Data) == "table" then
			table.clear(cdService.Data)
		end
	end
end

--- Toggles equipped state for Sword or Grimoire via verified Character/ClassUtils remotes.
function Combat.EnsureWeaponEquipped(kind, equipped)
	local remotes = ReplicatedStorage:FindFirstChild("Remotes")
	if not remotes then
		return false
	end
	local lower = string.lower(tostring(kind or ""))
	if lower == "sword" then
		local change = resolveRemoteFromPath(remotes, "Character", "ChangeSwordEquipState")
		if change and change:IsA("RemoteEvent") then
			pcall(change.FireServer, change, equipped ~= false)
			return true
		end
		local classRem = resolveRemoteFromPath(
			remotes,
			"ClassUtils",
			"Swordsman",
			(equipped == false and "UnequipSword") or "EquipSword"
		)
		if classRem and classRem:IsA("RemoteEvent") then
			pcall(classRem.FireServer, classRem)
			return true
		end
	elseif lower == "grimoire" then
		local change = resolveRemoteFromPath(remotes, "Character", "ChangeGrimoireEquipState")
		if change and change:IsA("RemoteEvent") then
			pcall(change.FireServer, change, equipped ~= false)
			return true
		end
		local classRem = resolveRemoteFromPath(
			remotes,
			"ClassUtils",
			"GrimoireUser",
			(equipped == false and "UnequipGrimoire") or "EquipGrimoire"
		)
		if classRem and classRem:IsA("RemoteEvent") then
			pcall(classRem.FireServer, classRem)
			return true
		end
	end
	return false
end

--------------------------------------------------------------------------------
-- Target Validation, SafeZones, Teams & Spatial Filtering
--------------------------------------------------------------------------------
local function resolveEnemyModel(entry)
	if entry:IsA("Model") then
		return entry
	end
	if entry:IsA("Folder") then
		local char = entry:FindFirstChild("Character")
		if char and char:IsA("Model") then
			return char
		end
		return entry:FindFirstChildOfClass("Model")
	end
	return nil
end

local function isPositionInBox(pos, cf, size)
	local rel = cf:PointToObjectSpace(pos)
	local half = size * 0.5
	return math.abs(rel.X) <= half.X and math.abs(rel.Y) <= half.Y and math.abs(rel.Z) <= half.Z
end

--- Checks whether a position or character model falls inside known OmniX SafeZones.
function Combat.IsInSafeZone(targetOrPos)
	local pos
	local model
	if typeof(targetOrPos) == "Vector3" then
		pos = targetOrPos
	elseif typeof(targetOrPos) == "Instance" then
		if targetOrPos:IsA("Model") then
			model = targetOrPos
			local root = targetOrPos:FindFirstChild("HumanoidRootPart") or targetOrPos.PrimaryPart
			if root and root:IsA("BasePart") then
				pos = root.Position
			end
		elseif targetOrPos:IsA("BasePart") then
			pos = targetOrPos.Position
		end
	end

	local _, safeZones, _ = getAuroraModules()
	if safeZones and model and type(safeZones.CheckNotInSafeZone) == "function" then
		local ok, notInSafe = pcall(safeZones.CheckNotInSafeZone, model)
		if ok and type(notInSafe) == "boolean" then
			return not notInSafe
		end
	end

	if pos then
		if type(safeZones) == "table" then
			for _, zone in pairs(safeZones) do
				if type(zone) == "table" and typeof(zone.CFrame) == "CFrame" and typeof(zone.Size) == "Vector3" then
					if isPositionInBox(pos, zone.CFrame, zone.Size) then
						return true
					end
				end
			end
		end
		local wsSafeZones = Workspace:FindFirstChild("SafeZones")
		if wsSafeZones then
			for _, part in ipairs(wsSafeZones:GetDescendants()) do
				if part:IsA("BasePart") and isPositionInBox(pos, part.CFrame, part.Size) then
					return true
				end
			end
		end
	end

	return false
end

local function isSameTeamOrParty(localPlayer, targetPlayer, targetModel)
	if localPlayer == targetPlayer then
		return true
	end

	local aurora, _, safeUsers = getAuroraModules()
	if type(safeUsers) == "table" and (safeUsers[targetPlayer.Name] or safeUsers[targetPlayer.UserId]) then
		return true
	end

	if type(aurora) == "table" and type(aurora.SemAliados) == "function" and localPlayer.Character and targetModel then
		local ok, isHostileOrResult = pcall(aurora.SemAliados, localPlayer.Character, { targetModel })
		if ok and type(isHostileOrResult) == "table" then
			-- SemAliados filters allied models out of the returned list
			local found = false
			for _, m in ipairs(isHostileOrResult) do
				if m == targetModel then
					found = true
					break
				end
			end
			if not found then
				return true
			end
		end
	end

	if localPlayer.Team ~= nil and targetPlayer.Team ~= nil and localPlayer.Team == targetPlayer.Team then
		if not localPlayer.Neutral and not targetPlayer.Neutral then
			return true
		end
	end

	local lpParty = localPlayer:GetAttribute("PartyId") or localPlayer:GetAttribute("Party")
	local tpParty = targetPlayer:GetAttribute("PartyId") or targetPlayer:GetAttribute("Party")
	if lpParty ~= nil and lpParty == tpParty then
		return true
	end

	return false
end

local function isDummyOrBossName(model)
	local lower = string.lower(model.Name)
	local parentName = model.Parent and string.lower(model.Parent.Name) or ""
	local isDummy = string.find(lower, "dummy") ~= nil
		or string.find(lower, "wall") ~= nil
		or string.find(parentName, "dummy") ~= nil
		or string.find(parentName, "wall") ~= nil
	local isBoss = model:GetAttribute("IsBoss") == true
		or model:GetAttribute("Boss") == true
		or (model.Parent ~= nil and model.Parent:GetAttribute("Boss") == true)
		or string.find(lower, "addwaitya") ~= nil
		or string.find(lower, "boss") ~= nil
	return isDummy, isBoss
end

--- Evaluates a candidate enemy/player model against alive, SafeZone, CanDamaged, team, and range rules.
function Combat.IsValidTarget(candidate, maxRange, originPos, opts)
	local model = resolveEnemyModel(candidate)
	if not model or not model.Parent then
		return false, nil
	end

	local lp = getLocalPlayer()
	if lp and lp.Character == model then
		return false, nil
	end

	local hum = model:FindFirstChildOfClass("Humanoid")
	local root = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
	if not hum or hum.Health <= 0 or not root or not root:IsA("BasePart") then
		return false, nil
	end

	local cfg = opts or state.Config.KillAura or DEFAULT_CONFIG.KillAura
	local targetPlayer = Players:GetPlayerFromCharacter(model)
	local isPlayer = targetPlayer ~= nil
	local isDummy, isBoss = isDummyOrBossName(model)

	if isPlayer then
		if not cfg.TargetPlayers then
			return false, nil
		end
		if cfg.RespectTeamsAndParty and lp and targetPlayer and isSameTeamOrParty(lp, targetPlayer, model) then
			return false, nil
		end
	else
		if not cfg.TargetEnemies then
			return false, nil
		end
		if isDummy and not cfg.TargetDummy then
			return false, nil
		end
		if isBoss and not cfg.TargetBosses then
			return false, nil
		end
	end

	if cfg.UseGameMagnetFilter and lp then
		local magnet = getM1Magnet()
		if type(magnet) == "table" and type(magnet.AlvoValido) == "function" then
			local ok, valid = pcall(magnet.AlvoValido, lp, model)
			if ok and valid == false then
				return false, nil
			end
		end
	end

	if cfg.RespectCanDamaged then
		local canDamaged = model:GetAttribute("CanDamaged")
		if canDamaged == nil and model.Parent then
			canDamaged = model.Parent:GetAttribute("CanDamaged")
		end
		if canDamaged == false then
			return false, nil
		end
		if isPlayer and canDamaged ~= nil and canDamaged ~= true then
			return false, nil
		end
	end

	if cfg.RespectSafeZones and Combat.IsInSafeZone(model) then
		return false, nil
	end

	local dist = 0
	if originPos then
		dist = (root.Position - originPos).Magnitude
		if maxRange and maxRange > 0 and dist > maxRange then
			return false, nil
		end
	end

	return true, {
		Model = model,
		Humanoid = hum,
		Root = root,
		Distance = dist,
		IsPlayer = isPlayer,
		IsBoss = isBoss,
		IsDummy = isDummy,
		Player = targetPlayer,
	}
end

--- Acquires and prioritizes valid combat targets from Workspace.Enemys and optional Players.
function Combat.GetValidTargets(maxRange, opts)
	local cfg = opts or state.Config.KillAura or DEFAULT_CONFIG.KillAura
	local _, myHum, myRoot = getCharacterParts()
	if not myRoot or not myHum or myHum.Health <= 0 then
		return {}
	end

	local range = maxRange or cfg.Range or 45
	local origin = myRoot.Position
	local seen = {}
	local results = {}

	if cfg.TargetEnemies then
		local enemysFolder = Workspace:FindFirstChild("Enemys")
		if enemysFolder then
			for _, entry in ipairs(enemysFolder:GetChildren()) do
				local ok, record = Combat.IsValidTarget(entry, range, origin, cfg)
				if ok and record and not seen[record.Model] then
					seen[record.Model] = true
					table.insert(results, record)
				end
			end
		end
	end

	if cfg.TargetPlayers then
		for _, plr in ipairs(Players:GetPlayers()) do
			if plr.Character then
				local ok, record = Combat.IsValidTarget(plr.Character, range, origin, cfg)
				if ok and record and not seen[record.Model] then
					seen[record.Model] = true
					table.insert(results, record)
				end
			end
		end
	end

	local priority = cfg.Priority or "Closest"
	table.sort(results, function(a, b)
		if priority == "LowestHealth" then
			if a.Humanoid.Health ~= b.Humanoid.Health then
				return a.Humanoid.Health < b.Humanoid.Health
			end
		elseif priority == "BossFirst" then
			if a.IsBoss ~= b.IsBoss then
				return a.IsBoss
			end
		end
		return a.Distance < b.Distance
	end)

	local maxTargets = cfg.MaxTargets or #results
	if #results > maxTargets then
		local trimmed = {}
		for i = 1, maxTargets do
			trimmed[i] = results[i]
		end
		return trimmed
	end

	return results
end

--- Client-side spatial box/sphere overlap query filtered through IsValidTarget.
-- Server authority note: AuroraV4.5 HitboxCalcule & Damage execute server damage only when
-- RunService:IsServer() is true; client overlap queries only identify targets for remote dispatch.
function Combat.QuerySpatialTargets(originCFrame, boxSize, radius)
	local myChar = getCharacterParts()
	local overlap = OverlapParams.new()
	overlap.FilterType = Enum.RaycastFilterType.Exclude
	overlap.FilterDescendantsInstances = myChar and { myChar } or {}

	local parts
	if radius and radius > 0 then
		parts = Workspace:GetPartBoundsInRadius(originCFrame.Position, radius, overlap)
	else
		parts = Workspace:GetPartBoundsInBox(originCFrame, boxSize or Vector3.new(16, 10, 16), overlap)
	end

	local out = {}
	local seen = {}
	for _, part in ipairs(parts) do
		local mdl = part:FindFirstAncestorOfClass("Model")
		if mdl and not seen[mdl] then
			seen[mdl] = true
			local valid, rec = Combat.IsValidTarget(mdl, nil, originCFrame.Position, state.Config.KillAura)
			if valid and rec then
				table.insert(out, rec)
			end
		end
	end

	table.sort(out, function(a, b)
		return a.Distance < b.Distance
	end)
	return out
end

--------------------------------------------------------------------------------
-- TargetLock, M1_Magnet & Character Positioning
--------------------------------------------------------------------------------
function Combat.SyncTargetLock(targetModel)
	local lp = getLocalPlayer()
	local targetLock = getTargetLock()
	if targetLock and type(targetLock) == "table" then
		if targetModel then
			if type(targetLock.GetTarget) == "function" then
				local okCur, cur = pcall(targetLock.GetTarget)
				if okCur and cur == targetModel then
					return
				end
			end
			if type(targetLock.Enable) == "function" then
				pcall(targetLock.Enable, targetModel)
			end
		elseif type(targetLock.Disable) == "function" then
			pcall(targetLock.Disable)
		end
	end
	if lp then
		pcall(lp.SetAttribute, lp, "TargetLock", targetModel and targetModel.Name or nil)
	end
end

function Combat.ApplyMagnetAndPosition(targetRecord)
	if not targetRecord or not targetRecord.Root or not targetRecord.Root.Parent then
		return
	end
	local lp = getLocalPlayer()
	local _, hum, myRoot = getCharacterParts(lp)
	if not myRoot or not hum or hum.Health <= 0 then
		return
	end

	local auraCfg = state.Config.KillAura
	if auraCfg.UseMagnetDash and lp then
		local magnet = getM1Magnet()
		if type(magnet) == "table" and type(magnet.BaseServidor) == "function" then
			pcall(magnet.BaseServidor, lp, myRoot, targetRecord.Model, auraCfg.MagnetStopDistance or 4)
		end
	end

	local targetPos = targetRecord.Root.Position
	if auraCfg.HoverTarget then
		local offset = auraCfg.HoverOffset or Vector3.new(0, 0, 4)
		local hoverPos = targetRecord.Root.CFrame:PointToWorldSpace(offset)
		myRoot.CFrame = CFrame.lookAt(hoverPos, targetPos)
	elseif auraCfg.FaceTarget then
		local flatTarget = Vector3.new(targetPos.X, myRoot.Position.Y, targetPos.Z)
		if (flatTarget - myRoot.Position).Magnitude > 0.05 then
			myRoot.CFrame = CFrame.lookAt(myRoot.Position, flatTarget)
		end
	end
end

--------------------------------------------------------------------------------
-- Non-Blocking Remote & Bindable Dispatchers
--------------------------------------------------------------------------------
local function spawnRemoteInvoke(remote, ...)
	if state.InFlight >= (state.Config.InFlightLimit or 24) then
		return false
	end
	if remote:IsA("RemoteEvent") then
		local args = table.pack(...)
		local ok = pcall(function()
			remote:FireServer(table.unpack(args, 1, args.n))
		end)
		if ok then
			state.TotalDispatched += 1
		end
		return ok
	elseif remote:IsA("RemoteFunction") then
		state.InFlight += 1
		local args = table.pack(...)
		trackThread(function()
			local ok = pcall(function()
				remote:InvokeServer(table.unpack(args, 1, args.n))
			end)
			state.InFlight = math.max(0, state.InFlight - 1)
			if ok then
				state.TotalDispatched += 1
			end
		end)
		return true
	end
	return false
end

local function fireCombatBindable(eventName, ...)
	local lp = getLocalPlayer()
	if not lp then
		return
	end
	local ps = lp:FindFirstChildOfClass("PlayerScripts")
	local bindables = ps and ps:FindFirstChild("BindableEvents")
	local combatSys = bindables and bindables:FindFirstChild("Combat_System")
	local evt = combatSys and combatSys:FindFirstChild(eventName)
	if evt and evt:IsA("BindableEvent") then
		pcall(evt.Fire, evt, ...)
	end
end

local function dispatchBasicWithArgs(remote, argMode, step, targetRecord)
	local targetModel = targetRecord and targetRecord.Model or nil
	if argMode == "none" then
		return spawnRemoteInvoke(remote)
	elseif argMode == "step" then
		return spawnRemoteInvoke(remote, step)
	elseif argMode == "target" then
		return spawnRemoteInvoke(remote, targetModel)
	elseif argMode == "target_step" then
		return spawnRemoteInvoke(remote, targetModel, step)
	else
		if targetModel and state.Config.MultiHit.PassTargetOnBasic then
			return spawnRemoteInvoke(remote, targetModel, step)
		end
		return spawnRemoteInvoke(remote, step)
	end
end

--- Dispatches a basic Punch M1 packet (`ReplicatedStorage.Remotes.Character.PVP.Punch`).
-- Server authority note: `PVP.Punch` is a server-authoritative RemoteFunction; hitboxes,
-- cooldown validation, and damage multipliers execute inside server handlers.
function Combat.DispatchPunch(comboStep, targetRecord)
	local remotes = ReplicatedStorage:FindFirstChild("Remotes")
	local punchRemote = resolveRemoteFromPath(remotes, "Character", "PVP", "Punch")
	if not punchRemote then
		return false
	end

	local step = comboStep or state.ComboStep
	if state.Config.FastAttack.BypassClientDebounce then
		Combat.ResetClientCombatLocks()
	end

	local argMode = state.Config.FastAttack.PunchArgMode or "auto"
	local dispatched = dispatchBasicWithArgs(punchRemote, argMode, step, targetRecord)

	if dispatched and state.Config.FastAttack.FireBindables then
		local bindName = (step == 2 and "M2") or (step == 3 and "M3") or "M1"
		fireCombatBindable(bindName, step)
	end
	return dispatched
end

--- Dispatches a Sword S1 basic attack (`ReplicatedStorage.Remotes.Character.PVP.Sword_Attack`).
function Combat.DispatchSwordAttack(comboStep, targetRecord)
	local remotes = ReplicatedStorage:FindFirstChild("Remotes")
	local swordRemote = resolveRemoteFromPath(remotes, "Character", "PVP", "Sword_Attack")
	if not swordRemote then
		return false
	end

	local step = comboStep or state.ComboStep
	if state.Config.FastAttack.BypassClientDebounce then
		Combat.ResetClientCombatLocks()
	end

	local dispatched = dispatchBasicWithArgs(swordRemote, "auto", step, targetRecord)
	if dispatched and state.Config.FastAttack.FireBindables then
		local bindName = (step == 2 and "S2") or (step == 3 and "S3") or "S1"
		fireCombatBindable(bindName, step)
	end
	return dispatched
end

--- Dispatches a Gun fire packet (`ReplicatedStorage.Remotes.Guns.CallFire`).
function Combat.DispatchGunAttack(_, targetRecord)
	local remotes = ReplicatedStorage:FindFirstChild("Remotes")
	local gunRemote = resolveRemoteFromPath(remotes, "Guns", "CallFire")
	if not gunRemote then
		return false
	end

	if state.Config.FastAttack.BypassClientDebounce then
		Combat.ResetClientCombatLocks()
	end

	if targetRecord and targetRecord.Root then
		return spawnRemoteInvoke(gunRemote, targetRecord.Root.Position, targetRecord.Model)
	end
	local _, _, myRoot = getCharacterParts()
	local aimPos = myRoot and (myRoot.Position + myRoot.CFrame.LookVector * 40) or Vector3.zero
	return spawnRemoteInvoke(gunRemote, aimPos)
end

local function selectBasicAttackDispatcher()
	local mode = state.Config.FastAttack.Mode or "Auto"
	if mode == "Punch" then
		return Combat.DispatchPunch
	elseif mode == "Sword" then
		return Combat.DispatchSwordAttack
	elseif mode == "Gun" then
		return Combat.DispatchGunAttack
	elseif mode == "All" then
		return function(step, targetRecord)
			local ok1 = Combat.DispatchPunch(step, targetRecord)
			local ok2 = Combat.DispatchSwordAttack(step, targetRecord)
			return ok1 or ok2
		end
	end

	local info = Combat.GetEquippedCombatInfo()
	if info.CombatType == "Sword" or info.SwordEquipped then
		return Combat.DispatchSwordAttack
	end
	return Combat.DispatchPunch
end

--------------------------------------------------------------------------------
-- Multi-Hit Burst & AoE Target Sweep
--------------------------------------------------------------------------------
--- Sweeps `dispatchFn` across `1..AoEMaxTargets` repeated `HitsPerAttack` times, bounded by `InFlightLimit`.
-- Server authority note: Multi-hit multiplies client remote dispatches; server scripts enforce true
-- per-swing cooldowns and hit caps independently on the server.
function Combat.RunMultiHitBurst(dispatchFn, targets)
	local mh = state.Config.MultiHit
	local fa = state.Config.FastAttack
	local hits = (mh.Enabled and math.max(1, mh.HitsPerAttack or 1)) or 1
	local maxTargets = (mh.Enabled and math.max(1, mh.AoEMaxTargets or 1)) or 1
	local delaySec = (mh.Enabled and (mh.BurstDelay or 0)) or 0

	local targetList = targets or state.CachedTargets
	local sweepCount = (#targetList > 0 and math.min(#targetList, maxTargets)) or 1
	local maxStep = math.max(1, fa.MaxComboStep or 4)

	local function executeSweep()
		for hitIdx = 1, hits do
			if state.Destroyed or (not state.Running and delaySec > 0) then
				return
			end
			for tIdx = 1, sweepCount do
				if state.InFlight >= (state.Config.InFlightLimit or 24) then
					return
				end
				local rec = targetList[tIdx]
				if not rec or not rec.Humanoid or rec.Humanoid.Health > 0 then
					dispatchFn(state.ComboStep, rec)
				end
			end
			state.ComboStep = (state.ComboStep % maxStep) + 1
			if delaySec > 0 and hitIdx < hits then
				task.wait(delaySec)
			end
		end
	end

	if delaySec > 0 then
		trackThread(executeSweep)
	else
		executeSweep()
	end
end

--------------------------------------------------------------------------------
-- Skill Resolution & Auto Skill / Combo Runner (Z / X / C / V / F)
--------------------------------------------------------------------------------
local function resolveRemoteFromBalanceEntry(entry)
	local r = entry.Remote
	if typeof(r) == "Instance" and (r:IsA("RemoteEvent") or r:IsA("RemoteFunction")) then
		return r
	end
	if type(r) == "string" and r ~= "" then
		local segments = string.split(r, ".")
		local cur = ReplicatedStorage
		for _, seg in ipairs(segments) do
			if seg ~= "ReplicatedStorage" and seg ~= "game" then
				cur = findChildCaseInsensitive(cur, seg)
			end
		end
		if cur and (cur:IsA("RemoteEvent") or cur:IsA("RemoteFunction")) then
			return cur
		end
	end
	return nil
end

local function findFallbackAlienRemotes(alienName)
	local out = {}
	local folder = ReplicatedStorage:FindFirstChild("AliensPowerRemotes")
	local alienFolder = findChildCaseInsensitive(folder, alienName)
	if not alienFolder then
		return out
	end
	local remotes = {}
	for _, child in ipairs(alienFolder:GetChildren()) do
		if child:IsA("RemoteEvent") or child:IsA("RemoteFunction") then
			table.insert(remotes, child)
		end
	end
	table.sort(remotes, function(a, b)
		return a.Name < b.Name
	end)
	for idx, slot in ipairs(SLOT_ORDER) do
		local rem = remotes[idx]
		if rem then
			table.insert(out, {
				Slot = slot,
				Source = "Alien",
				Name = rem.Name,
				Remote = rem,
				LiveRemote = nil,
				Balance = nil,
				IsAttack5 = (slot == "F"),
				Cooldown = 1.0,
			})
		end
	end
	return out
end

--- Resolves Z/X/C/V/F skill descriptors for active Alien (or Osmosian absorbed alien), Sword, and Grimoire.
function Combat.ResolveActiveSkillConfigs()
	local lp = getLocalPlayer()
	local info = Combat.GetEquippedCombatInfo()
	local balance = getBalanceamento()
	local loadoutMod = getAttackLoadout()
	local autoCfg = state.Config.AutoSkill
	local descriptors = {}

	-- 1. Alien Skills (ActualAlien or Osmosian AbsorbedAlien)
	local alienKey = (info.ActualAlien ~= "Human" and info.ActualAlien) or info.AbsorbedAlien
	if autoCfg.UseAlienSkills and alienKey and alienKey ~= "" and alienKey ~= "Human" then
		local resolvedAlienAny = false
		if type(balance) == "table" then
			local alienEntry = balance[alienKey] or balance[string.lower(alienKey)]
			if not alienEntry then
				for k, v in pairs(balance) do
					if type(k) == "string" and string.lower(k) == string.lower(alienKey) and type(v) == "table" then
						alienEntry = v
						break
					end
				end
			end

			if type(alienEntry) == "table" and type(alienEntry.Attacks) == "table" then
				local attacksTable = alienEntry.Attacks
				local slotToSkillKey = {}
				if lp and type(loadoutMod) == "table" and type(loadoutMod.Ler) == "function" then
					local okLer, saved = pcall(loadoutMod.Ler, lp, alienKey)
					if okLer and type(saved) == "table" and type(loadoutMod.AtaquesNasTeclas) == "function" then
						local okMap, keyMap = pcall(loadoutMod.AtaquesNasTeclas, alienKey, nil, saved)
						if okMap and type(keyMap) == "table" then
							for slot, skillName in pairs(keyMap) do
								slotToSkillKey[tostring(slot)] = tostring(skillName)
							end
						end
					end
				end

				for _, slot in ipairs(SLOT_ORDER) do
					local attackPosKey = SLOT_TO_ATTACK_INDEX[slot]
					local mappedName = slotToSkillKey[slot] or slotToSkillKey[attackPosKey]
					local skillCfg = mappedName and attacksTable[mappedName] or nil
					local skillName = mappedName or ""

					if not skillCfg then
						for k, v in pairs(attacksTable) do
							if type(v) == "table" and (v.Attack_Position_ID == attackPosKey or v.Key == slot) then
								skillCfg = v
								skillName = tostring(k)
								break
							end
						end
					end

					if type(skillCfg) == "table" then
						local rem = resolveRemoteFromBalanceEntry(skillCfg)
						if not rem then
							local aliensPower = ReplicatedStorage:FindFirstChild("AliensPowerRemotes")
							local af = findChildCaseInsensitive(aliensPower, alienKey)
							rem = af and findChildCaseInsensitive(af, skillName) or nil
						end
						if rem and (rem:IsA("RemoteEvent") or rem:IsA("RemoteFunction")) then
							resolvedAlienAny = true
							table.insert(descriptors, {
								Slot = slot,
								Source = "Alien",
								Name = skillName,
								Remote = rem,
								LiveRemote = skillCfg.LiveRemote,
								Balance = skillCfg,
								IsAttack5 = (slot == "F"),
								Cooldown = tonumber(skillCfg.Cooldown) or 1.5,
							})
						end
					end
				end
			end
		end

		if not resolvedAlienAny then
			for _, fallbackDesc in ipairs(findFallbackAlienRemotes(alienKey)) do
				table.insert(descriptors, fallbackDesc)
			end
		end
	end

	-- 2. Equipped Sword Special Attack (DefaultAttackScript / EquippedAttackScript / SwordAttackScript)
	if autoCfg.UseSwordSpecial and info.ActualSword ~= "None" and info.ActualSword ~= "" then
		local swordBalance = type(balance) == "table" and balance.Sword_System and balance.Sword_System[info.ActualSword]
		local special = type(swordBalance) == "table" and swordBalance.Special_Attack
		if type(special) == "table" then
			local rem = resolveRemoteFromBalanceEntry(special)
			local liveRem = special.LiveRemote
			if not rem then
				local swordsFolder = ReplicatedStorage:FindFirstChild("SwordsPowerRemotes")
				local specFolder = swordsFolder and swordsFolder:FindFirstChild("Specific_Attacks")
				local genFolder = swordsFolder and swordsFolder:FindFirstChild("General_Attacks")
				rem = findChildCaseInsensitive(specFolder, info.ActualSword)
					or findChildCaseInsensitive(genFolder, info.ActualSword)
			end
			if rem then
				table.insert(descriptors, {
					Slot = "F",
					Source = "Sword",
					Name = info.ActualSword .. "_Special",
					Remote = rem,
					LiveRemote = (typeof(liveRem) == "Instance" and liveRem) or nil,
					Balance = special,
					IsAttack5 = true,
					Cooldown = tonumber(special.Cooldown) or 2.0,
				})
			end
		end
	end

	-- 3. Equipped Grimoire Skills (GrimoiresAttackScript / GrimoiresPowerRemotes)
	if autoCfg.UseGrimoireSkills and info.ActualGrimoire ~= "None" and info.ActualGrimoire ~= "" then
		local grimBalance = type(balance) == "table"
			and balance.Grimoire_System
			and balance.Grimoire_System[info.ActualGrimoire]
		local grimAttacks = type(grimBalance) == "table" and grimBalance.Attacks
		if type(grimAttacks) == "table" then
			local grimFolder = findChildCaseInsensitive(
				ReplicatedStorage:FindFirstChild("GrimoiresPowerRemotes"),
				info.ActualGrimoire
			)
			for _, slot in ipairs(SLOT_ORDER) do
				local attackPosKey = SLOT_TO_ATTACK_INDEX[slot]
				local matchedKey, matchedCfg = nil, nil
				for k, v in pairs(grimAttacks) do
					if type(v) == "table" and (v.Attack_Position_ID == attackPosKey or v.Key == slot or k == slot) then
						matchedKey, matchedCfg = tostring(k), v
						break
					end
				end
				if matchedCfg then
					local rem = resolveRemoteFromBalanceEntry(matchedCfg)
					if not rem and grimFolder then
						rem = findChildCaseInsensitive(grimFolder, matchedKey)
							or findChildCaseInsensitive(grimFolder, "Grimoire_" .. matchedKey)
					end
					if rem then
						local liveRem = matchedCfg.LiveRemote
						if not liveRem and grimFolder then
							liveRem = findChildCaseInsensitive(grimFolder, rem.Name .. "_Aim")
								or findChildCaseInsensitive(grimFolder, rem.Name .. "_Live")
						end
						table.insert(descriptors, {
							Slot = slot,
							Source = "Grimoire",
							Name = matchedKey,
							Remote = rem,
							LiveRemote = (typeof(liveRem) == "Instance" and liveRem) or nil,
							Balance = matchedCfg,
							IsAttack5 = (slot == "F"),
							Cooldown = tonumber(matchedCfg.Cooldown) or 2.0,
						})
					end
				end
			end
		end
	end

	return descriptors
end

--- Invokes a resolved skill descriptor matching DefaultAttackScript / EquippedAttackScript protocols.
function Combat.DispatchSkillConfig(desc, targetRecord, holdAlphaOverride)
	if not desc or not desc.Remote then
		return false
	end
	if state.Config.FastAttack.BypassClientDebounce then
		Combat.ResetClientCombatLocks()
	end

	local autoCfg = state.Config.AutoSkill
	local bal = desc.Balance or {}
	local alpha = holdAlphaOverride or autoCfg.HoldChargeAlpha or 1.0

	local targetPos
	if targetRecord and targetRecord.Root then
		targetPos = targetRecord.Root.Position
	else
		local _, _, myRoot = getCharacterParts()
		targetPos = myRoot and (myRoot.Position + myRoot.CFrame.LookVector * 30) or Vector3.zero
	end

	-- Channel protocol: Start -> LiveRemote Aim -> delayed Stop
	if type(bal.Channel) == "table" and bal.Channel.Enabled then
		local startArg = bal.Channel.StartArg or "Start"
		local stopArg = bal.Channel.StopArg or "Stop"
		spawnRemoteInvoke(desc.Remote, startArg, targetPos)
		if desc.LiveRemote and desc.LiveRemote:IsA("RemoteEvent") then
			pcall(desc.LiveRemote.FireServer, desc.LiveRemote, "Aim", targetPos)
		end
		local chanDur = math.min(autoCfg.ChannelDuration or 0.15, state.Config.ChannelSafeFallbackTimeout or 2.0)
		trackDelay(chanDur, function()
			spawnRemoteInvoke(desc.Remote, stopArg)
		end)
		state.TotalSkillCasts += 1
		return true
	end

	local hasAim = (bal.Aim == true) or (type(bal.Aim) == "table" and bal.Aim.Enabled == true)
	local hasHolding = (bal.Holding == true) or (type(bal.Holding) == "table" and bal.Holding.Enabled == true)
	local extraArg = bal.ExtraArg

	if desc.LiveRemote and desc.LiveRemote:IsA("RemoteEvent") then
		if desc.Source == "Grimoire" then
			pcall(desc.LiveRemote.FireServer, desc.LiveRemote, "Start", targetPos)
			pcall(desc.LiveRemote.FireServer, desc.LiveRemote, "Aim", targetPos)
		elseif desc.Source == "Sword" then
			pcall(desc.LiveRemote.FireServer, desc.LiveRemote, "Start")
		end
	end

	local ok = false
	if hasAim and hasHolding then
		ok = spawnRemoteInvoke(desc.Remote, targetPos, alpha)
	elseif hasAim then
		ok = spawnRemoteInvoke(desc.Remote, targetPos)
	elseif hasHolding then
		if desc.IsAttack5 then
			ok = spawnRemoteInvoke(desc.Remote, extraArg, alpha)
		else
			ok = spawnRemoteInvoke(desc.Remote, alpha, extraArg)
		end
	elseif extraArg ~= nil then
		ok = spawnRemoteInvoke(desc.Remote, extraArg)
	elseif state.Config.MultiHit.UseAimTargetPos and targetRecord then
		ok = spawnRemoteInvoke(desc.Remote, targetPos)
	else
		ok = spawnRemoteInvoke(desc.Remote)
	end

	if ok then
		state.TotalSkillCasts += 1
	end
	return ok
end

--------------------------------------------------------------------------------
-- Tick / Pulse Execution
--------------------------------------------------------------------------------
function Combat.PulseAttackOnce()
	local targets = Combat.GetValidTargets(state.Config.KillAura.Range)
	state.CachedTargets = targets
	state.PrimaryTarget = targets[1]

	local dispatcher = selectBasicAttackDispatcher()
	if state.Config.MultiHit.Enabled then
		Combat.RunMultiHitBurst(dispatcher, targets)
	else
		dispatcher(state.ComboStep, targets[1])
		local maxStep = math.max(1, state.Config.FastAttack.MaxComboStep or 4)
		state.ComboStep = (state.ComboStep % maxStep) + 1
	end
end

function Combat.PulseSkillsOnce()
	local autoCfg = state.Config.AutoSkill
	local targets = Combat.GetValidTargets(autoCfg.Range or state.Config.KillAura.Range)
	if autoCfg.RequireTarget and #targets == 0 then
		return
	end

	local now = os.clock()
	local skills = Combat.ResolveActiveSkillConfigs()
	local primary = targets[1]

	for _, desc in ipairs(skills) do
		if autoCfg.Slots[desc.Slot] then
			local key = desc.Remote:GetFullName()
			local readyAt = state.SkillCooldowns[key] or 0
			if autoCfg.IgnoreClientCooldown or now >= readyAt then
				if state.Config.MultiHit.Enabled and state.Config.MultiHit.IncludeSkills then
					Combat.RunMultiHitBurst(function(_, rec)
						return Combat.DispatchSkillConfig(desc, rec or primary)
					end, targets)
				else
					Combat.DispatchSkillConfig(desc, primary)
				end
				state.SkillCooldowns[key] = now + math.max(0.15, desc.Cooldown)
			end
		end
	end
end

local function stepHeartbeat()
	if not state.Running or state.Destroyed then
		return
	end
	local now = os.clock()
	local _, hum, root = getCharacterParts()
	if not hum or hum.Health <= 0 or not root then
		return
	end

	local fa = state.Config.FastAttack
	local ka = state.Config.KillAura
	local ask = state.Config.AutoSkill

	if fa.ClientNoCooldowns then
		applyNoCooldownsAttribute(true)
	end

	-- 1. Kill Aura acquisition, TargetLock & magnet/hover positioning
	if ka.Enabled and (now - state.LastAuraTime) >= math.max(0.03, ka.Interval or 0.12) then
		state.LastAuraTime = now
		local targets = Combat.GetValidTargets(ka.Range)
		state.CachedTargets = targets
		state.PrimaryTarget = targets[1]

		if ka.AutoLockTarget then
			Combat.SyncTargetLock(targets[1] and targets[1].Model or nil)
		end

		if targets[1] then
			Combat.ApplyMagnetAndPosition(targets[1])
			if ka.TriggerAutoSkill and not ask.Enabled and (now - state.LastSkillTime) >= math.max(0.05, ask.Interval or 0.25) then
				state.LastSkillTime = now
				Combat.PulseSkillsOnce()
			end
		end
	end

	-- 2. Unified Basic Attack Dispatch (avoids duplicate same-frame packets when KillAura & FastAttack are both on)
	local auraHasTarget = ka.Enabled and ka.TriggerFastAttack and (#state.CachedTargets > 0)
	if fa.Enabled or auraHasTarget then
		local swingInterval = (fa.Enabled and math.max(0.02, fa.Interval or 0.08)) or math.max(0.03, ka.Interval or 0.12)
		if (now - state.LastAttackTime) >= swingInterval then
			state.LastAttackTime = now
			local targets = (ka.Enabled and state.CachedTargets) or Combat.GetValidTargets(ka.Range)
			state.CachedTargets = targets
			state.PrimaryTarget = targets[1]

			local dispatcher = selectBasicAttackDispatcher()
			if state.Config.MultiHit.Enabled then
				Combat.RunMultiHitBurst(dispatcher, targets)
			else
				dispatcher(state.ComboStep, targets[1])
				local maxStep = math.max(1, fa.MaxComboStep or 4)
				state.ComboStep = (state.ComboStep % maxStep) + 1
			end
		end
	end

	-- 3. Standalone Auto Skill / Combo Runner
	if ask.Enabled and (now - state.LastSkillTime) >= math.max(0.05, ask.Interval or 0.25) then
		state.LastSkillTime = now
		Combat.PulseSkillsOnce()
	end
end

--------------------------------------------------------------------------------
-- Public Lifecycle API (Init / Start / Stop / Config / Destroy)
--------------------------------------------------------------------------------
function Combat.Config(patch)
	if not state.Initialized then
		state.Config = deepCopy(DEFAULT_CONFIG)
		state.Initialized = true
	end
	if type(patch) == "table" then
		mergePatch(state.Config, patch)
		if patch.FastAttack and patch.FastAttack.ClientNoCooldowns ~= nil then
			applyNoCooldownsAttribute(state.Config.FastAttack.ClientNoCooldowns == true)
		end
	end
	return state.Config
end

Combat.SetConfig = Combat.Config

function Combat.GetConfig()
	if not state.Initialized then
		state.Config = deepCopy(DEFAULT_CONFIG)
		state.Initialized = true
	end
	return deepCopy(state.Config)
end

function Combat.Init(initialConfig)
	state.Destroyed = false
	state.Config = deepCopy(DEFAULT_CONFIG)
	state.Initialized = true
	if type(initialConfig) == "table" then
		mergePatch(state.Config, initialConfig)
	end
	return Combat
end

function Combat.Start()
	if not state.Initialized then
		Combat.Init()
	end
	if state.Running then
		return Combat
	end
	state.Running = true
	state.Destroyed = false

	if state.Config.FastAttack.ClientNoCooldowns then
		applyNoCooldownsAttribute(true)
	end

	local conn = RunService.Heartbeat:Connect(stepHeartbeat)
	table.insert(state.Connections, conn)
	return Combat
end

function Combat.Stop()
	state.Running = false
	for _, conn in ipairs(state.Connections) do
		if conn.Connected then
			conn:Disconnect()
		end
	end
	table.clear(state.Connections)

	for threadRef in pairs(state.Threads) do
		pcall(task.cancel, threadRef)
	end
	table.clear(state.Threads)
	state.InFlight = 0

	if state.Config.KillAura and state.Config.KillAura.AutoLockTarget then
		Combat.SyncTargetLock(nil)
	end
	applyNoCooldownsAttribute(false)
	return Combat
end

function Combat.Destroy()
	Combat.Stop()
	table.clear(state.SkillCooldowns)
	table.clear(state.CachedTargets)
	table.clear(state.CachedModules)
	state.PrimaryTarget = nil
	state.InFlight = 0
	state.Initialized = false
	state.Destroyed = true
end

function Combat.GetStatus()
	return {
		Initialized = state.Initialized,
		Running = state.Running,
		InFlight = state.InFlight,
		TotalDispatched = state.TotalDispatched,
		TotalSkillCasts = state.TotalSkillCasts,
		ComboStep = state.ComboStep,
		CachedTargetCount = #state.CachedTargets,
		PrimaryTargetName = state.PrimaryTarget and state.PrimaryTarget.Model and state.PrimaryTarget.Model.Name or nil,
	}
end

return Combat

end)()

--------------------------------------------------------------------------------
-- Module 2: FarmRaid (Auto Farm, Auto Quest, World Bosses, Auto Raid, Teleports)
--------------------------------------------------------------------------------
local FarmRaid = (function()
--[[
    OmniX Auto Farm, Auto Raid (Missions) & Safe Navigation Module
    Target Place: OmniX (Prime / D23 / Raids)
    Compatibility: DeltaX Mobile & PC Executors + Roblox Studio LocalScript contexts
    Zero global leaks: strictly returns the FarmRaid table.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local FarmRaid = {}

--------------------------------------------------------------------------------
-- Configuration & Runtime State
--------------------------------------------------------------------------------

FarmRaid.Config = {
    -- Core Loop
    LoopTick = 0.08,

    -- Auto Mob / Enemy / Dummy Farm
    FarmEnabled = false,
    FarmMode = "Nearest", -- "Nearest" | "Selected" | "LowestLevel" | "LowestHP" | "Boss" | "Dummy"
    SelectedEnemy = nil,  -- string enemy Name or NPC_Function
    TargetDummy = false,
    IncludeDestructibleWalls = false,
    PositionMode = "Above", -- "Above" | "Behind" | "Below" | "Front"
    FarmDistance = 7,
    AttackInterval = 0.14,
    AutoAttackFallback = true,
    RespectSafeZones = true,

    -- Auto Quest
    AutoQuestEnabled = false,
    PreferredQuestId = nil,
    AutoTurnIn = true,
    AutoAcceptNext = true,
    AutoDialogues = true,
    AutoSyncInterval = 4,

    -- Auto World Boss & Team Events
    AutoWorldBossEnabled = false,
    SelectedWorldBoss = "Any", -- "Any" or World Boss Name / Key
    WaitAtBossSpawn = false,
    AutoTeamEventEnabled = false,
    SelectedTeamEvents = nil, -- nil for all active, or table { [id] = true } / number

    -- Story / Side Events & Chests
    AutoBezelCharms = false,
    AutoMaxRV = false,
    AutoMercado = false,
    AutoIncendio = false,
    AutoAnimo = false,
    AutoAssalto = false,
    AutoChests = false,
    AutoGreyMatterForCard = true,
    AutoFlyAlienForAnimo = true,
    FlyAlienName = "stinkfly",
    PromptFireRadius = 24,

    -- Auto Raid (Missions)
    AutoRaidEnabled = false,
    SelectedMission = "Drones_1",
    SessionMode = "Local", -- "Local" | "Publico"
    AutoHostStart = true,
    AutoClearEnemies = true,
    AutoClearObjectives = true,
    AutoEndAction = "Replay", -- "Replay" | "Return" | "None"
    EndVoteDelay = 0.6,
    CheckMissionLevel = false,

    -- Safe Movement & Navigation
    MoveMode = "Tween", -- "Instant" | "Tween" | "StepCFrame"
    TweenSpeed = 240,
    StepSize = 48,
    StepDelay = 0.04,
    ChunkMaxDistance = 450,
    UseStreamingLoad = true,
    StreamingTimeout = 5,
    AntiFall = true,
    NoClip = false,
    HoverFreezeVelocity = true,

    -- Optional External Hooks
    AttackCallback = nil, -- function(targetModel, rootPart, enemyContainer)
    StatusCallback = nil, -- function(statusText)
}

FarmRaid.State = {
    Initialized = false,
    Running = false,
    StatusText = "Idle",
    InRaid = false,
    Dimension = "Prime",
    ActiveTarget = nil,
    ActiveTween = nil,
    TweenPrevAnchored = nil,
    LastAttackTime = 0,
    LastQuestSync = 0,
    LastMissionQueueTime = 0,
    LastHostStartTime = 0,
    LastEndVoteTime = 0,
    LastPromptTime = 0,
    LastSafeCFrame = nil,
    VoidFallTimer = 0,
    QuestState = nil,
    DialogueState = nil,
    ActiveWorldBosses = {},
    ActiveTeamEvents = {},
    SavedCollideParts = setmetatable({}, { __mode = "k" }),
    Connections = {},
    Threads = {},
    SafetyPlatform = nil,
}

--------------------------------------------------------------------------------
-- Verified Place Data Catalog
--------------------------------------------------------------------------------

FarmRaid.Data = {}

FarmRaid.Data.PlaceIds = {
    Production = {
        Main = 131073412590872,
        Raids = 101026405220822,
        D23 = 85122831959289,
        Tutorial = 138454270554803,
    },
    Testing = {
        Main = 77253923166437,
        Raids = 136605918770615,
        D23 = 112678598550308,
        Tutorial = 138454270554803,
    },
}

FarmRaid.Data.SafeZones = {
    { Zone_ID = "Houses", Dimension = nil, Zone_CF = CFrame.new(20650, -4000, 0), Zone_Size = Vector3.new(42100, 600, 700) },
    { Zone_ID = "Villains_Spawn_1", Dimension = nil, Zone_CF = CFrame.new(724, -176.254, -329), Zone_Size = Vector3.new(504, 266, 324) },
    { Zone_ID = "Villains_Spawn_2", Dimension = nil, Zone_CF = CFrame.new(4974.177, -403.508, -761.07), Zone_Size = Vector3.new(386, 196, 273) },
    { Zone_ID = "Heroes_Spawn_1", Dimension = nil, Zone_CF = CFrame.new(6285, -1376.309, -5128), Zone_Size = Vector3.new(1580, 1452, 1546) },
    { Zone_ID = "Heroes_Spawn_2", Dimension = nil, Zone_CF = CFrame.new(-1124.5, -206.374, -10190.5), Zone_Size = Vector3.new(705, 135, 845) },
    {
        Zone_ID = "D23_Magic_University_Library",
        Dimension = "D23",
        Zone_CF = CFrame.new(-366.485, -348.209, -3773.087) * CFrame.Angles(0, -0.17453292519943295, 0),
        Zone_Size = Vector3.new(195, 100, 84),
    },
    { Zone_ID = "Coliseu", Dimension = nil, Zone_CF = CFrame.new(-1139.7, 90, -6949.5), Zone_Size = Vector3.new(930, 330, 975) },
}

FarmRaid.Data.Missions = {
    Drones_1 = {
        Key = "Drones_1",
        Title = "Defense of the Earth",
        Type = "Raid",
        Difficulty = "Easy",
        Lv_Min = 0,
        MinPlayers = 1,
        MaxPlayers = 10,
        XP = 250,
        Cash = 50,
        Location = CFrame.new(-1173, 7.086, -3452),
    },
    Minigames = {
        Key = "Minigames",
        Title = "Minigames",
        Type = "Minigame",
        Difficulty = "Funny",
        Lv_Min = 10,
        MinPlayers = 1,
        MaxPlayers = 10,
        XP = 100,
        Cash = 100,
        Location = CFrame.new(-1075.89, 7.52, -6623.723),
    },
    Drones_2 = {
        Key = "Drones_2",
        Title = "Defense of the Earth 2",
        Type = "Raid",
        Difficulty = "Easy",
        Lv_Min = 25,
        MinPlayers = 1,
        MaxPlayers = 10,
        XP = 500,
        Cash = 50,
        Location = CFrame.new(-1013.778, 7.09, -3290.481),
    },
    Animal_1 = {
        Key = "Animal_1",
        Title = "Primary instinct",
        Type = "Raid",
        Difficulty = "Medium",
        Lv_Min = 50,
        MinPlayers = 1,
        MaxPlayers = 5,
        XP = 550,
        Cash = 150,
        Location = CFrame.new(254, 5.584, -915),
    },
    Limaxes_1 = {
        Key = "Limaxes_1",
        Title = "Limaxes",
        Type = "Tower_Attack",
        Difficulty = "Easy",
        Lv_Min = 75,
        MinPlayers = 1,
        MaxPlayers = 10,
        XP = 600,
        Cash = 200,
        Location = CFrame.new(-394, -139.75, 1112),
    },
    Beetle_1 = {
        Key = "Beetle_1",
        Title = "The big beetle",
        Type = "Tower_Attack",
        Difficulty = "Easy",
        Lv_Min = 125,
        MinPlayers = 1,
        MaxPlayers = 10,
        XP = 650,
        Cash = 0,
        Location = CFrame.new(4384.668, -35.617, -6212.431),
    },
    Terror_Florest = {
        Key = "Terror_Florest",
        Title = "The Florest of Terror",
        Type = "Tower_Attack",
        Difficulty = "Easy",
        Lv_Min = 150,
        MinPlayers = 1,
        MaxPlayers = 10,
        XP = 700,
        Cash = 0,
        Location = CFrame.new(4178.377, 3.732, -4207.266),
    },
    Circus_1 = {
        Key = "Circus_1",
        Title = "Cracking Up Laughing",
        Type = "Dungeon",
        Difficulty = "Medium",
        Lv_Min = 250,
        MinPlayers = 1,
        MaxPlayers = 10,
        XP = 750,
        Cash = 400,
        Location = CFrame.new(8906.88, 87.415, -11457.5),
    },
    Vilgax_Attack_1 = {
        Key = "Vilgax_Attack_1",
        Title = "Vilgax Attack",
        Type = "Raid",
        Difficulty = "Medium",
        Lv_Min = 500,
        MinPlayers = 1,
        MaxPlayers = 10,
        XP = 800,
        Cash = 0,
        Location = CFrame.new(-19900, 3557.222, -16050),
    },
    Knights_1 = {
        Key = "Knights_1",
        Title = "On our honor!",
        Type = "Raid",
        Difficulty = "Medium",
        Lv_Min = 800,
        MinPlayers = 1,
        MaxPlayers = 10,
        XP = 900,
        Cash = 300,
        Location = CFrame.new(2503.4, 297.104, -7037.7),
    },
    Maya_Temple = {
        Key = "Maya_Temple",
        Title = "Temple of the Sun",
        Type = "Dungeon",
        Difficulty = "Medium",
        Lv_Min = 1000,
        MinPlayers = 1,
        MaxPlayers = 4,
        XP = 1250,
        Cash = 2000,
        Location = CFrame.new(6214.55, 4.386, -7592.23),
    },
    Dna_Aliens_1 = {
        Key = "Dna_Aliens_1",
        Title = "Supreme invasion!",
        Type = "Raid",
        Difficulty = "Medium",
        Lv_Min = 1700,
        MinPlayers = 1,
        MaxPlayers = 10,
        XP = 1400,
        Cash = 450,
        Location = CFrame.new(6014.76, 391.893, -1279.24),
    },
    Infinity_1 = {
        Key = "Infinity_1",
        Title = "Infinity 1",
        Type = "Dungeon",
        Difficulty = "Hard",
        Lv_Min = 2500,
        MinPlayers = 1,
        MaxPlayers = 4,
        XP = 1750,
        Cash = 3000,
        Location = CFrame.new(-919.019, 22.061, 91980.609),
    },
    Perplexahedron = {
        Key = "Perplexahedron",
        Title = "Perplexahedron",
        Type = "Dungeon",
        Difficulty = "Hard",
        Lv_Min = 2750,
        MinPlayers = 1,
        MaxPlayers = 4,
        XP = 3500,
        Cash = 10000,
        Location = CFrame.new(78694.359, 2495.141, -3054.519),
    },
    Malware = {
        Key = "Malware",
        Title = "Malware",
        Type = "Raid",
        Difficulty = "Hard",
        Lv_Min = 3500,
        MinPlayers = 1,
        MaxPlayers = 3,
        XP = 3200,
        Cash = 4000,
        Location = CFrame.new(89439.531, 129.209, -75254.328),
    },
    Vilgax_AF = {
        Key = "Vilgax_AF",
        Title = "The revenge",
        Type = "Raid",
        Difficulty = "Very Hard",
        Lv_Min = 5000,
        MinPlayers = 1,
        MaxPlayers = 5,
        XP = 4000,
        Cash = 5000,
        Location = CFrame.new(-6257.912, 120.72, 2195.376),
    },
    Albedo_1 = {
        Key = "Albedo_1",
        Title = "Turnaround",
        Type = "Dungeon",
        Difficulty = "Very Hard",
        Lv_Min = 5500,
        MinPlayers = 1,
        MaxPlayers = 1,
        XP = 4500,
        Cash = 5500,
        Location = CFrame.new(18264.557, 4139.349, 9042.296),
    },
    Aggregor_1 = {
        Key = "Aggregor_1",
        Title = "United",
        Type = "Dungeon",
        Difficulty = "Very Hard",
        Lv_Min = 16000,
        MinPlayers = 1,
        MaxPlayers = 1,
        XP = 13000,
        Cash = 12000,
        Location = CFrame.new(-4270.084, 8.073, 2508.297),
    },
    Zombie_Girls = {
        Key = "Zombie_Girls",
        Title = "Zombie Girls",
        Type = "Raid",
        Difficulty = "Very Hard",
        Lv_Min = 17000,
        MinPlayers = 1,
        MaxPlayers = 4,
        XP = 14000,
        Cash = 15000,
        Location = CFrame.new(605.332, 130.517, -1840.94),
    },
    Deja_Vu = {
        Key = "Deja_Vu",
        Title = "Deja Vu",
        Type = "Raid",
        Difficulty = "Very Hard",
        Lv_Min = 20000,
        MinPlayers = 1,
        MaxPlayers = 4,
        XP = 17000,
        Cash = 18000,
        Location = CFrame.new(-4038.362, 36.543, 2213.513),
    },
    Ultimate_Sacrifice = {
        Key = "Ultimate_Sacrifice",
        Title = "Ultimate Sacrifice",
        Type = "Raid",
        Difficulty = "Very Hard",
        Lv_Min = 28500,
        MinPlayers = 1,
        MaxPlayers = 5,
        XP = 26000,
        Cash = 34000,
        Location = CFrame.new(79348.344, 25.588, -79508.828),
    },
}

FarmRaid.Data.WorldBosses = {
    -- Dimension Prime World Bosses (from World_Bosses.lua & Ominipedia)
    { Key = "Kraken", Name = "Kraken", BossId = "1", Place = "Prime", Level = 180, NPC_Function = "Kraken_1", SpawnCF = CFrame.new(2104, 32.199, 27) },
    { Key = "Ah_Puch_Totem", Name = "Ah Puch Totem", BossId = "2", Place = "Prime", Level = 500, NPC_Function = "Totem_1", SpawnCF = CFrame.new(6286.56, 17.159, -7723.66) },
    { Key = "Rojo_OS", Name = "Rojo", BossId = "4", Place = "Prime", Level = 800, NPC_Function = "Rojo_1", SpawnCF = CFrame.new(-10441, 11.387, -6212) },
    { Key = "Temporal_Monster", Name = "Trans Dimensional Monster", BossId = "3", Place = "Prime", Level = 1500, NPC_Function = "Trans_Dimensional_Monster", SpawnCF = CFrame.new(-4592.51, 8.311, 2017.76) },
    { Key = "Ship", Name = "Ship [ Ferris Wheel Form ]", BossId = "6", Place = "Prime", Level = 2500, NPC_Function = "Ship", SpawnCF = CFrame.new(8994.048, 12.768, -11991.051) },
    { Key = "Addwaitya", Name = "Addwaitya", BossId = "5", Place = "Prime", Level = 3000, NPC_Function = "Addwaitya", SpawnCF = CFrame.new(1072.96, -2641.054, -1539.036) },
    -- Dimension 23 World Bosses (metadata from Ominipedia; scanned dynamically in Workspace.Enemys)
    { Key = "Bivalvan", Name = "Bivalvan", BossId = "1", Place = "D23", Level = 7000, SpawnCF = nil },
    { Key = "Galapagus", Name = "Galapagus", BossId = "2", Place = "D23", Level = 8000, SpawnCF = nil },
    { Key = "Pandor", Name = "P'Andor", BossId = "3", Place = "D23", Level = 10000, SpawnCF = nil },
    { Key = "Andreas", Name = "Andreas", BossId = "4", Place = "D23", Level = 12500, SpawnCF = nil },
    { Key = "Raad", Name = "Ra'ad", BossId = "5", Place = "D23", Level = 15000, SpawnCF = nil },
    { Key = "Black_Knight", Name = "Black Knight", BossId = "6", Place = "D23", Level = 20000, SpawnCF = nil },
    { Key = "Vulkanus", Name = "Vulkanus", BossId = "7", Place = "D23", Level = 32000, SpawnCF = nil },
}

FarmRaid.Data.TeamEvents = {
    { Id = 1, Name = "Bank Heist", Dimension = "Prime", Team = "Villains", Local = "Bellwood Bank", Waypoint = CFrame.new(97.19, 4.78, -638.04) },
    { Id = 2, Name = "Cargo Plane Heist", Dimension = "Prime", Team = "Villains", Local = "Airport", Waypoint = CFrame.new(634.93, 79.591, 2212.514) },
    { Id = 3, Name = "Jewelry Heist", Dimension = "Prime", Team = "Villains", Local = "Bellwood Jewelry", Waypoint = CFrame.new(-364.781, 5.086, 202.628) },
    { Id = 4, Name = "Train Heist", Dimension = "Prime", Team = "Villains", Local = "Wood Bridge in the river", Waypoint = CFrame.new(-1985.385, 3.886, -3152.349) },
    { Id = 5, Name = "Fire in the Florest", Dimension = "Prime", Team = "Plumbers", Local = "Rushmore Florest", Waypoint = CFrame.new(117.741, 3.886, -3867.567) },
    { Id = 6, Name = "Hostage Rescue", Dimension = "Prime", Team = "Plumbers", Local = "Junkyard in the Sparksville", Waypoint = CFrame.new(-11134.872, 3.92, -2432.115) },
    { Id = 7, Name = "Desarm Bomb", Dimension = "Prime", Team = "Plumbers", Local = "Subway next to Billions Tower", Waypoint = CFrame.new(1.979, -44.83, -468.191) },
    { Id = 8, Name = "Alien Invasion", Dimension = "Prime", Team = "Plumbers", Local = "Behind the main city", Waypoint = CFrame.new(1786, 2.056, 1547) },
    { Id = 9, Name = "Tiffin Delivery", Dimension = "Prime", Team = "Plumbers", Local = "Emissary NPC", Waypoint = CFrame.new(-271.624, 3.942, -78.227) },
    { Id = 10, Name = "Building Fire", Dimension = "Prime", Team = "Plumbers", Local = "Corner building, downtown Bellwood", Waypoint = CFrame.new(-758.8, 6.1, -480) },
    { Id = 11, Name = "Getaway Chase", Dimension = "Prime", Team = "Plumbers", Local = "Downtown Bellwood streets", Waypoint = CFrame.new(-349.5, 6.1, 150) },
}

FarmRaid.Data.QuestGivers = {
    Max = { GiverId = "Max", Name = "Max Tennyson", NPC = "Max" },
    Mayor = { GiverId = "Mayor", Name = "The Mayor", NPC = "Mayor" },
    Police = { GiverId = "Police", Name = "Police Officer", NPC = "Police Officer", FallbackCF = CFrame.new(-1013.8, 7.1, -3290.5) },
    Camper = { GiverId = "Camper", Name = "Camper", NPC = "Camper", FallbackCF = CFrame.new(-1173, 7.1, -3452) },
    Smuggler = { GiverId = "Smuggler", Name = "Hoverboard Smuggler", NPC = "Illegal Hoverboard Seller" },
    Viktor = { GiverId = "Viktor", Name = "Dr. Viktor", NPC = "Dr. Viktor", FallbackCF = CFrame.new(25766, 25166, 1009) },
}

FarmRaid.Data.BezelCharms = {
    { Indice = 1, Item = "Bezel_Charm_Luck", Name = "Charm of Luck", Planet = "Mars", Position = Vector3.new(64572, 374, 64384) },
    { Indice = 2, Item = "Bezel_Charm_Telekinesis", Name = "Charm of Telekinesis", Planet = "Moon", Position = Vector3.new(-1650, 35061, 49568) },
    { Indice = 3, Item = "Bezel_Charm_Pyrokinesis", Name = "Charm of Pyrokinesis", Planet = "Mikd'lty", Position = Vector3.new(-925, 293, 92960) },
    { Indice = 4, Item = "Bezel_Charm_Resurrection", Name = "Charm of Resurrection", Planet = "Ledgerdomain", Position = Vector3.new(913, -2513, -1567) },
    { Indice = 5, Item = "Bezel_Charm_Electrokinesis", Name = "Charm of Electrokinesis", Planet = "Academy Space Station", Position = Vector3.new(72991, 3519, -3135) },
}

FarmRaid.Data.StorySpots = {
    MaxRV = {
        MaxCF = CFrame.lookAt(Vector3.new(-1062, 7.1, -3326), Vector3.new(-1058, 7.1, -3316)),
        Porta = Vector3.new(-1068, 7, -3327.5),
    },
    Mercado = {
        MaxEntrada = CFrame.lookAt(Vector3.new(603.5, 5.09, 322.5), Vector3.new(613.5, 5.09, 322.5)),
        MaxCaixa = CFrame.lookAt(Vector3.new(598, 5.09, 377.8), Vector3.new(608, 5.09, 377.8)),
        Aisle5 = Vector3.new(566, 6.1, 299.8),
        Items = {
            Milk = Vector3.new(531, 7.9, 421.8),
            Bread = Vector3.new(556, 10.12, 453.1),
            Steak = Vector3.new(514, 10.12, 453.1),
            Apples = Vector3.new(552, 9.5, 223.2),
            Pizza = Vector3.new(534, 7.9, 255.8),
            Sardines = Vector3.new(595.5, 8.95, 338.8),
        },
    },
    Incendio = {
        Entrada = Vector3.new(-758.8, 8.1, -480),
        Centro = Vector3.new(-770.9, 40, -451.1),
        Hospital = Vector3.new(238, 5.09, -545),
        Paredes = {
            Vector3.new(-760.45, 27.14, -452.2),
            Vector3.new(-785.65, 40.79, -445.9),
            Vector3.new(-760.45, 54.44, -452.2),
            Vector3.new(-785.65, 68.09, -452.2),
            Vector3.new(-765.7, 68.09, -445.9),
        },
        Refens = {
            Vector3.new(-751, 25.94, -468),
            Vector3.new(-793, 39.59, -433),
            Vector3.new(-751, 53.24, -468),
            Vector3.new(-793, 66.89, -468),
            Vector3.new(-760, 66.89, -432),
        },
    },
    Animo = {
        Frog = Vector3.new(592, 6.1, 339),
        AnimoStore = Vector3.new(598, 6.1, 345),
        ParakeetOrbit = Vector3.new(410, 82, -250),
        Museum = Vector3.new(240, 5.1, -915),
        MuseumDoor = Vector3.new(272, 5.1, -915),
        MonumentTop = Vector3.new(-66, 552, -1598.8),
        MonumentMax = Vector3.new(163, 4.1, -1588),
        FinaleVan = Vector3.new(194, 5.1, -906),
    },
}

-- Verified static teleports extracted directly from QuestList, SafeZones, MissionsList, World_Bosses, Bezel_Charms & world_coords.json
FarmRaid.Data.Teleports = {
    IslandsAndLandmarks = {
        ["Bellwood - Max's Plumbing"] = CFrame.new(-70.4, 7.5, -281.2),
        ["Bellwood - Bank"] = CFrame.new(97.19, 4.78, -638.04),
        ["Bellwood - Jewelry Store"] = CFrame.new(-364.781, 5.086, 202.628),
        ["Bellwood - Supermarket (Entrance)"] = CFrame.new(603.5, 6.1, 322.5),
        ["Bellwood - Hospital"] = CFrame.new(238, 5.09, -545),
        ["Bellwood - Museum"] = CFrame.new(240, 5.1, -915),
        ["Bellwood - Monument Top"] = CFrame.new(-66, 552, -1598.8),
        ["Bellwood - Burning Building"] = CFrame.new(-758.8, 8.1, -480),
        ["Bellwood - Billions Tower Subway"] = CFrame.new(1.979, -44.83, -468.191),
        ["Bellwood - Airport (Cargo Plane)"] = CFrame.new(634.93, 79.591, 2212.514),
        ["Bellwood - Behind City (Alien Invasion)"] = CFrame.new(1786, 2.056, 1547),
        ["Rushmore - Campsite / Camper"] = CFrame.new(-1173, 7.1, -3452),
        ["Rushmore - Police Officer"] = CFrame.new(-1013.8, 7.1, -3290.5),
        ["Rushmore - Rust Bucket (MaxRV)"] = CFrame.new(-1062, 7.1, -3326),
        ["Rushmore - Forest Fire"] = CFrame.new(117.741, 3.886, -3867.567),
        ["Rushmore - Wood Bridge (Train)"] = CFrame.new(-1985.385, 3.886, -3152.349),
        ["Sparksville - Junkyard"] = CFrame.new(-11134.872, 3.92, -2432.115),
        ["Underground - Omnitrix Capsule"] = CFrame.new(-361.2, -44.3, -4329.2),
        ["Underground - Ultimatrix Stabilizer Pt2"] = CFrame.new(-382, -714.5, -3412.6),
        ["Underground - Verdant Caverns Chest"] = CFrame.new(-1077.4, -604.5, -4339.4),
        ["Down City Villain Portal"] = CFrame.new(4928.5, -463, -622),
        ["Teleport To Watch Portal"] = CFrame.new(-182.7, 8.5, -3324.3),
        ["LoSoledad (Paradox Portal)"] = CFrame.new(-3997.4, 14.5, 2213.2),
        ["Ledgerdomain - Entrance Portal"] = CFrame.new(2902, 338.4, -6625),
        ["Ledgerdomain - Interior"] = CFrame.new(2340.4, -2754.1, -3472.8),
        ["Mars - Mysterious Face"] = CFrame.new(64562.5, 6.9, 64932.2),
        ["Mars - Charm of Luck Dune"] = CFrame.new(64572, 374, 64384),
        ["Moon - Orbital Station"] = CFrame.new(-1650, 35061, 49568),
        ["Mikd'lty - Temple"] = CFrame.new(-925, 293, 92960),
        ["Plumbers Academy - Station"] = CFrame.new(72991, 3519, -3135),
        ["Center of Creation - Portal"] = CFrame.new(219.5, 1203.9, 300000),
        ["Heroes Spawn 1"] = CFrame.new(6285, -1376.309, -5128),
        ["Heroes Spawn 2"] = CFrame.new(-1124.5, -206.374, -10190.5),
        ["Villains Spawn 1"] = CFrame.new(724, -176.254, -329),
        ["Villains Spawn 2"] = CFrame.new(4974.177, -403.508, -761.07),
        ["Coliseu"] = CFrame.new(-1139.7, 90, -6949.5),
        ["D23 - Anur Transyl Tower"] = CFrame.new(25611, 25168, 925),
        ["D23 - Tower Fuse Box"] = CFrame.new(25562, 25171, 992),
        ["D23 - Galvanic Machine Lab"] = CFrame.new(25626, 25390, 1028),
        ["D23 - Dr. Viktor Workshop"] = CFrame.new(25766, 25166, 1009),
        ["D23 - Pumpkin Fields"] = CFrame.new(25400, 25165, -79),
        ["D23 - Festival Square"] = CFrame.new(24942, 25165, 233),
        ["D23 - Cemetery Mausoleum"] = CFrame.new(24892, 25166, 835),
        ["D23 - Old Windmill"] = CFrame.new(24833, 25167, 194),
        ["D23 - Floating Stones Lake"] = CFrame.new(24568, 25242, 892),
        ["D23 - Magic University Library"] = CFrame.new(-366.485, -348.209, -3773.087),
    },
}

--------------------------------------------------------------------------------
-- Internal Utility Helpers
--------------------------------------------------------------------------------

local function setStatus(text)
    FarmRaid.State.StatusText = text
    local cb = FarmRaid.Config.StatusCallback
    if type(cb) == "function" then
        pcall(cb, text)
    end
end

local function getLocalPlayer()
    local plr = Players.LocalPlayer
    if not plr then
        Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
        plr = Players.LocalPlayer
    end
    return plr
end

local function getCharacterParts(player)
    player = player or getLocalPlayer()
    local char = player and player.Character
    if not (char and char.Parent) then
        return nil, nil, nil
    end
    local hum = char:FindFirstChildOfClass("Humanoid")
    local hrp = char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart
    if not (hum and hrp and hrp:IsA("BasePart") and hum.Health > 0) then
        return nil, nil, nil
    end
    return char, hum, hrp
end

local function resolvePath(root, ...)
    local cur = root
    for i = 1, select("#", ...) do
        if not cur then
            return nil
        end
        local name = select(i, ...)
        cur = cur:FindFirstChild(name)
    end
    return cur
end

local function getRemote(...)
    return resolvePath(ReplicatedStorage, "Remotes", ...)
end

local function getPlayerLevel(player)
    player = player or getLocalPlayer()
    local ls = player and player:FindFirstChild("leaderstats")
    local lvl = ls and ls:FindFirstChild("Level")
    return lvl and tonumber(lvl.Value) or 0
end

local function getPlayerTeamName(player)
    player = player or getLocalPlayer()
    local team = player and player.Team
    if not team then
        return "Civil"
    end
    if team.Name == "Plumbers" then
        return "Plumbers"
    elseif team.Name == "Villians" or team.Name == "Villains" then
        return "Villains"
    end
    return team.Name
end

local function getCurrentDimension()
    return Workspace:GetAttribute("Dimension_ID") or "Prime"
end

local function isInRaidPlace()
    if Workspace:GetAttribute("Raid_Place") == true then
        return true
    end
    local pid = game.PlaceId
    return pid == FarmRaid.Data.PlaceIds.Production.Raids or pid == FarmRaid.Data.PlaceIds.Testing.Raids
end

local function isInsideSafeZone(pos)
    if isInRaidPlace() then
        return false
    end
    local dim = getCurrentDimension()
    for _, zone in ipairs(FarmRaid.Data.SafeZones) do
        if not zone.Dimension or zone.Dimension == dim then
            local localPos = zone.Zone_CF:PointToObjectSpace(pos)
            local half = zone.Zone_Size * 0.5
            if math.abs(localPos.X) <= half.X and math.abs(localPos.Y) <= half.Y and math.abs(localPos.Z) <= half.Z then
                return true, zone.Zone_ID
            end
        end
    end
    return false, nil
end

local function trackConnection(conn)
    if conn then
        table.insert(FarmRaid.State.Connections, conn)
    end
    return conn
end

local function cancelAllThreads()
    for i = #FarmRaid.State.Threads, 1, -1 do
        local th = FarmRaid.State.Threads[i]
        FarmRaid.State.Threads[i] = nil
        if th and coroutine.status(th) ~= "dead" then
            pcall(task.cancel, th)
        end
    end
end

--------------------------------------------------------------------------------
-- Universal ProximityPrompt Trigger (Mobile + PC + DeltaX safe)
--------------------------------------------------------------------------------

function FarmRaid.TriggerPrompt(prompt)
    if not (prompt and prompt:IsA("ProximityPrompt") and prompt.Enabled) then
        return false
    end
    if type(fireproximityprompt) == "function" then
        local ok = pcall(fireproximityprompt, prompt)
        if ok then
            return true
        end
    end
    local origDuration = prompt.HoldDuration
    local origDist = prompt.MaxActivationDistance
    pcall(function()
        prompt.HoldDuration = 0
        if prompt.MaxActivationDistance < 24 then
            prompt.MaxActivationDistance = 24
        end
        prompt:InputHoldBegin()
        task.wait(0.06)
        prompt:InputHoldEnd()
        prompt.HoldDuration = origDuration
        prompt.MaxActivationDistance = origDist
    end)
    return true
end

local function findNearestPrompt(rootPos, maxRadius, ancestorFilter)
    local bestPrompt = nil
    local bestDist = maxRadius or 24
    for _, obj in ipairs(Workspace:GetDescendants()) do
        if obj:IsA("ProximityPrompt") and obj.Enabled and obj.Parent then
            local matchesFilter = true
            if type(ancestorFilter) == "function" then
                matchesFilter = ancestorFilter(obj)
            end
            if matchesFilter then
                local pPos = nil
                local parent = obj.Parent
                if parent:IsA("Attachment") then
                    pPos = parent.WorldPosition
                elseif parent:IsA("BasePart") then
                    pPos = parent.Position
                elseif parent:IsA("Model") then
                    pPos = parent:GetPivot().Position
                end
                if pPos then
                    local d = (pPos - rootPos).Magnitude
                    if d <= bestDist then
                        bestDist = d
                        bestPrompt = obj
                    end
                end
            end
        end
    end
    return bestPrompt, bestDist
end

--------------------------------------------------------------------------------
-- Safe Movement, Streaming Loader, NoClip & Anti-Fall
--------------------------------------------------------------------------------

function FarmRaid.RequestStream(position, timeout)
    if not FarmRaid.Config.UseStreamingLoad or not Workspace.StreamingEnabled then
        return true
    end
    local player = getLocalPlayer()
    if not player then
        return false
    end
    local pos = typeof(position) == "CFrame" and position.Position or position
    if typeof(pos) ~= "Vector3" then
        return false
    end
    local _, _, hrp = getCharacterParts(player)
    if hrp and (hrp.Position - pos).Magnitude <= 150 then
        return true
    end
    local ok = pcall(player.RequestStreamAroundAsync, player, pos, timeout or FarmRaid.Config.StreamingTimeout or 5)
    return ok
end

local function zeroCharacterVelocity(hrp)
    if hrp and hrp:IsA("BasePart") then
        hrp.AssemblyLinearVelocity = Vector3.zero
        hrp.AssemblyAngularVelocity = Vector3.zero
    end
end

local function setTempAnchor(hrp, anchored)
    if hrp and hrp:IsA("BasePart") then
        pcall(function()
            hrp.Anchored = anchored
        end)
    end
end

function FarmRaid.CancelTween()
    if FarmRaid.State.ActiveTween then
        pcall(FarmRaid.State.ActiveTween.Cancel, FarmRaid.State.ActiveTween)
        FarmRaid.State.ActiveTween = nil
    end
    local _, _, hrp = getCharacterParts()
    if hrp and FarmRaid.State.TweenPrevAnchored ~= nil then
        setTempAnchor(hrp, FarmRaid.State.TweenPrevAnchored)
        FarmRaid.State.TweenPrevAnchored = nil
    end
end

function FarmRaid.MoveToCFrame(target, modeOverride)
    local targetCF = typeof(target) == "Vector3" and CFrame.new(target) or target
    if typeof(targetCF) ~= "CFrame" then
        return false
    end

    local player = getLocalPlayer()
    local char, hum, hrp = getCharacterParts(player)
    if not (char and hum and hrp) then
        return false
    end

    if hum.Sit then
        hum.Sit = false
    end

    local mode = modeOverride or FarmRaid.Config.MoveMode or "Tween"
    local startPos = hrp.Position
    local totalDist = (targetCF.Position - startPos).Magnitude

    if totalDist <= 3 then
        zeroCharacterVelocity(hrp)
        char:PivotTo(targetCF)
        return true
    end

    -- Pre-stream long distances to sync with StreamingFallGuard
    if totalDist > 150 then
        zeroCharacterVelocity(hrp)
        FarmRaid.RequestStream(targetCF.Position, FarmRaid.Config.StreamingTimeout)
        char, hum, hrp = getCharacterParts(player)
        if not (char and hrp) then
            return false
        end
    end

    if mode == "Instant" then
        zeroCharacterVelocity(hrp)
        char:PivotTo(targetCF)
        zeroCharacterVelocity(hrp)
        return true
    end

    if mode == "StepCFrame" then
        local stepSize = math.max(8, tonumber(FarmRaid.Config.StepSize) or 48)
        local stepDelay = math.max(0.01, tonumber(FarmRaid.Config.StepDelay) or 0.04)
        local steps = math.max(1, math.ceil(totalDist / stepSize))
        local rot = targetCF.Rotation

        for i = 1, steps do
            if not FarmRaid.State.Running and modeOverride == nil then
                break
            end
            char, hum, hrp = getCharacterParts(player)
            if not (char and hrp) then
                return false
            end
            local alpha = i / steps
            local nextPos = startPos:Lerp(targetCF.Position, alpha)
            if i % 4 == 0 then
                FarmRaid.RequestStream(nextPos, 3)
            end
            zeroCharacterVelocity(hrp)
            char:PivotTo(CFrame.new(nextPos) * rot)
            task.wait(stepDelay)
        end

        char, hum, hrp = getCharacterParts(player)
        if char and hrp then
            zeroCharacterVelocity(hrp)
            char:PivotTo(targetCF)
            return true
        end
        return false
    end

    -- Default: Tween (anchored in transit & chunked across long distances so streaming loads safely)
    FarmRaid.CancelTween()
    local speed = math.max(30, tonumber(FarmRaid.Config.TweenSpeed) or 240)
    local chunkMax = math.max(150, tonumber(FarmRaid.Config.ChunkMaxDistance) or 450)
    local rot = targetCF.Rotation
    local wasAnchored = hrp.Anchored
    FarmRaid.State.TweenPrevAnchored = wasAnchored
    setTempAnchor(hrp, true)

    local function runSingleTween(destCF)
        local segDist = (destCF.Position - hrp.Position).Magnitude
        local duration = math.max(0.05, segDist / speed)
        local tween = TweenService:Create(hrp, TweenInfo.new(duration, Enum.EasingStyle.Linear), {
            CFrame = destCF,
        })
        FarmRaid.State.ActiveTween = tween
        tween:Play()
        local finished = false
        local conn = tween.Completed:Connect(function()
            finished = true
        end)
        while not finished and tween.PlaybackState == Enum.PlaybackState.Playing do
            if (not FarmRaid.State.Running and modeOverride == nil) or not (hrp and hrp.Parent) then
                pcall(tween.Cancel, tween)
                break
            end
            zeroCharacterVelocity(hrp)
            task.wait(0.05)
        end
        conn:Disconnect()
        if FarmRaid.State.ActiveTween == tween then
            FarmRaid.State.ActiveTween = nil
        end
    end

    if totalDist <= chunkMax then
        runSingleTween(targetCF)
    else
        local chunks = math.max(2, math.ceil(totalDist / chunkMax))
        for i = 1, chunks do
            if not FarmRaid.State.Running and modeOverride == nil then
                break
            end
            char, hum, hrp = getCharacterParts(player)
            if not (char and hrp) then
                break
            end
            local waypoint = CFrame.new(startPos:Lerp(targetCF.Position, i / chunks)) * rot
            FarmRaid.RequestStream(waypoint.Position, 3)
            runSingleTween(waypoint)
        end
    end

    char, hum, hrp = getCharacterParts(player)
    if char and hrp then
        setTempAnchor(hrp, wasAnchored)
        FarmRaid.State.TweenPrevAnchored = nil
        zeroCharacterVelocity(hrp)
        char:PivotTo(targetCF)
        return true
    end
    FarmRaid.State.TweenPrevAnchored = nil
    return false
end

function FarmRaid.TeleportTo(keyOrCFrame, modeOverride)
    local destCF = nil
    if typeof(keyOrCFrame) == "CFrame" then
        destCF = keyOrCFrame
    elseif typeof(keyOrCFrame) == "Vector3" then
        destCF = CFrame.new(keyOrCFrame)
    elseif type(keyOrCFrame) == "string" then
        if FarmRaid.Data.Teleports.IslandsAndLandmarks[keyOrCFrame] then
            destCF = FarmRaid.Data.Teleports.IslandsAndLandmarks[keyOrCFrame]
        elseif FarmRaid.Data.Missions[keyOrCFrame] then
            destCF = FarmRaid.Data.Missions[keyOrCFrame].Location
        else
            for _, boss in ipairs(FarmRaid.Data.WorldBosses) do
                if boss.Name == keyOrCFrame or boss.Key == keyOrCFrame then
                    destCF = boss.SpawnCF
                    break
                end
            end
            if not destCF then
                for _, ev in ipairs(FarmRaid.Data.TeamEvents) do
                    if ev.Name == keyOrCFrame then
                        destCF = ev.Waypoint
                        break
                    end
                end
            end
            if not destCF then
                for _, charm in ipairs(FarmRaid.Data.BezelCharms) do
                    if charm.Name == keyOrCFrame or charm.Item == keyOrCFrame then
                        destCF = CFrame.new(charm.Position)
                        break
                    end
                end
            end
            if not destCF then
                for _, npc in ipairs(FarmRaid.GetLiveNPCs()) do
                    if npc.Name == keyOrCFrame then
                        destCF = npc.CFrame
                        break
                    end
                end
            end
        end
    end

    if not destCF then
        return false, "Unknown teleport target"
    end
    return FarmRaid.MoveToCFrame(destCF, modeOverride or FarmRaid.Config.MoveMode)
end

local function restoreCollisions()
    for part, origCollide in pairs(FarmRaid.State.SavedCollideParts) do
        if part and part.Parent and part:IsA("BasePart") then
            pcall(function()
                part.CanCollide = origCollide
            end)
        end
        FarmRaid.State.SavedCollideParts[part] = nil
    end
end

function FarmRaid.SetNoClip(enabled)
    FarmRaid.Config.NoClip = enabled == true
    if not FarmRaid.Config.NoClip then
        restoreCollisions()
    end
end

function FarmRaid.SetAntiFall(enabled)
    FarmRaid.Config.AntiFall = enabled == true
    if not FarmRaid.Config.AntiFall and FarmRaid.State.SafetyPlatform then
        pcall(FarmRaid.State.SafetyPlatform.Destroy, FarmRaid.State.SafetyPlatform)
        FarmRaid.State.SafetyPlatform = nil
    end
end

local function stepMovementGuards(dt)
    local player = getLocalPlayer()
    local char, hum, hrp = getCharacterParts(player)
    if not (char and hum and hrp) then
        return
    end

    -- NoClip handling (also active smoothly while Farm / Raid / Tween holds character in air)
    local activeFlyMove = FarmRaid.Config.NoClip
        or (FarmRaid.State.Running and (FarmRaid.Config.FarmEnabled or FarmRaid.Config.AutoRaidEnabled or FarmRaid.Config.AutoWorldBossEnabled))

    if FarmRaid.State.Running and FarmRaid.State.ActiveTarget and FarmRaid.Config.HoverFreezeVelocity then
        zeroCharacterVelocity(hrp)
    end

    if FarmRaid.Config.NoClip then
        for _, part in ipairs(char:GetDescendants()) do
            if part:IsA("BasePart") then
                if FarmRaid.State.SavedCollideParts[part] == nil then
                    FarmRaid.State.SavedCollideParts[part] = part.CanCollide
                end
                part.CanCollide = false
            end
        end
    elseif next(FarmRaid.State.SavedCollideParts) ~= nil then
        restoreCollisions()
    end

    -- Anti-Fall & Streaming Void Protection (respects subterranean Ledgerdomain/Caverns Y levels)
    if FarmRaid.Config.AntiFall and not activeFlyMove then
        local rayParams = RaycastParams.new()
        rayParams.FilterType = Enum.RaycastFilterType.Exclude
        rayParams.FilterDescendantsInstances = { char }
        rayParams.RespectCanCollide = true

        local groundHit = Workspace:Raycast(hrp.Position, Vector3.new(0, -18, 0), rayParams)
        if groundHit then
            FarmRaid.State.LastSafeCFrame = hrp.CFrame
            FarmRaid.State.VoidFallTimer = 0
        else
            local vel = hrp.AssemblyLinearVelocity
            local deepVoidY = (Workspace.FallenPartsDestroyHeight or -500) + 120
            local farHit = Workspace:Raycast(hrp.Position, Vector3.new(0, -600, 0), rayParams)

            if hrp.Position.Y <= deepVoidY or (not farHit and vel.Y < -85) then
                FarmRaid.State.VoidFallTimer = FarmRaid.State.VoidFallTimer + dt
                if FarmRaid.State.VoidFallTimer >= 1.2 then
                    FarmRaid.State.VoidFallTimer = 0
                    FarmRaid.RequestStream(hrp.Position, 4)
                    if hrp.Position.Y <= deepVoidY and FarmRaid.State.LastSafeCFrame then
                        zeroCharacterVelocity(hrp)
                        char:PivotTo(FarmRaid.State.LastSafeCFrame + Vector3.new(0, 4, 0))
                    else
                        zeroCharacterVelocity(hrp)
                        local plat = FarmRaid.State.SafetyPlatform
                        if not (plat and plat.Parent) then
                            plat = Instance.new("Part")
                            plat.Name = "__OmniX_SafeFloor"
                            plat.Anchored = true
                            plat.CanCollide = true
                            plat.Transparency = 1
                            plat.Size = Vector3.new(20, 1, 20)
                            plat.Parent = Workspace
                            FarmRaid.State.SafetyPlatform = plat
                        end
                        plat.CFrame = CFrame.new(hrp.Position - Vector3.new(0, (hum.HipHeight or 2) + (hrp.Size.Y * 0.5) + 0.6, 0))
                    end
                end
            else
                FarmRaid.State.VoidFallTimer = 0
            end
        end
    end
end

--------------------------------------------------------------------------------
-- Live World Introspection & Teleport Lists (NPCs, Chests, Zones)
--------------------------------------------------------------------------------

function FarmRaid.GetLiveNPCs()
    local list = {}
    local npcsFolder = Workspace:FindFirstChild("NPCS")
    if not npcsFolder then
        return list
    end
    for _, npcFolder in ipairs(npcsFolder:GetChildren()) do
        local model = npcFolder:IsA("Model") and npcFolder or npcFolder:FindFirstChild("Character") or npcFolder:FindFirstChildWhichIsA("Model")
        local cf = nil
        if model and model:IsA("Model") then
            local hrp = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
            cf = hrp and hrp.CFrame or model:GetPivot()
        elseif npcFolder:IsA("BasePart") then
            cf = npcFolder.CFrame
        end
        if cf and cf.Position.Magnitude > 0.1 then
            local prompt = npcFolder:FindFirstChildWhichIsA("ProximityPrompt", true)
            table.insert(list, {
                Name = npcFolder.Name,
                Instance = npcFolder,
                CFrame = cf,
                Prompt = prompt,
            })
        end
    end
    table.sort(list, function(a, b)
        return a.Name < b.Name
    end)
    return list
end

function FarmRaid.GetLiveZones()
    local list = {}
    local world = Workspace:FindFirstChild("World")
    local map = world and world:FindFirstChild("Map")
    if not map then
        return list
    end
    for _, zone in ipairs(map:GetChildren()) do
        local cf = nil
        if zone:IsA("Model") then
            cf = zone:GetPivot()
        elseif zone:IsA("BasePart") then
            cf = zone.CFrame
        else
            local firstModel = zone:FindFirstChildWhichIsA("Model")
            local firstPart = zone:FindFirstChildWhichIsA("BasePart", true)
            if firstModel then
                cf = firstModel:GetPivot()
            elseif firstPart then
                cf = firstPart.CFrame
            end
        end
        if cf and cf.Position.Magnitude > 0.1 then
            table.insert(list, {
                Name = zone.Name,
                CFrame = cf,
            })
        end
    end
    return list
end

function FarmRaid.GetLiveChests()
    local list = {}
    local world = Workspace:FindFirstChild("World")
    local map = world and world:FindFirstChild("Map")
    local root = map or Workspace
    for _, obj in ipairs(root:GetDescendants()) do
        if obj:IsA("ProximityPrompt") and obj.Enabled and obj.Parent then
            local lname = string.lower(obj.Parent.Name)
            local lobj = string.lower(obj.ObjectText or "")
            local lparent = obj.Parent.Parent and string.lower(obj.Parent.Parent.Name) or ""
            if string.find(lname, "chest") or string.find(lobj, "chest") or string.find(lname, "bau") or string.find(lparent, "chest") then
                local part = obj.Parent:IsA("BasePart") and obj.Parent or obj:FindFirstAncestorWhichIsA("BasePart")
                local cf = part and part.CFrame or (obj.Parent:IsA("Attachment") and CFrame.new(obj.Parent.WorldPosition))
                if cf then
                    table.insert(list, {
                        Name = obj.Parent.Name,
                        Prompt = obj,
                        CFrame = cf,
                    })
                end
            end
        end
    end
    return list
end

function FarmRaid.GetMissionList()
    local list = {}
    for _, m in pairs(FarmRaid.Data.Missions) do
        table.insert(list, m)
    end
    table.sort(list, function(a, b)
        if (a.Lv_Min or 0) ~= (b.Lv_Min or 0) then
            return (a.Lv_Min or 0) < (b.Lv_Min or 0)
        end
        return tostring(a.Key) < tostring(b.Key)
    end)
    return list
end

function FarmRaid.GetActiveWorldBosses()
    local bosses = FarmRaid.ScanEnemies({
        OnlyWorldBoss = true,
        RespectSafeZones = false,
    })
    FarmRaid.State.ActiveWorldBosses = bosses
    return bosses
end

function FarmRaid.GetTeleportNames(category)
    local names = {}
    if category == "Missions" then
        for k in pairs(FarmRaid.Data.Missions) do
            table.insert(names, k)
        end
    elseif category == "WorldBosses" then
        for _, b in ipairs(FarmRaid.Data.WorldBosses) do
            if b.SpawnCF then
                table.insert(names, b.Name)
            end
        end
    elseif category == "TeamEvents" then
        for _, ev in ipairs(FarmRaid.Data.TeamEvents) do
            table.insert(names, ev.Name)
        end
    elseif category == "BezelCharms" then
        for _, c in ipairs(FarmRaid.Data.BezelCharms) do
            table.insert(names, c.Name)
        end
    elseif category == "NPCs" then
        for _, npc in ipairs(FarmRaid.GetLiveNPCs()) do
            table.insert(names, npc.Name)
        end
    else
        for name in pairs(FarmRaid.Data.Teleports.IslandsAndLandmarks) do
            table.insert(names, name)
        end
    end
    table.sort(names)
    return names
end

--------------------------------------------------------------------------------
-- Enemy Scanning, Positioning & Combat Hook
--------------------------------------------------------------------------------

local function extractEnemyData(container)
    if not (container and container.Parent) then
        return nil
    end

    local isWall = container:GetAttribute("Incendio_Parede") == true
    local model = container:IsA("Model") and container or container:FindFirstChild("Character")
    if isWall then
        local wallPart = container:IsA("BasePart") and container or container:FindFirstChildWhichIsA("BasePart", true)
        if wallPart and container:GetAttribute("CanDamaged") ~= false then
            return {
                Container = container,
                Model = model or container,
                Humanoid = nil,
                Root = wallPart,
                Name = container.Name,
                NPCFunction = "Cracked Wall",
                Level = 1,
                Health = 1,
                MaxHealth = 1,
                IsWorldBoss = false,
                IsDummy = false,
                IsWall = true,
                Team = "Object",
            }
        end
        return nil
    end

    if container:GetAttribute("CanDamaged") == false then
        return nil
    end
    if not (model and model:IsA("Model")) then
        return nil
    end

    local hum = model:FindFirstChildOfClass("Humanoid")
    local root = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
    if not (hum and root and root:IsA("BasePart") and hum.Health > 0) then
        return nil
    end

    local className = tostring(container:GetAttribute("Class") or model:GetAttribute("Class") or "")
    local isDummy = className == "Dummy Test" or string.sub(container.Name, 1, 5) == "Dummy"
    local isWorldBoss = container:GetAttribute("IsWorldBoss") == true or model:GetAttribute("IsWorldBoss") == true
    local level = tonumber(container:GetAttribute("Level")) or tonumber(model:GetAttribute("Level")) or 0

    return {
        Container = container,
        Model = model,
        Humanoid = hum,
        Root = root,
        Name = container.Name,
        NPCFunction = tostring(container:GetAttribute("NPC_Function") or ""),
        Level = level,
        Health = hum.Health,
        MaxHealth = hum.MaxHealth,
        IsWorldBoss = isWorldBoss,
        IsDummy = isDummy,
        IsWall = false,
        Team = tostring(container:GetAttribute("Team") or ""),
        ActiveMission = tostring(container:GetAttribute("ActiveMission") or "None"),
    }
end

function FarmRaid.ScanEnemies(opts)
    if type(opts) ~= "table" then
        opts = {}
    end
    local enemysFolder = Workspace:FindFirstChild("Enemys")
    if not enemysFolder then
        return {}
    end

    local _, _, myHrp = getCharacterParts()
    local myPos = myHrp and myHrp.Position or Vector3.zero
    local respectSafe = opts.RespectSafeZones
    if respectSafe == nil then
        respectSafe = FarmRaid.Config.RespectSafeZones
    end

    local results = {}
    for _, child in ipairs(enemysFolder:GetChildren()) do
        local info = extractEnemyData(child)
        if info then
            local skip = false
            if info.IsWall and not opts.IncludeWalls then
                skip = true
            elseif info.IsDummy and not opts.IncludeDummy then
                skip = true
            elseif opts.OnlyWorldBoss and not info.IsWorldBoss then
                skip = true
            elseif opts.NameFilter and opts.NameFilter ~= "" and opts.NameFilter ~= "Any" then
                local nf = string.lower(opts.NameFilter)
                if not string.find(string.lower(info.Name), nf, 1, true)
                    and not string.find(string.lower(info.NPCFunction), nf, 1, true) then
                    skip = true
                end
            end

            if not skip then
                local inSafe = respectSafe and not info.IsWall and isInsideSafeZone(info.Root.Position)
                if not inSafe then
                    info.Distance = (info.Root.Position - myPos).Magnitude
                    table.insert(results, info)
                end
            end
        end
    end
    return results
end

function FarmRaid.GetBestEnemy(opts)
    opts = opts or {}
    local mode = opts.Mode or FarmRaid.Config.FarmMode or "Nearest"
    local list = FarmRaid.ScanEnemies({
        IncludeDummy = opts.IncludeDummy or FarmRaid.Config.TargetDummy or mode == "Dummy",
        IncludeWalls = opts.IncludeWalls or FarmRaid.Config.IncludeDestructibleWalls,
        OnlyWorldBoss = opts.OnlyWorldBoss or mode == "Boss",
        NameFilter = opts.NameFilter or (mode == "Selected" and FarmRaid.Config.SelectedEnemy or nil),
        RespectSafeZones = opts.RespectSafeZones,
    })

    if #list == 0 then
        return nil
    end

    if mode == "Dummy" then
        for i = #list, 1, -1 do
            if not list[i].IsDummy then
                table.remove(list, i)
            end
        end
        if #list == 0 then
            return nil
        end
    end

    table.sort(list, function(a, b)
        if mode == "LowestLevel" then
            if a.Level ~= b.Level then
                return a.Level < b.Level
            end
            return a.Distance < b.Distance
        elseif mode == "LowestHP" then
            if a.Health ~= b.Health then
                return a.Health < b.Health
            end
            return a.Distance < b.Distance
        elseif mode == "Boss" then
            if a.IsWorldBoss ~= b.IsWorldBoss then
                return a.IsWorldBoss
            end
            return a.Distance < b.Distance
        end
        return a.Distance < b.Distance
    end)

    return list[1]
end

function FarmRaid.GetEnemyNames()
    local seen = {}
    local names = {}
    local enemysFolder = Workspace:FindFirstChild("Enemys")
    if enemysFolder then
        for _, child in ipairs(enemysFolder:GetChildren()) do
            if not seen[child.Name] then
                seen[child.Name] = true
                table.insert(names, child.Name)
            end
        end
    end
    table.sort(names)
    return names
end

function FarmRaid.ComputeFarmCFrame(targetRoot)
    local dist = math.max(2, tonumber(FarmRaid.Config.FarmDistance) or 7)
    local mode = FarmRaid.Config.PositionMode or "Above"
    local tCF = targetRoot.CFrame
    local tPos = targetRoot.Position
    local hoverPos

    if mode == "Behind" then
        hoverPos = tPos - tCF.LookVector * dist
    elseif mode == "Below" then
        hoverPos = tPos - Vector3.new(0, dist, 0)
    elseif mode == "Front" then
        hoverPos = tPos + tCF.LookVector * dist
    else
        hoverPos = tPos + Vector3.new(0, dist, 0)
    end

    return CFrame.lookAt(hoverPos, tPos)
end

function FarmRaid.DoAttack(targetInfo)
    if not targetInfo or not targetInfo.Root then
        return
    end
    local now = os.clock()
    local interval = math.max(0.05, tonumber(FarmRaid.Config.AttackInterval) or 0.14)
    if now - FarmRaid.State.LastAttackTime < interval then
        return
    end
    FarmRaid.State.LastAttackTime = now

    if type(FarmRaid.Config.AttackCallback) == "function" then
        local ok, err = pcall(FarmRaid.Config.AttackCallback, targetInfo.Model, targetInfo.Root, targetInfo.Container)
        if ok then
            return
        else
            warn("[FarmRaid] AttackCallback error:", err)
        end
    end

    if not FarmRaid.Config.AutoAttackFallback then
        return
    end

    -- Check equipped weapon via StatusEffect General attributes
    local player = getLocalPlayer()
    local actualSword = resolvePath(player, "atributos", "General", "Actual_Sword")
    local useSword = actualSword and actualSword.Value ~= nil and actualSword.Value ~= "" and actualSword.Value ~= "None"

    if useSword then
        local swordRemote = getRemote("Character", "PVP", "Sword_Attack")
        if swordRemote and swordRemote:IsA("RemoteFunction") then
            task.spawn(function()
                pcall(swordRemote.InvokeServer, swordRemote, 1)
            end)
            return
        end
    end

    local punchRemote = getRemote("Character", "PVP", "Punch")
    if punchRemote and punchRemote:IsA("RemoteFunction") then
        task.spawn(function()
            pcall(punchRemote.InvokeServer, punchRemote, 1)
        end)
    end
end

local function engageTarget(targetInfo, label)
    if not targetInfo or not targetInfo.Root or not targetInfo.Root.Parent then
        return false
    end
    FarmRaid.State.ActiveTarget = targetInfo
    setStatus(label or ("Engaging " .. tostring(targetInfo.Name)))

    local hoverCF = FarmRaid.ComputeFarmCFrame(targetInfo.Root)
    local _, _, hrp = getCharacterParts()
    if not hrp then
        return false
    end

    local dist = (hrp.Position - hoverCF.Position).Magnitude
    if dist > 28 then
        FarmRaid.MoveToCFrame(hoverCF)
    else
        local char = getLocalPlayer().Character
        if char and char.Parent then
            if FarmRaid.Config.HoverFreezeVelocity then
                zeroCharacterVelocity(hrp)
            end
            char:PivotTo(hoverCF)
        end
    end

    if targetInfo.Humanoid and targetInfo.Humanoid.Health <= 0 then
        return false
    end
    FarmRaid.DoAttack(targetInfo)
    return true
end

--------------------------------------------------------------------------------
-- Auto Quest & Dialogue Helpers
--------------------------------------------------------------------------------

local function fireUIManager(channel, action, ...)
    local rem = getRemote("UIManager", channel)
    if rem and rem:IsA("RemoteEvent") then
        local args = { ... }
        return pcall(function()
            rem:FireServer(action, table.unpack(args))
        end)
    end
    return false
end

function FarmRaid.SyncQuests()
    FarmRaid.State.LastQuestSync = os.clock()
    return fireUIManager("Quests", "Sync")
end

function FarmRaid.AcceptQuest(questId)
    if type(questId) ~= "string" then
        return false
    end
    return fireUIManager("Quests", "Accept", questId)
end

function FarmRaid.ClaimQuest(questId)
    if type(questId) ~= "string" then
        return false
    end
    return fireUIManager("Quests", "Claim", questId)
end

function FarmRaid.TrackQuest(questId, tracked)
    if type(questId) ~= "string" then
        return false
    end
    return fireUIManager("Quests", "Track", questId, tracked ~= false)
end

function FarmRaid.TalkQuestGiver(giverId)
    if type(giverId) ~= "string" then
        return false
    end
    return fireUIManager("Quests", "Talk", giverId)
end

function FarmRaid.ChooseDialogue(choice)
    return fireUIManager("Dialogues", "Choose", choice or 1)
end

local function getQuestModule()
    local mod = resolvePath(ReplicatedStorage, "Modules", "MissionFunction", "Quests")
    if mod then
        local ok, res = pcall(require, mod)
        if ok and type(res) == "table" then
            return res
        end
    end
    return nil
end

local function getQuestUIManagerState()
    local mod = resolvePath(ReplicatedStorage, "Modules", "UIManager", "Quests")
    if mod then
        local ok, res = pcall(require, mod)
        if ok and type(res) == "table" and type(res.State) == "table" then
            FarmRaid.State.QuestState = res.State
            return res.State
        end
    end
    return FarmRaid.State.QuestState
end

local function stepAutoQuest()
    local now = os.clock()
    local qState = getQuestUIManagerState()
    if not qState or (now - FarmRaid.State.LastQuestSync >= (FarmRaid.Config.AutoSyncInterval or 4)) then
        FarmRaid.SyncQuests()
        if not qState then
            return false
        end
    end

    local questsMod = getQuestModule()
    local activeMap = qState.Active or {}

    -- 1. Auto Claim ready quests
    if FarmRaid.Config.AutoTurnIn then
        for questId, qData in pairs(activeMap) do
            if type(qData) == "table" and qData.Ready == true then
                setStatus("Claiming Quest: " .. tostring(questId))
                FarmRaid.ClaimQuest(questId)
                task.wait(0.25)
                return true
            end
        end
    end

    -- 2. Auto Accept Preferred or Available Quest if none active
    local activeCount = 0
    local chosenQuestId = nil
    for questId in pairs(activeMap) do
        activeCount = activeCount + 1
        if FarmRaid.Config.PreferredQuestId and questId == FarmRaid.Config.PreferredQuestId then
            chosenQuestId = questId
        elseif not chosenQuestId then
            chosenQuestId = questId
        end
    end

    if not chosenQuestId and FarmRaid.Config.AutoAcceptNext and activeCount < 6 then
        local targetToAccept = FarmRaid.Config.PreferredQuestId
        if not targetToAccept and questsMod and type(questsMod.List) == "table" and type(questsMod.Status) == "function" then
            local evalState = {
                Active = qState.Active or {},
                Completed = qState.Completed or {},
                Now = qState.Now,
                Level = qState.Level or getPlayerLevel(),
                Team = qState.Team or getPlayerTeamName(),
                Class = qState.Class,
                Flags = qState.Flags,
                Items = qState.Items,
            }
            local candidates = {}
            for qId in pairs(questsMod.List) do
                local okSt, st = pcall(questsMod.Status, qId, evalState)
                if okSt and st == "Available" then
                    table.insert(candidates, qId)
                end
            end
            if #candidates > 0 then
                pcall(questsMod.Sort, candidates)
                targetToAccept = candidates[1]
            end
        end
        if targetToAccept then
            setStatus("Accepting Quest: " .. tostring(targetToAccept))
            FarmRaid.AcceptQuest(targetToAccept)
            task.wait(0.25)
            return true
        end
    end

    if not (chosenQuestId and questsMod and type(questsMod.List) == "table") then
        return false
    end

    local qDef = questsMod.List[chosenQuestId]
    local qProgress = activeMap[chosenQuestId]
    if not qDef or not qDef.Objectives then
        return false
    end

    -- Find first incomplete objective
    local nextObj = nil
    local counts = type(qProgress) == "table" and (qProgress.Objectives or qProgress.Progress or {}) or {}
    for idx, obj in ipairs(qDef.Objectives) do
        local needed = obj.Amount or 1
        local cur = tonumber(counts[idx]) or 0
        if cur < needed then
            nextObj = obj
            break
        end
    end

    if not nextObj then
        return false
    end

    local oType = nextObj.Type
    if oType == "Talk" and nextObj.Target then
        local giver = FarmRaid.Data.QuestGivers[nextObj.Target]
        if giver then
            for _, npc in ipairs(FarmRaid.GetLiveNPCs()) do
                if npc.Name == giver.NPC then
                    FarmRaid.MoveToCFrame(npc.CFrame * CFrame.new(0, 0, 4))
                    if npc.Prompt then
                        FarmRaid.TriggerPrompt(npc.Prompt)
                    end
                    break
                end
            end
            if giver.FallbackCF then
                FarmRaid.MoveToCFrame(giver.FallbackCF * CFrame.new(0, 0, 4))
            end
        end
        setStatus("Talking to " .. tostring(nextObj.Target))
        FarmRaid.TalkQuestGiver(nextObj.Target)
        if FarmRaid.Config.AutoDialogues then
            task.wait(0.2)
            FarmRaid.ChooseDialogue(1)
        end
        task.wait(0.25)
        return true
    elseif oType == "Reach" and typeof(nextObj.Position) == "Vector3" then
        setStatus("Reaching " .. tostring(nextObj.Place or chosenQuestId))
        FarmRaid.MoveToCFrame(CFrame.new(nextObj.Position + Vector3.new(0, 3, 0)))
        return true
    elseif oType == "Kill" then
        local enemy = FarmRaid.GetBestEnemy({ NameFilter = nextObj.Target })
        if enemy then
            return engageTarget(enemy, "Quest Kill: " .. tostring(enemy.Name))
        elseif typeof(nextObj.Position) == "Vector3" then
            setStatus("Moving to Kill zone: " .. tostring(nextObj.Place or nextObj.Target))
            FarmRaid.MoveToCFrame(CFrame.new(nextObj.Position + Vector3.new(0, 6, 0)))
            return true
        end
    elseif oType == "Boss" then
        local boss = FarmRaid.GetBestEnemy({ OnlyWorldBoss = true, NameFilter = nextObj.Target })
        if boss then
            return engageTarget(boss, "Quest Boss: " .. tostring(boss.Name))
        end
    elseif oType == "Action" and typeof(nextObj.Position) == "Vector3" then
        local tStr = tostring(nextObj.Target or "")
        if string.sub(tStr, 1, 5) == "Raid_" and not isInRaidPlace() then
            local missionKey = string.sub(tStr, 6)
            if FarmRaid.Data.Missions[missionKey] then
                FarmRaid.QueueMission(missionKey, FarmRaid.Config.SessionMode)
                return true
            end
        end
        setStatus("Quest Objective: " .. tostring(nextObj.Text or tStr))
        FarmRaid.MoveToCFrame(CFrame.new(nextObj.Position + Vector3.new(0, 3, 0)))
        local _, _, hrp = getCharacterParts()
        if hrp then
            local prompt = findNearestPrompt(hrp.Position, FarmRaid.Config.PromptFireRadius)
            if prompt then
                FarmRaid.TriggerPrompt(prompt)
            end
        end
        return true
    end

    return false
end

--------------------------------------------------------------------------------
-- Auto World Boss & Team Events
--------------------------------------------------------------------------------

function FarmRaid.GetActiveTeamEvents()
    local active = {}
    local evWarner = getRemote("UI", "Event_Warner")
    if not evWarner then
        return active
    end
    local dim = getCurrentDimension()
    for _, ev in ipairs(FarmRaid.Data.TeamEvents) do
        if ev.Dimension == dim and evWarner:GetAttribute("Active_" .. tostring(ev.Id)) ~= nil then
            table.insert(active, ev)
        end
    end
    FarmRaid.State.ActiveTeamEvents = active
    return active
end

local function stepWorldBoss()
    local targetFilter = FarmRaid.Config.SelectedWorldBoss
    local boss = FarmRaid.GetBestEnemy({
        OnlyWorldBoss = true,
        NameFilter = (targetFilter and targetFilter ~= "Any") and targetFilter or nil,
        RespectSafeZones = false,
    })

    if boss then
        return engageTarget(boss, ("Fighting World Boss: %s (Lv.%d)"):format(boss.Name, boss.Level))
    end

    -- Optionally wait near selected boss spawn pad
    if FarmRaid.Config.WaitAtBossSpawn and targetFilter and targetFilter ~= "Any" then
        for _, info in ipairs(FarmRaid.Data.WorldBosses) do
            if (info.Name == targetFilter or info.Key == targetFilter) and info.SpawnCF then
                local _, _, hrp = getCharacterParts()
                if hrp and (hrp.Position - info.SpawnCF.Position).Magnitude > 40 then
                    setStatus("Moving to Boss Spawn: " .. info.Name)
                    FarmRaid.MoveToCFrame(info.SpawnCF * CFrame.new(0, 6, 0))
                else
                    setStatus("Waiting for World Boss: " .. info.Name)
                end
                return true
            end
        end
    end

    return false
end

local function isEventSelected(evId)
    local sel = FarmRaid.Config.SelectedTeamEvents
    if sel == nil then
        return true
    end
    if type(sel) == "number" then
        return sel == evId
    end
    if type(sel) == "table" then
        return sel[evId] == true
    end
    return true
end

local function stepTeamEvent()
    local activeList = FarmRaid.GetActiveTeamEvents()
    if #activeList == 0 then
        return false
    end

    local chosen = nil
    local myTeam = getPlayerTeamName()
    for _, ev in ipairs(activeList) do
        if isEventSelected(ev.Id) then
            if ev.Team == myTeam then
                chosen = ev
                break
            elseif not chosen then
                chosen = ev
            end
        end
    end

    if not chosen then
        return false
    end

    local _, _, hrp = getCharacterParts()
    if hrp and (hrp.Position - chosen.Waypoint.Position).Magnitude > 140 then
        setStatus("Moving to Team Event: " .. chosen.Name)
        FarmRaid.MoveToCFrame(chosen.Waypoint * CFrame.new(0, 4, 0))
        return true
    end

    -- First engage enemies near the event location
    local nearbyEnemy = FarmRaid.GetBestEnemy({ IncludeWalls = true })
    if nearbyEnemy and nearbyEnemy.Distance <= 260 then
        return engageTarget(nearbyEnemy, ("Event %s -> %s"):format(chosen.Name, nearbyEnemy.Name))
    end

    -- Otherwise check nearby event ProximityPrompts (Bombs, Hostages, Detonator, Incursean Mothership, etc.)
    if hrp then
        local prompt = findNearestPrompt(hrp.Position, 180, function(p)
            local pName = p.Parent and p.Parent.Name or ""
            return not string.find(pName, "House") and not string.find(p:GetFullName(), "NPCS")
        end)
        if prompt then
            local pPos = prompt.Parent:IsA("Attachment") and prompt.Parent.WorldPosition
                or (prompt.Parent:IsA("BasePart") and prompt.Parent.Position or hrp.Position)
            if (pPos - hrp.Position).Magnitude > 12 then
                FarmRaid.MoveToCFrame(CFrame.new(pPos + Vector3.new(0, 3, 0)))
            end
            setStatus("Interacting Event Prompt: " .. tostring(prompt.ObjectText ~= "" and prompt.ObjectText or chosen.Name))
            FarmRaid.TriggerPrompt(prompt)
            return true
        end
    end

    return false
end

--------------------------------------------------------------------------------
-- Story / Side Events & Workspace Chests
--------------------------------------------------------------------------------

local function isBitSet(mask, index)
    if type(mask) ~= "number" or not index then
        return false
    end
    return bit32.band(mask, bit32.lshift(1, index - 1)) ~= 0
end

local function ensureMorphAlien(alienName)
    local player = getLocalPlayer()
    local char = player and player.Character
    if char and string.lower(tostring(char:GetAttribute("Alien") or "")) == string.lower(alienName) then
        return true
    end
    local morphRemote = getRemote("Character", "Morph", "AlienMorph")
    if morphRemote and morphRemote:IsA("RemoteFunction") then
        local ok = pcall(morphRemote.InvokeServer, morphRemote, alienName, 0.3)
        if ok then
            task.wait(0.45)
        end
        return ok
    end
    return false
end

local function stepBezelCharms()
    if getCurrentDimension() ~= "Prime" then
        return false
    end
    local player = getLocalPlayer()
    if player:GetAttribute("BezelQuest") ~= true then
        return false
    end

    local bitmask = player:GetAttribute("BezelPegos")
    local inv = player:FindFirstChild("Inventory")
    local world = Workspace:FindFirstChild("World")
    local bezelFolder = world and world:FindFirstChild("Bezel_Charms")

    for _, charm in ipairs(FarmRaid.Data.BezelCharms) do
        local collected = isBitSet(bitmask, charm.Indice) or (inv and inv:FindFirstChild(charm.Item) ~= nil)
        if not collected then
            setStatus("Collecting Bezel Charm: " .. charm.Name .. " (" .. charm.Planet .. ")")
            FarmRaid.MoveToCFrame(CFrame.new(charm.Position + Vector3.new(0, 4, 0)))
            task.wait(0.25)

            if not bezelFolder then
                world = Workspace:FindFirstChild("World")
                bezelFolder = world and world:FindFirstChild("Bezel_Charms")
            end
            if bezelFolder then
                for _, model in ipairs(bezelFolder:GetChildren()) do
                    if model:GetAttribute("Item") == charm.Item or tonumber(model:GetAttribute("Indice")) == charm.Indice then
                        local prompt = model:FindFirstChildWhichIsA("ProximityPrompt", true)
                        if prompt then
                            FarmRaid.TriggerPrompt(prompt)
                        end
                    end
                end
            end
            return true
        end
    end
    return false
end

local function stepMaxRV()
    if getCurrentDimension() ~= "Prime" then
        return false
    end
    local player = getLocalPlayer()
    local rvRemote = getRemote("Historia", "MaxRV")
    if not rvRemote then
        return false
    end

    local stepNum = tonumber(player:GetAttribute("MaxRV_Passo")) or 0
    if stepNum <= 0 then
        return false
    end

    local spots = FarmRaid.Data.StorySpots.MaxRV
    if stepNum == 1 or stepNum == 2 then
        local carry = player:GetAttribute("MaxRV_Carry") == true
        local itemId = player:GetAttribute("MaxRV_Item")
        local spotVec = player:GetAttribute("MaxRV_Spot")

        if carry then
            setStatus("MaxRV: Delivering belonging to Grandpa Max")
            FarmRaid.MoveToCFrame(spots.MaxCF * CFrame.new(0, 0, 4))
            pcall(rvRemote.FireServer, rvRemote, "Entregar")
            task.wait(0.2)
            return true
        elseif type(itemId) == "string" and typeof(spotVec) == "Vector3" then
            setStatus("MaxRV: Picking up " .. itemId)
            FarmRaid.MoveToCFrame(CFrame.new(spotVec + Vector3.new(0, 3, 0)))
            pcall(rvRemote.FireServer, rvRemote, "Pegar", itemId)
            task.wait(0.2)
            return true
        elseif stepNum == 1 then
            setStatus("MaxRV: Talking to Grandpa Max")
            FarmRaid.MoveToCFrame(spots.MaxCF * CFrame.new(0, 0, 4))
            pcall(rvRemote.FireServer, rvRemote, "Falar")
            task.wait(0.2)
            return true
        end
    elseif stepNum == 3 then
        setStatus("MaxRV: Boarding Rust Bucket")
        FarmRaid.MoveToCFrame(CFrame.new(spots.Porta + Vector3.new(0, 2, 0)))
        pcall(rvRemote.FireServer, rvRemote, "Embarcar")
        task.wait(0.3)
        return true
    end
    return false
end

local function stepMercado()
    if getCurrentDimension() ~= "Prime" then
        return false
    end
    local mercadoRemote = getRemote("Historia", "Mercado")
    local localFolder = Workspace:FindFirstChild("Mercado_Local")
    if not (mercadoRemote and localFolder) then
        return false
    end

    local _, _, hrp = getCharacterParts()
    if not hrp then
        return false
    end

    -- Trigger any spawned Mercado_Local prompts (items, Max, Sumo Slammers boxes)
    for _, desc in ipairs(localFolder:GetDescendants()) do
        if desc:IsA("ProximityPrompt") and desc.Enabled then
            local actionLower = string.lower(desc.ActionText or "")
            if FarmRaid.Config.AutoGreyMatterForCard and (string.find(actionLower, "search") or string.find(actionLower, "procurar")) then
                ensureMorphAlien("greymatter")
            end
            local pPos = desc.Parent:IsA("BasePart") and desc.Parent.Position or (desc.Parent:IsA("Attachment") and desc.Parent.WorldPosition)
            if pPos then
                setStatus("Mercado: Interacting -> " .. tostring(desc.ObjectText ~= "" and desc.ObjectText or desc.ActionText))
                FarmRaid.MoveToCFrame(CFrame.new(pPos + Vector3.new(0, 3, 0)))
                FarmRaid.TriggerPrompt(desc)
                task.wait(0.2)
                return true
            end
        end
    end

    return false
end

local function stepIncendio()
    if getCurrentDimension() ~= "Prime" then
        return false
    end
    -- Break Cracked Walls in Workspace.Enemys first
    local wall = FarmRaid.GetBestEnemy({ IncludeWalls = true, NameFilter = "Cracked Wall", RespectSafeZones = false })
    if wall and wall.IsWall then
        return engageTarget(wall, "Incendio: Breaking Cracked Wall")
    end

    -- Trigger hostage prompts inside Incendio_Missao
    local missaoFolder = Workspace:FindFirstChild("Incendio_Missao")
    if missaoFolder then
        for _, desc in ipairs(missaoFolder:GetDescendants()) do
            if desc:IsA("ProximityPrompt") and desc.Enabled then
                local pPos = desc.Parent:IsA("BasePart") and desc.Parent.Position or (desc.Parent:IsA("Attachment") and desc.Parent.WorldPosition)
                if pPos then
                    setStatus("Incendio: " .. tostring(desc.ActionText or "Hostage"))
                    FarmRaid.MoveToCFrame(CFrame.new(pPos + Vector3.new(0, 3, 0)))
                    FarmRaid.TriggerPrompt(desc)
                    task.wait(0.2)
                    return true
                end
            end
        end
    end
    return false
end

local function stepAnimoAndAssalto()
    if getCurrentDimension() ~= "Prime" then
        return false
    end
    if FarmRaid.Config.AutoAnimo then
        local animoFolder = Workspace:FindFirstChild("Animo_Local")
        local animoRemote = getRemote("Historia", "Animo")
        if animoFolder then
            local parakeet = animoFolder:FindFirstChild("Animo_Ave", true)
            if parakeet and FarmRaid.Config.AutoFlyAlienForAnimo then
                ensureMorphAlien(FarmRaid.Config.FlyAlienName or "stinkfly")
            end
            for _, desc in ipairs(animoFolder:GetDescendants()) do
                if desc:IsA("ProximityPrompt") and desc.Enabled then
                    local pPos = desc.Parent:IsA("BasePart") and desc.Parent.Position or (desc.Parent:IsA("Attachment") and desc.Parent.WorldPosition)
                    if pPos then
                        setStatus("Animo: Interacting Prompt")
                        FarmRaid.MoveToCFrame(CFrame.new(pPos + Vector3.new(0, 3, 0)))
                        FarmRaid.TriggerPrompt(desc)
                        if animoRemote then
                            pcall(animoRemote.FireServer, animoRemote, "Luta")
                        end
                        return true
                    end
                end
            end
        end
    end

    if FarmRaid.Config.AutoAssalto then
        local assaltoFolder = Workspace:FindFirstChild("Fuga_Local")
        if assaltoFolder then
            for _, desc in ipairs(assaltoFolder:GetDescendants()) do
                if desc:IsA("ProximityPrompt") and desc.Enabled then
                    local pPos = desc.Parent:IsA("BasePart") and desc.Parent.Position or (desc.Parent:IsA("Attachment") and desc.Parent.WorldPosition)
                    if pPos then
                        setStatus("Assalto: Interacting Prompt")
                        FarmRaid.MoveToCFrame(CFrame.new(pPos + Vector3.new(0, 3, 0)))
                        FarmRaid.TriggerPrompt(desc)
                        return true
                    end
                end
            end
        end
    end
    return false
end

local function stepChests()
    local chests = FarmRaid.GetLiveChests()
    if #chests == 0 then
        -- Fallback to Verdant Caverns known chest coordinate if streamed out
        local cPos = Vector3.new(-1077.4, -604.5, -4339.4)
        FarmRaid.RequestStream(cPos, 3)
        chests = FarmRaid.GetLiveChests()
    end
    if #chests == 0 then
        return false
    end

    local chest = chests[1]
    setStatus("Opening Chest: " .. tostring(chest.Name))
    FarmRaid.MoveToCFrame(chest.CFrame * CFrame.new(0, 3, 0))
    task.wait(0.15)
    FarmRaid.TriggerPrompt(chest.Prompt)
    task.wait(0.25)
    return true
end

--------------------------------------------------------------------------------
-- Auto Raid (Missions Queue, Session Choice, Host Start, Clear & EndVote)
--------------------------------------------------------------------------------

function FarmRaid.QueueMission(missionKey, sessionMode)
    local key = missionKey or FarmRaid.Config.SelectedMission
    local mData = FarmRaid.Data.Missions[key]
    if not mData then
        return false, "Invalid mission key"
    end
    if FarmRaid.Config.CheckMissionLevel and getPlayerLevel() < (mData.Lv_Min or 0) then
        return false, "Level below Lv_Min (" .. tostring(mData.Lv_Min) .. ")"
    end
    FarmRaid.State.LastMissionQueueTime = os.clock()
    setStatus("Moving to Mission Pad: " .. mData.Title)
    local moved = FarmRaid.MoveToCFrame(mData.Location * CFrame.new(0, 3, 0))
    if moved and sessionMode then
        task.wait(0.25)
        local sesRemote = getRemote("UI", "Mission_Session")
        if sesRemote then
            pcall(sesRemote.FireServer, sesRemote, "Escolha", key, sessionMode)
        end
    end
    return moved
end

function FarmRaid.StartHostedMission(missionKey)
    local key = missionKey or FarmRaid.Config.SelectedMission
    local player = getLocalPlayer()
    local hostBtn = resolvePath(player, "PlayerGui", "HUD2", "Missions", "Mission_1", "HostStartArea", "HostStart")
    local mode = hostBtn and hostBtn:GetAttribute("Mode") or (FarmRaid.Config.SessionMode == "Publico" and "Public" or "Local")

    if mode == "Public" then
        local sesRemote = getRemote("UI", "Mission_Session")
        if sesRemote then
            return pcall(sesRemote.FireServer, sesRemote, "Iniciar", key)
        end
    else
        local hostRemote = getRemote("UI", "Mission_HostStart")
        if hostRemote then
            return pcall(hostRemote.FireServer, hostRemote, key)
        end
    end
    return false
end

function FarmRaid.VoteEndMission(choice)
    local vote = choice or FarmRaid.Config.AutoEndAction
    if vote ~= "Replay" and vote ~= "Return" then
        return false
    end
    FarmRaid.State.LastEndVoteTime = os.clock()
    setStatus("Voting EndMission: " .. vote)
    return fireUIManager("EndMission", "Choose", vote)
end

local function stepAutoRaid()
    local inRaid = isInRaidPlace()
    FarmRaid.State.InRaid = inRaid

    if inRaid then
        -- 1. Check EndMission UI visibility & cast vote
        local player = getLocalPlayer()
        local endFrame = resolvePath(player, "PlayerGui", "HUD2", "Fim_Missao")
        if endFrame and endFrame.Visible then
            local now = os.clock()
            if now - FarmRaid.State.LastEndVoteTime >= 2.0 and FarmRaid.Config.AutoEndAction ~= "None" then
                task.wait(FarmRaid.Config.EndVoteDelay or 0.6)
                FarmRaid.VoteEndMission(FarmRaid.Config.AutoEndAction)
            end
            return true
        end

        -- 2. Auto Clear all mission Enemies
        if FarmRaid.Config.AutoClearEnemies then
            local enemy = FarmRaid.GetBestEnemy({
                RespectSafeZones = false,
                IncludeDummy = false,
                IncludeWalls = true,
            })
            if enemy then
                return engageTarget(enemy, "Raid Clear: " .. tostring(enemy.Name))
            end
        end

        -- 3. Auto Clear Objective Prompts inside Mission instance (e.g. doors, crystals, generators)
        if FarmRaid.Config.AutoClearObjectives then
            local _, _, hrp = getCharacterParts(player)
            if hrp then
                local now = os.clock()
                if now - FarmRaid.State.LastPromptTime >= 0.45 then
                    local prompt = findNearestPrompt(hrp.Position, 600)
                    if prompt then
                        FarmRaid.State.LastPromptTime = now
                        local pPos = prompt.Parent:IsA("Attachment") and prompt.Parent.WorldPosition
                            or (prompt.Parent:IsA("BasePart") and prompt.Parent.Position or hrp.Position)
                        setStatus("Raid Objective Prompt: " .. tostring(prompt.ActionText or "Interact"))
                        if (pPos - hrp.Position).Magnitude > 12 then
                            FarmRaid.MoveToCFrame(CFrame.new(pPos + Vector3.new(0, 3, 0)))
                        end
                        FarmRaid.TriggerPrompt(prompt)
                        return true
                    end
                end
            end
        end

        setStatus("Raid: Waiting for wave / end screen")
        return true
    end

    -- In Hub (Main / D23): handle Lobby UI & Host Start
    local player = getLocalPlayer()
    local missionKey = FarmRaid.Config.SelectedMission or "Drones_1"
    local hostBtn = resolvePath(player, "PlayerGui", "HUD2", "Missions", "Mission_1", "HostStartArea", "HostStart")

    if hostBtn and hostBtn.Visible and hostBtn:GetAttribute("MissionKey") then
        local activeKey = hostBtn:GetAttribute("MissionKey")
        local isHost = hostBtn:GetAttribute("IsHost") == true
        local playersIn = tonumber(hostBtn:GetAttribute("Players")) or 0
        local minPlayers = tonumber(hostBtn:GetAttribute("MinPlayers")) or 1
        local found = hostBtn:GetAttribute("Found") == true
        local now = os.clock()

        if found then
            setStatus("Public Raid Found! Teleporting...")
            return true
        end

        if FarmRaid.Config.AutoHostStart and isHost and playersIn >= minPlayers and (now - FarmRaid.State.LastHostStartTime >= 3.5) then
            FarmRaid.State.LastHostStartTime = now
            setStatus("Starting Raid: " .. tostring(activeKey))
            FarmRaid.StartHostedMission(activeKey)
            return true
        end

        setStatus(("In Mission Lobby (%s): %d/%d"):format(tostring(activeKey), playersIn, minPlayers))
        return true
    end

    -- Move onto Mission_Location pad periodically until Mission_Session prompts
    local mData = FarmRaid.Data.Missions[missionKey]
    if mData then
        local _, _, hrp = getCharacterParts(player)
        local now = os.clock()
        if hrp and ((hrp.Position - mData.Location.Position).Magnitude > 12 or now - FarmRaid.State.LastMissionQueueTime >= 5) then
            FarmRaid.QueueMission(missionKey, nil)
            return true
        end
    end

    return false
end

--------------------------------------------------------------------------------
-- Main Priority Loop & Remote Listeners
--------------------------------------------------------------------------------

local function hookEventListeners()
    -- Mission_Session ("Escolher") auto-selects Local / Publico when AutoRaidEnabled is active
    local missionSession = getRemote("UI", "Mission_Session")
    if missionSession and missionSession:IsA("RemoteEvent") then
        trackConnection(missionSession.OnClientEvent:Connect(function(action, payload)
            if action == "Escolher" and FarmRaid.Config.AutoRaidEnabled then
                local chosenKey = (type(payload) == "table" and payload.Key) or FarmRaid.Config.SelectedMission
                local mode = FarmRaid.Config.SessionMode == "Publico" and "Publico" or "Local"
                task.delay(0.15, function()
                    if FarmRaid.Config.AutoRaidEnabled then
                        pcall(missionSession.FireServer, missionSession, "Escolha", chosenKey, mode)
                    end
                end)
            end
        end))
    end

    -- EndMission auto-vote ("Show" -> "Replay" / "Return")
    local endMissionRemote = getRemote("UIManager", "EndMission")
    if endMissionRemote and endMissionRemote:IsA("RemoteEvent") then
        trackConnection(endMissionRemote.OnClientEvent:Connect(function(action)
            if (action == "Show" or action == "Update") and FarmRaid.Config.AutoRaidEnabled and FarmRaid.Config.AutoEndAction ~= "None" then
                local now = os.clock()
                if now - FarmRaid.State.LastEndVoteTime >= 2.0 then
                    FarmRaid.State.LastEndVoteTime = now
                    task.delay(FarmRaid.Config.EndVoteDelay or 0.6, function()
                        if FarmRaid.Config.AutoRaidEnabled then
                            FarmRaid.VoteEndMission(FarmRaid.Config.AutoEndAction)
                        end
                    end)
                end
            end
        end))
    end

    -- Dialogue auto-advance when AutoQuest & AutoDialogues are enabled
    local dlgRemote = getRemote("UIManager", "Dialogues")
    if dlgRemote and dlgRemote:IsA("RemoteEvent") then
        trackConnection(dlgRemote.OnClientEvent:Connect(function(action, payload)
            if action == "Show" then
                FarmRaid.State.DialogueState = payload
                if FarmRaid.Config.AutoQuestEnabled and FarmRaid.Config.AutoDialogues then
                    task.delay(0.15, function()
                        FarmRaid.ChooseDialogue(1)
                    end)
                end
            elseif action == "Close" then
                FarmRaid.State.DialogueState = nil
            end
        end))
    end

    -- Quests sync capture
    local questsRemote = getRemote("UIManager", "Quests")
    if questsRemote and questsRemote:IsA("RemoteEvent") then
        trackConnection(questsRemote.OnClientEvent:Connect(function(action, payload)
            if action == "Sync" and type(payload) == "table" then
                FarmRaid.State.QuestState = payload
            end
        end))
    end

    -- Stepped movement guard (NoClip + AntiFall)
    trackConnection(RunService.Stepped:Connect(function(_, dt)
        if FarmRaid.State.Initialized then
            pcall(stepMovementGuards, dt or 0.016)
        end
    end))
end

local function mainLoop()
    while FarmRaid.State.Running do
        local cfg = FarmRaid.Config
        FarmRaid.State.Dimension = getCurrentDimension()
        FarmRaid.State.InRaid = isInRaidPlace()

        local handled = false

        -- Priority 1: Auto Raid (inside Raid instance OR queueing lobby)
        if cfg.AutoRaidEnabled then
            local ok, res = pcall(stepAutoRaid)
            handled = ok and res == true
        end

        -- Priority 2: Auto World Boss
        if not handled and cfg.AutoWorldBossEnabled and not FarmRaid.State.InRaid then
            local ok, res = pcall(stepWorldBoss)
            handled = ok and res == true
        end

        -- Priority 3: Auto Team Events
        if not handled and cfg.AutoTeamEventEnabled and not FarmRaid.State.InRaid then
            local ok, res = pcall(stepTeamEvent)
            handled = ok and res == true
        end

        -- Priority 4: Story & Side Events (Bezel / MaxRV / Mercado / Incendio / Animo / Assalto)
        if not handled and not FarmRaid.State.InRaid then
            if cfg.AutoBezelCharms then
                local ok, res = pcall(stepBezelCharms)
                handled = ok and res == true
            end
            if not handled and cfg.AutoMaxRV then
                local ok, res = pcall(stepMaxRV)
                handled = ok and res == true
            end
            if not handled and cfg.AutoMercado then
                local ok, res = pcall(stepMercado)
                handled = ok and res == true
            end
            if not handled and cfg.AutoIncendio then
                local ok, res = pcall(stepIncendio)
                handled = ok and res == true
            end
            if not handled and (cfg.AutoAnimo or cfg.AutoAssalto) then
                local ok, res = pcall(stepAnimoAndAssalto)
                handled = ok and res == true
            end
        end

        -- Priority 5: Chests
        if not handled and cfg.AutoChests and not FarmRaid.State.InRaid then
            local ok, res = pcall(stepChests)
            handled = ok and res == true
        end

        -- Priority 6: Auto Quest
        if not handled and cfg.AutoQuestEnabled and not FarmRaid.State.InRaid then
            local ok, res = pcall(stepAutoQuest)
            handled = ok and res == true
        end

        -- Priority 7: General Mob / Enemy / Dummy Farm
        if not handled and cfg.FarmEnabled and not FarmRaid.State.InRaid then
            local target = FarmRaid.GetBestEnemy()
            if target then
                handled = engageTarget(target, "Farming: " .. tostring(target.Name))
            else
                FarmRaid.State.ActiveTarget = nil
                setStatus("Farm: Waiting for targets...")
            end
        end

        if not handled and not (cfg.FarmEnabled or cfg.AutoRaidEnabled or cfg.AutoQuestEnabled or cfg.AutoWorldBossEnabled or cfg.AutoTeamEventEnabled or cfg.AutoBezelCharms or cfg.AutoMaxRV or cfg.AutoMercado or cfg.AutoIncendio or cfg.AutoAnimo or cfg.AutoAssalto or cfg.AutoChests) then
            FarmRaid.State.ActiveTarget = nil
            setStatus("Idle")
        end

        task.wait(cfg.LoopTick or 0.08)
    end
end

--------------------------------------------------------------------------------
-- Public Lifecycle API (Init / Configure / Start / Stop / Cleanup)
--------------------------------------------------------------------------------

function FarmRaid.Configure(opts)
    if type(opts) ~= "table" then
        return
    end
    for k, v in pairs(opts) do
        if FarmRaid.Config[k] ~= nil or k == "AttackCallback" or k == "StatusCallback" or k == "SelectedEnemy" or k == "PreferredQuestId" or k == "SelectedTeamEvents" then
            FarmRaid.Config[k] = v
        end
    end
    if opts.NoClip ~= nil then
        FarmRaid.SetNoClip(opts.NoClip)
    end
    if opts.AntiFall ~= nil then
        FarmRaid.SetAntiFall(opts.AntiFall)
    end
end

function FarmRaid.Start()
    if not FarmRaid.State.Initialized then
        FarmRaid.Init()
    end
    if FarmRaid.State.Running then
        return FarmRaid
    end
    FarmRaid.State.Running = true
    local th = task.spawn(mainLoop)
    table.insert(FarmRaid.State.Threads, th)
    return FarmRaid
end

function FarmRaid.Stop()
    FarmRaid.State.Running = false
    FarmRaid.State.ActiveTarget = nil
    FarmRaid.CancelTween()
    cancelAllThreads()
    setStatus("Stopped")
    return FarmRaid
end

function FarmRaid.Init(opts)
    if opts then
        FarmRaid.Configure(opts)
    end
    if FarmRaid.State.Initialized then
        return FarmRaid
    end
    FarmRaid.State.Initialized = true
    FarmRaid.State.Dimension = getCurrentDimension()
    FarmRaid.State.InRaid = isInRaidPlace()
    hookEventListeners()
    FarmRaid.Start()
    return FarmRaid
end

function FarmRaid.Cleanup()
    FarmRaid.Stop()
    FarmRaid.SetNoClip(false)
    FarmRaid.SetAntiFall(false)
    restoreCollisions()

    for i = #FarmRaid.State.Connections, 1, -1 do
        local conn = FarmRaid.State.Connections[i]
        FarmRaid.State.Connections[i] = nil
        if conn and conn.Connected then
            pcall(conn.Disconnect, conn)
        end
    end

    if FarmRaid.State.SafetyPlatform then
        pcall(FarmRaid.State.SafetyPlatform.Destroy, FarmRaid.State.SafetyPlatform)
        FarmRaid.State.SafetyPlatform = nil
    end

    FarmRaid.State.Initialized = false
    setStatus("Cleaned Up")
end

return FarmRaid

end)()

--------------------------------------------------------------------------------
-- Module 3: MasteryExtras (Fast Mastery, Inventory/Trade Stress, QoL & ESP)
--------------------------------------------------------------------------------
local MasteryExtras = (function()
--[[
    OmniX Client Module: Mastery, Storage/Trade Routines & QoL Extras
    Target Place: OmniX - Copy.rbxl
    Compatibility: DeltaX Mobile, PC Executors, Roblox Studio Client Playtest
    Note: Self-contained module table returning `MasteryExtras` with zero global leaks.
]]

local MasteryExtras = {}

local function safeCloneref(obj)
	if type(cloneref) == "function" then
		local ok, res = pcall(cloneref, obj)
		if ok and res then
			return res
		end
	end
	return obj
end

local Players = safeCloneref(game:GetService("Players"))
local ReplicatedStorage = safeCloneref(game:GetService("ReplicatedStorage"))
local RunService = safeCloneref(game:GetService("RunService"))
local UserInputService = safeCloneref(game:GetService("UserInputService"))
local TeleportService = safeCloneref(game:GetService("TeleportService"))
local HttpService = safeCloneref(game:GetService("HttpService"))
local VirtualUser = nil
pcall(function()
	VirtualUser = safeCloneref(game:GetService("VirtualUser"))
end)

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
	Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
	LocalPlayer = Players.LocalPlayer
end

-- Module state
local State = {
	Initialized = false,
	Running = false,
	Connections = {},
	Threads = {},
	Logs = {},
	MaxLogs = 100,
	OnLog = nil,

	-- Mastery config
	SelectedAlien = "heatblast",
	TargetMasteryLevel = 100,
	AutoMasteryEnabled = false,
	AutoCycleAliens = false,
	AutoMorphKeep = false,
	AutoMasteryRemotePulse = false,
	AutoUnlockLoadouts = false,
	MasteryInterval = 0.25,
	MasteryPositionOffset = Vector3.new(0, 7, 0),
	AutoPositionForMastery = false,

	-- Economy / Transaction config
	BurstCount = 5,
	BurstDelay = 0,
	SelectedItemId = "",
	SelectedTargetPlayer = nil,
	TransferAmount = 1,

	-- QoL config
	InfStamina = false,
	HookStaminaRemote = false,
	NoCooldowns = false,
	AntiStun = false,
	WalkSpeedEnabled = false,
	WalkSpeedValue = 32,
	JumpPowerEnabled = false,
	JumpPowerValue = 75,
	FlyEnabled = false,
	FlySpeed = 80,
	InfJump = false,
	NoClip = false,
	AntiAFK = true,

	-- ESP config
	EspEnemies = false,
	EspBosses = false,
	EspNPCs = false,
	EspPlayers = false,
	EspMaxDistance = 2000,
}

local ESPFolder = nil
local ESPCache = {} -- [Instance] = { gui, highlight, kind }
local FlyObjects = { bv = nil, bg = nil, conn = nil }
local StaminaHookInstalled = false
local StaminaHookActive = false

-- ============================================================================
-- Internal Helpers
-- ============================================================================

local function log(tag, msg)
	local line = string.format("[%s] %s", tostring(tag), tostring(msg))
	table.insert(State.Logs, 1, line)
	if #State.Logs > State.MaxLogs then
		table.remove(State.Logs)
	end
	if type(State.OnLog) == "function" then
		pcall(State.OnLog, tag, msg, line)
	end
	return line
end

local function resolvePath(root, ...)
	local cur = root
	for i = 1, select("#", ...) do
		if not cur then
			return nil
		end
		local name = select(i, ...)
		cur = cur:FindFirstChild(name)
	end
	return cur
end

local function safeRequire(inst)
	if not inst or not inst:IsA("ModuleScript") then
		return nil
	end
	local ok, mod = pcall(require, inst)
	if ok then
		return mod
	end
	return nil
end

local function getCharacterParts()
	local char = LocalPlayer and LocalPlayer.Character
	if not char then
		return nil, nil, nil
	end
	local hrp = char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart
	local hum = char:FindFirstChildOfClass("Humanoid")
	return char, hrp, hum
end

local function safeInvoke(remote, ...)
	if not remote or not remote:IsA("RemoteFunction") then
		return false, "RemoteFunction missing"
	end
	return pcall(remote.InvokeServer, remote, ...)
end

local function safeInvokeWithTimeout(remote, timeoutSec, ...)
	if not remote or not remote:IsA("RemoteFunction") then
		return false, "RemoteFunction missing"
	end
	local done, ok, r1, r2 = false, false, nil, nil
	local args = table.pack(...)
	task.spawn(function()
		ok, r1, r2 = pcall(remote.InvokeServer, remote, table.unpack(args, 1, args.n))
		done = true
	end)
	local t0 = os.clock()
	while not done and os.clock() - t0 < (timeoutSec or 3) do
		task.wait(0.05)
	end
	if not done then
		return false, "InvokeServer timeout"
	end
	return ok, r1, r2
end

local function safeFire(remote, ...)
	if not remote or not remote:IsA("RemoteEvent") then
		return false, "RemoteEvent missing"
	end
	return pcall(remote.FireServer, remote, ...)
end

local function sendUIManager(channel, action, ...)
	local uiMgr = safeRequire(resolvePath(ReplicatedStorage, "Modules", "UIManager"))
	if type(uiMgr) == "table" and type(uiMgr.SendServer) == "function" then
		local ok, err = pcall(uiMgr.SendServer, channel, action, ...)
		if ok then
			return true, "UIManager.SendServer"
		end
		log("UIManager", "SendServer err, falling back: " .. tostring(err))
	end
	local remote = resolvePath(ReplicatedStorage, "Remotes", "UIManager", channel)
	if remote and remote:IsA("RemoteEvent") then
		local ok, err = pcall(remote.FireServer, remote, action, ...)
		return ok, ok and ("Remotes.UIManager." .. channel) or tostring(err)
	end
	return false, "Channel missing: " .. tostring(channel)
end

local function getSafeUiContainer()
	if type(gethui) == "function" then
		local ok, res = pcall(gethui)
		if ok and typeof(res) == "Instance" then
			return res
		end
	end
	local okCore, coreGui = pcall(function()
		return safeCloneref(game:GetService("CoreGui"))
	end)
	if okCore and coreGui then
		local testOk = pcall(function()
			local f = Instance.new("Folder")
			f.Name = "__omnix_probe"
			f.Parent = coreGui
			f:Destroy()
		end)
		if testOk then
			return coreGui
		end
	end
	return LocalPlayer:FindFirstChildOfClass("PlayerGui")
end

local function trackConn(conn)
	if conn then
		table.insert(State.Connections, conn)
	end
	return conn
end

local function disconnectAll()
	for _, conn in ipairs(State.Connections) do
		pcall(function()
			conn:Disconnect()
		end)
	end
	table.clear(State.Connections)
end

-- ============================================================================
-- 1. Mastery & Progression Automation
-- ============================================================================

function MasteryExtras.GetActualAlien()
	local temp = resolvePath(LocalPlayer, "atributos", "Temporary", "Ominitrix_Properties_Temporary", "ActualAlien")
	if temp and temp:IsA("ValueBase") then
		return tostring(temp.Value)
	end
	return "Human"
end

function MasteryExtras.GetAlienMastery(alienName)
	local folder = resolvePath(LocalPlayer, "atributos", "Aliens_Mastery")
	local valObj = folder and folder:FindFirstChild(alienName)
	local level = (valObj and valObj:IsA("ValueBase")) and (tonumber(valObj.Value) or 0) or 0
	local xp = valObj and (tonumber(valObj:GetAttribute("XP")) or 0) or 0

	local maxXp = 0
	local bal = safeRequire(resolvePath(ReplicatedStorage, "Modules", "Balanceamento", "Ominitrix_Balanceamento"))
	if type(bal) == "table" and type(bal.MasteryXPForLevel) == "function" then
		local ok, req = pcall(bal.MasteryXPForLevel, level)
		if ok and type(req) == "number" then
			maxXp = req
		end
	end
	return level, xp, maxXp
end

function MasteryExtras.GetOwnedAliens()
	local list = {}
	local seen = {}
	local aliensFolder = resolvePath(LocalPlayer, "atributos", "Aliens")
	if aliensFolder then
		for _, child in ipairs(aliensFolder:GetChildren()) do
			if not seen[child.Name] then
				seen[child.Name] = true
				table.insert(list, child.Name)
			end
		end
	end
	table.sort(list)
	return list
end

function MasteryExtras.GetAllKnownAliens()
	local list = {}
	local seen = {}
	local function add(name)
		if type(name) ~= "string" or name == "" then
			return
		end
		local key = string.lower(name)
		if not seen[key] then
			seen[key] = true
			table.insert(list, name)
		end
	end

	for _, name in ipairs(MasteryExtras.GetOwnedAliens()) do
		add(name)
	end
	local omiBal = safeRequire(resolvePath(ReplicatedStorage, "Modules", "Balanceamento", "Ominitrix_Balanceamento"))
	if type(omiBal) == "table" and type(omiBal.AliensMastery) == "table" and type(omiBal.AliensMastery.Aliens) == "table" then
		for k, v in pairs(omiBal.AliensMastery.Aliens) do
			add(type(k) == "string" and k or v)
		end
	end
	local bal = safeRequire(resolvePath(ReplicatedStorage, "Modules", "Balanceamento"))
	if type(bal) == "table" and type(bal.AliensChances) == "table" then
		for k in pairs(bal.AliensChances) do
			add(k)
		end
	end
	local powerRemotes = resolvePath(ReplicatedStorage, "AliensPowerRemotes")
	if powerRemotes then
		for _, folder in ipairs(powerRemotes:GetChildren()) do
			add(folder.Name)
		end
	end
	table.sort(list)
	return list
end

function MasteryExtras.MorphAlien(alienName)
	local remote = resolvePath(ReplicatedStorage, "Remotes", "Character", "Morph", "AlienMorph")
	local ok, res = safeInvokeWithTimeout(remote, 3, alienName, 0.3)
	log("Morph", string.format("%s -> ok=%s res=%s", tostring(alienName), tostring(ok), tostring(res)))
	return ok, res
end

function MasteryExtras.Unmorph()
	local remote = resolvePath(ReplicatedStorage, "Remotes", "Character", "Morph", "AlienUnMorph")
	local ok, res = safeInvoke(remote)
	log("Unmorph", string.format("ok=%s res=%s", tostring(ok), tostring(res)))
	return ok, res
end

-- Direct remote trigger for Status_Utils.Mastery_Up (note: server may validate mastery XP)
function MasteryExtras.PulseMasteryUp(alienName)
	local remote = resolvePath(ReplicatedStorage, "Remotes", "Status_Utils", "Mastery_Up")
	if not remote then
		return false, "Mastery_Up remote missing"
	end
	local target = alienName or State.SelectedAlien
	local ok1, r1 = safeFire(remote, target)
	local ok2, r2 = safeFire(remote)
	log("Mastery_Up", string.format("target=%s fired=(%s/%s)", tostring(target), tostring(ok1), tostring(ok2)))
	return ok1 or ok2, r1 or r2
end

function MasteryExtras.UnlockAlien(alienName)
	local remote = resolvePath(ReplicatedStorage, "Remotes", "ClassUtils", "Ominitrix", "Request_Unlock")
	local ok, res = safeInvoke(remote, alienName)
	log("UnlockAlien", string.format("%s -> ok=%s res=%s", tostring(alienName), tostring(ok), tostring(res)))
	return ok, res
end

function MasteryExtras.UnlockAllAvailableAliens()
	local owned = {}
	for _, name in ipairs(MasteryExtras.GetOwnedAliens()) do
		owned[name] = true
	end
	local remote = resolvePath(ReplicatedStorage, "Remotes", "ClassUtils", "Ominitrix", "Request_Unlock")
	local unlocked = 0
	for _, alienName in ipairs(MasteryExtras.GetAllKnownAliens()) do
		if not owned[alienName] then
			local ok, res = safeInvokeWithTimeout(remote, 2.5, alienName)
			if ok and res == true then
				unlocked = unlocked + 1
			end
			task.wait(0.06)
		end
	end
	log("UnlockAll", string.format("Unlocked %d aliens", unlocked))
	return unlocked
end

function MasteryExtras.SetMasterControl(enabled)
	local omi = resolvePath(ReplicatedStorage, "Remotes", "ClassUtils", "Ominitrix")
	local rPower = omi and omi:FindFirstChild("Power_MasterControl")
	local rReq = omi and omi:FindFirstChild("Request_Change_Master_Control")
	local ok1, res1 = safeInvoke(rPower, enabled == true)
	local ok2, res2 = safeInvoke(rReq, enabled == true)
	-- Also check UIManager MasterControl channel from Cellphone_MasterControl.lua
	local ok3, res3 = sendUIManager("MasterControl", "SetPartial", enabled == true)
	log("MasterControl", string.format("Power=%s(%s) Req=%s(%s) UI=%s(%s)",
		tostring(ok1), tostring(res1), tostring(ok2), tostring(res2), tostring(ok3), tostring(res3)))
	return (ok1 and res1) or (ok2 and res2) or ok3
end

function MasteryExtras.SetMasterControlKeybind(alienName, slot)
	local remote = resolvePath(ReplicatedStorage, "Remotes", "ClassUtils", "Ominitrix", "Change_MasterControl_Keybind")
	local numSlot = math.clamp(tonumber(slot) or 1, 1, 5)
	local ok, res = safeInvoke(remote, alienName, numSlot)
	log("MCKeybind", string.format("slot=%d alien=%s ok=%s res=%s", numSlot, tostring(alienName), tostring(ok), tostring(res)))
	return ok, res
end

function MasteryExtras.ResetPlaylist()
	local remote = resolvePath(ReplicatedStorage, "Remotes", "ClassUtils", "Ominitrix", "Request_PlayList_Reset")
	local ok, res = safeInvoke(remote)
	log("ResetPlaylist", string.format("ok=%s res=%s", tostring(ok), tostring(res)))
	return ok, res
end

function MasteryExtras.UnlockAllAttackLoadouts(alienName)
	local targetAlien = alienName or State.SelectedAlien
	local bal = safeRequire(resolvePath(ReplicatedStorage, "Modules", "Balanceamento"))
	local desb = resolvePath(ReplicatedStorage, "Remotes", "AttackLoadout", "Desbloquear")
	if not desb then
		return 0, "AttackLoadout.Desbloquear missing"
	end
	local alienData = type(bal) == "table" and bal[targetAlien]
	local attacks = type(alienData) == "table" and alienData.Attacks
	if type(attacks) ~= "table" then
		return 0, "No attacks table for " .. tostring(targetAlien)
	end
	local count = 0
	for attackId in pairs(attacks) do
		local ok, res = safeInvokeWithTimeout(desb, 2.5, targetAlien, attackId)
		if ok and res == true then
			count = count + 1
		end
		task.wait(0.05)
	end
	log("AttackLoadout", string.format("Unlocked %d attacks for %s", count, tostring(targetAlien)))
	return count
end

function MasteryExtras.EquipAttackSlot(alienName, attackId, slotKey)
	local equip = resolvePath(ReplicatedStorage, "Remotes", "AttackLoadout", "Equipar")
	local ok, res, extra = safeInvoke(equip, alienName, attackId, slotKey)
	log("EquipLoadout", string.format("%s.%s -> %s ok=%s res=%s (%s)",
		tostring(alienName), tostring(attackId), tostring(slotKey), tostring(ok), tostring(res), tostring(extra)))
	return ok, res
end

local function findNearestValidMasteryEnemy()
	-- Ominitrix_Balanceamento.AliensMasteryCombat excludes Dummy / Dummy Test from combat mastery XP
	local enemys = workspace:FindFirstChild("Enemys")
	if not enemys then
		return nil, nil
	end
	local _, myHrp = getCharacterParts()
	local myPos = myHrp and myHrp.Position or Vector3.zero
	local bestModel, bestHrp, bestDist = nil, nil, math.huge

	for _, desc in ipairs(enemys:GetDescendants()) do
		if desc:IsA("Model") then
			local hum = desc:FindFirstChildOfClass("Humanoid")
			local hrp = desc:FindFirstChild("HumanoidRootPart") or desc.PrimaryPart
			if hum and hrp and hum.Health > 0 then
				local nameLower = desc.Name:lower()
				if nameLower ~= "dummy" and not nameLower:find("dummy test", 1, true) then
					local d = (hrp.Position - myPos).Magnitude
					if d < bestDist then
						bestDist = d
						bestModel = desc
						bestHrp = hrp
					end
				end
			end
		end
	end
	return bestModel, bestHrp
end

local function fireAlienPowerBurst(alienName, targetPos)
	local folder = resolvePath(ReplicatedStorage, "AliensPowerRemotes", alienName)
	if not folder then
		-- Case-insensitive lookup (e.g., heatblast vs heatBlast)
		local parent = resolvePath(ReplicatedStorage, "AliensPowerRemotes")
		if parent then
			local lowerTarget = tostring(alienName):lower()
			for _, child in ipairs(parent:GetChildren()) do
				if child.Name:lower() == lowerTarget then
					folder = child
					break
				end
			end
		end
	end
	if not folder then
		return
	end
	for _, r in ipairs(folder:GetChildren()) do
		if not State.AutoMasteryEnabled then
			break
		end
		if r:IsA("RemoteFunction") then
			task.spawn(function()
				pcall(r.InvokeServer, r, targetPos)
			end)
		elseif r:IsA("RemoteEvent") then
			pcall(r.FireServer, r, targetPos)
		end
		task.wait(0.03)
	end
end

local function pickNextMasteryAlien()
	local owned = MasteryExtras.GetOwnedAliens()
	for _, name in ipairs(owned) do
		local lv = MasteryExtras.GetAlienMastery(name)
		if lv < State.TargetMasteryLevel then
			return name
		end
	end
	return State.SelectedAlien
end

local function runAutoMasteryStep()
	local targetAlien = State.SelectedAlien
	local curLv = MasteryExtras.GetAlienMastery(targetAlien)
	if State.AutoCycleAliens and curLv >= State.TargetMasteryLevel then
		local nxt = pickNextMasteryAlien()
		if nxt and nxt ~= targetAlien then
			State.SelectedAlien = nxt
			targetAlien = nxt
			log("Mastery", "Auto-cycled to next alien: " .. tostring(targetAlien))
		end
	end

	-- Keep player morphed into target alien (grants passive 10 XP / 3s + skill XP)
	local actual = MasteryExtras.GetActualAlien()
	if (State.AutoMorphKeep or State.AutoMasteryEnabled) and actual:lower() ~= targetAlien:lower() then
		MasteryExtras.MorphAlien(targetAlien)
		task.wait(0.35)
	end

	if State.AutoMasteryRemotePulse then
		MasteryExtras.PulseMasteryUp(targetAlien)
	end

	if State.AutoUnlockLoadouts then
		MasteryExtras.UnlockAllAttackLoadouts(targetAlien)
	end

	if State.AutoMasteryEnabled then
		local enemy, eHrp = findNearestValidMasteryEnemy()
		local _, myHrp = getCharacterParts()
		if enemy and eHrp and myHrp then
			if State.AutoPositionForMastery then
				local dest = CFrame.new(eHrp.Position + State.MasteryPositionOffset, eHrp.Position)
				myHrp.CFrame = dest
			end
			-- Dispatch Punch + active alien abilities for fast hit/kill mastery XP
			local punch = resolvePath(ReplicatedStorage, "Remotes", "Character", "PVP", "Punch")
			if punch and punch:IsA("RemoteFunction") then
				task.spawn(function()
					pcall(punch.InvokeServer, punch, 1)
				end)
			end
			fireAlienPowerBurst(targetAlien, eHrp.Position)
		end
	end
end

-- ============================================================================
-- 2. Inventory, Storage, Trade & Economy Client Routines
-- ============================================================================

function MasteryExtras.GetInventorySnapshot()
	local inv = LocalPlayer:FindFirstChild("Inventory")
	local items = {}
	if not inv then
		return items
	end
	local tradeRules = safeRequire(resolvePath(ReplicatedStorage, "Modules", "TradeRules"))
	for _, folder in ipairs(inv:GetChildren()) do
		local amtObj = folder:FindFirstChild("Amount")
		local amount = (amtObj and amtObj:IsA("ValueBase")) and (tonumber(amtObj.Value) or 1) or 1
		local equippedObj = folder:FindFirstChild("Equipped")
		local filterObj = folder:FindFirstChild("Filter")
		local tradeable = false
		if tradeRules and type(tradeRules.Trocavel) == "function" then
			local ok, t = pcall(tradeRules.Trocavel, folder.Name)
			tradeable = ok and t == true
		end
		table.insert(items, {
			id = folder.Name,
			amount = amount,
			equipped = (equippedObj and equippedObj:IsA("ValueBase")) and (equippedObj.Value == true) or false,
			filter = (filterObj and filterObj:IsA("ValueBase")) and tostring(filterObj.Value) or "Item",
			tradeable = tradeable,
		})
	end
	table.sort(items, function(a, b)
		return a.id < b.id
	end)
	return items
end

function MasteryExtras.GetMoney()
	local ls = LocalPlayer:FindFirstChild("leaderstats")
	local m = ls and ls:FindFirstChild("Money")
	return (m and m:IsA("ValueBase")) and (tonumber(m.Value) or 0) or 0
end

function MasteryExtras.EquipItemById(itemId, equip)
	local charRem = resolvePath(ReplicatedStorage, "Remotes", "Character")
	if not charRem then
		return false, "Character remotes missing"
	end
	local remote = charRem:FindFirstChild(equip == false and "Unequip_Item" or "Equip_Item")
	local ok, res = safeInvoke(remote, itemId)
	log("Equip", string.format("%s %s -> ok=%s res=%s", equip == false and "Unequip" or "Equip", tostring(itemId), tostring(ok), tostring(res)))
	return ok, res
end

function MasteryExtras.ClaimDailyReward()
	local ok1, m1 = sendUIManager("DailyRewards", "Sync")
	task.wait(0.15)
	local ok2, m2 = sendUIManager("DailyRewards", "Claim")
	log("DailyRewards", string.format("Sync=%s(%s) Claim=%s(%s)", tostring(ok1), tostring(m1), tostring(ok2), tostring(m2)))
	return ok2
end

function MasteryExtras.ClaimGroupReward()
	local ok, msg = sendUIManager("GroupRewards", "Check")
	log("GroupRewards", string.format("Check=%s (%s)", tostring(ok), tostring(msg)))
	return ok
end

function MasteryExtras.RedeemCode(code)
	local remote = resolvePath(ReplicatedStorage, "Remotes", "Codes", "RedeemCode")
	local ok, res, detail = safeInvoke(remote, tostring(code or ""))
	log("RedeemCode", string.format("code='%s' ok=%s res=%s detail=%s", tostring(code), tostring(ok), tostring(res), tostring(detail)))
	return ok, res, detail
end

function MasteryExtras.RedeemCodeBatch(codes)
	local results = {}
	for _, code in ipairs(codes or {}) do
		local ok, res, detail = MasteryExtras.RedeemCode(code)
		table.insert(results, { code = code, ok = ok, res = res, detail = detail })
		task.wait(0.12)
	end
	return results
end

function MasteryExtras.TransferMoney(targetPlayer, amount)
	local remote = resolvePath(ReplicatedStorage, "Remotes", "Balance", "Transfer_Money")
	local ok, res, detail = safeInvoke(remote, targetPlayer, tonumber(amount) or 0)
	log("TransferMoney", string.format("to=%s amt=%s ok=%s res=%s detail=%s",
		targetPlayer and targetPlayer.Name or "nil", tostring(amount), tostring(ok), tostring(res), tostring(detail)))
	return ok, res, detail
end

function MasteryExtras.GuildBankDeposit(amount)
	local ok, msg = sendUIManager("Guilds", "BankDeposit", tonumber(amount) or 0)
	log("GuildBank", string.format("Deposit %s -> ok=%s (%s)", tostring(amount), tostring(ok), tostring(msg)))
	return ok
end

function MasteryExtras.GuildBankPay(targetUserId, amount)
	local ok, msg = sendUIManager("Guilds", "BankPay", tonumber(targetUserId) or 0, tonumber(amount) or 0)
	log("GuildBank", string.format("Pay user=%s amt=%s -> ok=%s (%s)", tostring(targetUserId), tostring(amount), tostring(ok), tostring(msg)))
	return ok
end

-- Concurrent transaction stress test: Inventoria pillars & equip race
function MasteryExtras.RunInventoriaStress(itemId, burstCount)
	local acao = resolvePath(ReplicatedStorage, "Remotes", "Inventoria", "Acao")
	local equip = resolvePath(ReplicatedStorage, "Remotes", "Character", "Equip_Item")
	local unequip = resolvePath(ReplicatedStorage, "Remotes", "Character", "Unequip_Item")
	if not acao then
		log("Stress:Inventoria", "Remotes.Inventoria.Acao missing")
		return false
	end

	local count = math.clamp(tonumber(burstCount) or State.BurstCount, 1, 30)
	local beforeSnap = MasteryExtras.GetInventorySnapshot()
	local beforeAmt = 0
	for _, it in ipairs(beforeSnap) do
		if it.id == itemId then
			beforeAmt = it.amount
			break
		end
	end

	log("Stress:Inventoria", string.format("Starting %dx concurrent Definir/Equip on '%s' (beforeAmt=%d)", count, tostring(itemId), beforeAmt))
	safeInvokeWithTimeout(acao, 2.5, "Entrar")
	local doneCount = 0
	for i = 1, count do
		local pillar = ((i - 1) % 40) + 1
		task.spawn(function()
			local ok1, r1 = safeInvoke(acao, "Definir", pillar, itemId)
			local ok2, r2 = safeInvoke(equip, itemId)
			log("Stress:Inventoria", string.format("#%d pillar=%d Definir=(%s,%s) Equip=(%s,%s)",
				i, pillar, tostring(ok1), tostring(r1), tostring(ok2), tostring(r2)))
			doneCount = doneCount + 1
		end)
		if State.BurstDelay > 0 then
			task.wait(State.BurstDelay)
		end
	end

	local t0 = os.clock()
	while doneCount < count and os.clock() - t0 < 5 do
		task.wait(0.05)
	end
	-- Clear test pillars and unequip cleanly
	for i = 1, math.min(count, 40) do
		task.spawn(function()
			safeInvoke(acao, "Definir", i, "")
		end)
	end
	if unequip then
		task.spawn(function()
			safeInvoke(unequip, itemId)
		end)
	end

	task.wait(0.25)
	safeInvokeWithTimeout(acao, 2.5, "Sair")
	local afterAmt = 0
	for _, it in ipairs(MasteryExtras.GetInventorySnapshot()) do
		if it.id == itemId then
			afterAmt = it.amount
			break
		end
	end
	log("Stress:Inventoria", string.format("Completed. Item '%s' before=%d after=%d delta=%d",
		tostring(itemId), beforeAmt, afterAmt, afterAmt - beforeAmt))
	return true
end

-- Concurrent Equip / Unequip stress test
function MasteryExtras.RunEquipStress(itemId, burstCount)
	local charRem = resolvePath(ReplicatedStorage, "Remotes", "Character")
	local equip = charRem and charRem:FindFirstChild("Equip_Item")
	local unequip = charRem and charRem:FindFirstChild("Unequip_Item")
	if not equip or not unequip then
		log("Stress:Equip", "Equip_Item/Unequip_Item missing")
		return false
	end
	local count = math.clamp(tonumber(burstCount) or State.BurstCount, 1, 30)
	local beforeAmt = 0
	for _, it in ipairs(MasteryExtras.GetInventorySnapshot()) do
		if it.id == itemId then
			beforeAmt = it.amount
			break
		end
	end
	log("Stress:Equip", string.format("Firing %dx concurrent Equip/Unequip on '%s' (before=%d)", count, tostring(itemId), beforeAmt))
	local finished = 0
	for i = 1, count do
		task.spawn(function()
			local ok1, r1 = safeInvoke(equip, itemId)
			local ok2, r2 = safeInvoke(unequip, itemId)
			log("Stress:Equip", string.format("#%d Equip=(%s,%s) Unequip=(%s,%s)", i, tostring(ok1), tostring(r1), tostring(ok2), tostring(r2)))
			finished = finished + 1
		end)
	end
	local t0 = os.clock()
	while finished < count and os.clock() - t0 < 5 do
		task.wait(0.05)
	end
	local afterAmt = 0
	for _, it in ipairs(MasteryExtras.GetInventorySnapshot()) do
		if it.id == itemId then
			afterAmt = it.amount
			break
		end
	end
	log("Stress:Equip", string.format("Done. Item '%s' before=%d after=%d delta=%d", tostring(itemId), beforeAmt, afterAmt, afterAmt - beforeAmt))
	return true
end

-- Trade state transition & concurrency stress test
function MasteryExtras.RunTradeStress(itemId, amount, burstCount)
	local tradeMod = safeRequire(resolvePath(ReplicatedStorage, "Modules", "UIManager", "Trade"))
	local version = (tradeMod and type(tradeMod.State) == "table" and tradeMod.State.Versao) or 1
	local count = math.clamp(tonumber(burstCount) or State.BurstCount, 1, 25)
	local amt = tonumber(amount) or 1
	log("Stress:Trade", string.format("Testing %dx Trade Item+Accept+Cancel burst (item=%s amt=%s ver=%s)",
		count, tostring(itemId), tostring(amt), tostring(version)))
	for i = 1, count do
		task.spawn(function()
			sendUIManager("Trade", "Item", itemId, amt)
			sendUIManager("Trade", "Accept", version)
		end)
	end
	task.wait(0.15)
	sendUIManager("Trade", "Unaccept")
	log("Stress:Trade", "Burst sent. Check trade window / inventory delta.")
	return true
end

-- Bank & Transfer concurrency / boundary test
function MasteryExtras.RunBankTransferStress(targetPlayer, amount, burstCount)
	local remote = resolvePath(ReplicatedStorage, "Remotes", "Balance", "Transfer_Money")
	local count = math.clamp(tonumber(burstCount) or State.BurstCount, 1, 25)
	local beforeMoney = MasteryExtras.GetMoney()
	local amt = tonumber(amount) or 1
	log("Stress:Bank", string.format("Testing %dx Transfer_Money + GuildBank on target=%s amt=%s (beforeMoney=%d)",
		count, targetPlayer and targetPlayer.Name or "nil", tostring(amt), beforeMoney))

	local done = 0
	if remote and targetPlayer then
		for i = 1, count do
			task.spawn(function()
				local ok, res = safeInvoke(remote, targetPlayer, amt)
				log("Stress:Bank", string.format("#%d Transfer(%s) -> ok=%s res=%s", i, tostring(amt), tostring(ok), tostring(res)))
				done = done + 1
			end)
		end
	else
		done = count
		-- Test guild bank deposit concurrency if no target player selected
		for i = 1, count do
			task.spawn(function()
				local ok, msg = sendUIManager("Guilds", "BankDeposit", amt)
				log("Stress:GuildBank", string.format("#%d Deposit(%s) -> ok=%s (%s)", i, tostring(amt), tostring(ok), tostring(msg)))
			end)
		end
	end
	local t0 = os.clock()
	while done < count and os.clock() - t0 < 5 do
		task.wait(0.05)
	end
	local afterMoney = MasteryExtras.GetMoney()
	log("Stress:Bank", string.format("Money before=%d after=%d delta=%d", beforeMoney, afterMoney, afterMoney - beforeMoney))
	return true
end

-- Spawns / DailyRewards concurrency test
function MasteryExtras.RunSpawnsAndRewardsStress(burstCount)
	local count = math.clamp(tonumber(burstCount) or State.BurstCount, 1, 20)
	local spawnsAcao = resolvePath(ReplicatedStorage, "Remotes", "Spawns", "Acao")
	local beforeMoney = MasteryExtras.GetMoney()
	log("Stress:Rewards", string.format("Testing %dx DailyRewards.Claim + Spawns.Acao (beforeMoney=%d)", count, beforeMoney))
	for i = 1, count do
		task.spawn(function()
			sendUIManager("DailyRewards", "Claim")
			if spawnsAcao and spawnsAcao:IsA("RemoteFunction") then
				local ok, res = safeInvoke(spawnsAcao, "Claim")
				log("Stress:Spawns", string.format("#%d Acao('Claim') -> ok=%s res=%s", i, tostring(ok), tostring(res)))
			end
		end)
	end
	task.wait(0.4)
	local afterMoney = MasteryExtras.GetMoney()
	log("Stress:Rewards", string.format("Money before=%d after=%d delta=%d", beforeMoney, afterMoney, afterMoney - beforeMoney))
	return true
end

-- ============================================================================
-- 3. Client QoL, Stamina, Cooldowns, Movement, ESP & Diagnostics
-- ============================================================================

local function installStaminaHook()
	if StaminaHookInstalled then
		return true
	end
	if type(hookmetamethod) ~= "function" or type(getnamecallmethod) ~= "function" then
		return false
	end
	local isCheckCaller = (type(checkcaller) == "function" and checkcaller) or function()
		return false
	end
	local wrapClosure = (type(newcclosure) == "function" and newcclosure) or function(fn)
		return fn
	end
	local removeStamina = resolvePath(ReplicatedStorage, "Remotes", "Status_Utils", "Remove_Stamina")
	local ok = pcall(function()
		local oldNamecall
		oldNamecall = hookmetamethod(game, "__namecall", wrapClosure(function(self, ...)
			local method = getnamecallmethod()
			if StaminaHookActive and not isCheckCaller() and method == "FireServer" then
				if self == removeStamina or (typeof(self) == "Instance" and self.Name == "Remove_Stamina") then
					return nil
				end
			end
			return oldNamecall(self, ...)
		end))
	end)
	if ok then
		StaminaHookInstalled = true
	end
	return StaminaHookInstalled
end

function MasteryExtras.SetInfStamina(enabled)
	State.InfStamina = enabled == true
	StaminaHookActive = State.InfStamina and State.HookStaminaRemote
	if StaminaHookActive then
		installStaminaHook()
	end
end

function MasteryExtras.SetNoCooldowns(enabled)
	State.NoCooldowns = enabled == true
	pcall(function()
		LocalPlayer:SetAttribute("NoCooldowns", State.NoCooldowns)
	end)
	if State.NoCooldowns then
		local cdMod = safeRequire(resolvePath(ReplicatedStorage, "Modules", "CooldownService"))
		if type(cdMod) == "table" and type(cdMod.Data) == "table" then
			table.clear(cdMod.Data)
		end
	end
end

function MasteryExtras.SetNoClip(enabled)
	State.NoClip = enabled == true
	if not State.NoClip then
		local char = LocalPlayer and LocalPlayer.Character
		if char then
			for _, name in ipairs({ "HumanoidRootPart", "UpperTorso", "LowerTorso", "Torso", "Head" }) do
				local part = char:FindFirstChild(name)
				if part and part:IsA("BasePart") then
					part.CanCollide = true
				end
			end
		end
	end
end

function MasteryExtras.SyncServerWalkSpeed(speed)
	local remote = resolvePath(ReplicatedStorage, "Remotes", "Character", "ChangePlayerWalkSpeed")
	return safeFire(remote, LocalPlayer, tonumber(speed) or State.WalkSpeedValue)
end

function MasteryExtras.SetFly(enabled, speed)
	State.FlyEnabled = enabled == true
	if speed then
		State.FlySpeed = tonumber(speed) or State.FlySpeed
	end

	local function cleanupFly()
		if FlyObjects.conn then
			pcall(function()
				FlyObjects.conn:Disconnect()
			end)
			FlyObjects.conn = nil
		end
		if FlyObjects.bv then
			pcall(function()
				FlyObjects.bv:Destroy()
			end)
			FlyObjects.bv = nil
		end
		if FlyObjects.bg then
			pcall(function()
				FlyObjects.bg:Destroy()
			end)
			FlyObjects.bg = nil
		end
		local _, _, hum = getCharacterParts()
		if hum then
			hum.PlatformStand = false
		end
	end

	cleanupFly()
	if not State.FlyEnabled then
		return
	end

	local _, hrp, hum = getCharacterParts()
	if not hrp or not hum then
		return
	end

	local bv = Instance.new("BodyVelocity")
	bv.MaxForce = Vector3.new(1e6, 1e6, 1e6)
	bv.Velocity = Vector3.zero
	bv.Parent = hrp

	local bg = Instance.new("BodyGyro")
	bg.MaxTorque = Vector3.new(1e6, 1e6, 1e6)
	bg.P = 1e4
	bg.CFrame = hrp.CFrame
	bg.Parent = hrp

	FlyObjects.bv = bv
	FlyObjects.bg = bg

	FlyObjects.conn = RunService.RenderStepped:Connect(function()
		if not State.FlyEnabled then
			cleanupFly()
			return
		end
		local _, cHrp, cHum = getCharacterParts()
		local cam = workspace.CurrentCamera
		if not cHrp or not cHum or not cam or bv.Parent ~= cHrp then
			cleanupFly()
			return
		end
		cHum.PlatformStand = true
		local moveVec = Vector3.zero
		-- Keyboard support + universal mobile MoveDirection projection
		if UserInputService:IsKeyDown(Enum.KeyCode.W) then
			moveVec += cam.CFrame.LookVector
		end
		if UserInputService:IsKeyDown(Enum.KeyCode.S) then
			moveVec -= cam.CFrame.LookVector
		end
		if UserInputService:IsKeyDown(Enum.KeyCode.A) then
			moveVec -= cam.CFrame.RightVector
		end
		if UserInputService:IsKeyDown(Enum.KeyCode.D) then
			moveVec += cam.CFrame.RightVector
		end
		if UserInputService:IsKeyDown(Enum.KeyCode.Space) then
			moveVec += Vector3.new(0, 1, 0)
		end
		if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) then
			moveVec -= Vector3.new(0, 1, 0)
		end
		-- Mobile thumbstick fallback when no keyboard directional input
		if moveVec.Magnitude < 0.01 and cHum.MoveDirection.Magnitude > 0.05 then
			local flatLook = Vector3.new(cam.CFrame.LookVector.X, 0, cam.CFrame.LookVector.Z)
			local flatRight = Vector3.new(cam.CFrame.RightVector.X, 0, cam.CFrame.RightVector.Z)
			local fwdAmt = flatLook.Magnitude > 0.01 and cHum.MoveDirection:Dot(flatLook.Unit) or 0
			local sideAmt = flatRight.Magnitude > 0.01 and cHum.MoveDirection:Dot(flatRight.Unit) or 0
			moveVec = (cam.CFrame.LookVector * fwdAmt) + (cam.CFrame.RightVector * sideAmt)
		end

		if moveVec.Magnitude > 0.01 then
			bv.Velocity = moveVec.Unit * State.FlySpeed
		else
			bv.Velocity = Vector3.zero
		end
		bg.CFrame = cam.CFrame
	end)
end

-- ============================================================================
-- ESP Pool (Enemies / Bosses / NPCs / Players)
-- ============================================================================

local ESP_COLORS = {
	Enemy = Color3.fromRGB(255, 85, 85),
	Boss = Color3.fromRGB(255, 185, 50),
	NPC = Color3.fromRGB(90, 210, 255),
	Player = Color3.fromRGB(130, 255, 130),
}

local function ensureESPFolder()
	if ESPFolder and ESPFolder.Parent then
		return ESPFolder
	end
	local parent = getSafeUiContainer()
	if not parent then
		return nil
	end
	local existing = parent:FindFirstChild("OmniX_ESP_Container")
	if existing then
		existing:Destroy()
	end
	local f = Instance.new("Folder")
	f.Name = "OmniX_ESP_Container"
	f.Parent = parent
	ESPFolder = f
	return f
end

local function removeESP(target)
	local rec = ESPCache[target]
	if rec then
		if rec.gui then
			pcall(function()
				rec.gui:Destroy()
			end)
		end
		if rec.highlight then
			pcall(function()
				rec.highlight:Destroy()
			end)
		end
		ESPCache[target] = nil
	end
end

local function clearAllESP()
	for target in pairs(ESPCache) do
		removeESP(target)
	end
	if ESPFolder then
		pcall(function()
			ESPFolder:Destroy()
		end)
		ESPFolder = nil
	end
end

local function upsertESP(model, kind, labelText, adorneePart)
	local folder = ensureESPFolder()
	if not folder or not model or not adorneePart then
		return
	end
	local col = ESP_COLORS[kind] or Color3.new(1, 1, 1)
	local rec = ESPCache[model]
	if not rec then
		local hl = Instance.new("Highlight")
		hl.Name = "ESP_HL"
		hl.Adornee = model
		hl.FillColor = col
		hl.OutlineColor = Color3.new(1, 1, 1)
		hl.FillTransparency = 0.72
		hl.OutlineTransparency = 0.15
		hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		hl.Parent = folder

		local bb = Instance.new("BillboardGui")
		bb.Name = "ESP_BB"
		bb.Adornee = adorneePart
		bb.Size = UDim2.fromOffset(180, 38)
		bb.StudsOffset = Vector3.new(0, 3.2, 0)
		bb.AlwaysOnTop = true
		bb.Parent = folder

		local tl = Instance.new("TextLabel")
		tl.Name = "Text"
		tl.BackgroundTransparency = 1
		tl.Size = UDim2.fromScale(1, 1)
		tl.Font = Enum.Font.GothamBold
		tl.TextSize = 12
		tl.TextColor3 = col
		tl.TextStrokeTransparency = 0.25
		tl.TextStrokeColor3 = Color3.new(0, 0, 0)
		tl.Parent = bb

		rec = { highlight = hl, gui = bb, label = tl, kind = kind }
		ESPCache[model] = rec
	end
	rec.gui.Adornee = adorneePart
	rec.highlight.Adornee = model
	rec.highlight.FillColor = col
	rec.label.TextColor3 = col
	rec.label.Text = labelText
end

local function updateESPCycle()
	local anyEnabled = State.EspEnemies or State.EspBosses or State.EspNPCs or State.EspPlayers
	if not anyEnabled then
		if next(ESPCache) ~= nil then
			clearAllESP()
		end
		return
	end

	local _, myHrp = getCharacterParts()
	local myPos = myHrp and myHrp.Position or Vector3.zero
	local activeTargets = {}

	local function handleModel(model, kind)
		if not model or not model:IsA("Model") then
			return
		end
		local part = model:FindFirstChild("HumanoidRootPart") or model:FindFirstChild("Head") or model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart")
		if not part then
			return
		end
		local dist = (part.Position - myPos).Magnitude
		if dist > State.EspMaxDistance then
			return
		end
		local hum = model:FindFirstChildOfClass("Humanoid")
		local hpText = hum and string.format(" [%d/%d]", math.floor(hum.Health), math.floor(hum.MaxHealth)) or ""
		local text = string.format("%s%s (%dm)", model.Name, hpText, math.floor(dist))
		activeTargets[model] = true
		upsertESP(model, kind, text, part)
	end

	if State.EspEnemies or State.EspBosses then
		local enemys = workspace:FindFirstChild("Enemys")
		if enemys then
			for _, desc in ipairs(enemys:GetDescendants()) do
				if desc:IsA("Model") and desc:FindFirstChildOfClass("Humanoid") then
					local isBoss = desc:GetAttribute("Boss") == true or desc.Name:lower():find("boss", 1, true) ~= nil or desc.Name == "Addwaitya"
					if isBoss and State.EspBosses then
						handleModel(desc, "Boss")
					elseif not isBoss and State.EspEnemies then
						handleModel(desc, "Enemy")
					end
				end
			end
		end
	end

	if State.EspNPCs then
		local npcs = workspace:FindFirstChild("NPCS")
		if npcs then
			for _, folder in ipairs(npcs:GetChildren()) do
				local char = folder:FindFirstChild("Character") or (folder:IsA("Model") and folder or nil)
				if char then
					handleModel(char, "NPC")
				end
			end
		end
	end

	if State.EspPlayers then
		for _, plr in ipairs(Players:GetPlayers()) do
			if plr ~= LocalPlayer and plr.Character then
				handleModel(plr.Character, "Player")
			end
		end
	end

	for cached in pairs(ESPCache) do
		if not activeTargets[cached] or not cached.Parent then
			removeESP(cached)
		end
	end
end

-- ============================================================================
-- Server & Diagnostic Helpers
-- ============================================================================

function MasteryExtras.Rejoin()
	log("Server", "Rejoining current instance...")
	local ok, err = pcall(function()
		TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, LocalPlayer)
	end)
	if not ok then
		log("Server", "Rejoin err: " .. tostring(err))
	end
	return ok, err
end

function MasteryExtras.ServerHop()
	log("Server", "Fetching public servers for PlaceId " .. tostring(game.PlaceId))
	local ok, err = pcall(function()
		local url = string.format("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100", game.PlaceId)
		local raw
		if type(game.HttpGet) == "function" then
			raw = game:HttpGet(url)
		else
			raw = HttpService:GetAsync(url)
		end
		local data = HttpService:JSONDecode(raw)
		for _, srv in ipairs(data.data or {}) do
			if srv.id ~= game.JobId and (srv.playing or 0) < (srv.maxPlayers or 99) then
				TeleportService:TeleportToPlaceInstance(game.PlaceId, srv.id, LocalPlayer)
				return
			end
		end
		error("No available server found")
	end)
	if not ok then
		log("ServerHop", "Failed: " .. tostring(err))
	end
	return ok, err
end

function MasteryExtras.ProbeAdminConsole()
	local adminRem = resolvePath(ReplicatedStorage, "Remotes", "Admin")
	local rankVal = LocalPlayer:FindFirstChild("Rank")
	local rank = rankVal and tostring(rankVal.Value) or "Regular"
	local consoleData = adminRem and adminRem:FindFirstChild("ConsoleData")
	local ok, payload = safeInvoke(consoleData)
	log("AdminDiag", string.format("Rank=%s ConsoleData ok=%s type=%s", rank, tostring(ok), typeof(payload)))
	return rank, ok, payload
end

function MasteryExtras.GetLogs()
	return State.Logs
end

function MasteryExtras.ClearLogs()
	table.clear(State.Logs)
end

-- ============================================================================
-- Lifecycle: Init / Start / Stop / Config
-- ============================================================================

MasteryExtras.Config = State

function MasteryExtras.Init(ctx)
	if type(ctx) == "table" then
		if type(ctx.OnLog) == "function" then
			State.OnLog = ctx.OnLog
		end
		if type(ctx.Config) == "table" then
			for k, v in pairs(ctx.Config) do
				if State[k] ~= nil then
					State[k] = v
				end
			end
		end
	end
	State.Initialized = true
	return MasteryExtras
end

function MasteryExtras.Start()
	if State.Running then
		return MasteryExtras
	end
	if not State.Initialized then
		MasteryExtras.Init()
	end
	State.Running = true

	-- Heartbeat loop: Stamina lock, Anti-Stun, NoCooldowns, WalkSpeed/JumpPower
	trackConn(RunService.Heartbeat:Connect(function()
		if not State.Running then
			return
		end

		if State.InfStamina then
			local stam = resolvePath(LocalPlayer, "atributos", "Temporary", "General_Temporary", "Stamina")
			if stam and stam:IsA("ValueBase") then
				local maxVal = tonumber(stam:GetAttribute("MaxValue")) or 100
				if stam.Value < maxVal then
					stam.Value = maxVal
				end
			end
			if LocalPlayer:GetAttribute("CanRegenStamina") == false then
				LocalPlayer:SetAttribute("CanRegenStamina", true)
			end
		end

		if State.NoCooldowns then
			if LocalPlayer:GetAttribute("NoCooldowns") ~= true then
				LocalPlayer:SetAttribute("NoCooldowns", true)
			end
			local cdMod = safeRequire(resolvePath(ReplicatedStorage, "Modules", "CooldownService"))
			if type(cdMod) == "table" and type(cdMod.Data) == "table" and next(cdMod.Data) ~= nil then
				table.clear(cdMod.Data)
			end
		end

		if State.AntiStun then
			for _, attr in ipairs({ "CanAttack", "CanUseHability", "CanDash", "CanFly", "CanJump", "CanRun", "CanWalk", "CanDoubleJump" }) do
				if LocalPlayer:GetAttribute(attr) == false then
					LocalPlayer:SetAttribute(attr, true)
				end
			end
			if LocalPlayer:GetAttribute("Attacking") == true then
				LocalPlayer:SetAttribute("Attacking", false)
			end
		end

		local _, _, hum = getCharacterParts()
		if hum then
			if State.WalkSpeedEnabled and hum.WalkSpeed ~= State.WalkSpeedValue then
				hum.WalkSpeed = State.WalkSpeedValue
			end
			if State.JumpPowerEnabled then
				if hum.UseJumpPower then
					if hum.JumpPower ~= State.JumpPowerValue then
						hum.JumpPower = State.JumpPowerValue
					end
				else
					local targetHeight = math.max(7.2, State.JumpPowerValue * 0.144)
					if math.abs(hum.JumpHeight - targetHeight) > 0.2 then
						hum.JumpHeight = targetHeight
					end
				end
			end
		end
	end))

	-- NoClip Stepped loop
	trackConn(RunService.Stepped:Connect(function()
		if not State.Running or not State.NoClip then
			return
		end
		local char = LocalPlayer and LocalPlayer.Character
		if not char then
			return
		end
		for _, part in ipairs(char:GetDescendants()) do
			if part:IsA("BasePart") and part.CanCollide then
				part.CanCollide = false
			end
		end
	end))

	-- Infinite Jump
	trackConn(UserInputService.JumpRequest:Connect(function()
		if State.Running and State.InfJump then
			local _, _, hum = getCharacterParts()
			if hum then
				hum:ChangeState(Enum.HumanoidStateType.Jumping)
			end
		end
	end))

	-- Anti-AFK
	trackConn(LocalPlayer.Idled:Connect(function()
		if State.Running and State.AntiAFK and VirtualUser then
			pcall(function()
				VirtualUser:CaptureController()
				VirtualUser:ClickButton2(Vector2.new())
			end)
		end
	end))

	-- Mastery background worker
	local masteryThread = task.spawn(function()
		while State.Running do
			if State.AutoMasteryEnabled or State.AutoMorphKeep or State.AutoMasteryRemotePulse then
				pcall(runAutoMasteryStep)
				task.wait(math.max(0.1, tonumber(State.MasteryInterval) or 0.25))
			else
				task.wait(0.35)
			end
		end
	end)
	table.insert(State.Threads, masteryThread)

	-- ESP background worker (throttled ~5Hz to keep DeltaX mobile FPS smooth)
	local espThread = task.spawn(function()
		while State.Running do
			pcall(updateESPCycle)
			task.wait(0.2)
		end
	end)
	table.insert(State.Threads, espThread)

	log("MasteryExtras", "Started successfully")
	return MasteryExtras
end

function MasteryExtras.Stop()
	local wasWalkSpeed = State.WalkSpeedEnabled
	State.Running = false
	State.AutoMasteryEnabled = false
	State.AutoMorphKeep = false
	State.AutoMasteryRemotePulse = false
	State.InfStamina = false
	StaminaHookActive = false
	State.NoCooldowns = false
	State.AntiStun = false
	State.WalkSpeedEnabled = false
	State.JumpPowerEnabled = false
	State.FlyEnabled = false
	State.NoClip = false
	State.InfJump = false
	State.EspEnemies = false
	State.EspBosses = false
	State.EspNPCs = false
	State.EspPlayers = false
	MasteryExtras.SetFly(false)
	clearAllESP()
	disconnectAll()
	for _, th in ipairs(State.Threads) do
		pcall(task.cancel, th)
	end
	table.clear(State.Threads)
	if wasWalkSpeed then
		local _, _, hum = getCharacterParts()
		if hum then
			pcall(function()
				hum.WalkSpeed = 16
			end)
		end
	end
	pcall(function()
		if LocalPlayer then
			LocalPlayer:SetAttribute("NoCooldowns", false)
		end
	end)
	log("MasteryExtras", "Stopped and cleaned up")
end

return MasteryExtras

end)()

--------------------------------------------------------------------------------
-- WindUI Integration & Unified Hub Controller (DeltaX Mobile + PC + Studio)
--------------------------------------------------------------------------------
local function bootOmniXHub(Combat, FarmRaid, MasteryExtras)
	local cloneref = (type(cloneref) == "function" and cloneref)
		or (type(clonereference) == "function" and clonereference)
		or function(inst)
			return inst
		end

	local Players = cloneref(game:GetService("Players"))
	local UserInputService = cloneref(game:GetService("UserInputService"))
	local Workspace = cloneref(game:GetService("Workspace"))

	local LocalPlayer = Players.LocalPlayer
	if not LocalPlayer then
		Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
		LocalPlayer = Players.LocalPlayer
	end

	-- Idempotent reload guard: cleanly unload any previous instance before mounting
	local globalEnv = (type(getgenv) == "function" and getgenv()) or shared
	if type(globalEnv) == "table" and type(globalEnv.__OMNIX_HUB_CLEANUP) == "function" then
		pcall(globalEnv.__OMNIX_HUB_CLEANUP)
		globalEnv.__OMNIX_HUB_CLEANUP = nil
	end

	local function httpGet(url)
		if type(game.HttpGet) == "function" then
			local ok, body = pcall(function()
				return game:HttpGet(url)
			end)
			if ok and type(body) == "string" and #body > 128 then
				return true, body
			end
		end

		local req = (type(request) == "function" and request)
			or (type(http_request) == "function" and http_request)
			or (type(syn) == "table" and type(syn.request) == "function" and syn.request)
			or (type(http) == "table" and type(http.request) == "function" and http.request)
		if req then
			local rOk, res = pcall(req, { Url = url, Method = "GET" })
			if rOk and type(res) == "table" and type(res.Body) == "string" and #res.Body > 128 then
				return true, res.Body
			end
		end

		return false, nil
	end

	local function loadWindUI()
		local preloaded = nil
		if type(shared) == "table" and shared.__OMNIX_WINDUI ~= nil then
			preloaded = shared.__OMNIX_WINDUI
		elseif type(getgenv) == "function" then
			local env = getgenv()
			if type(env) == "table" and env.__OMNIX_WINDUI ~= nil then
				preloaded = env.__OMNIX_WINDUI
			end
		end

		if type(preloaded) == "function" then
			local okPre, lib = pcall(preloaded)
			if okPre and type(lib) == "table" and type(lib.CreateWindow) == "function" then
				return lib, false
			end
		elseif type(preloaded) == "table" then
			return preloaded, true
		end

		local urls = {
			"https://github.com/Footagesus/WindUI/releases/latest/download/main.lua",
			"https://github.com/Footagesus/WindUI/releases/download/1.6.66/main.lua",
			"https://raw.githubusercontent.com/Footagesus/WindUI/main/dist/main.lua",
		}
		local loaderFn = (type(loadstring) == "function" and loadstring) or load
		if type(loaderFn) ~= "function" then
			error("[OmniX Hub] Neither preloaded WindUI nor loadstring() is available.")
		end

		for _, url in ipairs(urls) do
			local ok, src = httpGet(url)
			if ok and src then
				local chunk, compileErr = loaderFn(src)
				if chunk then
					local execOk, lib = pcall(chunk)
					if execOk and type(lib) == "table" and type(lib.CreateWindow) == "function" then
						return lib, false
					end
				else
					warn("[OmniX Hub] WindUI compile error (" .. url .. "): " .. tostring(compileErr))
				end
			end
		end
		error("[OmniX Hub] Failed to load WindUI from all remote endpoints.")
	end

	local WindUI, isCachedWindUI = loadWindUI()

	local function resolveSafeUiParent()
		if type(gethui) == "function" then
			local ok, res = pcall(gethui)
			if ok and typeof(res) == "Instance" then
				return res
			end
		end
		local okCore, coreGui = pcall(function()
			return cloneref(game:GetService("CoreGui"))
		end)
		if okCore and coreGui then
			local okProbe = pcall(function()
				local probe = Instance.new("Folder")
				probe.Name = "__omnix_ui_probe"
				probe.Parent = coreGui
				probe:Destroy()
			end)
			if okProbe then
				return coreGui
			end
		end
		return LocalPlayer:FindFirstChildOfClass("PlayerGui") or LocalPlayer:WaitForChild("PlayerGui", 5)
	end

	local function ensureWindUIContainers(lowerNotifications)
		local uiParent = resolveSafeUiParent()
		if not uiParent then
			return
		end
		local sg = WindUI.ScreenGui
		if not sg or not sg.Parent then
			sg = Instance.new("ScreenGui")
			sg.Name = "WindUI"
			sg.ResetOnSpawn = false
			sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
			sg.IgnoreGuiInset = true
			sg.ScreenInsets = Enum.ScreenInsets.None
			sg.DisplayOrder = -99999
			sg.Parent = uiParent
			WindUI.ScreenGui = sg
		end
		for _, folderName in ipairs({ "Window", "KeySystem", "Popups", "ToolTips" }) do
			if not sg:FindFirstChild(folderName) then
				local f = Instance.new("Folder")
				f.Name = folderName
				f.Parent = sg
			end
		end
		local notifRecreated = false
		local auxSpecs = {
			{ key = "NotificationGui", name = "WindUI/Notifications" },
			{ key = "DropdownGui", name = "WindUI/Dropdowns" },
			{ key = "TooltipGui", name = "WindUI/Tooltips" },
		}
		for _, spec in ipairs(auxSpecs) do
			local g = WindUI[spec.key]
			if not g or not g.Parent then
				g = Instance.new("ScreenGui")
				g.Name = spec.name
				g.ResetOnSpawn = false
				g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
				g.IgnoreGuiInset = true
				g.Parent = uiParent
				WindUI[spec.key] = g
				if spec.key == "NotificationGui" then
					notifRecreated = true
				end
			end
		end

		local scaleValid = false
		if typeof(WindUI.UIScaleObj) == "Instance" and WindUI.UIScaleObj:IsA("UIScale") then
			scaleValid = pcall(function()
				local u = WindUI.UIScaleObj
				local curParent = u.Parent
				if curParent ~= nil then
					u.Parent = curParent
				else
					-- Probe whether Parent is locked (destroyed UIScale errors when re-parented to non-nil sg)
					u.Parent = sg
					u.Parent = nil
				end
			end)
		end
		if not scaleValid then
			pcall(function()
				if typeof(WindUI.UIScaleObj) == "Instance" then
					WindUI.UIScaleObj:Destroy()
				end
			end)
			local newScale = Instance.new("UIScale")
			newScale.Scale = tonumber(WindUI.UIScale) or 1
			WindUI.UIScaleObj = newScale
		end

		if notifRecreated and type(WindUI.NotificationModule) == "table" and type(WindUI.NotificationModule.Init) == "function" then
			local okInit, holder = pcall(WindUI.NotificationModule.Init, WindUI.NotificationGui)
			if okInit and type(holder) == "table" then
				WindUI.Notify = function(_self, cfg)
					if type(cfg) == "table" then
						cfg.Holder = holder.Frame
						cfg.Window = WindUI.Window
					end
					return WindUI.NotificationModule.New(cfg)
				end
				if type(holder.SetLower) == "function" then
					WindUI.SetNotificationLower = function(_self, val)
						return holder.SetLower(val)
					end
				end
			end
		end
		if lowerNotifications and type(WindUI.SetNotificationLower) == "function" then
			pcall(WindUI.SetNotificationLower, WindUI, true)
		end
	end

	local function resetTabModule(tabMod, clearGuiRefs)
		if type(tabMod) ~= "table" then
			return
		end
		pcall(function()
			if type(tabMod.Tabs) == "table" then
				table.clear(tabMod.Tabs)
			else
				tabMod.Tabs = {}
			end
			if type(tabMod.Containers) == "table" then
				table.clear(tabMod.Containers)
			else
				tabMod.Containers = {}
			end
			tabMod.SelectedTab = nil
			tabMod.TabCount = 0
			if clearGuiRefs then
				tabMod.ToolTipParent = nil
				tabMod.TabHighlight = nil
			end
		end)
	end

	local function clearStaleWindUIState()
		pcall(function()
			local w = WindUI.Window
			local tm = (w and w.TabModule) or WindUI.__OmniXSavedTabModule
			WindUI.Window = nil
			if w and type(w.Destroy) == "function" and not w.Destroyed then
				pcall(w.Destroy, w)
			end
			resetTabModule(tm, true)
			WindUI.CurrentInput = nil
		end)
		for _, key in ipairs({ "ScreenGui", "NotificationGui", "DropdownGui", "TooltipGui" }) do
			pcall(function()
				local gui = WindUI[key]
				-- Keep destroyed Instance reference so WindUI's async 0.4s Destroy coroutine doesn't index nil;
				-- ensureWindUIContainers() checks `not g.Parent` and replaces destroyed ScreenGuis.
				if typeof(gui) == "Instance" and gui.Parent then
					pcall(gui.Destroy, gui)
				end
			end)
		end
		pcall(function()
			local u = WindUI.UIScaleObj
			WindUI.UIScaleObj = nil
			if typeof(u) == "Instance" then
				pcall(u.Destroy, u)
			end
		end)
		pcall(function()
			WindUI.__OmniXLastDestroyClock = os.clock()
		end)
	end

	local function detectExecutorName()
		if type(identifyexecutor) == "function" then
			local ok, name, ver = pcall(identifyexecutor)
			if ok and name then
				return ver and (tostring(name) .. " " .. tostring(ver)) or tostring(name)
			end
		end
		if type(getexecutorname) == "function" then
			local ok, name = pcall(getexecutorname)
			if ok and name then
				return tostring(name)
			end
		end
		return "Roblox Client"
	end

	local isTouchPreferred = false
	pcall(function()
		isTouchPreferred = (UserInputService.PreferredInput == Enum.PreferredInput.Touch)
	end)
	local cam = Workspace.CurrentCamera
	local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
	local isMobile = isTouchPreferred
		or (UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled)
		or (vp.X <= 920)
		or (vp.Y <= 520)
	local isCompact = isMobile or (vp.Y <= 460)
	local winW = isCompact and math.clamp(math.floor(vp.X - 68), 380, 520) or 600
	local winH = isCompact and math.clamp(math.floor(vp.Y - 96), 250, 350) or 470
	local sideW = isCompact and 144 or 190
	local minWinSize = isCompact and Vector2.new(360, 240) or Vector2.new(380, 260)

	if type(WindUI.AddTheme) == "function" then
		pcall(WindUI.AddTheme, WindUI, {
			Name = "OmniDark",
			Accent = Color3.fromHex("#18181B"),
			Dialog = Color3.fromHex("#16161A"),
			Outline = Color3.fromHex("#2E2E38"),
			Text = Color3.fromHex("#F4F4F5"),
			Placeholder = Color3.fromHex("#8E8E9E"),
			Background = Color3.fromHex("#0F0F14"),
			Button = Color3.fromHex("#10B981"),
			Icon = Color3.fromHex("#A1A1AA"),
			Toggle = Color3.fromHex("#22C55E"),
			Slider = Color3.fromHex("#10B981"),
			Checkbox = Color3.fromHex("#10B981"),
			ElementBackground = Color3.fromHex("#1D1D24"),
			ElementBackgroundTransparency = 0,
		})
	end
	if type(WindUI.SetTheme) == "function" then
		pcall(WindUI.SetTheme, WindUI, "OmniDark")
	end

	-- Hub UI state
	local UIState = {
		Alive = true,
		UseSkillDuringFarm = false,
		SelectedTeleportLandmark = nil,
		SelectedTeleportNPC = nil,
		SelectedTeleportBoss = nil,
		SelectedTeleportEventOrCharm = nil,
		SelectedItemId = "",
		CustomItemId = "",
		CustomAmount = "",
		SelectedTargetPlayerName = "",
		PromoCode = "",
		SelectedStressMode = "Inventoria",
		StressLoopEnabled = false,
		MasterControlSlot = 1,
		ConfigName = "default",
		NoCooldownsUnified = false,
		NoClipUnified = false,
	}

	-- Initialize & start backend modules
	Combat.Init()
	Combat.Start()

	FarmRaid.Init({
		AttackCallback = function(_targetModel, _rootPart, _container)
			Combat.PulseAttackOnce()
			if UIState.UseSkillDuringFarm then
				Combat.PulseSkillsOnce()
			end
		end,
	})

	MasteryExtras.Init()
	MasteryExtras.Start()

	-- Wait out WindUI's async 0.4s Window:Destroy() coroutine if reloading a cached WindUI table
	if isCachedWindUI and type(WindUI.__OmniXLastDestroyClock) == "number" then
		local elapsed = os.clock() - WindUI.__OmniXLastDestroyClock
		if elapsed < 0.45 then
			task.wait(0.45 - elapsed)
		end
	end
	if WindUI.Window ~= nil then
		clearStaleWindUIState()
		task.wait(0.45)
	end
	ensureWindUIContainers(isMobile)

	local windowCfg = {
		Title = "OmniX Hub",
		Icon = "sparkles",
		Author = detectExecutorName() .. (isMobile and " (Mobile)" or " (PC)"),
		Folder = "OmniXHub",
		Size = UDim2.fromOffset(winW, winH),
		MinSize = minWinSize,
		MaxSize = Vector2.new(850, 560),
		SideBarWidth = sideW,
		Theme = "OmniDark",
		Transparent = false,
		Acrylic = false,
		Resizable = true,
		AutoScale = true,
		HideSearchBar = false,
		ScrollBarEnabled = true,
		ToggleKey = Enum.KeyCode.RightShift,
		IgnoreAlerts = true,
		User = {
			Enabled = true,
			Anonymous = false,
		},
		OpenButton = {
			Title = "OmniX",
			Icon = "sparkles",
			CornerRadius = UDim.new(0, 16),
			StrokeThickness = 2,
			Color = ColorSequence.new(Color3.fromHex("#10B981"), Color3.fromHex("#3B82F6")),
			OnlyMobile = false,
			Enabled = true,
			Draggable = true,
			Scale = isMobile and 0.9 or 1,
		},
	}

	local okWin, Window = pcall(WindUI.CreateWindow, WindUI, windowCfg)
	if not okWin or type(Window) ~= "table" then
		clearStaleWindUIState()
		task.wait(0.45)
		ensureWindUIContainers(isMobile)
		okWin, Window = pcall(WindUI.CreateWindow, WindUI, windowCfg)
	end
	if not okWin or type(Window) ~= "table" then
		warn("[OmniX Hub] Failed to initialize WindUI window: " .. tostring(Window))
		pcall(Combat.Destroy)
		pcall(FarmRaid.Cleanup)
		pcall(MasteryExtras.Stop)
		if type(globalEnv) == "table" then
			globalEnv.__OMNIX_HUB_CLEANUP = nil
		end
		return
	end

	if Window and type(Window.TabModule) == "table" then
		WindUI.__OmniXSavedTabModule = Window.TabModule
		-- WindUI's internal TabModule (`a.load'aa'`) is a module-level singleton across cached reloads;
		-- clear any stale destroyed tabs/containers and reset TabCount before registering our tabs.
		resetTabModule(Window.TabModule, false)
	end

	if Window and type(Window.Tag) == "function" then
		pcall(Window.Tag, Window, {
			Title = "OmniX",
			Color = Color3.fromHex("#10B981"),
		})
		pcall(Window.Tag, Window, {
			Title = "v" .. tostring(WindUI.Version or "1.6"),
			Color = Color3.fromHex("#3B82F6"),
		})
	end

	local function notify(title, content, icon, duration)
		if type(WindUI.Notify) == "function" then
			pcall(WindUI.Notify, WindUI, {
				Title = title,
				Content = content,
				Icon = icon or "info",
				Duration = duration or 3,
			})
		end
	end

	local function runAsyncAction(label, fn, timeoutSec)
		local finished = false
		local timedOut = false
		local timeout = timeoutSec or 8
		task.spawn(function()
			local ok, errOrRes = pcall(fn)
			finished = true
			if not ok then
				warn("[OmniX Hub] " .. tostring(label) .. " error: " .. tostring(errOrRes))
				if UIState.Alive then
					notify(label, "Error: " .. tostring(errOrRes), "alert-triangle", 3)
				end
			elseif timedOut and UIState.Alive then
				notify(label, "Completed after delay.", "check", 2)
			end
		end)
		task.delay(timeout, function()
			if not finished and UIState.Alive then
				timedOut = true
				notify(label, "Waiting on server response (running in background)...", "clock", 3)
			end
		end)
	end

	local function cleanShutdown()
		if not UIState.Alive then
			return
		end
		UIState.Alive = false
		UIState.StressLoopEnabled = false
		pcall(Combat.Destroy)
		pcall(FarmRaid.Cleanup)
		pcall(MasteryExtras.Stop)
		local w = Window
		pcall(function()
			if WindUI.Window == w then
				WindUI.Window = nil
			end
		end)
		if w and type(w.Destroy) == "function" and not w.Destroyed then
			pcall(w.Destroy, w)
		end
		clearStaleWindUIState()
	end

	if Window and type(Window.OnDestroy) == "function" then
		pcall(Window.OnDestroy, Window, function()
			if UIState.Alive then
				UIState.Alive = false
				UIState.StressLoopEnabled = false
				pcall(Combat.Destroy)
				pcall(FarmRaid.Cleanup)
				pcall(MasteryExtras.Stop)
				pcall(function()
					WindUI.Window = nil
					WindUI.__OmniXLastDestroyClock = os.clock()
				end)
			end
		end)
	end

	if type(globalEnv) == "table" then
		globalEnv.__OMNIX_HUB_CLEANUP = cleanShutdown
	end

	-- Shared helper to coordinate NoCooldowns across Combat & MasteryExtras
	local function setUnifiedNoCooldowns(val)
		UIState.NoCooldownsUnified = val == true
		Combat.Config({ FastAttack = { ClientNoCooldowns = UIState.NoCooldownsUnified } })
		MasteryExtras.SetNoCooldowns(UIState.NoCooldownsUnified)
	end

	-- Shared helper to coordinate NoClip through FarmRaid's collision-preserving controller
	local function setUnifiedNoClip(val)
		UIState.NoClipUnified = val == true
		FarmRaid.SetNoClip(UIState.NoClipUnified)
		MasteryExtras.Config.NoClip = false
	end

	-- Live telemetry references updated periodically
	local TelemetryRefs = {}
	local QuickToggles = {}

	----------------------------------------------------------------------------
	-- Tab 1: Home
	----------------------------------------------------------------------------
	local function buildHomeTab()
		local tab = Window:Tab({ Title = "Home", Icon = "home" })
		local infoSec = tab:Section({ Title = "Overview & Live Telemetry", Icon = "activity", Box = true, Opened = true })
		TelemetryRefs.HomeStatus = infoSec:Paragraph({
			Title = "OmniX Runtime Status",
			Desc = "Initializing telemetry...",
		})
		infoSec:Button({
			Title = "Refresh Telemetry",
			Icon = "refresh-cw",
			Callback = function()
				if TelemetryRefs.RefreshNow then
					TelemetryRefs.RefreshNow()
				end
			end,
		})

		local quickSec = tab:Section({ Title = "Quick Master Switches", Icon = "zap", Box = true, Opened = true })
		QuickToggles.KillAura = quickSec:Toggle({
			Title = "Kill Aura",
			Desc = "Auto-acquire and attack enemies in range",
			Flag = "quick_killaura",
			Value = false,
			Callback = function(v)
				Combat.Config({ KillAura = { Enabled = v } })
			end,
		})
		QuickToggles.FastAttack = quickSec:Toggle({
			Title = "Fast Attack",
			Desc = "Rapid M1 / Sword / Gun attack dispatch",
			Flag = "quick_fastattack",
			Value = false,
			Callback = function(v)
				Combat.Config({ FastAttack = { Enabled = v } })
			end,
		})
		QuickToggles.AutoFarm = quickSec:Toggle({
			Title = "Auto Farm",
			Desc = "Engage Workspace.Enemys targets automatically",
			Flag = "quick_autofarm",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ FarmEnabled = v })
			end,
		})
		QuickToggles.AutoRaid = quickSec:Toggle({
			Title = "Auto Raid",
			Desc = "Queue, host/start, clear, and replay raids",
			Flag = "quick_autoraid",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoRaidEnabled = v })
			end,
		})
		QuickToggles.FastMastery = quickSec:Toggle({
			Title = "Fast Mastery Loop",
			Desc = "Morph & cycle alien attacks on valid enemies",
			Flag = "quick_fastmastery",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.AutoMasteryEnabled = v
			end,
		})
		QuickToggles.InfStamina = quickSec:Toggle({
			Title = "Infinite Stamina",
			Flag = "quick_infstam",
			Value = false,
			Callback = function(v)
				MasteryExtras.SetInfStamina(v)
			end,
		})
		QuickToggles.NoCooldowns = quickSec:Toggle({
			Title = "Client No-Cooldowns",
			Flag = "quick_nocd",
			Value = false,
			Callback = function(v)
				setUnifiedNoCooldowns(v)
			end,
		})
		return tab
	end

	----------------------------------------------------------------------------
	-- Tab 2: Combat
	----------------------------------------------------------------------------
	local function buildCombatTab()
		local tab = Window:Tab({ Title = "Combat", Icon = "swords" })

		local faSec = tab:Section({ Title = "Fast Attack", Icon = "zap", Box = true, Opened = true })
		faSec:Toggle({
			Title = "Enable Fast Attack",
			Flag = "combat_fa_enabled",
			Value = false,
			Callback = function(v)
				Combat.Config({ FastAttack = { Enabled = v } })
				if QuickToggles.FastAttack then
					QuickToggles.FastAttack:Set(v, false)
				end
			end,
		})
		faSec:Dropdown({
			Title = "Attack Mode",
			Flag = "combat_fa_mode",
			Values = { "Auto", "Punch", "Sword", "Gun", "All" },
			Value = "Auto",
			Callback = function(val)
				if type(val) == "string" then
					Combat.Config({ FastAttack = { Mode = val } })
				end
			end,
		})
		faSec:Dropdown({
			Title = "Punch Arg Protocol",
			Flag = "combat_fa_puncharg",
			Values = { "auto", "step", "none", "target", "target_step" },
			Value = "auto",
			Callback = function(val)
				if type(val) == "string" then
					Combat.Config({ FastAttack = { PunchArgMode = val } })
				end
			end,
		})
		faSec:Slider({
			Title = "Attack Interval (ms)",
			Flag = "combat_fa_interval",
			Step = 10,
			Value = { Min = 20, Max = 500, Default = 80 },
			Callback = function(v)
				Combat.Config({ FastAttack = { Interval = v / 1000 } })
			end,
		})
		faSec:Slider({
			Title = "Max Combo Step",
			Flag = "combat_fa_combo",
			Step = 1,
			Value = { Min = 1, Max = 6, Default = 4 },
			Callback = function(v)
				Combat.Config({ FastAttack = { MaxComboStep = v } })
			end,
		})
		faSec:Toggle({
			Title = "Reset Client Debounce",
			Flag = "combat_fa_debounce",
			Value = true,
			Callback = function(v)
				Combat.Config({ FastAttack = { BypassClientDebounce = v } })
			end,
		})
		faSec:Toggle({
			Title = "Clear CooldownService Table",
			Flag = "combat_fa_clearcd",
			Value = false,
			Callback = function(v)
				Combat.Config({ FastAttack = { ClearCooldownService = v } })
			end,
		})
		faSec:Toggle({
			Title = "Fire VFX Bindables",
			Flag = "combat_fa_bindables",
			Value = false,
			Callback = function(v)
				Combat.Config({ FastAttack = { FireBindables = v } })
			end,
		})

		local mhSec = tab:Section({ Title = "Multi-Damage / Multi-Hit", Icon = "layers", Box = true, Opened = true })
		mhSec:Paragraph({
			Title = "Server Authority Note",
			Desc = "Multi-Hit fans client remote packets across hits & AoE targets; server handlers still enforce server-side cooldowns and hit caps.",
		})
		mhSec:Toggle({
			Title = "Enable Multi-Hit Burst",
			Flag = "combat_mh_enabled",
			Value = false,
			Callback = function(v)
				Combat.Config({ MultiHit = { Enabled = v } })
			end,
		})
		mhSec:Slider({
			Title = "Hits Per Attack",
			Flag = "combat_mh_hits",
			Step = 1,
			Value = { Min = 1, Max = 15, Default = 3 },
			Callback = function(v)
				Combat.Config({ MultiHit = { HitsPerAttack = v } })
			end,
		})
		mhSec:Slider({
			Title = "AoE Max Targets",
			Flag = "combat_mh_aoe",
			Step = 1,
			Value = { Min = 1, Max = 15, Default = 3 },
			Callback = function(v)
				Combat.Config({ MultiHit = { AoEMaxTargets = v } })
			end,
		})
		mhSec:Slider({
			Title = "Burst Delay (ms)",
			Flag = "combat_mh_delay",
			Step = 5,
			Value = { Min = 0, Max = 200, Default = 0 },
			Callback = function(v)
				Combat.Config({ MultiHit = { BurstDelay = v / 1000 } })
			end,
		})
		mhSec:Toggle({
			Title = "Include Skills in Multi-Hit",
			Flag = "combat_mh_skills",
			Value = false,
			Callback = function(v)
				Combat.Config({ MultiHit = { IncludeSkills = v } })
			end,
		})
		mhSec:Toggle({
			Title = "Pass Target on Basic Punch/Sword",
			Flag = "combat_mh_passtarget",
			Value = false,
			Callback = function(v)
				Combat.Config({ MultiHit = { PassTargetOnBasic = v } })
			end,
		})

		local kaSec = tab:Section({ Title = "Kill Aura", Icon = "crosshair", Box = true, Opened = true })
		kaSec:Toggle({
			Title = "Enable Kill Aura",
			Flag = "combat_ka_enabled",
			Value = false,
			Callback = function(v)
				Combat.Config({ KillAura = { Enabled = v } })
				if QuickToggles.KillAura then
					QuickToggles.KillAura:Set(v, false)
				end
			end,
		})
		kaSec:Slider({
			Title = "Aura Range (studs)",
			Flag = "combat_ka_range",
			Step = 5,
			Value = { Min = 10, Max = 200, Default = 45 },
			Callback = function(v)
				Combat.Config({ KillAura = { Range = v } })
			end,
		})
		kaSec:Slider({
			Title = "Aura Tick Interval (ms)",
			Flag = "combat_ka_interval",
			Step = 10,
			Value = { Min = 30, Max = 500, Default = 120 },
			Callback = function(v)
				Combat.Config({ KillAura = { Interval = v / 1000 } })
			end,
		})
		kaSec:Slider({
			Title = "Max Targets",
			Flag = "combat_ka_maxtargets",
			Step = 1,
			Value = { Min = 1, Max = 20, Default = 5 },
			Callback = function(v)
				Combat.Config({ KillAura = { MaxTargets = v } })
			end,
		})
		kaSec:Dropdown({
			Title = "Target Priority",
			Flag = "combat_ka_priority",
			Values = { "Closest", "LowestHealth", "BossFirst" },
			Value = "Closest",
			Callback = function(val)
				if type(val) == "string" then
					Combat.Config({ KillAura = { Priority = val } })
				end
			end,
		})
		kaSec:Toggle({
			Title = "Target Enemies",
			Flag = "combat_ka_enemies",
			Value = true,
			Callback = function(v)
				Combat.Config({ KillAura = { TargetEnemies = v } })
			end,
		})
		kaSec:Toggle({
			Title = "Target Bosses",
			Flag = "combat_ka_bosses",
			Value = true,
			Callback = function(v)
				Combat.Config({ KillAura = { TargetBosses = v } })
			end,
		})
		kaSec:Toggle({
			Title = "Target Training Dummies",
			Flag = "combat_ka_dummy",
			Value = true,
			Callback = function(v)
				Combat.Config({ KillAura = { TargetDummy = v } })
			end,
		})
		kaSec:Toggle({
			Title = "Target Players (PvP)",
			Flag = "combat_ka_players",
			Value = false,
			Callback = function(v)
				Combat.Config({ KillAura = { TargetPlayers = v } })
			end,
		})
		kaSec:Toggle({
			Title = "Respect SafeZones",
			Flag = "combat_ka_safezones",
			Value = true,
			Callback = function(v)
				Combat.Config({ KillAura = { RespectSafeZones = v } })
			end,
		})
		kaSec:Toggle({
			Title = "Respect Teams & Party",
			Flag = "combat_ka_teams",
			Value = true,
			Callback = function(v)
				Combat.Config({ KillAura = { RespectTeamsAndParty = v } })
			end,
		})
		kaSec:Toggle({
			Title = "Face Primary Target",
			Flag = "combat_ka_face",
			Value = false,
			Callback = function(v)
				Combat.Config({ KillAura = { FaceTarget = v } })
			end,
		})
		kaSec:Toggle({
			Title = "Hover Behind Target",
			Flag = "combat_ka_hover",
			Value = false,
			Callback = function(v)
				Combat.Config({ KillAura = { HoverTarget = v } })
			end,
		})
		kaSec:Slider({
			Title = "Hover Offset Distance",
			Flag = "combat_ka_hoverdist",
			Step = 1,
			Value = { Min = 2, Max = 20, Default = 4 },
			Callback = function(v)
				Combat.Config({ KillAura = { HoverOffset = Vector3.new(0, 0, v) } })
			end,
		})
		kaSec:Toggle({
			Title = "Auto TargetLock",
			Flag = "combat_ka_lock",
			Value = false,
			Callback = function(v)
				Combat.Config({ KillAura = { AutoLockTarget = v } })
			end,
		})
		kaSec:Toggle({
			Title = "Use M1_Magnet Dash",
			Flag = "combat_ka_magnet",
			Value = false,
			Callback = function(v)
				Combat.Config({ KillAura = { UseMagnetDash = v } })
			end,
		})
		kaSec:Toggle({
			Title = "Aura Triggers Fast Attack",
			Flag = "combat_ka_trigfa",
			Value = true,
			Callback = function(v)
				Combat.Config({ KillAura = { TriggerFastAttack = v } })
			end,
		})

		local skSec = tab:Section({ Title = "Auto Skill Combo (Z/X/C/V/F)", Icon = "flame", Box = true, Opened = true })
		skSec:Toggle({
			Title = "Enable Auto Skill Runner",
			Flag = "combat_sk_enabled",
			Value = false,
			Callback = function(v)
				Combat.Config({ AutoSkill = { Enabled = v } })
			end,
		})
		skSec:Dropdown({
			Title = "Skill Key Slots",
			Flag = "combat_sk_slots",
			Values = { "Z", "X", "C", "V", "F" },
			Value = { "Z", "X", "C", "V", "F" },
			Multi = true,
			AllowNone = true,
			Callback = function(selected)
				if type(selected) == "table" then
					local slots = { Z = false, X = false, C = false, V = false, F = false }
					for _, key in ipairs(selected) do
						if slots[key] ~= nil then
							slots[key] = true
						end
					end
					Combat.Config({ AutoSkill = { Slots = slots } })
				end
			end,
		})
		skSec:Slider({
			Title = "Skill Interval (ms)",
			Flag = "combat_sk_interval",
			Step = 25,
			Value = { Min = 50, Max = 1000, Default = 250 },
			Callback = function(v)
				Combat.Config({ AutoSkill = { Interval = v / 1000 } })
			end,
		})
		skSec:Toggle({
			Title = "Use Alien Skills",
			Flag = "combat_sk_alien",
			Value = true,
			Callback = function(v)
				Combat.Config({ AutoSkill = { UseAlienSkills = v } })
			end,
		})
		skSec:Toggle({
			Title = "Use Sword Special",
			Flag = "combat_sk_sword",
			Value = true,
			Callback = function(v)
				Combat.Config({ AutoSkill = { UseSwordSpecial = v } })
			end,
		})
		skSec:Toggle({
			Title = "Use Grimoire Skills",
			Flag = "combat_sk_grim",
			Value = true,
			Callback = function(v)
				Combat.Config({ AutoSkill = { UseGrimoireSkills = v } })
			end,
		})
		skSec:Toggle({
			Title = "Ignore Client Cooldown Tracking",
			Flag = "combat_sk_ignorecd",
			Value = false,
			Callback = function(v)
				Combat.Config({ AutoSkill = { IgnoreClientCooldown = v } })
			end,
		})
		skSec:Toggle({
			Title = "Require Target in Range",
			Flag = "combat_sk_reqtarget",
			Value = true,
			Callback = function(v)
				Combat.Config({ AutoSkill = { RequireTarget = v } })
			end,
		})
		skSec:Slider({
			Title = "Skill Acquisition Range",
			Flag = "combat_sk_range",
			Step = 5,
			Value = { Min = 15, Max = 200, Default = 65 },
			Callback = function(v)
				Combat.Config({ AutoSkill = { Range = v } })
			end,
		})
		skSec:Button({
			Title = "Equip Sword",
			Icon = "sword",
			Callback = function()
				runAsyncAction("Equip Sword", function()
					Combat.EnsureWeaponEquipped("sword", true)
				end)
			end,
		})
		skSec:Button({
			Title = "Equip Grimoire",
			Icon = "book-open",
			Callback = function()
				runAsyncAction("Equip Grimoire", function()
					Combat.EnsureWeaponEquipped("grimoire", true)
				end)
			end,
		})
		skSec:Button({
			Title = "Pulse Attack Once",
			Icon = "play",
			Callback = function()
				runAsyncAction("Pulse Attack", function()
					Combat.PulseAttackOnce()
				end)
			end,
		})
		skSec:Button({
			Title = "Pulse Skills Once",
			Icon = "play",
			Callback = function()
				runAsyncAction("Pulse Skills", function()
					Combat.PulseSkillsOnce()
				end)
			end,
		})
		return tab
	end

	----------------------------------------------------------------------------
	-- Tab 3: Auto Farm
	----------------------------------------------------------------------------
	local function buildFarmTab()
		local tab = Window:Tab({ Title = "Auto Farm", Icon = "bot" })

		local mobSec = tab:Section({ Title = "Enemy & Mob Farm", Icon = "target", Box = true, Opened = true })
		TelemetryRefs.FarmStatus = mobSec:Paragraph({
			Title = "Farm Status",
			Desc = "Idle",
		})
		mobSec:Toggle({
			Title = "Enable Auto Farm",
			Flag = "farm_enabled",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ FarmEnabled = v })
				if QuickToggles.AutoFarm then
					QuickToggles.AutoFarm:Set(v, false)
				end
			end,
		})
		mobSec:Dropdown({
			Title = "Farm Mode",
			Flag = "farm_mode",
			Values = { "Nearest", "Selected", "LowestLevel", "LowestHP", "Boss", "Dummy" },
			Value = "Nearest",
			Callback = function(val)
				if type(val) == "string" then
					FarmRaid.Configure({ FarmMode = val })
				end
			end,
		})
		local initialEnemies = FarmRaid.GetEnemyNames()
		if #initialEnemies == 0 then
			initialEnemies = { "Addwaitya", "Dummy" }
		end
		local enemyDrop = mobSec:Dropdown({
			Title = "Select Specific Enemy",
			Flag = "farm_selected_enemy",
			Values = initialEnemies,
			Value = initialEnemies[1],
			SearchBarEnabled = true,
			Callback = function(val)
				if type(val) == "string" then
					FarmRaid.Configure({ SelectedEnemy = val })
				end
			end,
		})
		mobSec:Button({
			Title = "Refresh Enemy List",
			Icon = "refresh-cw",
			Callback = function()
				local names = FarmRaid.GetEnemyNames()
				if #names == 0 then
					names = { "None Found" }
				end
				enemyDrop:Refresh(names)
				notify("Auto Farm", "Refreshed " .. tostring(#names) .. " enemy types.", "check", 2)
			end,
		})
		mobSec:Dropdown({
			Title = "Hover Position Mode",
			Flag = "farm_pos_mode",
			Values = { "Above", "Behind", "Below", "Front" },
			Value = "Above",
			Callback = function(val)
				if type(val) == "string" then
					FarmRaid.Configure({ PositionMode = val })
				end
			end,
		})
		mobSec:Slider({
			Title = "Farm Distance (studs)",
			Flag = "farm_distance",
			Step = 1,
			Value = { Min = 2, Max = 25, Default = 7 },
			Callback = function(v)
				FarmRaid.Configure({ FarmDistance = v })
			end,
		})
		mobSec:Slider({
			Title = "Farm Attack Interval (ms)",
			Flag = "farm_atk_interval",
			Step = 10,
			Value = { Min = 50, Max = 500, Default = 140 },
			Callback = function(v)
				FarmRaid.Configure({ AttackInterval = v / 1000 })
			end,
		})
		mobSec:Toggle({
			Title = "Trigger Skills During Farm",
			Flag = "farm_use_skills",
			Value = false,
			Callback = function(v)
				UIState.UseSkillDuringFarm = v
			end,
		})
		mobSec:Toggle({
			Title = "Include Training Dummies",
			Flag = "farm_dummy",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ TargetDummy = v })
			end,
		})
		mobSec:Toggle({
			Title = "Break Destructible Walls",
			Flag = "farm_walls",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ IncludeDestructibleWalls = v })
			end,
		})
		mobSec:Toggle({
			Title = "Respect SafeZones",
			Flag = "farm_safezones",
			Value = true,
			Callback = function(v)
				FarmRaid.Configure({ RespectSafeZones = v })
			end,
		})

		local qSec = tab:Section({ Title = "Auto Quest & Dialogues", Icon = "scroll", Box = true, Opened = true })
		qSec:Toggle({
			Title = "Enable Auto Quest",
			Flag = "farm_auto_quest",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoQuestEnabled = v })
			end,
		})
		qSec:Input({
			Title = "Preferred Quest ID (Optional)",
			Flag = "farm_pref_quest",
			Placeholder = "Leave blank for auto...",
			Value = "",
			Callback = function(txt)
				if type(txt) == "string" then
					local trimmed = txt:gsub("^%s+", ""):gsub("%s+$", "")
					FarmRaid.Configure({ PreferredQuestId = (trimmed ~= "" and trimmed) or nil })
				end
			end,
		})
		qSec:Toggle({
			Title = "Auto Accept Available Quests",
			Flag = "farm_quest_accept",
			Value = true,
			Callback = function(v)
				FarmRaid.Configure({ AutoAcceptNext = v })
			end,
		})
		qSec:Toggle({
			Title = "Auto Turn-In Ready Quests",
			Flag = "farm_quest_turnin",
			Value = true,
			Callback = function(v)
				FarmRaid.Configure({ AutoTurnIn = v })
			end,
		})
		qSec:Toggle({
			Title = "Auto Advance Dialogues",
			Flag = "farm_quest_dlg",
			Value = true,
			Callback = function(v)
				FarmRaid.Configure({ AutoDialogues = v })
			end,
		})
		qSec:Button({
			Title = "Sync Quests Now",
			Icon = "refresh-cw",
			Callback = function()
				runAsyncAction("Quests", function()
					FarmRaid.SyncQuests()
				end)
			end,
		})

		local evSec = tab:Section({ Title = "World Bosses, Events & Story", Icon = "crown", Box = true, Opened = true })
		evSec:Toggle({
			Title = "Auto World Bosses",
			Flag = "farm_world_boss",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoWorldBossEnabled = v })
			end,
		})
		local bossChoices = { "Any" }
		for _, b in ipairs(FarmRaid.Data.WorldBosses) do
			table.insert(bossChoices, b.Name)
		end
		evSec:Dropdown({
			Title = "Target World Boss",
			Flag = "farm_sel_boss",
			Values = bossChoices,
			Value = "Any",
			Callback = function(val)
				if type(val) == "string" then
					FarmRaid.Configure({ SelectedWorldBoss = val })
				end
			end,
		})
		evSec:Toggle({
			Title = "Wait at Boss Spawn",
			Flag = "farm_wait_boss",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ WaitAtBossSpawn = v })
			end,
		})
		evSec:Toggle({
			Title = "Auto Team Events",
			Flag = "farm_team_events",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoTeamEventEnabled = v })
			end,
		})
		evSec:Toggle({
			Title = "Auto Collect Bezel Charms",
			Flag = "farm_bezel",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoBezelCharms = v })
			end,
		})
		evSec:Toggle({
			Title = "Auto Max RV (Historia)",
			Flag = "farm_maxrv",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoMaxRV = v })
			end,
		})
		evSec:Toggle({
			Title = "Auto Mercado (Historia)",
			Flag = "farm_mercado",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoMercado = v })
			end,
		})
		evSec:Toggle({
			Title = "Auto Burning Building (Incendio)",
			Flag = "farm_incendio",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoIncendio = v })
			end,
		})
		evSec:Toggle({
			Title = "Auto Dr. Animo",
			Flag = "farm_animo",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoAnimo = v })
			end,
		})
		evSec:Toggle({
			Title = "Auto Getaway Chase (Assalto)",
			Flag = "farm_assalto",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoAssalto = v })
			end,
		})
		evSec:Toggle({
			Title = "Auto Open Live Chests",
			Flag = "farm_chests",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoChests = v })
			end,
		})
		return tab
	end

	----------------------------------------------------------------------------
	-- Tab 4: Auto Raid
	----------------------------------------------------------------------------
	local function buildRaidTab()
		local tab = Window:Tab({ Title = "Auto Raid", Icon = "shield" })

		local raidSec = tab:Section({ Title = "Mission / Raid Runner", Icon = "swords", Box = true, Opened = true })
		local missionKeys = {}
		for _, m in ipairs(FarmRaid.GetMissionList()) do
			table.insert(missionKeys, m.Key)
		end
		raidSec:Toggle({
			Title = "Enable Auto Raid",
			Flag = "raid_enabled",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ AutoRaidEnabled = v })
				if QuickToggles.AutoRaid then
					QuickToggles.AutoRaid:Set(v, false)
				end
			end,
		})
		raidSec:Dropdown({
			Title = "Mission / Raid Key",
			Flag = "raid_mission_key",
			Values = missionKeys,
			Value = missionKeys[1] or "Drones_1",
			SearchBarEnabled = true,
			Callback = function(val)
				if type(val) == "string" then
					FarmRaid.Configure({ SelectedMission = val })
				end
			end,
		})
		raidSec:Dropdown({
			Title = "Session Mode",
			Flag = "raid_session_mode",
			Values = { "Local", "Publico" },
			Value = "Local",
			Callback = function(val)
				if type(val) == "string" then
					FarmRaid.Configure({ SessionMode = val })
				end
			end,
		})
		raidSec:Dropdown({
			Title = "End Mission Action",
			Flag = "raid_end_action",
			Values = { "Replay", "Return", "None" },
			Value = "Replay",
			Callback = function(val)
				if type(val) == "string" then
					FarmRaid.Configure({ AutoEndAction = val })
				end
			end,
		})
		raidSec:Slider({
			Title = "End Vote Delay (ms)",
			Flag = "raid_vote_delay",
			Step = 100,
			Value = { Min = 200, Max = 3000, Default = 600 },
			Callback = function(v)
				FarmRaid.Configure({ EndVoteDelay = v / 1000 })
			end,
		})
		raidSec:Toggle({
			Title = "Auto Host & Start Lobby",
			Flag = "raid_auto_host",
			Value = true,
			Callback = function(v)
				FarmRaid.Configure({ AutoHostStart = v })
			end,
		})
		raidSec:Toggle({
			Title = "Auto Clear Raid Enemies",
			Flag = "raid_clear_enemies",
			Value = true,
			Callback = function(v)
				FarmRaid.Configure({ AutoClearEnemies = v })
			end,
		})
		raidSec:Toggle({
			Title = "Auto Clear Objective Prompts",
			Flag = "raid_clear_objs",
			Value = true,
			Callback = function(v)
				FarmRaid.Configure({ AutoClearObjectives = v })
			end,
		})
		raidSec:Toggle({
			Title = "Check Minimum Level",
			Flag = "raid_check_lv",
			Value = false,
			Callback = function(v)
				FarmRaid.Configure({ CheckMissionLevel = v })
			end,
		})

		local actSec = tab:Section({ Title = "Manual Raid Controls", Icon = "play", Box = true, Opened = true })
		actSec:Button({
			Title = "Move & Queue Selected Mission",
			Icon = "map-pin",
			Callback = function()
				runAsyncAction("Auto Raid", function()
					local ok, err = FarmRaid.QueueMission(FarmRaid.Config.SelectedMission, FarmRaid.Config.SessionMode)
					notify("Auto Raid", ok and "Queued mission." or tostring(err), ok and "check" or "alert-triangle", 3)
				end, 12)
			end,
		})
		actSec:Button({
			Title = "Start Hosted Mission Now",
			Icon = "play",
			Callback = function()
				runAsyncAction("Start Raid", function()
					FarmRaid.StartHostedMission(FarmRaid.Config.SelectedMission)
				end)
			end,
		})
		actSec:Button({
			Title = "Vote Replay Now",
			Icon = "repeat",
			Callback = function()
				runAsyncAction("Vote Replay", function()
					FarmRaid.VoteEndMission("Replay")
				end)
			end,
		})
		actSec:Button({
			Title = "Vote Return Now",
			Icon = "log-out",
			Callback = function()
				runAsyncAction("Vote Return", function()
					FarmRaid.VoteEndMission("Return")
				end)
			end,
		})
		return tab
	end

	----------------------------------------------------------------------------
	-- Tab 5: Mastery & Watch
	----------------------------------------------------------------------------
	local function buildMasteryTab()
		local tab = Window:Tab({ Title = "Mastery & Watch", Icon = "watch" })

		local mSec = tab:Section({ Title = "Fast Mastery Engine", Icon = "trending-up", Box = true, Opened = true })
		TelemetryRefs.MasteryStatus = mSec:Paragraph({
			Title = "Alien Mastery Telemetry",
			Desc = "Checking mastery...",
		})
		local knownAliens = MasteryExtras.GetAllKnownAliens()
		if #knownAliens == 0 then
			knownAliens = { "heatblast", "xrl8", "fourarms", "diamond", "alienx" }
		end
		local alienDrop = mSec:Dropdown({
			Title = "Select Target Alien",
			Flag = "mastery_alien",
			Values = knownAliens,
			Value = knownAliens[1],
			SearchBarEnabled = true,
			Callback = function(val)
				if type(val) == "string" then
					MasteryExtras.Config.SelectedAlien = val
				end
			end,
		})
		mSec:Button({
			Title = "Refresh Alien List",
			Icon = "refresh-cw",
			Callback = function()
				local list = MasteryExtras.GetAllKnownAliens()
				if #list > 0 then
					alienDrop:Refresh(list)
				end
			end,
		})
		mSec:Toggle({
			Title = "Auto Fast Mastery Loop",
			Desc = "Keeps alien morphed & bursts Punch + Alien powers on nearest valid enemy",
			Flag = "mastery_auto",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.AutoMasteryEnabled = v
				if QuickToggles.FastMastery then
					QuickToggles.FastMastery:Set(v, false)
				end
			end,
		})
		mSec:Slider({
			Title = "Target Mastery Level",
			Flag = "mastery_target_lv",
			Step = 1,
			Value = { Min = 1, Max = 100, Default = 100 },
			Callback = function(v)
				MasteryExtras.Config.TargetMasteryLevel = v
			end,
		})
		mSec:Slider({
			Title = "Mastery Loop Interval (ms)",
			Flag = "mastery_interval",
			Step = 25,
			Value = { Min = 100, Max = 1500, Default = 250 },
			Callback = function(v)
				MasteryExtras.Config.MasteryInterval = v / 1000
			end,
		})
		mSec:Toggle({
			Title = "Auto Cycle Unlocked Aliens < Target",
			Flag = "mastery_cycle",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.AutoCycleAliens = v
			end,
		})
		mSec:Toggle({
			Title = "Keep Target Alien Morphed",
			Flag = "mastery_keep_morph",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.AutoMorphKeep = v
			end,
		})
		mSec:Toggle({
			Title = "Auto Pulse Mastery_Up Remote",
			Flag = "mastery_pulse_remote",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.AutoMasteryRemotePulse = v
			end,
		})
		mSec:Toggle({
			Title = "Auto Position Above Mastery Target",
			Flag = "mastery_autopos",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.AutoPositionForMastery = v
			end,
		})
		mSec:Toggle({
			Title = "Auto Unlock Attack Loadouts",
			Flag = "mastery_unlock_loadout",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.AutoUnlockLoadouts = v
			end,
		})

		local wSec = tab:Section({ Title = "Omnitrix & Loadout Actions", Icon = "cpu", Box = true, Opened = true })
		wSec:Button({
			Title = "Morph Selected Alien",
			Icon = "sparkles",
			Callback = function()
				runAsyncAction("Morph", function()
					MasteryExtras.MorphAlien(MasteryExtras.Config.SelectedAlien)
				end)
			end,
		})
		wSec:Button({
			Title = "Unmorph",
			Icon = "user",
			Callback = function()
				runAsyncAction("Unmorph", MasteryExtras.Unmorph)
			end,
		})
		wSec:Button({
			Title = "Pulse Mastery_Up Once",
			Icon = "arrow-up-circle",
			Callback = function()
				runAsyncAction("Mastery_Up", function()
					MasteryExtras.PulseMasteryUp(MasteryExtras.Config.SelectedAlien)
				end)
			end,
		})
		wSec:Button({
			Title = "Unlock Selected Alien",
			Icon = "unlock",
			Callback = function()
				runAsyncAction("Unlock Alien", function()
					MasteryExtras.UnlockAlien(MasteryExtras.Config.SelectedAlien)
				end)
			end,
		})
		wSec:Button({
			Title = "Unlock ALL Available Aliens",
			Icon = "key",
			Callback = function()
				runAsyncAction("Unlock All Aliens", function()
					local n = MasteryExtras.UnlockAllAvailableAliens()
					notify("Omnitrix", "Unlocked " .. tostring(n) .. " aliens.", "check", 3)
				end, 20)
			end,
		})
		wSec:Button({
			Title = "Unlock All Loadouts (Selected Alien)",
			Icon = "grid",
			Callback = function()
				runAsyncAction("Unlock Loadouts", function()
					MasteryExtras.UnlockAllAttackLoadouts(MasteryExtras.Config.SelectedAlien)
				end, 15)
			end,
		})
		wSec:Button({
			Title = "Enable Master Control",
			Icon = "zap",
			Callback = function()
				runAsyncAction("Master Control", function()
					MasteryExtras.SetMasterControl(true)
				end)
			end,
		})
		wSec:Button({
			Title = "Disable Master Control",
			Icon = "power",
			Callback = function()
				runAsyncAction("Master Control", function()
					MasteryExtras.SetMasterControl(false)
				end)
			end,
		})
		wSec:Slider({
			Title = "Master Control Slot (1-5)",
			Flag = "mastery_mc_slot",
			Step = 1,
			Value = { Min = 1, Max = 5, Default = 1 },
			Callback = function(v)
				UIState.MasterControlSlot = v
			end,
		})
		wSec:Button({
			Title = "Bind Selected Alien to MC Slot",
			Icon = "link",
			Callback = function()
				runAsyncAction("MC Keybind", function()
					MasteryExtras.SetMasterControlKeybind(MasteryExtras.Config.SelectedAlien, UIState.MasterControlSlot)
				end)
			end,
		})
		wSec:Button({
			Title = "Reset Playlist",
			Icon = "rotate-ccw",
			Callback = function()
				runAsyncAction("Reset Playlist", MasteryExtras.ResetPlaylist)
			end,
		})
		return tab
	end

	----------------------------------------------------------------------------
	-- Tab 6: Inventory & Dupe
	----------------------------------------------------------------------------
	local function buildEconTab()
		local tab = Window:Tab({ Title = "Inventory & Dupe", Icon = "package" })

		local invSec = tab:Section({ Title = "Target Item & Telemetry", Icon = "database", Box = true, Opened = true })
		TelemetryRefs.EconStatus = invSec:Paragraph({
			Title = "Inventory & Economy Logs",
			Desc = "Money: 0 | Items: 0",
		})

		local function getItemChoices()
			local out, seen = {}, {}
			for _, it in ipairs(MasteryExtras.GetInventorySnapshot()) do
				if type(it.id) == "string" and it.id ~= "" and not seen[it.id] then
					seen[it.id] = true
					table.insert(out, it.id)
				end
			end
			if #out == 0 then
				table.insert(out, "(Empty Inventory)")
			end
			return out
		end

		local function getPlayerChoices()
			local out, seen = {}, {}
			for _, p in ipairs(Players:GetPlayers()) do
				if p ~= LocalPlayer and not seen[p.Name] then
					seen[p.Name] = true
					table.insert(out, p.Name)
				end
			end
			if #out == 0 then
				table.insert(out, "(No Other Players)")
			end
			return out
		end

		local itemDrop = invSec:Dropdown({
			Title = "Inventory Item",
			Flag = "econ_item_select",
			Values = getItemChoices(),
			Value = getItemChoices()[1],
			SearchBarEnabled = true,
			Callback = function(val)
				if type(val) == "string" and val ~= "(Empty Inventory)" then
					UIState.SelectedItemId = val
					MasteryExtras.Config.SelectedItemId = val
				end
			end,
		})
		invSec:Input({
			Title = "Custom Item ID Override",
			Flag = "econ_custom_item",
			Placeholder = "Optional exact ItemId...",
			Value = "",
			Callback = function(txt)
				if type(txt) == "string" then
					UIState.CustomItemId = txt:gsub("^%s+", ""):gsub("%s+$", "")
				end
			end,
		})
		local plrDrop = invSec:Dropdown({
			Title = "Target Player (Trade / Transfer)",
			Flag = "econ_target_player",
			Values = getPlayerChoices(),
			Value = getPlayerChoices()[1],
			Callback = function(val)
				if type(val) == "string" and val ~= "(No Other Players)" then
					UIState.SelectedTargetPlayerName = val
					MasteryExtras.Config.SelectedTargetPlayer = Players:FindFirstChild(val)
				end
			end,
		})
		invSec:Button({
			Title = "Refresh Inventory & Players",
			Icon = "refresh-cw",
			Callback = function()
				itemDrop:Refresh(getItemChoices())
				plrDrop:Refresh(getPlayerChoices())
				if TelemetryRefs.RefreshNow then
					TelemetryRefs.RefreshNow()
				end
			end,
		})
		invSec:Slider({
			Title = "Concurrent Burst Count",
			Flag = "econ_burst_count",
			Step = 1,
			Value = { Min = 1, Max = 30, Default = 5 },
			Callback = function(v)
				MasteryExtras.Config.BurstCount = v
			end,
		})
		invSec:Slider({
			Title = "Transfer / Trade Amount",
			Flag = "econ_amount",
			Step = 1,
			Value = { Min = 1, Max = 10000, Default = 1 },
			Callback = function(v)
				MasteryExtras.Config.TransferAmount = v
			end,
		})
		invSec:Input({
			Title = "Custom Amount Override (Optional)",
			Flag = "econ_custom_amt",
			Placeholder = "e.g. 1, 0, -1",
			Value = "",
			Callback = function(txt)
				if type(txt) == "string" then
					UIState.CustomAmount = txt:gsub("^%s+", ""):gsub("%s+$", "")
				end
			end,
		})

		local function activeItem()
			if UIState.CustomItemId ~= "" then
				return UIState.CustomItemId
			end
			return UIState.SelectedItemId
		end

		local function activeAmount()
			local parsed = tonumber(UIState.CustomAmount)
			return parsed or MasteryExtras.Config.TransferAmount or 1
		end

		local function activeTargetPlayer()
			if UIState.SelectedTargetPlayerName ~= "" then
				return Players:FindFirstChild(UIState.SelectedTargetPlayerName)
			end
			return MasteryExtras.Config.SelectedTargetPlayer
		end

		local dupeSec = tab:Section({ Title = "Dupe & Concurrency Routines", Icon = "copy", Box = true, Opened = true })
		dupeSec:Button({
			Title = "Inventoria Pillar + Equip Burst",
			Desc = "Concurrent Inventoria.Acao (Entrar/Definir/Sair) + Equip_Item delta test",
			Icon = "layers",
			Callback = function()
				runAsyncAction("Inventoria Burst", function()
					MasteryExtras.RunInventoriaStress(activeItem(), MasteryExtras.Config.BurstCount)
				end, 12)
			end,
		})
		dupeSec:Button({
			Title = "Equip / Unequip Concurrent Swap",
			Desc = "Concurrent Equip_Item / Unequip_Item race test with Amount delta log",
			Icon = "repeat",
			Callback = function()
				runAsyncAction("Equip Swap Burst", function()
					MasteryExtras.RunEquipStress(activeItem(), MasteryExtras.Config.BurstCount)
				end, 10)
			end,
		})
		dupeSec:Button({
			Title = "Trade Item + Accept + Unaccept Burst",
			Desc = "Concurrent Trade Item/Accept/Unaccept state transition test",
			Icon = "arrow-left-right",
			Callback = function()
				runAsyncAction("Trade Burst", function()
					MasteryExtras.RunTradeStress(activeItem(), activeAmount(), MasteryExtras.Config.BurstCount)
				end)
			end,
		})
		dupeSec:Button({
			Title = "Bank Transfer / Guild Bank Burst",
			Desc = "Concurrent Balance.Transfer_Money / Guilds BankDeposit test",
			Icon = "landmark",
			Callback = function()
				runAsyncAction("Bank Burst", function()
					MasteryExtras.RunBankTransferStress(activeTargetPlayer(), activeAmount(), MasteryExtras.Config.BurstCount)
				end, 10)
			end,
		})
		dupeSec:Button({
			Title = "Spawns.Acao + DailyRewards Burst",
			Desc = "Concurrent DailyRewards.Claim & Spawns.Acao delta test",
			Icon = "gift",
			Callback = function()
				runAsyncAction("Spawns & Rewards Burst", function()
					MasteryExtras.RunSpawnsAndRewardsStress(MasteryExtras.Config.BurstCount)
				end)
			end,
		})
		dupeSec:Dropdown({
			Title = "Loop Stress Routine Mode",
			Flag = "econ_stress_mode",
			Values = { "Inventoria", "EquipSwap", "Trade", "Bank", "SpawnsRewards" },
			Value = "Inventoria",
			Callback = function(val)
				if type(val) == "string" then
					UIState.SelectedStressMode = val
				end
			end,
		})
		dupeSec:Toggle({
			Title = "Loop Selected Routine",
			Flag = "econ_stress_loop",
			Value = false,
			Callback = function(v)
				UIState.StressLoopEnabled = v
				if v then
					task.spawn(function()
						while UIState.Alive and UIState.StressLoopEnabled do
							local mode = UIState.SelectedStressMode
							if mode == "Inventoria" then
								MasteryExtras.RunInventoriaStress(activeItem(), MasteryExtras.Config.BurstCount)
							elseif mode == "EquipSwap" then
								MasteryExtras.RunEquipStress(activeItem(), MasteryExtras.Config.BurstCount)
							elseif mode == "Trade" then
								MasteryExtras.RunTradeStress(activeItem(), activeAmount(), MasteryExtras.Config.BurstCount)
							elseif mode == "Bank" then
								MasteryExtras.RunBankTransferStress(activeTargetPlayer(), activeAmount(), MasteryExtras.Config.BurstCount)
							elseif mode == "SpawnsRewards" then
								MasteryExtras.RunSpawnsAndRewardsStress(MasteryExtras.Config.BurstCount)
							end
							task.wait(0.6)
						end
					end)
				end
			end,
		})
		dupeSec:Button({
			Title = "Equip Selected Item",
			Icon = "check",
			Callback = function()
				runAsyncAction("Equip Item", function()
					MasteryExtras.EquipItemById(activeItem(), true)
				end)
			end,
		})
		dupeSec:Button({
			Title = "Unequip Selected Item",
			Icon = "x",
			Callback = function()
				runAsyncAction("Unequip Item", function()
					MasteryExtras.EquipItemById(activeItem(), false)
				end)
			end,
		})
		dupeSec:Button({
			Title = "Clear Telemetry Logs",
			Icon = "trash-2",
			Callback = function()
				MasteryExtras.ClearLogs()
				if TelemetryRefs.RefreshNow then
					TelemetryRefs.RefreshNow()
				end
			end,
		})

		local rewSec = tab:Section({ Title = "Rewards & Code Redemption", Icon = "gift", Box = true, Opened = true })
		rewSec:Button({
			Title = "Claim Daily Reward",
			Icon = "calendar",
			Callback = function()
				runAsyncAction("Daily Reward", MasteryExtras.ClaimDailyReward)
			end,
		})
		rewSec:Button({
			Title = "Claim Group Reward",
			Icon = "users",
			Callback = function()
				runAsyncAction("Group Reward", MasteryExtras.ClaimGroupReward)
			end,
		})
		rewSec:Input({
			Title = "Redeem Code",
			Flag = "econ_code_input",
			Placeholder = "Enter code...",
			Value = "",
			Callback = function(txt)
				if type(txt) == "string" then
					UIState.PromoCode = txt:gsub("^%s+", ""):gsub("%s+$", "")
				end
			end,
		})
		rewSec:Button({
			Title = "Redeem Entered Code",
			Icon = "ticket",
			Callback = function()
				if UIState.PromoCode ~= "" then
					runAsyncAction("Redeem Code", function()
						MasteryExtras.RedeemCode(UIState.PromoCode)
					end)
				end
			end,
		})
		return tab
	end

	----------------------------------------------------------------------------
	-- Tab 7: Teleports & World
	----------------------------------------------------------------------------
	local function buildTeleportsTab()
		local tab = Window:Tab({ Title = "Teleports", Icon = "map-pin" })

		local navSec = tab:Section({ Title = "Navigation & Streaming Safety", Icon = "navigation", Box = true, Opened = true })
		navSec:Dropdown({
			Title = "Movement Mode",
			Flag = "tp_move_mode",
			Values = { "Tween", "StepCFrame", "Instant" },
			Value = "Tween",
			Callback = function(val)
				if type(val) == "string" then
					FarmRaid.Configure({ MoveMode = val })
				end
			end,
		})
		navSec:Slider({
			Title = "Tween Speed",
			Flag = "tp_tween_speed",
			Step = 10,
			Value = { Min = 50, Max = 600, Default = 240 },
			Callback = function(v)
				FarmRaid.Configure({ TweenSpeed = v })
			end,
		})
		navSec:Slider({
			Title = "StepCFrame Size",
			Flag = "tp_step_size",
			Step = 4,
			Value = { Min = 10, Max = 120, Default = 48 },
			Callback = function(v)
				FarmRaid.Configure({ StepSize = v })
			end,
		})
		navSec:Toggle({
			Title = "Streaming Pre-Load",
			Flag = "tp_streaming",
			Value = true,
			Callback = function(v)
				FarmRaid.Configure({ UseStreamingLoad = v })
			end,
		})
		navSec:Toggle({
			Title = "Safe Anti-Fall Guard",
			Flag = "tp_antifall",
			Value = true,
			Callback = function(v)
				FarmRaid.SetAntiFall(v)
			end,
		})
		navSec:Toggle({
			Title = "NoClip (Unified)",
			Flag = "tp_noclip",
			Value = false,
			Callback = function(v)
				setUnifiedNoClip(v)
			end,
		})

		local locSec = tab:Section({ Title = "World Teleports", Icon = "compass", Box = true, Opened = true })
		local landmarks = FarmRaid.GetTeleportNames("IslandsAndLandmarks")
		UIState.SelectedTeleportLandmark = landmarks[1]
		locSec:Dropdown({
			Title = "Islands & Landmarks",
			Flag = "tp_landmark",
			Values = landmarks,
			Value = landmarks[1],
			SearchBarEnabled = true,
			Callback = function(val)
				if type(val) == "string" then
					UIState.SelectedTeleportLandmark = val
				end
			end,
		})
		locSec:Button({
			Title = "Teleport to Landmark",
			Icon = "map-pin",
			Callback = function()
				if UIState.SelectedTeleportLandmark then
					runAsyncAction("Teleport", function()
						FarmRaid.TeleportTo(UIState.SelectedTeleportLandmark)
					end, 12)
				end
			end,
		})

		local npcs = FarmRaid.GetTeleportNames("NPCs")
		if #npcs == 0 then
			npcs = { "(No Live NPCs)" }
		end
		UIState.SelectedTeleportNPC = npcs[1]
		local npcDrop = locSec:Dropdown({
			Title = "Live NPCs",
			Flag = "tp_npc",
			Values = npcs,
			Value = npcs[1],
			SearchBarEnabled = true,
			Callback = function(val)
				if type(val) == "string" then
					UIState.SelectedTeleportNPC = val
				end
			end,
		})
		locSec:Button({
			Title = "Refresh Live NPCs",
			Icon = "refresh-cw",
			Callback = function()
				local list = FarmRaid.GetTeleportNames("NPCs")
				if #list == 0 then
					list = { "(No Live NPCs)" }
				end
				npcDrop:Refresh(list)
			end,
		})
		locSec:Button({
			Title = "Teleport to NPC",
			Icon = "user",
			Callback = function()
				if UIState.SelectedTeleportNPC and UIState.SelectedTeleportNPC ~= "(No Live NPCs)" then
					runAsyncAction("Teleport NPC", function()
						FarmRaid.TeleportTo(UIState.SelectedTeleportNPC)
					end, 12)
				end
			end,
		})
		locSec:Button({
			Title = "Teleport & Trigger NPC Prompt",
			Icon = "message-square",
			Callback = function()
				if UIState.SelectedTeleportNPC and UIState.SelectedTeleportNPC ~= "(No Live NPCs)" then
					runAsyncAction("NPC Interact", function()
						for _, npc in ipairs(FarmRaid.GetLiveNPCs()) do
							if npc.Name == UIState.SelectedTeleportNPC then
								FarmRaid.MoveToCFrame(npc.CFrame * CFrame.new(0, 0, 4))
								if npc.Prompt then
									task.wait(0.15)
									FarmRaid.TriggerPrompt(npc.Prompt)
								end
								break
							end
						end
					end, 12)
				end
			end,
		})

		local bossSpawns = FarmRaid.GetTeleportNames("WorldBosses")
		UIState.SelectedTeleportBoss = bossSpawns[1]
		locSec:Dropdown({
			Title = "World Boss Spawns",
			Flag = "tp_boss",
			Values = bossSpawns,
			Value = bossSpawns[1],
			Callback = function(val)
				if type(val) == "string" then
					UIState.SelectedTeleportBoss = val
				end
			end,
		})
		locSec:Button({
			Title = "Teleport to Boss Spawn",
			Icon = "crown",
			Callback = function()
				if UIState.SelectedTeleportBoss then
					runAsyncAction("Boss Teleport", function()
						FarmRaid.TeleportTo(UIState.SelectedTeleportBoss)
					end, 12)
				end
			end,
		})

		local evCharms = {}
		for _, n in ipairs(FarmRaid.GetTeleportNames("BezelCharms")) do
			table.insert(evCharms, n)
		end
		for _, n in ipairs(FarmRaid.GetTeleportNames("TeamEvents")) do
			table.insert(evCharms, n)
		end
		UIState.SelectedTeleportEventOrCharm = evCharms[1]
		locSec:Dropdown({
			Title = "Bezel Charms & Team Events",
			Flag = "tp_evcharm",
			Values = evCharms,
			Value = evCharms[1],
			SearchBarEnabled = true,
			Callback = function(val)
				if type(val) == "string" then
					UIState.SelectedTeleportEventOrCharm = val
				end
			end,
		})
		locSec:Button({
			Title = "Teleport to Charm / Event",
			Icon = "sparkles",
			Callback = function()
				if UIState.SelectedTeleportEventOrCharm then
					runAsyncAction("Event Teleport", function()
						FarmRaid.TeleportTo(UIState.SelectedTeleportEventOrCharm)
					end, 12)
				end
			end,
		})
		locSec:Button({
			Title = "Teleport & Open Nearest Chest",
			Icon = "box",
			Callback = function()
				runAsyncAction("Chest Open", function()
					local chests = FarmRaid.GetLiveChests()
					if #chests == 0 then
						FarmRaid.RequestStream(Vector3.new(-1077.4, -604.5, -4339.4), 3)
						chests = FarmRaid.GetLiveChests()
					end
					if #chests > 0 then
						FarmRaid.MoveToCFrame(chests[1].CFrame * CFrame.new(0, 3, 0))
						task.wait(0.15)
						FarmRaid.TriggerPrompt(chests[1].Prompt)
						notify("Chests", "Triggered " .. tostring(chests[1].Name), "check", 2)
					else
						notify("Chests", "No live chests found nearby.", "alert-triangle", 2)
					end
				end, 12)
			end,
		})
		return tab
	end

	----------------------------------------------------------------------------
	-- Tab 8: Player & ESP
	----------------------------------------------------------------------------
	local function buildPlayerEspTab()
		local tab = Window:Tab({ Title = "Player & ESP", Icon = "eye" })

		local pSec = tab:Section({ Title = "Player & Mobility", Icon = "user", Box = true, Opened = true })
		pSec:Toggle({
			Title = "Infinite Stamina",
			Flag = "plr_infstam",
			Value = false,
			Callback = function(v)
				MasteryExtras.SetInfStamina(v)
				if QuickToggles.InfStamina then
					QuickToggles.InfStamina:Set(v, false)
				end
			end,
		})
		pSec:Toggle({
			Title = "Hook Remove_Stamina Remote",
			Desc = "Blocks client Remove_Stamina FireServer via __namecall when available",
			Flag = "plr_hookstam",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.HookStaminaRemote = v
				MasteryExtras.SetInfStamina(MasteryExtras.Config.InfStamina)
			end,
		})
		pSec:Toggle({
			Title = "Client No-Cooldowns",
			Flag = "plr_nocd",
			Value = false,
			Callback = function(v)
				setUnifiedNoCooldowns(v)
				if QuickToggles.NoCooldowns then
					QuickToggles.NoCooldowns:Set(v, false)
				end
			end,
		})
		pSec:Toggle({
			Title = "Anti-Stun Lock Reset",
			Flag = "plr_antistun",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.AntiStun = v
			end,
		})
		pSec:Toggle({
			Title = "WalkSpeed Override",
			Flag = "plr_ws_enabled",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.WalkSpeedEnabled = v
			end,
		})
		pSec:Slider({
			Title = "WalkSpeed Value",
			Flag = "plr_ws_val",
			Step = 2,
			Value = { Min = 16, Max = 200, Default = 32 },
			Callback = function(v)
				MasteryExtras.Config.WalkSpeedValue = v
			end,
		})
		pSec:Button({
			Title = "Sync WalkSpeed Remote",
			Icon = "gauge",
			Callback = function()
				runAsyncAction("WalkSpeed Sync", function()
					MasteryExtras.SyncServerWalkSpeed(MasteryExtras.Config.WalkSpeedValue)
				end)
			end,
		})
		pSec:Toggle({
			Title = "JumpPower Override",
			Flag = "plr_jp_enabled",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.JumpPowerEnabled = v
			end,
		})
		pSec:Slider({
			Title = "JumpPower Value",
			Flag = "plr_jp_val",
			Step = 5,
			Value = { Min = 50, Max = 300, Default = 75 },
			Callback = function(v)
				MasteryExtras.Config.JumpPowerValue = v
			end,
		})
		pSec:Toggle({
			Title = "Infinite Jump",
			Flag = "plr_infjump",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.InfJump = v
			end,
		})
		pSec:Toggle({
			Title = "Fly (Mobile & PC)",
			Flag = "plr_fly",
			Value = false,
			Callback = function(v)
				MasteryExtras.SetFly(v, MasteryExtras.Config.FlySpeed)
			end,
		})
		pSec:Slider({
			Title = "Fly Speed",
			Flag = "plr_fly_speed",
			Step = 5,
			Value = { Min = 20, Max = 300, Default = 80 },
			Callback = function(v)
				MasteryExtras.Config.FlySpeed = v
			end,
		})
		pSec:Toggle({
			Title = "Anti-AFK",
			Flag = "plr_antiafk",
			Value = true,
			Callback = function(v)
				MasteryExtras.Config.AntiAFK = v
			end,
		})

		local espSec = tab:Section({ Title = "ESP Visuals", Icon = "scan", Box = true, Opened = true })
		espSec:Toggle({
			Title = "Enemy ESP",
			Flag = "esp_enemies",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.EspEnemies = v
			end,
		})
		espSec:Toggle({
			Title = "Boss ESP",
			Flag = "esp_bosses",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.EspBosses = v
			end,
		})
		espSec:Toggle({
			Title = "NPC ESP",
			Flag = "esp_npcs",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.EspNPCs = v
			end,
		})
		espSec:Toggle({
			Title = "Player ESP",
			Flag = "esp_players",
			Value = false,
			Callback = function(v)
				MasteryExtras.Config.EspPlayers = v
			end,
		})
		espSec:Slider({
			Title = "ESP Max Distance",
			Flag = "esp_maxdist",
			Step = 100,
			Value = { Min = 100, Max = 5000, Default = 2000 },
			Callback = function(v)
				MasteryExtras.Config.EspMaxDistance = v
			end,
		})

		local srvSec = tab:Section({ Title = "Server & Diagnostics", Icon = "server", Box = true, Opened = true })
		srvSec:Button({
			Title = "Rejoin Current Server",
			Icon = "rotate-cw",
			Callback = function()
				runAsyncAction("Rejoin", MasteryExtras.Rejoin)
			end,
		})
		srvSec:Button({
			Title = "Server Hop (Public)",
			Icon = "globe",
			Callback = function()
				runAsyncAction("Server Hop", MasteryExtras.ServerHop, 12)
			end,
		})
		srvSec:Button({
			Title = "Probe AdminConsole Data",
			Icon = "terminal",
			Callback = function()
				runAsyncAction("Diagnostics", function()
					local rank, ok, payload = MasteryExtras.ProbeAdminConsole()
					notify("Diagnostics", string.format("Rank=%s | ConsoleData=%s (%s)", tostring(rank), tostring(ok), typeof(payload)), "terminal", 4)
				end)
			end,
		})
		return tab
	end

	----------------------------------------------------------------------------
	-- Tab 9: Settings & Config
	----------------------------------------------------------------------------
	local function buildSettingsTab()
		local tab = Window:Tab({ Title = "Settings", Icon = "settings" })

		local uiSec = tab:Section({ Title = "Appearance & Window", Icon = "palette", Box = true, Opened = true })
		local themes = { "OmniDark" }
		if type(WindUI.GetThemes) == "function" then
			local ok, map = pcall(WindUI.GetThemes, WindUI)
			if ok and type(map) == "table" then
				table.clear(themes)
				for name in pairs(map) do
					table.insert(themes, name)
				end
				table.sort(themes)
			end
		end
		uiSec:Dropdown({
			Title = "Theme",
			Flag = "ui_theme",
			Values = themes,
			Value = "OmniDark",
			Callback = function(val)
				if type(val) == "string" and type(WindUI.SetTheme) == "function" then
					pcall(WindUI.SetTheme, WindUI, val)
				end
			end,
		})
		uiSec:Keybind({
			Title = "Toggle Window Keybind",
			Flag = "ui_toggle_key",
			Value = "RightShift",
			Callback = function(keyName)
				if type(keyName) ~= "string" or keyName == "None" or keyName == "Unknown" then
					return
				end
				local ok, code = pcall(function()
					return Enum.KeyCode[keyName]
				end)
				if ok and code and type(Window.SetToggleKey) == "function" then
					pcall(Window.SetToggleKey, Window, code)
				end
			end,
		})
		uiSec:Button({
			Title = "Unload & Cleanup Hub",
			Icon = "power",
			Callback = function()
				cleanShutdown()
			end,
		})

		local cfgSec = tab:Section({ Title = "Config Manager", Icon = "save", Box = true, Opened = true })
		if Window.ConfigManager then
			local ConfigInstances = {}
			local function getOrCreateConfig(name)
				if ConfigInstances[name] then
					return ConfigInstances[name]
				end
				if type(Window.ConfigManager.GetConfig) == "function" then
					local existing = Window.ConfigManager:GetConfig(name)
					if type(existing) == "table" and type(existing.Save) == "function" then
						ConfigInstances[name] = existing
						return existing
					end
				end
				local created = Window.ConfigManager:Config(name)
				if type(created) == "table" then
					ConfigInstances[name] = created
				end
				return created
			end

			local currentCfg = getOrCreateConfig(UIState.ConfigName)
			cfgSec:Input({
				Title = "Config Profile Name",
				InputIcon = "file",
				Placeholder = "default",
				Value = "default",
				Callback = function(txt)
					if type(txt) == "string" and txt ~= "" then
						UIState.ConfigName = txt
					end
				end,
			})
			local autoLoadToggle
			autoLoadToggle = cfgSec:Toggle({
				Title = "Auto Load Selected Config",
				Value = (currentCfg and currentCfg.AutoLoad == true) or false,
				Callback = function(v)
					local cfg = getOrCreateConfig(UIState.ConfigName)
					if cfg then
						cfg:SetAutoLoad(v)
						cfg:Save()
					end
				end,
			})
			cfgSec:Button({
				Title = "Save Config",
				Icon = "save",
				Callback = function()
					local cfg = getOrCreateConfig(UIState.ConfigName)
					if cfg then
						cfg:Save()
						notify("Config", "Saved profile: " .. UIState.ConfigName, "check", 3)
					end
				end,
			})
			cfgSec:Button({
				Title = "Load Config",
				Icon = "download",
				Callback = function()
					local cfg = getOrCreateConfig(UIState.ConfigName)
					if cfg then
						cfg:Load()
						if autoLoadToggle then
							autoLoadToggle:Set(cfg.AutoLoad == true, false)
						end
						notify("Config", "Loaded profile: " .. UIState.ConfigName, "refresh-cw", 3)
					end
				end,
			})
		else
			cfgSec:Paragraph({
				Title = "Config Persistence Unavailable",
				Desc = "Executor writefile() is unavailable in this environment (normal in Studio Playtest).",
			})
		end
		return tab
	end

	-- Construct all 9 tabs inside separate closures
	local homeTab = buildHomeTab()
	buildCombatTab()
	buildFarmTab()
	buildRaidTab()
	buildMasteryTab()
	buildEconTab()
	buildTeleportsTab()
	buildPlayerEspTab()
	buildSettingsTab()

	-- Select Home tab safely
	if type(homeTab.Select) == "function" then
		pcall(homeTab.Select, homeTab)
	elseif type(Window.SelectTab) == "function" then
		pcall(Window.SelectTab, Window, 1)
	end

	-- Shared telemetry refresh routine
	TelemetryRefs.RefreshNow = function()
		local cStat = Combat.GetStatus()
		local actualAlien = MasteryExtras.GetActualAlien()
		local mLv, mXp, mMax = MasteryExtras.GetAlienMastery(MasteryExtras.Config.SelectedAlien)
		local inv = MasteryExtras.GetInventorySnapshot()
		local money = MasteryExtras.GetMoney()

		if TelemetryRefs.HomeStatus then
			TelemetryRefs.HomeStatus:SetDesc(string.format(
				"Executor: %s | PlaceId: %d | Dim: %s\nAlien: %s | Money: %d | Inv Items: %d\nCombat Dispatches: %d (Skills: %d) | Target: %s\nFarm/Raid: %s",
				detectExecutorName(),
				game.PlaceId,
				tostring(FarmRaid.State.Dimension),
				tostring(actualAlien),
				money,
				#inv,
				cStat.TotalDispatched or 0,
				cStat.TotalSkillCasts or 0,
				tostring(cStat.PrimaryTargetName or "None"),
				tostring(FarmRaid.State.StatusText)
			))
		end
		if TelemetryRefs.FarmStatus then
			TelemetryRefs.FarmStatus:SetDesc(string.format(
				"Status: %s | InRaid: %s | Dim: %s",
				tostring(FarmRaid.State.StatusText),
				tostring(FarmRaid.State.InRaid),
				tostring(FarmRaid.State.Dimension)
			))
		end
		if TelemetryRefs.MasteryStatus then
			TelemetryRefs.MasteryStatus:SetDesc(string.format(
				"Target: %s (Lv.%d | XP %d/%d) | Active Morph: %s",
				tostring(MasteryExtras.Config.SelectedAlien),
				mLv,
				mXp,
				mMax,
				tostring(actualAlien)
			))
		end
		if TelemetryRefs.EconStatus then
			local logs = MasteryExtras.GetLogs()
			local tail = {}
			for i = 1, math.min(6, #logs) do
				table.insert(tail, logs[i])
			end
			TelemetryRefs.EconStatus:SetDesc(string.format(
				"Money: %d | Inventory Items: %d\n%s",
				money,
				#inv,
				(#tail > 0 and table.concat(tail, "\n")) or "No telemetry logs yet."
			))
		end
	end

	task.spawn(function()
		while UIState.Alive do
			pcall(TelemetryRefs.RefreshNow)
			task.wait(1.0)
		end
	end)

	notify("OmniX Hub", "Loaded successfully on " .. detectExecutorName(), "sparkles", 4)
end

bootOmniXHub(Combat, FarmRaid, MasteryExtras)

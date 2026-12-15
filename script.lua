-- OmniX Hub v3.1 | OmniX_Raid & Main | Mobile & PC Executors

--------------------------------------------------------------------------------
-- Module 0: Core (Shared Services, Remotes, Target & Zone Helpers)
--------------------------------------------------------------------------------
local Core = (function()
	local M = {}

	local function safeCloneref(obj)
		if type(cloneref) == "function" then
			local ok, res = pcall(cloneref, obj)
			if ok and res then
				return res
			end
		end
		return obj
	end

	M.Cloneref = safeCloneref
	M.Players = safeCloneref(game:GetService("Players"))
	M.ReplicatedStorage = safeCloneref(game:GetService("ReplicatedStorage"))
	M.RunService = safeCloneref(game:GetService("RunService"))
	M.HttpService = safeCloneref(game:GetService("HttpService"))
	M.UserInputService = safeCloneref(game:GetService("UserInputService"))
	M.Workspace = safeCloneref(workspace)

	M.VirtualUser = nil
	pcall(function()
		M.VirtualUser = safeCloneref(game:GetService("VirtualUser"))
	end)

	local modCache = {}
	local noclipConn = nil
	local noclipSources = {}
	local antiFallPart = nil
	local masteryPadPart = nil

	local BOSS_TOKENS = {
		"boss", "kraken", "ah_puch", "ah puch", "totem",
		"trans_dimensional", "dimensional", "rojo", "addwaitya", "ship",
		"bivalvan", "galapagus", "pandor", "p'andor", "andreas",
		"raad", "ra'ad", "black_knight", "black knight", "vulkanus",
		"vilgax", "malware", "aggregor", "zombozo", "darkstar",
	}

	function M.GetLocalPlayer()
		local plr = M.Players.LocalPlayer
		if not plr then
			M.Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
			plr = M.Players.LocalPlayer
		end
		return plr
	end

	function M.GetCharacterParts(player, allowDead)
		player = player or M.GetLocalPlayer()
		local char = player and player.Character
		if not (char and char.Parent) then
			return nil, nil, nil
		end
		local hum = char:FindFirstChildOfClass("Humanoid")
		local hrp = char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart
		if not (hum and hrp and hrp:IsA("BasePart")) then
			return nil, nil, nil
		end
		if not allowDead and hum.Health <= 0 then
			return nil, nil, nil
		end
		return char, hum, hrp
	end

	function M.ResolvePath(root, ...)
		local cur = root
		for i = 1, select("#", ...) do
			if not cur then
				return nil
			end
			local seg = select(i, ...)
			if type(seg) ~= "string" then
				return nil
			end
			cur = cur:FindFirstChild(seg)
		end
		return cur
	end

	function M.GetRemote(...)
		return M.ResolvePath(M.ReplicatedStorage, "Remotes", ...)
	end

	function M.FindChildCI(parent, name)
		if not parent or type(name) ~= "string" then
			return nil
		end
		local direct = parent:FindFirstChild(name)
		if direct then
			return direct
		end
		local lower = string.lower(name)
		for _, child in ipairs(parent:GetChildren()) do
			if string.lower(child.Name) == lower then
				return child
			end
		end
		return nil
	end

	function M.SafeRequireByPath(cacheKey, ...)
		if modCache[cacheKey] ~= nil then
			return modCache[cacheKey] or nil
		end
		local inst = M.ResolvePath(M.ReplicatedStorage, ...)
		if inst and inst:IsA("ModuleScript") then
			local done, ok, res = false, false, nil
			task.spawn(function()
				ok, res = pcall(require, inst)
				done = true
			end)
			local t0 = os.clock()
			while not done and os.clock() - t0 < 0.35 do
				task.wait(0.02)
			end
			if done and ok and res ~= nil then
				modCache[cacheKey] = res
				return res
			end
		end
		return nil
	end

	function M.SafeInvoke(remote, ...)
		if not remote or not remote:IsA("RemoteFunction") then
			return false, "RemoteFunction missing"
		end
		return pcall(remote.InvokeServer, remote, ...)
	end

	function M.SafeInvokeTimeout(remote, timeoutSec, ...)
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

	function M.SafeFire(remote, ...)
		if not remote or not remote:IsA("RemoteEvent") then
			return false, "RemoteEvent missing"
		end
		return pcall(remote.FireServer, remote, ...)
	end

	function M.SendUIManager(channel, action, ...)
		local uiMgr = M.SafeRequireByPath("_UIManager", "Modules", "UIManager")
		if type(uiMgr) == "table" and type(uiMgr.SendServer) == "function" then
			local ok = pcall(uiMgr.SendServer, channel, action, ...)
			if ok then
				return true, "UIManager.SendServer"
			end
		end
		local rem = M.GetRemote("UIManager", channel)
		if rem and rem:IsA("RemoteEvent") then
			local ok, err = pcall(rem.FireServer, rem, action, ...)
			return ok, ok and ("Remotes.UIManager." .. channel) or tostring(err)
		elseif rem and rem:IsA("RemoteFunction") then
			local ok, res = M.SafeInvokeTimeout(rem, 3, action, ...)
			return ok, res
		end
		return false, "Channel missing: " .. tostring(channel)
	end

	function M.IsPointInBox(pos, cf, size)
		local rel = cf:PointToObjectSpace(pos)
		local half = size * 0.5
		return math.abs(rel.X) <= half.X and math.abs(rel.Y) <= half.Y and math.abs(rel.Z) <= half.Z
	end

	function M.IsRaidActive()
		return M.Workspace:GetAttribute("Raid_Place") == true
			or M.ReplicatedStorage:GetAttribute("Raids_Server") == true
	end

	function M.ResolveEnemyModel(inst)
		if typeof(inst) ~= "Instance" then
			return nil, nil
		end
		if inst:IsA("Model") then
			local container = (inst.Parent and inst.Parent.Name ~= "Enemys") and inst.Parent or nil
			if inst:FindFirstChildOfClass("Humanoid") then
				return inst, container
			end
			for _, child in ipairs(inst:GetChildren()) do
				if child:IsA("Model") and child:FindFirstChildOfClass("Humanoid") then
					return child, inst
				end
			end
		elseif inst:IsA("Folder") then
			for _, child in ipairs(inst:GetChildren()) do
				if child:IsA("Model") and child:FindFirstChildOfClass("Humanoid") then
					return child, inst
				end
			end
		end
		return nil, nil
	end

	function M.GetEnemyDisplayName(model, container)
		if model and model.Name ~= "Character" then
			return model.Name
		end
		if container then
			return container.Name
		end
		return model and model.Name or "Unknown"
	end

	function M.IsDummyOrBoss(model)
		local lower = string.lower(model.Name)
		local parent = model.Parent
		local parentLower = (parent and parent.Name ~= "Enemys") and string.lower(parent.Name) or ""
		local inRaid = M.IsRaidActive()

		local isWall = string.find(lower, "wall", 1, true) ~= nil
			or string.find(parentLower, "wall", 1, true) ~= nil
			or model:GetAttribute("Incendio_Parede") == true
			or (parent ~= nil and parent:GetAttribute("Incendio_Parede") == true)

		local isDummy = string.find(lower, "dummy", 1, true) ~= nil
			or string.find(parentLower, "dummy", 1, true) ~= nil
			or (not inRaid and isWall)

		local isBoss = model:GetAttribute("IsWorldBoss") == true
			or model:GetAttribute("IsBoss") == true
			or model:GetAttribute("Boss") == true
			or (parent ~= nil and (
				parent:GetAttribute("IsWorldBoss") == true
				or parent:GetAttribute("IsBoss") == true
				or parent:GetAttribute("Boss") == true
			))

		if not isBoss then
			local npcFn = model:GetAttribute("NPC_Function") or (parent and parent:GetAttribute("NPC_Function"))
			local npcFnLower = type(npcFn) == "string" and string.lower(npcFn) or ""
			for _, tok in ipairs(BOSS_TOKENS) do
				if string.find(lower, tok, 1, true)
					or (parentLower ~= "" and string.find(parentLower, tok, 1, true))
					or (npcFnLower ~= "" and string.find(npcFnLower, tok, 1, true))
				then
					isBoss = true
					break
				end
			end
		end

		return isDummy, isBoss
	end

	function M.IsInSafeZone(targetOrPos, extraZones)
		local pos, model = nil, nil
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

		local safeZones = M.SafeRequireByPath("_SafeZones", "Modules", "AuroraV4.5", "SafeZones")
		if safeZones and model and type(safeZones.CheckNotInSafeZone) == "function" then
			local ok, notInSafe = pcall(safeZones.CheckNotInSafeZone, model)
			if ok and type(notInSafe) == "boolean" then
				return not notInSafe
			end
		end

		if pos then
			if type(safeZones) == "table" then
				for _, z in pairs(safeZones) do
					local cf = type(z) == "table" and (z.Zone_CF or z.CFrame)
					local sz = type(z) == "table" and (z.Zone_Size or z.Size)
					if typeof(cf) == "CFrame" and typeof(sz) == "Vector3" and M.IsPointInBox(pos, cf, sz) then
						return true
					end
				end
			end
			if type(extraZones) == "table" then
				for _, z in ipairs(extraZones) do
					if M.IsPointInBox(pos, z.Zone_CF, z.Zone_Size) then
						return true
					end
				end
			end
			local wsZones = M.Workspace:FindFirstChild("SafeZones")
			if wsZones then
				for _, p in ipairs(wsZones:GetDescendants()) do
					if p:IsA("BasePart") and M.IsPointInBox(pos, p.CFrame, p.Size) then
						return true
					end
				end
			end
		end
		return false
	end

	function M.SetNoClip(sourceOrEnabled, maybeEnabled)
		if type(sourceOrEnabled) == "string" then
			if maybeEnabled then
				noclipSources[sourceOrEnabled] = true
			else
				noclipSources[sourceOrEnabled] = nil
			end
		elseif sourceOrEnabled == true then
			noclipSources.default = true
		elseif sourceOrEnabled == false then
			noclipSources.default = nil
		elseif sourceOrEnabled == nil and maybeEnabled == false then
			table.clear(noclipSources)
		end

		local anyActive = next(noclipSources) ~= nil
		if anyActive and not noclipConn then
			noclipConn = M.RunService.Stepped:Connect(function()
				local char = M.GetCharacterParts(nil, true)
				if char then
					for _, p in ipairs(char:GetDescendants()) do
						if p:IsA("BasePart") and p.CanCollide then
							p.CanCollide = false
						end
					end
				end
			end)
		elseif not anyActive and noclipConn then
			noclipConn:Disconnect()
			noclipConn = nil
		end
	end

	function M.SetAntiFall(enabled)
		if not enabled then
			if antiFallPart then
				pcall(antiFallPart.Destroy, antiFallPart)
				antiFallPart = nil
			end
			return
		end
		local _, _, hrp = M.GetCharacterParts(nil, true)
		if not hrp then
			return
		end
		local pos = hrp.Position
		if not antiFallPart or not antiFallPart.Parent then
			local p = Instance.new("Part")
			p.Name = "__OmniXAntiFall"
			p.Size = Vector3.new(20, 2, 20)
			p.Anchored = true
			p.CanCollide = true
			p.Transparency = 1
			p.Parent = M.Workspace
			antiFallPart = p
			antiFallPart.CFrame = CFrame.new(pos.X, pos.Y - 4.5, pos.Z)
			return
		end
		local oldPos = antiFallPart.Position
		local targetY = pos.Y - 4.5
		local horizDist = Vector2.new(pos.X - oldPos.X, pos.Z - oldPos.Z).Magnitude
		-- Only raise Y on genuine teleport (> 12 studs XZ) or small steps (<= 3.5 studs); never ratchet skyward in place
		local nextY = (horizDist <= 12 and targetY > oldPos.Y + 3.5) and oldPos.Y or targetY
		antiFallPart.CFrame = CFrame.new(pos.X, nextY, pos.Z)
	end

	function M.SetMasteryPad(destCF)
		if typeof(destCF) ~= "CFrame" then
			return nil
		end
		if not masteryPadPart or not masteryPadPart.Parent then
			local p = Instance.new("Part")
			p.Name = "__OmniXMasteryPad"
			p.Size = Vector3.new(32, 2, 32)
			p.Anchored = true
			p.CanCollide = true
			p.Transparency = 0.85
			p.Material = Enum.Material.SmoothPlastic
			p.Parent = M.Workspace
			masteryPadPart = p
		end
		masteryPadPart.CFrame = CFrame.new(destCF.Position - Vector3.new(0, 4, 0))
		return masteryPadPart
	end

	function M.ClearMasteryPad()
		if masteryPadPart then
			pcall(masteryPadPart.Destroy, masteryPadPart)
			masteryPadPart = nil
		end
	end

	function M.StopMove()
		local _, hum, hrp = M.GetCharacterParts(nil, true)
		if hrp then
			hrp.AssemblyLinearVelocity = Vector3.zero
			hrp.AssemblyAngularVelocity = Vector3.zero
		end
		if hum then
			hum.PlatformStand = false
		end
	end

	function M.TeleportTo(destCF)
		if typeof(destCF) ~= "CFrame" then
			return false
		end
		local char, _, hrp = M.GetCharacterParts(nil, true)
		if not char or not hrp then
			return false
		end
		hrp.AssemblyLinearVelocity = Vector3.zero
		hrp.AssemblyAngularVelocity = Vector3.zero
		local ok = pcall(function()
			char:PivotTo(destCF)
		end)
		if not ok then
			hrp.CFrame = destCF
		end
		return true
	end

	function M.TriggerPrompt(prompt, fireRadius)
		if not prompt or not prompt:IsA("ProximityPrompt") or not prompt.Enabled then
			return false
		end
		local _, _, hrp = M.GetCharacterParts(nil, true)
		local p = prompt.Parent
		local pPos = (p and p:IsA("Attachment") and p.WorldPosition)
			or (p and p:IsA("BasePart") and p.Position)
			or (p and p:IsA("Model") and p.PrimaryPart and p.PrimaryPart.Position)
			or nil
		if hrp and pPos and (hrp.Position - pPos).Magnitude > (fireRadius or (prompt.MaxActivationDistance + 8)) then
			M.TeleportTo(CFrame.new(pPos + Vector3.new(0, 3, 0)))
			task.wait(0.05)
		end
		if type(fireproximityprompt) == "function" then
			local ok = pcall(fireproximityprompt, prompt)
			if ok then
				return true
			end
		end
		pcall(function()
			prompt:InputHoldBegin()
			task.wait((prompt.HoldDuration or 0) + 0.05)
			prompt:InputHoldEnd()
		end)
		return true
	end

	function M.GetSafeUiParent()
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
		local lp = M.GetLocalPlayer()
		return lp:FindFirstChildOfClass("PlayerGui") or lp:WaitForChild("PlayerGui", 5)
	end

	function M.IsMobilePlatform()
		local isTouch = false
		pcall(function()
			isTouch = M.UserInputService.TouchEnabled and not M.UserInputService.KeyboardEnabled
			if M.UserInputService.PreferredInput == Enum.PreferredInput.Touch then
				isTouch = true
			end
		end)
		local cam = M.Workspace.CurrentCamera
		local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
		return isTouch or vp.X <= 900, vp
	end

	function M.DetectExecutorName()
		if type(identifyexecutor) == "function" then
			local ok, name = pcall(identifyexecutor)
			if ok and name then
				return tostring(name)
			end
		elseif type(getexecutorname) == "function" then
			local ok, name = pcall(getexecutorname)
			if ok and name then
				return tostring(name)
			end
		end
		return M.RunService:IsStudio() and "Roblox Studio" or "Executor"
	end

	function M.HttpGet(url)
		local ok, body = pcall(function()
			return game:HttpGet(url)
		end)
		if ok and type(body) == "string" and #body > 128 then
			return true, body
		end
		if type(game.HttpGetAsync) == "function" then
			local ok2, body2 = pcall(function()
				return game:HttpGetAsync(url)
			end)
			if ok2 and type(body2) == "string" and #body2 > 128 then
				return true, body2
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

	return M
end)()

--------------------------------------------------------------------------------
-- Module 0.5: SettingsStore (Strictly ONE Folder: "OmniX_Settings")
--------------------------------------------------------------------------------
local SettingsStore = (function()
	local S = {
		Folder = "OmniX_Settings",
		FilePath = "OmniX_Settings/config.json",
		AutoSave = true,
		IsApplying = false,
		Data = {},
		Bindings = {},
		LastSaveStatus = "Not saved yet",
		HasFileSystem = false,
	}

	local HttpService = Core.HttpService
	local pendingSave = false
	local guardActive = false
	local savedEnvHandlers = {}

	local function collectEnvTables()
		local list, seen = {}, {}
		local function add(t)
			if type(t) == "table" and not seen[t] then
				seen[t] = true
				table.insert(list, t)
			end
		end
		if type(getgenv) == "function" then
			local ok, g = pcall(getgenv)
			if ok then add(g) end
		end
		if type(getfenv) == "function" then
			local ok0, e0 = pcall(getfenv, 0)
			if ok0 then add(e0) end
			local ok1, e1 = pcall(getfenv, 1)
			if ok1 then add(e1) end
		end
		add(_G)
		return list
	end

	local function hasFS()
		return type(writefile) == "function" and type(readfile) == "function"
			and type(isfile) == "function" and type(makefolder) == "function"
	end

	S.HasFileSystem = hasFS()

	local function copyValue(v)
		if type(v) ~= "table" then
			return v
		end
		local out = {}
		for k, item in pairs(v) do
			out[k] = copyValue(item)
		end
		return out
	end

	-- Restricts UI folder creation strictly to OmniX_Settings
	function S.BeginWindUIGuard(extraEnv)
		local envs = guardActive and {} or collectEnvTables()
		if type(extraEnv) == "table" then
			table.insert(envs, extraEnv)
		end
		local pending = {}
		for _, envTbl in ipairs(envs) do
			if not savedEnvHandlers[envTbl] then
				local raw = rawget(envTbl, "makefolder")
				if type(raw) == "function" then
					pending[envTbl] = raw
				end
			end
		end
		for envTbl, origMk in pairs(pending) do
			savedEnvHandlers[envTbl] = origMk
			envTbl.makefolder = function(path)
				if tostring(path or "") == S.Folder then
					return origMk(path)
				end
				return nil
			end
		end
		guardActive = true
	end

	function S.EndWindUIGuard()
		if not guardActive then
			return
		end
		for envTbl, origMk in pairs(savedEnvHandlers) do
			envTbl.makefolder = origMk
		end
		table.clear(savedEnvHandlers)
		guardActive = false
	end

	local function ensureOnlyOmniXFolder()
		if type(makefolder) == "function" then
			local okIs, isDir = false, false
			if type(isfolder) == "function" then
				okIs, isDir = pcall(isfolder, S.Folder)
			end
			if not (okIs and isDir) then
				pcall(makefolder, S.Folder)
			end
		end
	end

	function S.Load()
		S.HasFileSystem = hasFS()
		if S.HasFileSystem then
			ensureOnlyOmniXFolder()
			if isfile(S.FilePath) then
				local okR, raw = pcall(readfile, S.FilePath)
				if okR and type(raw) == "string" and raw ~= "" then
					local okJ, decoded = pcall(HttpService.JSONDecode, HttpService, raw)
					if okJ and type(decoded) == "table" then
						S.Data = decoded
						S.LastSaveStatus = "Loaded " .. S.FilePath
						return true
					end
				end
			end
			S.LastSaveStatus = "New (" .. S.FilePath .. ")"
			return false
		elseif type(shared) == "table" and type(shared.__OMNIX_SETTINGS) == "table" then
			S.Data = copyValue(shared.__OMNIX_SETTINGS)
			S.LastSaveStatus = "Studio memory"
			return true
		end
		S.LastSaveStatus = "Studio fallback"
		return false
	end

	function S.Save()
		S.HasFileSystem = hasFS()
		if S.HasFileSystem then
			ensureOnlyOmniXFolder()
			local okJ, json = pcall(HttpService.JSONEncode, HttpService, S.Data)
			if okJ and type(json) == "string" then
				local okW, err = pcall(writefile, S.FilePath, json)
				if okW then
					S.LastSaveStatus = "Saved " .. S.FilePath
					return true
				end
				S.LastSaveStatus = "Write err: " .. tostring(err)
			end
			return false
		elseif type(shared) == "table" then
			shared.__OMNIX_SETTINGS = copyValue(S.Data)
			S.LastSaveStatus = "Saved Studio memory"
			return true
		end
		return false
	end

	function S.ScheduleSave()
		if not S.AutoSave or S.IsApplying or pendingSave then
			return
		end
		pendingSave = true
		task.delay(0.25, function()
			pendingSave = false
			S.Save()
		end)
	end

	function S.Get(key, default)
		local val = S.Data[key]
		if val == nil then
			return copyValue(default)
		end
		return copyValue(val)
	end

	function S.RecordChange(key, value, sourceWidget)
		local cloned = copyValue(value)
		S.Data[key] = cloned
		if not S.IsApplying and S.Bindings[key] then
			S.IsApplying = true
			for _, entry in ipairs(S.Bindings[key]) do
				if entry.Widget ~= sourceWidget and entry.ApplyToWidget then
					pcall(entry.ApplyToWidget, copyValue(cloned))
				end
			end
			S.IsApplying = false
		end
		S.ScheduleSave()
	end

	function S.RegisterBinding(key, entry)
		if not S.Bindings[key] then
			S.Bindings[key] = {}
		end
		entry.Default = copyValue(entry.Default)
		table.insert(S.Bindings[key], entry)
	end

	function S.ApplyAllToUI(useDefaults)
		S.IsApplying = true
		for key, list in pairs(S.Bindings) do
			if list[1] then
				local targetVal = useDefaults and copyValue(list[1].Default) or S.Get(key, list[1].Default)
				S.Data[key] = copyValue(targetVal)
				for _, entry in ipairs(list) do
					if entry.ApplyToWidget then pcall(entry.ApplyToWidget, copyValue(targetVal)) end
					if entry.ApplyEffect then pcall(entry.ApplyEffect, copyValue(targetVal)) end
				end
			end
		end
		S.IsApplying = false
		if S.AutoSave then
			S.Save()
		end
	end

	function S.ResetDefaults()
		table.clear(S.Data)
		S.ApplyAllToUI(true)
	end

	return S
end)()

--------------------------------------------------------------------------------
-- Module 1: Combat (Fast Attack & Auto Skills)
--------------------------------------------------------------------------------
local Combat = (function()
	local M = {}

	local ReplicatedStorage = Core.ReplicatedStorage
	local RunService = Core.RunService
	local Workspace = Core.Workspace

	local SLOT_ORDER = { "Z", "X", "C", "V", "F" }
	local SLOT_TO_ATTACK_INDEX = { Z = "Attack1", X = "Attack2", C = "Attack3", V = "Attack4", F = "Attack5" }

	local DEFAULT_CONFIG = {
		InFlightLimit = 96,
		ChannelSafeFallbackTimeout = 2.0,
		ScanRange = 180,
		FastAttack = {
			Enabled = false,
			Mode = "Auto", -- "Auto", "All", "Punch", "Sword", "Gun"
			Interval = 0.08,
			MaxComboStep = 4,
			AutoEquipWeapon = true,
			ClientNoCooldowns = false,
			HitboxExpand = true,
			HitboxSize = 26,
			LongRange = true,
		},
		MultiHit = {
			Enabled = true,
			HitsPerAttack = 3,
			AoEMaxTargets = 6,
		},
		AutoSkill = {
			Enabled = false,
			Slots = { Z = true, X = true, C = true, V = true, F = true },
			Interval = 0.08,
			SkillsPerPulse = 2,
			Range = 180,
			HoldChargeAlpha = 1.0,
			ChannelDuration = 0.15,
		},
	}

	local state = {
		Initialized = false,
		Running = false,
		Destroyed = false,
		Config = nil,
		ComboStep = 1,
		LastAttackTime = 0,
		LastSkillTime = 0,
		LastHitboxTime = 0,
		InFlight = 0,
		LastFlightChange = 0,
		TotalDispatched = 0,
		TotalSkillCasts = 0,
		DamageCount = 0,
		ExternalPositioning = false,
		BlinkBusy = false,
		CachedTargets = {},
		PrimaryTarget = nil,
		SkillCooldowns = {},
		SkillArgMode = {},
		BasicCalibration = {},
		ExpandedHitboxes = {},
		Connections = {},
		ActiveThreads = {},
	}

	local MOVEMENT_UTILITY_TOKENS = {
		"fly", "flight", "jump", "leap", "firehand", "fireno", "wings",
		"surf", "dash", "teleport", "tp", "speed_shift", "speedshift",
		"burrow", "transform", "switch_mode", "change_selection",
		"transparent", "camouflage", "meltform", "energy_form",
		"cryo_mode", "pyro_mode", "overdrive", "rage", "aim",
		"live", "charge", "mira", "step", "vfx", "fx", "ground", "disable",
	}

	local function isMovementOrUtilitySkill(skillName, cfg, remoteName)
		if type(cfg) == "table" then
			if cfg.InitSpeed ~= nil or cfg.MaxSpeed ~= nil or cfg.JumpHeight ~= nil then
				return true
			end
		end
		local parts = {}
		if type(skillName) == "string" then table.insert(parts, string.lower(skillName)) end
		if type(cfg) == "table" and type(cfg.AttackID) == "string" then
			table.insert(parts, string.lower(cfg.AttackID))
		end
		if type(remoteName) == "string" then table.insert(parts, string.lower(remoteName)) end
		local combined = table.concat(parts, "|")
		for _, tok in ipairs(MOVEMENT_UTILITY_TOKENS) do
			if string.find(combined, tok, 1, true) then
				return true
			end
		end
		return false
	end

	local function deepCopy(t)
		if type(t) ~= "table" then
			return t
		end
		local copy = {}
		for k, v in pairs(t) do
			copy[k] = deepCopy(v)
		end
		return copy
	end

	local function mergePatch(dst, src)
		for k, v in pairs(src) do
			if type(v) == "table" and type(dst[k]) == "table" then
				mergePatch(dst[k], v)
			else
				dst[k] = deepCopy(v)
			end
		end
	end

	local function trackThread(fn)
		local th
		th = task.spawn(function()
			pcall(fn)
			state.ActiveThreads[th] = nil
		end)
		state.ActiveThreads[th] = true
		return th
	end

	local function trackDelay(delaySec, fn)
		local th
		th = task.delay(delaySec, function()
			state.ActiveThreads[th] = nil
			pcall(fn)
		end)
		state.ActiveThreads[th] = true
		return th
	end

	local function applyNoCooldownsAttribute(enabled)
		local lp = Core.GetLocalPlayer()
		if not lp then
			return
		end
		pcall(lp.SetAttribute, lp, "NoCooldowns", enabled == true)
		local char = lp.Character
		if char then
			pcall(char.SetAttribute, char, "NoCooldowns", enabled == true)
		end
	end

	function M.ResetClientCombatLocks()
		local lp = Core.GetLocalPlayer()
		local char = lp and lp.Character
		local temp = Core.ResolvePath(lp, "atributos", "Temporary")
		local omiTemp = temp and temp:FindFirstChild("Ominitrix_Properties_Temporary")

		local function resetObjLocks(obj)
			if not obj then
				return
			end
			for _, attr in ipairs({ "CanAttack", "CanUseHability" }) do
				if obj:GetAttribute(attr) ~= nil then
					pcall(obj.SetAttribute, obj, attr, true)
				end
			end
			for _, attr in ipairs({ "Attacking", "Stun", "Stuned", "UsingHability", "Flying" }) do
				if obj:GetAttribute(attr) ~= nil then
					pcall(obj.SetAttribute, obj, attr, false)
				end
			end
		end

		resetObjLocks(lp)
		resetObjLocks(char)

		if char then
			local tool = char:FindFirstChildOfClass("Tool")
			if tool and tool:GetAttribute("GunReloading") == true then
				pcall(tool.SetAttribute, tool, "GunReloading", false)
			end
		end

		if omiTemp then
			local att = omiTemp:FindFirstChild("Attacking")
			if att and att:IsA("BoolValue") then
				att.Value = false
			end
		end

		if state.Config and state.Config.FastAttack and state.Config.FastAttack.ClientNoCooldowns then
			local cd = Core.SafeRequireByPath("_CooldownService", "Modules", "CooldownService")
			if type(cd) == "table" and type(cd.Data) == "table" then
				table.clear(cd.Data)
			end
		end
	end

	function M.GetEquippedCombatInfo()
		local lp = Core.GetLocalPlayer()
		local char = Core.GetCharacterParts()
		local omiTemp = Core.ResolvePath(lp, "atributos", "Temporary", "Ominitrix_Properties_Temporary")
		local omiMain = Core.ResolvePath(lp, "atributos", "Ominitrix_Properties")

		local function readVal(parent, name, fallback)
			local obj = parent and parent:FindFirstChild(name)
			if obj and obj:IsA("ValueBase") then
				return obj.Value
			end
			return fallback
		end

		local actualAlien = tostring(readVal(omiTemp, "ActualAlien", "Human"))
		local actualSword = tostring(readVal(omiTemp, "ActualSword", "None"))
		local swordEquipped = readVal(omiTemp, "SwordEquipped", false) == true
		local actualGrimoire = tostring(readVal(omiTemp, "ActualGrimoire", "None"))
		local grimoireEquipped = readVal(omiTemp, "GrimoireEquipped", false) == true
		local absorbedAlien = readVal(omiMain, "AbsorbedAlien", nil)

		local tool = char and char:FindFirstChildOfClass("Tool")
		local isGun = tool ~= nil and (tool:GetAttribute("GunActualAmmo") ~= nil or tool:GetAttribute("GunMaxAmmo") ~= nil or tool.Name:lower():find("gun", 1, true) ~= nil)

		local combatType = (isGun and "Gun")
			or ((swordEquipped or actualSword ~= "None") and "Sword")
			or ((grimoireEquipped or actualGrimoire ~= "None") and "Grimoire")
			or "Punch"

		return {
			CombatType = combatType,
			ActualAlien = actualAlien,
			AbsorbedAlien = absorbedAlien and tostring(absorbedAlien) or nil,
			ActualSword = actualSword,
			SwordEquipped = swordEquipped,
			ActualGrimoire = actualGrimoire,
			GrimoireEquipped = grimoireEquipped,
			EquippedTool = tool,
			HasGunTool = isGun,
		}
	end

	function M.EnsureWeaponEquipped(kind, info)
		info = info or M.GetEquippedCombatInfo()
		local lp = Core.GetLocalPlayer()
		local char, hum = Core.GetCharacterParts()
		local remotes = ReplicatedStorage:FindFirstChild("Remotes")

		if kind == "Sword" then
			if not info.SwordEquipped then
				local chg = Core.ResolvePath(remotes, "Character", "ChangeSwordEquipState")
				if chg and chg:IsA("RemoteEvent") then
					pcall(chg.FireServer, chg, true)
					return true
				end
				local eq = Core.ResolvePath(remotes, "ClassUtils", "Swordsman", "EquipSword")
				if eq and info.ActualSword ~= "None" then
					Core.SafeFire(eq, info.ActualSword)
					return true
				end
			end
		elseif kind == "Grimoire" then
			if not info.GrimoireEquipped then
				local chg = Core.ResolvePath(remotes, "Character", "ChangeGrimoireEquipState")
				if chg and chg:IsA("RemoteEvent") then
					pcall(chg.FireServer, chg, true)
					return true
				end
			end
		elseif kind == "Gun" then
			if not info.HasGunTool and lp and char and hum then
				local bp = lp:FindFirstChildOfClass("Backpack")
				if bp then
					for _, t in ipairs(bp:GetChildren()) do
						if t:IsA("Tool") and (t:GetAttribute("GunActualAmmo") ~= nil or t:GetAttribute("GunMaxAmmo") ~= nil or t.Name:lower():find("gun", 1, true)) then
							pcall(hum.EquipTool, hum, t)
							return true
						end
					end
				end
			end
		end
		return false
	end

	local function makeTargetRecord(model, container, hum, root, dist, isBoss)
		return {
			Model = model,
			Container = container,
			Name = Core.GetEnemyDisplayName(model, container),
			Humanoid = hum,
			Root = root,
			Head = model:FindFirstChild("Head"),
			Distance = dist or 0,
			IsBoss = isBoss == true,
		}
	end

	function M.RestoreHitboxes()
		for part, orig in pairs(state.ExpandedHitboxes) do
			if typeof(part) == "Instance" and part.Parent and part:IsA("BasePart") then
				pcall(function()
					part.Size = orig.Size
					part.CanCollide = orig.CanCollide
					part.Massless = orig.Massless
					part.Transparency = orig.Transparency
				end)
			end
			state.ExpandedHitboxes[part] = nil
		end
	end

	function M.UpdateHitboxes(boxSize)
		local sz = math.clamp(tonumber(boxSize) or 26, 4, 80)
		local targetVec = Vector3.new(sz, sz, sz)
		local enemysFolder = Workspace:FindFirstChild("Enemys")
		local inRaid = Core.IsRaidActive()
		local activeSet = {}

		if enemysFolder then
			for _, entry in ipairs(enemysFolder:GetChildren()) do
				local model = Core.ResolveEnemyModel(entry)
				if model and model.Parent then
					local hum = model:FindFirstChildOfClass("Humanoid")
					local root = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
					if hum and hum.Health > 0 and root and root:IsA("BasePart") then
						local isDummy = Core.IsDummyOrBoss(model)
						local wallOk = inRaid and (string.find(string.lower(model.Name), "wall", 1, true) ~= nil)
						if not isDummy or wallOk then
							activeSet[root] = true
							if not state.ExpandedHitboxes[root] then
								state.ExpandedHitboxes[root] = {
									Size = root.Size,
									CanCollide = root.CanCollide,
									Massless = root.Massless,
									Transparency = root.Transparency,
								}
							end
							if root.Size ~= targetVec then
								root.Size = targetVec
								root.CanCollide = false
								root.Massless = true
								root.Transparency = 0.85
							end
						end
					end
				end
			end
		end

		for part, orig in pairs(state.ExpandedHitboxes) do
			if not activeSet[part] then
				if typeof(part) == "Instance" and part.Parent and part:IsA("BasePart") then
					pcall(function()
						part.Size = orig.Size
						part.CanCollide = orig.CanCollide
						part.Massless = orig.Massless
						part.Transparency = orig.Transparency
					end)
				end
				state.ExpandedHitboxes[part] = nil
			end
		end
	end

	function M.GetNearbyTargets(maxRange, includeWalls)
		local _, myHum, myRoot = Core.GetCharacterParts()
		if not myRoot or not myHum or myHum.Health <= 0 then
			return {}
		end

		local enemysFolder = Workspace:FindFirstChild("Enemys")
		if not enemysFolder then
			return {}
		end

		local range = maxRange or (state.Config and state.Config.ScanRange) or 180
		local inRaid = Core.IsRaidActive()
		local origin = myRoot.Position
		local seen, results = {}, {}

		for _, entry in ipairs(enemysFolder:GetChildren()) do
			local model, container = Core.ResolveEnemyModel(entry)
			if model and model.Parent and not seen[model] then
				local hum = model:FindFirstChildOfClass("Humanoid")
				local root = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
				if hum and hum.Health > 0 and root and root:IsA("BasePart") then
					local isDummy, isBoss = Core.IsDummyOrBoss(model)
					local wallAllowed = includeWalls == true and (string.find(string.lower(model.Name), "wall", 1, true) ~= nil)
					if (not isDummy or wallAllowed) then
						local cd = model:GetAttribute("CanDamaged")
						if cd == nil and model.Parent then
							cd = model.Parent:GetAttribute("CanDamaged")
						end
						if cd ~= false and (inRaid or not Core.IsInSafeZone(model)) then
							local dist = (root.Position - origin).Magnitude
							if range <= 0 or dist <= range then
								seen[model] = true
								table.insert(results, makeTargetRecord(model, container, hum, root, dist, isBoss))
							end
						end
					end
				end
			end
		end

		table.sort(results, function(a, b)
			return a.Distance < b.Distance
		end)

		local cap = (state.Config and state.Config.MultiHit and state.Config.MultiHit.AoEMaxTargets) or 6
		if #results > cap then
			local trimmed = {}
			for i = 1, cap do
				trimmed[i] = results[i]
			end
			return trimmed
		end
		return results
	end

	local function spawnRemoteInvokeWithCb(remote, onResult, ...)
		local now = os.clock()
		local limit = (state.Config and state.Config.InFlightLimit) or 96
		if state.InFlight > 0 and (now - state.LastFlightChange) > 2.0 then
			state.InFlight = 0
		end
		if state.InFlight >= limit then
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
			if onResult then
				pcall(onResult, ok, true)
			end
			return ok
		elseif remote:IsA("RemoteFunction") then
			state.InFlight += 1
			state.LastFlightChange = now
			local args = table.pack(...)
			trackThread(function()
				local ok, r1, r2 = pcall(function()
					return remote:InvokeServer(table.unpack(args, 1, args.n))
				end)
				state.InFlight = math.max(0, state.InFlight - 1)
				state.LastFlightChange = os.clock()
				if ok then
					state.TotalDispatched += 1
				end
				if onResult then
					pcall(onResult, ok, r1, r2)
				end
			end)
			return true
		end
		return false
	end

	local function spawnRemoteInvoke(remote, ...)
		return spawnRemoteInvokeWithCb(remote, nil, ...)
	end

	local function dispatchCalibratedBasic(remoteKey, remote, step, targetRecord)
		local targetArg = targetRecord and (targetRecord.Container or targetRecord.Model) or nil
		local cal = state.BasicCalibration[remoteKey]
		if not cal then
			cal = { Mode = 1, Locked = false, Misses = 0 }
			state.BasicCalibration[remoteKey] = cal
		end
		local dmgBefore = state.DamageCount
		local mode = cal.Mode
		if not targetArg and (mode == 1 or mode == 2 or mode == 4) then
			mode = 3
		end

		local function onRes(ok, r1)
			local dmgHit = state.DamageCount > dmgBefore
			local truthy = (ok and r1 ~= false and r1 ~= nil) or dmgHit
			if truthy then
				cal.Locked = true
				cal.Misses = 0
			else
				cal.Misses += 1
				if not cal.Locked or cal.Misses >= 8 then
					cal.Locked = false
					cal.Misses = 0
					cal.Mode = (cal.Mode % 5) + 1
				end
			end
		end

		if mode == 1 then
			return spawnRemoteInvokeWithCb(remote, onRes, step, targetArg)
		elseif mode == 2 then
			return spawnRemoteInvokeWithCb(remote, onRes, targetArg, step)
		elseif mode == 3 then
			return spawnRemoteInvokeWithCb(remote, onRes, step)
		elseif mode == 4 then
			return spawnRemoteInvokeWithCb(remote, onRes, targetArg)
		else
			return spawnRemoteInvokeWithCb(remote, onRes)
		end
	end

	function M.DispatchPunch(comboStep, targetRecord)
		local punchRemote = Core.GetRemote("Character", "PVP", "Punch")
		if not punchRemote then
			return false
		end
		M.ResetClientCombatLocks()
		return dispatchCalibratedBasic("Punch", punchRemote, comboStep or state.ComboStep, targetRecord)
	end

	function M.DispatchSwordAttack(comboStep, targetRecord)
		local swordRemote = Core.GetRemote("Character", "PVP", "Sword_Attack")
		if not swordRemote then
			return false
		end
		M.ResetClientCombatLocks()
		return dispatchCalibratedBasic("Sword_Attack", swordRemote, comboStep or state.ComboStep, targetRecord)
	end

	-- CallFire expects close-range CFrame pointing at Head
	function M.DispatchGunAttack(_, targetRecord)
		local gunRemote = Core.GetRemote("Guns", "CallFire")
		if not gunRemote then
			return false
		end
		M.ResetClientCombatLocks()

		local lp = Core.GetLocalPlayer()
		local char, _, myRoot = Core.GetCharacterParts()
		if not char or not myRoot then
			return false
		end

		if state.Config.FastAttack.AutoEquipWeapon then
			local info = M.GetEquippedCombatInfo()
			if not info.HasGunTool then
				M.EnsureWeaponEquipped("Gun", info)
			end
		end

		local tool = char:FindFirstChildOfClass("Tool")
		if tool then
			if tool:GetAttribute("GunReloading") == true then
				pcall(tool.SetAttribute, tool, "GunReloading", false)
			end
			local maxAmmo = tonumber(tool:GetAttribute("GunMaxAmmo") or tool:GetAttribute("MaxAmmo")) or 30
			local curAmmo = tonumber(tool:GetAttribute("GunActualAmmo"))
			if curAmmo ~= nil and curAmmo <= 0 then
				pcall(tool.SetAttribute, tool, "GunActualAmmo", maxAmmo)
			end
		end

		local pivotPos = char:GetPivot().Position
		local fireCF
		if targetRecord and targetRecord.Root then
			local aimPart = (targetRecord.Head and targetRecord.Head.Parent) and targetRecord.Head or targetRecord.Root
			local aimPos = aimPart.Position
			local delta = aimPos - pivotPos
			local dist = delta.Magnitude
			local maxDist = math.max(15, ((lp and lp.CameraMaxZoomDistance) or 128) + 50)
			local originPos
			if dist <= 0.1 then
				originPos = pivotPos - myRoot.CFrame.LookVector * 1.5
			elseif dist <= maxDist then
				originPos = aimPos - delta.Unit * math.min(2.5, math.max(0.75, dist * 0.25))
			else
				originPos = pivotPos + delta.Unit * maxDist
			end
			fireCF = CFrame.lookAt(originPos, aimPos)
		else
			fireCF = CFrame.lookAt(pivotPos, pivotPos + myRoot.CFrame.LookVector * 30)
		end

		return spawnRemoteInvoke(gunRemote, fireCF)
	end

	local function selectBasicDispatcher()
		local mode = state.Config.FastAttack.Mode or "Auto"
		if mode == "Punch" then
			return M.DispatchPunch
		elseif mode == "Sword" then
			return M.DispatchSwordAttack
		elseif mode == "Gun" then
			return M.DispatchGunAttack
		elseif mode == "All" then
			return function(step, targetRecord)
				local ok1 = M.DispatchPunch(step, targetRecord)
				local ok2 = M.DispatchSwordAttack(step, targetRecord)
				local ok3 = M.DispatchGunAttack(step, targetRecord)
				return ok1 or ok2 or ok3
			end
		end
		local info = M.GetEquippedCombatInfo()
		if info.CombatType == "Gun" then
			return M.DispatchGunAttack
		elseif info.CombatType == "Sword" then
			return M.DispatchSwordAttack
		end
		return M.DispatchPunch
	end

	function M.RunMultiHitBurst(dispatchFn, targets)
		local mh = state.Config.MultiHit
		local fa = state.Config.FastAttack
		local hits = math.max(1, mh.HitsPerAttack or 5)
		local maxStep = math.max(1, fa.MaxComboStep or 4)
		local targetCap = math.min(#targets, mh.AoEMaxTargets or 6)

		if fa.AutoEquipWeapon then
			local mode = fa.Mode or "Auto"
			local info = M.GetEquippedCombatInfo()
			if mode == "Sword" then
				M.EnsureWeaponEquipped("Sword", info)
			elseif mode == "Gun" then
				M.EnsureWeaponEquipped("Gun", info)
			end
		end

		if targetCap == 0 then
			for _ = 1, hits do
				dispatchFn(state.ComboStep, nil)
				state.ComboStep = (state.ComboStep % maxStep) + 1
			end
			return
		end

		for _ = 1, hits do
			for ti = 1, targetCap do
				if state.InFlight >= (state.Config.InFlightLimit or 64) then
					break
				end
				dispatchFn(state.ComboStep, targets[ti])
			end
			state.ComboStep = (state.ComboStep % maxStep) + 1
		end
	end

	local function resolveRemoteFromEntry(cfg)
		if type(cfg) ~= "table" then
			return nil
		end
		local rem = cfg.Remote
		if typeof(rem) == "Instance" and (rem:IsA("RemoteEvent") or rem:IsA("RemoteFunction")) then
			return rem
		end
		return nil
	end

	function M.ResolveActiveSkillConfigs()
		local lp = Core.GetLocalPlayer()
		local info = M.GetEquippedCombatInfo()
		local balance = Core.SafeRequireByPath("_Balanceamento", "Modules", "Balanceamento")
		local loadout = Core.SafeRequireByPath("_AttackLoadout", "Modules", "Omnitrix", "AlienLab", "AttackLoadout")
		local out = {}

		local alienKey = (info.ActualAlien ~= "Human" and info.ActualAlien) or info.AbsorbedAlien
		if alienKey and alienKey ~= "" and alienKey ~= "Human" then
			local resolvedAny = false
			if type(balance) == "table" then
				local entry = balance[alienKey] or balance[string.lower(alienKey)]
				if not entry then
					for k, v in pairs(balance) do
						if type(k) == "string" and string.lower(k) == string.lower(alienKey) and type(v) == "table" then
							entry = v
							break
						end
					end
				end
				if type(entry) == "table" and type(entry.Attacks) == "table" then
					local slotMap = {}
					if lp and type(loadout) == "table" and type(loadout.Ler) == "function" then
						local okL, saved = pcall(loadout.Ler, lp, alienKey)
						if okL and type(saved) == "table" and type(loadout.AtaquesNasTeclas) == "function" then
							local okM, km = pcall(loadout.AtaquesNasTeclas, alienKey, nil, saved)
							if okM and type(km) == "table" then
								for sl, sn in pairs(km) do
									slotMap[tostring(sl)] = tostring(sn)
								end
							end
						end
					end
					local af = Core.FindChildCI(ReplicatedStorage:FindFirstChild("AliensPowerRemotes"), alienKey)
					local usedSkills = {}
					local function tryAddAlienSkill(slot, skillName, sCfg)
						if type(sCfg) ~= "table" then
							return false
						end
						local rem = resolveRemoteFromEntry(sCfg) or (af and Core.FindChildCI(af, skillName))
						local rName = rem and rem.Name or skillName
						if isMovementOrUtilitySkill(skillName, sCfg, rName) then
							return false
						end
						if rem and (rem:IsA("RemoteEvent") or rem:IsA("RemoteFunction")) then
							resolvedAny = true
							usedSkills[rem] = true
							table.insert(out, {
								Slot = slot, Source = "Alien", Name = skillName, Remote = rem,
								LiveRemote = sCfg.LiveRemote, Balance = sCfg, IsAttack5 = (slot == "F"),
								Cooldown = tonumber(sCfg.Cooldown) or 1.5,
							})
							return true
						end
						return false
					end
					for _, slot in ipairs(SLOT_ORDER) do
						local idxKey = SLOT_TO_ATTACK_INDEX[slot]
						local skillName = slotMap[slot] or slotMap[idxKey] or ""
						local sCfg = skillName ~= "" and entry.Attacks[skillName] or nil
						if sCfg and isMovementOrUtilitySkill(skillName, sCfg, sCfg.Remote and sCfg.Remote.Name) then
							sCfg = nil
						end
						if not sCfg then
							for k, v in pairs(entry.Attacks) do
								if type(v) == "table" and (v.Attack_Position_ID == idxKey or v.Key == slot) and not isMovementOrUtilitySkill(tostring(k), v, v.Remote and v.Remote.Name) then
									sCfg, skillName = v, tostring(k)
									break
								end
							end
						end
						if not sCfg then
							for k, v in pairs(entry.Attacks) do
								local rem = resolveRemoteFromEntry(v) or (af and Core.FindChildCI(af, tostring(k)))
								if rem and not usedSkills[rem] and not isMovementOrUtilitySkill(tostring(k), v, rem.Name) then
									sCfg, skillName = v, tostring(k)
									break
								end
							end
						end
						if sCfg then
							tryAddAlienSkill(slot, skillName, sCfg)
						end
					end
				end
			end
			if not resolvedAny then
				local af = Core.FindChildCI(ReplicatedStorage:FindFirstChild("AliensPowerRemotes"), alienKey)
				if af then
					local list = {}
					for _, c in ipairs(af:GetChildren()) do
						if (c:IsA("RemoteEvent") or c:IsA("RemoteFunction")) and not isMovementOrUtilitySkill(c.Name, nil, c.Name) then
							table.insert(list, c)
						end
					end
					table.sort(list, function(a, b) return a.Name < b.Name end)
					for idx, slot in ipairs(SLOT_ORDER) do
						if list[idx] then
							table.insert(out, {
								Slot = slot, Source = "Alien", Name = list[idx].Name, Remote = list[idx],
								IsAttack5 = (slot == "F"), Cooldown = 1.0,
							})
						end
					end
				end
			end
		end

		if info.ActualSword ~= "None" and info.ActualSword ~= "" then
			local swBal = type(balance) == "table" and balance.Sword_System and balance.Sword_System[info.ActualSword]
			local sp = type(swBal) == "table" and swBal.Special_Attack
			if type(sp) == "table" then
				local sf = ReplicatedStorage:FindFirstChild("SwordsPowerRemotes")
				local rem = resolveRemoteFromEntry(sp)
					or (sf and Core.FindChildCI(sf:FindFirstChild("Specific_Attacks"), info.ActualSword))
					or (sf and Core.FindChildCI(sf:FindFirstChild("General_Attacks"), info.ActualSword))
				if rem then
					table.insert(out, {
						Slot = "F", Source = "Sword", Name = info.ActualSword .. "_Special", Remote = rem,
						LiveRemote = typeof(sp.LiveRemote) == "Instance" and sp.LiveRemote or nil,
						Balance = sp, IsAttack5 = true, Cooldown = tonumber(sp.Cooldown) or 2.0,
					})
				end
			end
		end

		if info.ActualGrimoire ~= "None" and info.ActualGrimoire ~= "" then
			local grBal = type(balance) == "table" and balance.Grimoire_System and balance.Grimoire_System[info.ActualGrimoire]
			local grAt = type(grBal) == "table" and grBal.Attacks
			if type(grAt) == "table" then
				local gf = Core.FindChildCI(ReplicatedStorage:FindFirstChild("GrimoiresPowerRemotes"), info.ActualGrimoire)
				for _, slot in ipairs(SLOT_ORDER) do
					local idxKey = SLOT_TO_ATTACK_INDEX[slot]
					local mk, mc = nil, nil
					for k, v in pairs(grAt) do
						if type(v) == "table" and (v.Attack_Position_ID == idxKey or v.Key == slot or k == slot) then
							mk, mc = tostring(k), v
							break
						end
					end
					if mc then
						local rem = resolveRemoteFromEntry(mc) or (gf and (Core.FindChildCI(gf, mk) or Core.FindChildCI(gf, "Grimoire_" .. mk)))
						if rem then
							local lr = mc.LiveRemote or (gf and (Core.FindChildCI(gf, rem.Name .. "_Aim") or Core.FindChildCI(gf, rem.Name .. "_Live")))
							table.insert(out, {
								Slot = slot, Source = "Grimoire", Name = mk, Remote = rem,
								LiveRemote = typeof(lr) == "Instance" and lr or nil,
								Balance = mc, IsAttack5 = (slot == "F"), Cooldown = tonumber(mc.Cooldown) or 2.0,
							})
						end
					end
				end
			end
		end
		return out
	end

	function M.DispatchSkillConfig(desc, targetRecord, holdAlphaOverride)
		if not desc or not desc.Remote then
			return false
		end
		if isMovementOrUtilitySkill(desc.Name, desc.Balance, desc.Remote.Name) then
			return false
		end
		M.ResetClientCombatLocks()
		local autoCfg = state.Config.AutoSkill
		local bal = desc.Balance or {}
		local alpha = holdAlphaOverride or autoCfg.HoldChargeAlpha or 1.0
		local _, _, myRoot = Core.GetCharacterParts()
		local targetPos
		if targetRecord and targetRecord.Root then
			targetPos = targetRecord.Root.Position
		elseif targetRecord and typeof(targetRecord.Position) == "Vector3" then
			targetPos = targetRecord.Position
		else
			targetPos = myRoot and (myRoot.Position + myRoot.CFrame.LookVector * 28) or Vector3.zero
		end
		local aimDir = myRoot and (targetPos - myRoot.Position) or Vector3.new(0, 0, -1)
		aimDir = aimDir.Magnitude > 0.05 and aimDir.Unit or Vector3.new(0, 0, -1)

		if type(bal.Channel) == "table" and bal.Channel.Enabled then
			spawnRemoteInvoke(desc.Remote, bal.Channel.StartArg or "Start", targetPos)
			if desc.LiveRemote and desc.LiveRemote:IsA("RemoteEvent") then
				pcall(desc.LiveRemote.FireServer, desc.LiveRemote, "Aim", targetPos)
			end
			trackDelay(math.min(autoCfg.ChannelDuration or 0.15, state.Config.ChannelSafeFallbackTimeout or 2.0), function()
				spawnRemoteInvoke(desc.Remote, bal.Channel.StopArg or "Stop")
			end)
			state.TotalSkillCasts += 1
			return true
		end

		local hasHoldTag = false
		if type(bal.Tags) == "table" then
			for _, t in pairs(bal.Tags) do
				local tl = string.lower(tostring(t))
				if string.find(tl, "hold", 1, true) or string.find(tl, "charg", 1, true) then
					hasHoldTag = true
					break
				end
			end
		end

		local hasAim = (bal.Aim == true) or (type(bal.Aim) == "table" and bal.Aim.Enabled == true) or (bal.Range ~= nil) or (bal.MaxDistance ~= nil)
		local hasHold = (bal.Holding == true) or (type(bal.Holding) == "table" and bal.Holding.Enabled == true) or (bal.MinHold ~= nil) or (bal.ChargeTime ~= nil) or (bal.MaxHold ~= nil) or hasHoldTag
		local extra = bal.ExtraArg
		if desc.LiveRemote and desc.LiveRemote:IsA("RemoteEvent") then
			if desc.Source == "Grimoire" then
				pcall(desc.LiveRemote.FireServer, desc.LiveRemote, "Start", targetPos)
				pcall(desc.LiveRemote.FireServer, desc.LiveRemote, "Aim", targetPos)
			elseif desc.Source == "Sword" then
				pcall(desc.LiveRemote.FireServer, desc.LiveRemote, "Start")
			end
		end

		local rKey = desc.Remote:GetFullName()
		local cal = state.SkillArgMode[rKey]
		if not cal then
			local defaultMode = 1
			if hasAim and hasHold then
				defaultMode = 2
			elseif hasHold then
				defaultMode = 3
			elseif not hasAim and extra == nil and not targetRecord then
				defaultMode = 5
			end
			cal = { Mode = defaultMode, Locked = false }
			state.SkillArgMode[rKey] = cal
		end

		local function onSkillRes(ok, r1)
			if ok and r1 ~= false and r1 ~= nil then
				cal.Locked = true
			elseif not cal.Locked and r1 == false then
				cal.Mode = (cal.Mode % 5) + 1
			end
		end

		local ok = false
		if extra ~= nil then
			ok = hasHold and spawnRemoteInvokeWithCb(desc.Remote, onSkillRes, extra, alpha) or spawnRemoteInvokeWithCb(desc.Remote, onSkillRes, extra)
		else
			local m = cal.Mode
			if m == 1 then
				ok = spawnRemoteInvokeWithCb(desc.Remote, onSkillRes, targetPos)
			elseif m == 2 then
				ok = spawnRemoteInvokeWithCb(desc.Remote, onSkillRes, targetPos, alpha)
			elseif m == 3 then
				ok = spawnRemoteInvokeWithCb(desc.Remote, onSkillRes, alpha, targetPos)
			elseif m == 4 then
				ok = spawnRemoteInvokeWithCb(desc.Remote, onSkillRes, aimDir)
			else
				ok = spawnRemoteInvokeWithCb(desc.Remote, onSkillRes)
			end
		end
		if ok then
			state.TotalSkillCasts += 1
		end
		return ok
	end

	local function resolveTargetsWithExplicit(maxRange, explicitModel, explicitRoot, explicitContainer)
		local targets = M.GetNearbyTargets(maxRange, Core.IsRaidActive())
		if #targets == 0 and explicitModel and explicitModel.Parent then
			local hum = explicitModel:FindFirstChildOfClass("Humanoid")
			local root = explicitRoot or explicitModel:FindFirstChild("HumanoidRootPart") or explicitModel.PrimaryPart
			if hum and root and hum.Health > 0 then
				targets = { makeTargetRecord(explicitModel, explicitContainer, hum, root, 0, false) }
			end
		end
		return targets
	end

	function M.SetExternalPositioning(active)
		state.ExternalPositioning = (active == true)
	end

	function M.PulseAttackOnce(explicitModel, explicitRoot, explicitContainer)
		local targets = resolveTargetsWithExplicit(state.Config.ScanRange, explicitModel, explicitRoot, explicitContainer)
		state.CachedTargets = targets
		state.PrimaryTarget = targets[1]
		local dispatcher = selectBasicDispatcher()
		local fa = state.Config.FastAttack

		local function fireBurst()
			if state.Config.MultiHit.Enabled then
				M.RunMultiHitBurst(dispatcher, targets)
			else
				dispatcher(state.ComboStep, targets[1])
				state.ComboStep = (state.ComboStep % math.max(1, fa.MaxComboStep or 4)) + 1
			end
		end

		if not state.ExternalPositioning and fa.LongRange and fa.Mode ~= "Gun" and not explicitModel then
			local primary = targets[1]
			local _, _, myRoot = Core.GetCharacterParts()
			if primary and primary.Root and myRoot and primary.Distance > 14 then
				if state.BlinkBusy then
					return
				end
				state.BlinkBusy = true
				local origCF = myRoot.CFrame
				pcall(function()
					local tPos = primary.Root.Position
					local flat = Vector3.new(tPos.X - origCF.Position.X, 0, tPos.Z - origCF.Position.Z)
					local dir = flat.Magnitude > 0.1 and flat.Unit or origCF.LookVector
					local snapCF = CFrame.lookAt(tPos - dir * 3.5 + Vector3.new(0, 0.5, 0), tPos)
					Core.TeleportTo(snapCF)
					RunService.Heartbeat:Wait()
					fireBurst()
				end)
				Core.TeleportTo(origCF)
				state.BlinkBusy = false
				return
			end
		end

		fireBurst()
	end

	function M.PulseSkillsOnce(explicitModel, explicitRoot, explicitContainer, syntheticAimPos)
		local autoCfg = state.Config.AutoSkill
		local targets = resolveTargetsWithExplicit(autoCfg.Range or state.Config.ScanRange, explicitModel, explicitRoot, explicitContainer)
		local primary = targets[1] or state.PrimaryTarget
		if not primary and typeof(syntheticAimPos) == "Vector3" then
			primary = { Position = syntheticAimPos }
		end
		local skills = M.ResolveActiveSkillConfigs()
		local bypass = state.Config.FastAttack.ClientNoCooldowns
		local now = os.clock()
		local fired = 0

		for _, desc in ipairs(skills) do
			if autoCfg.Slots[desc.Slot] then
				local key = desc.Remote:GetFullName()
				local ready = state.SkillCooldowns[key] or 0
				if bypass or now >= ready then
					if #targets > 0 then
						M.RunMultiHitBurst(function(_, rec)
							return M.DispatchSkillConfig(desc, rec or primary)
						end, targets)
					else
						M.DispatchSkillConfig(desc, primary)
					end
					state.SkillCooldowns[key] = now + (bypass and 0.08 or math.max(0.15, desc.Cooldown))
					fired += 1
					if fired >= (autoCfg.SkillsPerPulse or 2) then
						break
					end
				end
			end
		end
		return fired
	end

	local function stepHeartbeat()
		if not state.Running or state.Destroyed or state.BlinkBusy then
			return
		end
		local _, hum, root = Core.GetCharacterParts()
		if not hum or hum.Health <= 0 or not root then
			return
		end

		local now = os.clock()
		local fa = state.Config.FastAttack
		local ask = state.Config.AutoSkill

		if fa.ClientNoCooldowns then
			applyNoCooldownsAttribute(true)
		end

		if fa.Enabled and fa.HitboxExpand then
			if (now - state.LastHitboxTime) >= 0.25 then
				state.LastHitboxTime = now
				M.UpdateHitboxes(fa.HitboxSize)
			end
		elseif next(state.ExpandedHitboxes) ~= nil then
			M.RestoreHitboxes()
		end

		if fa.Enabled then
			local interval = math.max(0.05, fa.Interval or 0.08)
			if (now - state.LastAttackTime) >= interval then
				state.LastAttackTime = now
				M.PulseAttackOnce()
			end
		end

		if ask.Enabled and (now - state.LastSkillTime) >= math.max(0.05, ask.Interval or 0.08) then
			state.LastSkillTime = now
			M.PulseSkillsOnce()
		end
	end

	function M.Config(patch)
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

	function M.Init(initial)
		state.Destroyed = false
		state.Config = deepCopy(DEFAULT_CONFIG)
		state.Initialized = true
		if type(initial) == "table" then
			mergePatch(state.Config, initial)
		end
		return M
	end

	function M.Start()
		if not state.Initialized then
			M.Init()
		end
		if state.Running then
			return M
		end
		state.Running = true
		state.Destroyed = false
		if state.Config.FastAttack.ClientNoCooldowns then
			applyNoCooldownsAttribute(true)
		end
		local dmgRem = Core.GetRemote("UI", "DamageCount")
		if dmgRem and dmgRem:IsA("RemoteEvent") then
			table.insert(state.Connections, dmgRem.OnClientEvent:Connect(function()
				state.DamageCount += 1
			end))
		end
		table.insert(state.Connections, RunService.Heartbeat:Connect(stepHeartbeat))
		return M
	end

	function M.Stop()
		state.Running = false
		state.BlinkBusy = false
		state.ExternalPositioning = false
		for _, c in ipairs(state.Connections) do
			pcall(c.Disconnect, c)
		end
		table.clear(state.Connections)
		for th in pairs(state.ActiveThreads) do
			pcall(task.cancel, th)
		end
		table.clear(state.ActiveThreads)
		state.InFlight = 0
		table.clear(state.CachedTargets)
		state.PrimaryTarget = nil
		table.clear(state.SkillCooldowns)
		M.RestoreHitboxes()
		applyNoCooldownsAttribute(false)
	end

	function M.Destroy()
		state.Destroyed = true
		M.Stop()
	end

	function M.IsMovementOrUtilitySkill(skillName, cfg, remoteName)
		return isMovementOrUtilitySkill(skillName, cfg, remoteName)
	end

	function M.GetStatus()
		local info = M.GetEquippedCombatInfo()
		return {
			Running = state.Running,
			TotalDispatched = state.TotalDispatched,
			TotalSkillCasts = state.TotalSkillCasts,
			CombatType = info.CombatType,
			TargetName = state.PrimaryTarget and state.PrimaryTarget.Model.Name or "None",
			TargetCount = #state.CachedTargets,
		}
	end

	return M
end)()

--------------------------------------------------------------------------------
-- Module 2: AutoEngine (Farm, Boss, Quest, Raid + Retry, Mastery Safe Spot & Infinite Morph)
--------------------------------------------------------------------------------
local AutoEngine = (function()
	local M = {}

	local ReplicatedStorage = Core.ReplicatedStorage
	local VirtualUser = Core.VirtualUser
	local Workspace = Core.Workspace

	M.Config = {
		FarmEnabled = false,
		FarmFilter = "All", -- "All", "Mobs", "Boss"
		PositionMode = "Behind", -- "Behind", "Above"
		HoverOffsetAbove = Vector3.new(2.2, 3.0, 2.2),
		HoverOffsetBehind = Vector3.new(0, 0.5, 3.5),

		AutoBossEnabled = false,
		SelectedBoss = "All",

		AutoQuestEnabled = false,
		SelectedQuest = "Auto (Available)",

		AutoRaidEnabled = false,
		AutoRetry = true,
		SelectedMission = "Drones_1",
		SessionMode = "Local", -- "Local", "Public"

		AutoMasteryEnabled = false,
		InfiniteMorphEnabled = false,
		SelectedAlien = "heatblast",
		AutoCycleAliens = false,
		AutoMorphKeep = true,
		TargetMasteryLevel = 100,

		LoopDelay = 0.06,
	}

	M.State = {
		Running = false,
		StatusText = "Idle",
		CurrentTarget = "None",
		InRaid = false,
		LastHostStart = 0,
		LastEndVote = 0,
		LastQueueAttempt = 0,
		LastPromptTime = 0,
		LastMorphTime = 0,
		LastMasteryPulse = 0,
		LastQuestAttempt = 0,
		LastAcceptedQuest = nil,
		LockedAlien = nil,
		LastServerBattery = nil,
		ClampingBattery = false,
		TriedMasterControl = false,
		QuestLabelToId = {},
		UnlockedLoadouts = {},
		Connections = {},
		CharConnections = {},
		BatteryConn = nil,
		BatteryInst = nil,
		LoopThread = nil,
	}

	M.Data = {
		PlaceIds = {
			Production = { Main = 131073412590872, Raids = 101026405220822, D23 = 85122831959289 },
			Testing = { Main = 77253923166437, Raids = 136605918770615, D23 = 112678598550308 },
		},
		SafeZones = {
			{ Zone_ID = "Houses", Zone_CF = CFrame.new(20650, -4000, 0), Zone_Size = Vector3.new(42100, 600, 700) },
			{ Zone_ID = "Villains_Spawn_1", Zone_CF = CFrame.new(724, -176.254, -329), Zone_Size = Vector3.new(504, 266, 324) },
			{ Zone_ID = "Villains_Spawn_2", Zone_CF = CFrame.new(4974.177, -403.508, -761.07), Zone_Size = Vector3.new(386, 196, 273) },
			{ Zone_ID = "Heroes_Spawn_1", Zone_CF = CFrame.new(6285, -1376.309, -5128), Zone_Size = Vector3.new(1580, 1452, 1546) },
			{ Zone_ID = "Heroes_Spawn_2", Zone_CF = CFrame.new(-1124.5, -206.374, -10190.5), Zone_Size = Vector3.new(705, 135, 845) },
			{ Zone_ID = "D23_Magic_University_Library", Dimension = "D23", Zone_CF = CFrame.new(-366.485, -348.209, -3773.087) * CFrame.Angles(0, -0.17453292519943295, 0), Zone_Size = Vector3.new(195, 100, 84) },
			{ Zone_ID = "Coliseu", Zone_CF = CFrame.new(-1139.7, 90, -6949.5), Zone_Size = Vector3.new(930, 330, 975) },
		},
		Missions = {
			Drones_1 = { Key = "Drones_1", Title = "Defense of the Earth", Lv_Min = 0, Location = CFrame.new(-1173, 7.086, -3452) },
			Minigames = { Key = "Minigames", Title = "Minigames", Lv_Min = 10, Location = CFrame.new(-1075.89, 7.52, -6623.723) },
			Drones_2 = { Key = "Drones_2", Title = "Defense of the Earth 2", Lv_Min = 25, Location = CFrame.new(-1013.778, 7.09, -3290.481) },
			Animal_1 = { Key = "Animal_1", Title = "Primary instinct", Lv_Min = 50, Location = CFrame.new(254, 5.584, -915) },
			Limaxes_1 = { Key = "Limaxes_1", Title = "Limaxes", Lv_Min = 75, Location = CFrame.new(-394, -139.75, 1112) },
			Beetle_1 = { Key = "Beetle_1", Title = "The big beetle", Lv_Min = 125, Location = CFrame.new(4384.668, -35.617, -6212.431) },
			Terror_Florest = { Key = "Terror_Florest", Title = "The Florest of Terror", Lv_Min = 150, Location = CFrame.new(4178.377, 3.732, -4207.266) },
			Circus_1 = { Key = "Circus_1", Title = "Cracking Up Laughing", Lv_Min = 250, Location = CFrame.new(8906.88, 87.415, -11457.5) },
			Vilgax_Attack_1 = { Key = "Vilgax_Attack_1", Title = "Vilgax Attack", Lv_Min = 500, Location = CFrame.new(-19900, 3557.222, -16050) },
			Knights_1 = { Key = "Knights_1", Title = "On our honor!", Lv_Min = 800, Location = CFrame.new(2503.4, 297.104, -7037.7) },
			Maya_Temple = { Key = "Maya_Temple", Title = "Temple of the Sun", Lv_Min = 1000, Location = CFrame.new(6214.55, 4.386, -7592.23) },
			Dna_Aliens_1 = { Key = "Dna_Aliens_1", Title = "Supreme invasion!", Lv_Min = 1700, Location = CFrame.new(6014.76, 391.893, -1279.24) },
			Infinity_1 = { Key = "Infinity_1", Title = "Infinity 1", Lv_Min = 2500, Location = CFrame.new(-919.019, 22.061, 91980.609) },
			Perplexahedron = { Key = "Perplexahedron", Title = "Perplexahedron", Lv_Min = 2750, Location = CFrame.new(78694.359, 2495.141, -3054.519) },
			Malware = { Key = "Malware", Title = "Malware", Lv_Min = 3500, Location = CFrame.new(89439.531, 129.209, -75254.328) },
			Vilgax_AF = { Key = "Vilgax_AF", Title = "The revenge", Lv_Min = 5000, Location = CFrame.new(-6257.912, 120.72, 2195.376) },
			Albedo_1 = { Key = "Albedo_1", Title = "Turnaround", Lv_Min = 5500, Location = CFrame.new(18264.557, 4139.349, 9042.296) },
			Aggregor_1 = { Key = "Aggregor_1", Title = "United", Lv_Min = 16000, Location = CFrame.new(-4270.084, 8.073, 2508.297) },
			Zombie_Girls = { Key = "Zombie_Girls", Title = "Zombie Girls", Lv_Min = 17000, Location = CFrame.new(605.332, 130.517, -1840.94) },
			Deja_Vu = { Key = "Deja_Vu", Title = "Deja Vu", Lv_Min = 20000, Location = CFrame.new(-4038.362, 36.543, 2213.513) },
			Ultimate_Sacrifice = { Key = "Ultimate_Sacrifice", Title = "Ultimate Sacrifice", Lv_Min = 28500, Location = CFrame.new(79348.344, 25.588, -79508.828) },
		},
		WorldBosses = {
			{ Key = "Kraken", Name = "Kraken", Level = 180, SpawnCF = CFrame.new(2104, 32.199, 27) },
			{ Key = "Ah_Puch_Totem", Name = "Ah Puch Totem", Level = 500, SpawnCF = CFrame.new(6286.56, 17.159, -7723.66) },
			{ Key = "Rojo_OS", Name = "Rojo", Level = 800, SpawnCF = CFrame.new(-10441, 11.387, -6212) },
			{ Key = "Temporal_Monster", Name = "Trans Dimensional Monster", Level = 1500, SpawnCF = CFrame.new(-4592.51, 8.311, 2017.76) },
			{ Key = "Ship", Name = "Ship [ Ferris Wheel Form ]", Level = 2500, SpawnCF = CFrame.new(8994.048, 12.768, -11991.051) },
			{ Key = "Addwaitya", Name = "Addwaitya", Level = 3000, SpawnCF = CFrame.new(1072.96, -2641.054, -1539.036) },
			{ Key = "Bivalvan", Name = "Bivalvan", Level = 7000 },
			{ Key = "Galapagus", Name = "Galapagus", Level = 8000 },
			{ Key = "Pandor", Name = "P'Andor", Level = 10000 },
			{ Key = "Andreas", Name = "Andreas", Level = 12500 },
			{ Key = "Raad", Name = "Ra'ad", Level = 15000 },
			{ Key = "Black_Knight", Name = "Black Knight", Level = 20000 },
			{ Key = "Vulkanus", Name = "Vulkanus", Level = 32000 },
		},
	}

	function M.FormatMissionLabel(mission)
		return string.format("%s (Lv %d)", mission.Key, mission.Lv_Min or 0)
	end

	function M.GetMissionLabels()
		local items = {}
		for _, m in pairs(M.Data.Missions) do
			table.insert(items, m)
		end
		table.sort(items, function(a, b)
			if a.Lv_Min ~= b.Lv_Min then
				return a.Lv_Min < b.Lv_Min
			end
			return a.Key < b.Key
		end)
		local labels = {}
		for _, m in ipairs(items) do
			table.insert(labels, M.FormatMissionLabel(m))
		end
		return labels
	end

	function M.ResolveMissionKey(labelOrKey)
		if type(labelOrKey) ~= "string" then
			return "Drones_1"
		end
		if M.Data.Missions[labelOrKey] then
			return labelOrKey
		end
		local key = labelOrKey:match("^([^%s]+)%s*%(Lv")
		if key and M.Data.Missions[key] then
			return key
		end
		return "Drones_1"
	end

	function M.FormatBossLabel(boss)
		return string.format("%s (Lv %d)", boss.Name, boss.Level or 0)
	end

	function M.GetBossLabels()
		local labels = { "All" }
		for _, b in ipairs(M.Data.WorldBosses) do
			table.insert(labels, M.FormatBossLabel(b))
		end
		return labels
	end

	function M.ResolveBossKey(labelOrKey)
		if type(labelOrKey) ~= "string" or labelOrKey == "" or labelOrKey == "All" then
			return "All"
		end
		for _, b in ipairs(M.Data.WorldBosses) do
			if b.Key == labelOrKey or b.Name == labelOrKey or M.FormatBossLabel(b) == labelOrKey then
				return b.Key
			end
		end
		return labelOrKey
	end

	local function isInRaidPlace()
		if Core.IsRaidActive() then
			return true
		end
		local pid = game.PlaceId
		local p = M.Data.PlaceIds
		return pid == p.Production.Raids or pid == p.Testing.Raids
	end

	local function findNearestPrompt(originPos, maxRadius)
		local best, bestDist = nil, maxRadius or 50
		for _, desc in ipairs(Workspace:GetDescendants()) do
			if desc:IsA("ProximityPrompt") and desc.Enabled then
				local p = desc.Parent
				local pos = (p and p:IsA("Attachment") and p.WorldPosition)
					or (p and p:IsA("BasePart") and p.Position)
					or (p and p:IsA("Model") and p.PrimaryPart and p.PrimaryPart.Position)
				if pos then
					local d = (pos - originPos).Magnitude
					if d < bestDist then
						bestDist, best = d, desc
					end
				end
			end
		end
		return best, bestDist
	end

	function M.ScanEnemies(opts)
		opts = opts or {}
		local _, _, hrp = Core.GetCharacterParts(nil, true)
		local origin = hrp and hrp.Position or Vector3.zero
		local enemysFolder = Workspace:FindFirstChild("Enemys")
		if not enemysFolder then
			return {}
		end

		local filter = opts.Filter or "All" -- "All", "Mobs", "Boss"
		local maxDist = opts.MaxDistance or 50000
		local checkSafe = opts.RespectSafeZones ~= false
		local nameFilter = type(opts.NameFilter) == "string" and string.lower(opts.NameFilter) or nil
		local seen, out = {}, {}

		for _, child in ipairs(enemysFolder:GetChildren()) do
			local mdl, container = Core.ResolveEnemyModel(child)
			if mdl and mdl.Parent and not seen[mdl] then
				local hum = mdl:FindFirstChildOfClass("Humanoid")
				local root = mdl:FindFirstChild("HumanoidRootPart") or mdl.PrimaryPart
				if hum and hum.Health > 0 and root and root:IsA("BasePart") then
					local isDummy, isBoss = Core.IsDummyOrBoss(mdl)
					local dName = Core.GetEnemyDisplayName(mdl, container or child)
					local isWall = string.find(string.lower(dName), "wall", 1, true) ~= nil
						or string.find(string.lower(mdl.Name), "wall", 1, true) ~= nil
					local skip = (isDummy and not (opts.IncludeWalls and isWall))
						or (filter == "Boss" and not isBoss)
						or (filter == "Mobs" and isBoss)

					if not skip and nameFilter then
						local pLower = child ~= mdl and string.lower(child.Name) or ""
						local nLower = string.lower(dName)
						if not string.find(nLower, nameFilter, 1, true) and (pLower == "" or not string.find(pLower, nameFilter, 1, true)) then
							skip = true
						end
					end

					if not skip then
						local cd = mdl:GetAttribute("CanDamaged")
						if cd == nil and mdl.Parent then
							cd = mdl.Parent:GetAttribute("CanDamaged")
						end
						if cd ~= false then
							local inSafe = checkSafe and not Core.IsRaidActive() and Core.IsInSafeZone(root.Position, M.Data.SafeZones) or false
							if not inSafe then
								local dist = (root.Position - origin).Magnitude
								if dist <= maxDist then
									seen[mdl] = true
									table.insert(out, {
										Model = mdl,
										Container = container or (child ~= mdl and child or nil),
										Humanoid = hum,
										Root = root,
										Distance = dist,
										IsBoss = isBoss,
										Name = dName,
									})
								end
							end
						end
					end
				end
			end
		end

		table.sort(out, function(a, b)
			return a.Distance < b.Distance
		end)
		return out
	end

	function M.GetActiveWorldBosses()
		return M.ScanEnemies({ Filter = "Boss", MaxDistance = 50000 })
	end

	local function engageTarget(rec, label, castSkills)
		if not rec or not rec.Root or not rec.Root.Parent then
			return false
		end
		M.State.CurrentTarget = rec.Name
		M.State.StatusText = label or rec.Name

		local tPos = rec.Root.Position
		local destCF
		if M.Config.PositionMode == "Above" then
			destCF = CFrame.lookAt(tPos + M.Config.HoverOffsetAbove, tPos)
		else
			local lv = rec.Root.CFrame.LookVector
			local lookXZ = Vector3.new(lv.X, 0, lv.Z)
			if lookXZ.Magnitude < 0.05 then
				lookXZ = Vector3.new(0, 0, -1)
			else
				lookXZ = lookXZ.Unit
			end
			local distBack = (M.Config.HoverOffsetBehind and M.Config.HoverOffsetBehind.Z) or 3.5
			local yOff = (M.Config.HoverOffsetBehind and M.Config.HoverOffsetBehind.Y) or 0.5
			destCF = CFrame.lookAt(tPos - lookXZ * distBack + Vector3.new(0, yOff, 0), tPos)
		end

		Core.TeleportTo(destCF)
		Combat.PulseAttackOnce(rec.Model, rec.Root, rec.Container)
		if castSkills then
			Combat.PulseSkillsOnce(rec.Model, rec.Root, rec.Container)
		end
		return true
	end

	-- Auto Raid (SessionClient / HostStartClient / EndMission)
	function M.VoteReplay()
		local now = os.clock()
		if now - M.State.LastEndVote < 1.5 then
			return false
		end
		M.State.LastEndVote = now
		M.State.StatusText = "Raid: Auto Retry (Replay)"
		return Core.SendUIManager("EndMission", "Choose", "Replay")
	end

	local function sendMissionChoice(missionKey)
		local rem = Core.GetRemote("UI", "Mission_Session")
		if not rem then
			return false
		end
		local modeArg = (M.Config.SessionMode == "Public") and "Publico" or "Local"
		return Core.SafeFire(rem, "Escolha", missionKey, modeArg)
	end

	function M.JoinSelectedRaidNow()
		local key = M.ResolveMissionKey(M.Config.SelectedMission)
		local m = M.Data.Missions[key]
		if not m then
			return false
		end
		M.State.StatusText = "Joining Raid: " .. key
		if m.Location then
			Core.TeleportTo(m.Location)
			task.wait(0.08)
			local prompt = findNearestPrompt(m.Location.Position, 25)
			if prompt then
				Core.TriggerPrompt(prompt, 25)
			end
		end
		return sendMissionChoice(key)
	end

	local function stepAutoRaid()
		local inRaid = isInRaidPlace()
		M.State.InRaid = inRaid
		local lp = Core.GetLocalPlayer()

		if inRaid then
			local hud2 = lp and lp:FindFirstChild("PlayerGui") and lp.PlayerGui:FindFirstChild("HUD2")
			local endFrame = hud2 and hud2:FindFirstChild("Fim_Missao")
			local rewFrame = hud2 and hud2:FindFirstChild("Recompensas_UI")
			if M.Config.AutoRetry and ((endFrame and endFrame.Visible) or (rewFrame and rewFrame.Visible)) then
				M.VoteReplay()
				return true
			end

			local enemy = M.ScanEnemies({ Filter = "All", RespectSafeZones = false, IncludeWalls = true, MaxDistance = 50000 })[1]
			if enemy then
				return engageTarget(enemy, "Raid: " .. enemy.Name, true)
			end

			local _, _, hrp = Core.GetCharacterParts()
			if hrp and (os.clock() - M.State.LastPromptTime) >= 0.45 then
				local p = findNearestPrompt(hrp.Position, 600)
				if p then
					M.State.LastPromptTime = os.clock()
					M.State.StatusText = "Raid: Trigger Objective"
					Core.TriggerPrompt(p, 600)
					return true
				end
			end

			M.State.StatusText = "Raid: Waiting wave/end"
			return true
		end

		local hostBtn = Core.ResolvePath(lp, "PlayerGui", "HUD2", "Missions", "Mission_1", "HostStartArea", "HostStart")
		if hostBtn and hostBtn.Visible and hostBtn:GetAttribute("MissionKey") then
			local activeKey = tostring(hostBtn:GetAttribute("MissionKey"))
			local isHost = hostBtn:GetAttribute("IsHost") == true
			local modeAttr = hostBtn:GetAttribute("Mode")
			local playersIn = tonumber(hostBtn:GetAttribute("Players")) or 0
			local minPlayers = tonumber(hostBtn:GetAttribute("MinPlayers")) or 1

			if modeAttr == "Public" and hostBtn:GetAttribute("Found") == true then
				M.State.StatusText = "Raid Public: Found! Teleporting..."
				return true
			end

			if isHost and playersIn >= minPlayers and (os.clock() - M.State.LastHostStart) >= 3.0 then
				M.State.LastHostStart = os.clock()
				if modeAttr == "Public" then
					Core.SafeFire(Core.GetRemote("UI", "Mission_Session"), "Iniciar", activeKey)
				else
					Core.SafeFire(Core.GetRemote("UI", "Mission_HostStart"), activeKey)
				end
				M.State.StatusText = "Raid Starting: " .. activeKey
				return true
			end

			M.State.StatusText = string.format("Lobby (%s): %d/%d", activeKey, playersIn, minPlayers)
			return true
		end

		local key = M.ResolveMissionKey(M.Config.SelectedMission)
		local sessMenu = Core.ResolvePath(lp, "PlayerGui", "HUD2", "Missions", "SessionMenu")
		if sessMenu and sessMenu.Visible and (os.clock() - M.State.LastQueueAttempt) >= 1.0 then
			M.State.LastQueueAttempt = os.clock()
			sendMissionChoice(key)
			M.State.StatusText = "Raid Selecting: " .. key
			return true
		end

		if (os.clock() - M.State.LastQueueAttempt) >= 3.5 then
			M.State.LastQueueAttempt = os.clock()
			M.JoinSelectedRaidNow()
		else
			M.State.StatusText = "Raid Waiting: " .. key
		end
		return true
	end

	-- Auto Boss
	local function findBossDef(sel)
		for _, def in ipairs(M.Data.WorldBosses) do
			if def.Key == sel or def.Name == sel or M.FormatBossLabel(def) == sel then
				return def
			end
		end
		return nil
	end

	local function stepAutoBoss()
		local selKey = M.ResolveBossKey(M.Config.SelectedBoss)
		local bosses = M.GetActiveWorldBosses()
		local chosen = nil

		if selKey ~= "All" then
			local def = findBossDef(selKey)
			local searchName = string.lower(def and def.Name or selKey)
			local searchKey = string.lower(def and def.Key or selKey)
			for _, b in ipairs(bosses) do
				local nLower = string.lower(b.Name)
				local cLower = b.Container and string.lower(b.Container.Name) or ""
				if string.find(nLower, searchKey, 1, true)
					or string.find(nLower, searchName, 1, true)
					or (cLower ~= "" and (string.find(cLower, searchKey, 1, true) or string.find(cLower, searchName, 1, true)))
				then
					chosen = b
					break
				end
			end
			if not chosen and def and def.SpawnCF and not M.Config.FarmEnabled and not M.Config.AutoMasteryEnabled then
				M.State.CurrentTarget = "None"
				M.State.StatusText = "Waiting Boss: " .. def.Name
				Core.TeleportTo(def.SpawnCF * CFrame.new(0, 6, 0))
				return true
			end
		else
			chosen = bosses[1]
		end

		if chosen then
			return engageTarget(chosen, "Boss: " .. chosen.Name)
		end
		return false
	end

	-- Auto Quest (Teleport & Accept Only)
	local function buildQuestCheckState()
		local uiQ = Core.SafeRequireByPath("_UIQuests", "Modules", "UIManager", "Quests")
		if type(uiQ) == "table" and type(uiQ.State) == "table" then
			return uiQ.State
		end
		local qMod = Core.SafeRequireByPath("_QuestsMod", "Modules", "MissionFunction", "Quests")
		local lp = Core.GetLocalPlayer()
		local lvVal = Core.ResolvePath(lp, "leaderstats", "Level")
		return {
			Now = os.time(),
			Level = (lvVal and lvVal:IsA("ValueBase")) and (tonumber(lvVal.Value) or 1) or 1,
			Team = (type(qMod) == "table" and type(qMod.TeamOf) == "function") and qMod.TeamOf(lp) or "Civil",
			Active = {},
			Completed = {},
			Flags = {},
			Items = {},
		}
	end

	local function isQuestInThisPlace(qMod, def)
		if type(def) ~= "table" then
			return false
		end
		if type(qMod) ~= "table" or type(qMod.InThisPlace) ~= "function" then
			return true
		end
		local ok, res = pcall(qMod.InThisPlace, def)
		if ok then
			return res == true
		end
		return true
	end

	function M.GetQuestLabels()
		local labels = { "Auto (Available)" }
		table.clear(M.State.QuestLabelToId)
		local qMod = Core.SafeRequireByPath("_QuestsMod", "Modules", "MissionFunction", "Quests")
		if type(qMod) ~= "table" or type(qMod.List) ~= "table" then
			return labels
		end
		local ids = {}
		for qid, def in pairs(qMod.List) do
			if isQuestInThisPlace(qMod, def) then
				table.insert(ids, qid)
			end
		end
		if type(qMod.Sort) == "function" then
			pcall(qMod.Sort, ids)
		else
			table.sort(ids)
		end
		for _, qid in ipairs(ids) do
			local def = qMod.List[qid]
			local lbl = string.format("%s [%s] (#%s)", tostring(def.Name or qid), tostring(def.Category or "Quest"), tostring(qid))
			M.State.QuestLabelToId[lbl] = qid
			table.insert(labels, lbl)
		end
		return labels
	end

	function M.ResolveQuestId(labelOrId)
		if type(labelOrId) ~= "string" or labelOrId == "" or labelOrId == "Auto (Available)" then
			return "Auto"
		end
		if M.State.QuestLabelToId[labelOrId] then
			return M.State.QuestLabelToId[labelOrId]
		end
		local qid = string.match(labelOrId, "#([^%)]+)%)%s*$")
		if qid then
			return qid
		end
		return labelOrId
	end

	local function findNpcWorldPos(npcKey)
		if type(npcKey) ~= "string" or npcKey == "" then
			return nil
		end
		local qMod = Core.SafeRequireByPath("_QuestsMod", "Modules", "MissionFunction", "Quests")
		local giver = type(qMod) == "table" and type(qMod.Givers) == "table" and qMod.Givers[npcKey] or nil
		local targetName = (type(giver) == "table" and giver.NPC) or npcKey
		local dispName = (type(giver) == "table" and giver.Name) or targetName

		local npcsFolder = Workspace:FindFirstChild("NPCS")
		if not npcsFolder then
			return nil
		end

		local tLow, dLow = string.lower(targetName), string.lower(dispName)
		local best = nil
		for _, npc in ipairs(npcsFolder:GetChildren()) do
			local nLow = string.lower(npc.Name)
			if nLow == tLow or nLow == dLow or string.find(nLow, tLow, 1, true) or string.find(nLow, dLow, 1, true) then
				best = npc
				break
			end
		end
		if best then
			local ch = best:FindFirstChild("Character") or best
			local hrp = ch:FindFirstChild("HumanoidRootPart") or (ch:IsA("Model") and ch.PrimaryPart)
			if hrp and hrp:IsA("BasePart") then
				return hrp.Position
			end
			if ch:IsA("Model") then
				local ok, pv = pcall(ch.GetPivot, ch)
				if ok and typeof(pv) == "CFrame" then
					return pv.Position
				end
			end
		end
		return nil
	end

	function M.ResolveQuestAcceptLocation(questId)
		local qMod = Core.SafeRequireByPath("_QuestsMod", "Modules", "MissionFunction", "Quests")
		local def = type(qMod) == "table" and type(qMod.List) == "table" and qMod.List[questId] or nil
		if type(def) ~= "table" then
			return nil
		end
		if def.Giver then
			local p = findNpcWorldPos(def.Giver)
			if p then return p end
		end
		for _, obj in ipairs(def.Objectives or {}) do
			if obj.Type == "Talk" and obj.Target then
				local p = findNpcWorldPos(obj.Target)
				if p then return p end
			end
		end
		for _, obj in ipairs(def.Objectives or {}) do
			if typeof(obj.Position) == "Vector3" then
				return obj.Position
			end
		end
		return nil
	end

	function M.AcceptQuestNow(questIdOrAuto)
		if isInRaidPlace() then
			M.State.StatusText = "Quest: Disabled in Raid"
			return false
		end
		local qMod = Core.SafeRequireByPath("_QuestsMod", "Modules", "MissionFunction", "Quests")
		local uiQ = Core.SafeRequireByPath("_UIQuests", "Modules", "UIManager", "Quests")
		if type(qMod) ~= "table" or type(qMod.List) ~= "table" then
			M.State.StatusText = "Quest: Module missing"
			return false
		end

		if type(uiQ) ~= "table" or type(uiQ.State) ~= "table" then
			Core.SendUIManager("Quests", "Sync")
			task.wait(0.15)
		end

		local st = buildQuestCheckState()
		local req = questIdOrAuto or M.ResolveQuestId(M.Config.SelectedQuest)
		local targetId = nil

		if req == "Auto" or not qMod.List[req] then
			local ids = {}
			for qid, def in pairs(qMod.List) do
				if isQuestInThisPlace(qMod, def) then
					table.insert(ids, qid)
				end
			end
			if type(qMod.Sort) == "function" then
				pcall(qMod.Sort, ids)
			end
			for _, qid in ipairs(ids) do
				local status = "Available"
				if type(qMod.Status) == "function" then
					local sOk, sVal = pcall(qMod.Status, qid, st)
					if sOk and sVal ~= nil then status = sVal end
				end
				if status == "Ready" then
					Core.SendUIManager("Quests", "Claim", qid)
				elseif status == "Available" or status == "Replay" then
					if M.ResolveQuestAcceptLocation(qid) or qMod.List[qid].Giver then
						targetId = qid
						break
					end
				end
			end
			if not targetId and ids[1] then
				targetId = ids[1]
			end
		else
			targetId = req
		end

		if not targetId or not qMod.List[targetId] then
			M.State.StatusText = "Quest: None available"
			return false
		end

		local def = qMod.List[targetId]
		if st.Active and st.Active[targetId] then
			M.State.CurrentTarget = def.Name or targetId
			M.State.StatusText = "Quest Active: " .. tostring(def.Name or targetId)
			return true
		end

		local pos = M.ResolveQuestAcceptLocation(targetId)
		if pos then
			Core.TeleportTo(CFrame.new(pos + Vector3.new(0, 3, 4), pos))
			task.wait(0.12)
			local prompt = findNearestPrompt(pos, 25)
			if prompt then
				Core.TriggerPrompt(prompt, 25)
			end
		end

		Core.SendUIManager("Quests", "Accept", targetId)
		if def.Giver then
			Core.SendUIManager("Quests", "Talk", def.Giver)
		end

		local dlg = Core.SafeRequireByPath("_Dialogues", "Modules", "UIManager", "Dialogues")
		if type(dlg) == "table" and type(dlg.State) == "table" and type(dlg.State.Options) == "table" then
			for _, opt in ipairs(dlg.State.Options) do
				if opt.Kind == "Accept" and opt.Index then
					pcall(dlg.Choose, opt.Index)
					break
				end
			end
		end

		M.State.LastAcceptedQuest = targetId
		M.State.CurrentTarget = def.Name or targetId
		M.State.StatusText = "Quest Accepted: " .. tostring(def.Name or targetId)
		return true
	end

	local function stepAutoQuest()
		if isInRaidPlace() then
			M.State.StatusText = "Quest: Disabled in Raid"
			return false
		end
		local qMod = Core.SafeRequireByPath("_QuestsMod", "Modules", "MissionFunction", "Quests")
		local st = buildQuestCheckState()
		local sel = M.ResolveQuestId(M.Config.SelectedQuest)
		local activeCheckId = (sel ~= "Auto" and sel) or M.State.LastAcceptedQuest

		if activeCheckId and st.Active and st.Active[activeCheckId] then
			local def = qMod and qMod.List and qMod.List[activeCheckId]
			M.State.CurrentTarget = (def and def.Name) or activeCheckId
			M.State.StatusText = "Quest Active: " .. tostring(M.State.CurrentTarget)
			return true
		end

		if (os.clock() - M.State.LastQuestAttempt) >= 4.0 then
			M.State.LastQuestAttempt = os.clock()
			M.AcceptQuestNow(sel)
		else
			M.State.StatusText = "Quest: Ready (" .. tostring(sel) .. ")"
		end
		return true
	end

	-- Auto Mastery (Safe Spot + No Flying) & Infinite Morph (No Timer)
	local unmorphHookInstalled = false

	local function setUnmorphHookFlag(val)
		local gEnv = (type(getgenv) == "function" and getgenv()) or (type(shared) == "table" and shared) or _G
		if type(gEnv) == "table" then
			gEnv.__OMNIX_INF_MORPH_ACTIVE = (val == true)
		end
	end

	local function installOptionalUnmorphGuard()
		setUnmorphHookFlag(true)
		if unmorphHookInstalled then
			return
		end
		unmorphHookInstalled = true
		pcall(function()
			if type(hookmetamethod) ~= "function" or type(getnamecallmethod) ~= "function" then
				return
			end
			local gEnv = (type(getgenv) == "function" and getgenv()) or (type(shared) == "table" and shared) or _G
			if type(gEnv) == "table" and gEnv.__OMNIX_UNMORPH_HOOKED then
				return
			end
			if type(gEnv) == "table" then
				gEnv.__OMNIX_UNMORPH_HOOKED = true
			end
			local origNamecall
			origNamecall = hookmetamethod(game, "__namecall", function(self, ...)
				local method = getnamecallmethod()
				if (method == "InvokeServer" or method == "invokeServer")
					and typeof(self) == "Instance"
					and self.Name == "AlienUnMorph"
					and type(gEnv) == "table" and gEnv.__OMNIX_INF_MORPH_ACTIVE
				then
					local _, hum = Core.GetCharacterParts()
					if hum and hum.Health > 0 then
						return true
					end
				end
				return origNamecall(self, ...)
			end)
		end)
	end

	local function disconnectBatteryGuard()
		if M.State.BatteryConn then
			pcall(M.State.BatteryConn.Disconnect, M.State.BatteryConn)
			M.State.BatteryConn = nil
		end
		M.State.BatteryInst = nil
		M.State.LastServerBattery = nil
		setUnmorphHookFlag(false)
	end

	local function ensureBatteryGuard()
		local lp = Core.GetLocalPlayer()
		local bat = Core.ResolvePath(lp, "atributos", "Temporary", "Ominitrix_Properties_Temporary", "Battery")
		if not bat or not bat:IsA("NumberValue") then
			return
		end
		if M.State.BatteryInst ~= bat and M.State.BatteryConn then
			pcall(M.State.BatteryConn.Disconnect, M.State.BatteryConn)
			M.State.BatteryConn = nil
		end
		M.State.BatteryInst = bat
		local omiUtil = Core.SafeRequireByPath("_OmiUtil", "Modules", "Misc", "ClassUtilites", "Ominitrix")
		local maxBat = (type(omiUtil) == "table" and type(omiUtil.GetMaxBattery) == "function") and (select(2, pcall(omiUtil.GetMaxBattery, lp))) or nil
		maxBat = (type(maxBat) == "number" and maxBat > 0) and maxBat or 60

		if bat.Value < maxBat - 0.1 then
			M.State.LastServerBattery = bat.Value
			M.State.ClampingBattery = true
			bat.Value = maxBat
			M.State.ClampingBattery = false
		end

		if not M.State.BatteryConn or not M.State.BatteryConn.Connected then
			M.State.BatteryConn = bat:GetPropertyChangedSignal("Value"):Connect(function()
				if M.State.ClampingBattery then
					return
				end
				if not (M.Config.InfiniteMorphEnabled or M.Config.AutoMasteryEnabled) then
					return
				end
				local _, hum = Core.GetCharacterParts()
				if not hum or hum.Health <= 0 then
					return
				end
				local cur = bat.Value
				local mx = (type(omiUtil) == "table" and type(omiUtil.GetMaxBattery) == "function") and (select(2, pcall(omiUtil.GetMaxBattery, lp))) or nil
				mx = (type(mx) == "number" and mx > 0) and mx or 60
				if cur < mx - 0.5 then
					M.State.LastServerBattery = cur
					M.State.ClampingBattery = true
					bat.Value = mx
					M.State.ClampingBattery = false
				end
			end)
		end
	end

	function M.GetMasterySafeCFrame()
		local fpdh = Workspace.FallenPartsDestroyHeight
		if isInRaidPlace() then
			return CFrame.new(0, 350, 0)
		end
		local dim = Workspace:GetAttribute("Dimension_ID") or "Prime"
		if dim == "D23" then
			if type(fpdh) == "number" and fpdh > -340 then
				return CFrame.new(-366.485, 350, -3773.087)
			end
			return CFrame.new(-366.485, -315, -3773.087)
		end
		return CFrame.new(-1139.7, 210, -6949.5)
	end

	local function maintainInfiniteMorph(preferredAlien)
		local _, hum = Core.GetCharacterParts()
		if not hum or hum.Health <= 0 then
			M.State.LockedAlien = nil
			M.State.LastServerBattery = nil
			setUnmorphHookFlag(false)
			return
		end

		installOptionalUnmorphGuard()
		ensureBatteryGuard()

		if not M.State.TriedMasterControl then
			M.State.TriedMasterControl = true
			local mcRem = Core.GetRemote("ClassUtils", "Ominitrix", "Power_MasterControl")
			if mcRem then
				task.spawn(Core.SafeInvokeTimeout, mcRem, 2, true)
			end
		end

		local curAlien = M.GetActualAlien()
		if curAlien ~= "Human" and curAlien ~= "" then
			M.State.LockedAlien = curAlien
		end

		local targetAlien = preferredAlien or M.State.LockedAlien
		if not targetAlien or targetAlien == "Human" or targetAlien == "" then
			return
		end

		local lowBattery = type(M.State.LastServerBattery) == "number" and M.State.LastServerBattery <= 5
		if string.lower(curAlien) ~= string.lower(targetAlien) or lowBattery then
			if (os.clock() - M.State.LastMorphTime) >= 0.6 then
				M.State.LastMorphTime = os.clock()
				M.State.LastServerBattery = nil
				local morphRem = Core.GetRemote("Character", "Morph", "AlienMorph")
				if morphRem then
					task.spawn(Core.SafeInvokeTimeout, morphRem, 3, targetAlien, 0.3)
				end
			end
		end
	end

	local function clearMasteryFlight()
		local lp = Core.GetLocalPlayer()
		if lp and lp:GetAttribute("Flying") == true then
			pcall(lp.SetAttribute, lp, "Flying", false)
		end
		local _, hum, hrp = Core.GetCharacterParts()
		if hum then
			hum.PlatformStand = false
		end
		if hrp then
			for _, c in ipairs(hrp:GetChildren()) do
				if c.Name == "BodyVelocity" or c:IsA("BodyGyro") then
					pcall(c.Destroy, c)
				end
			end
		end
	end
	function M.GetActualAlien()
		local t = Core.ResolvePath(Core.GetLocalPlayer(), "atributos", "Temporary", "Ominitrix_Properties_Temporary", "ActualAlien")
		return (t and t:IsA("ValueBase")) and tostring(t.Value) or "Human"
	end

	function M.GetAlienMastery(alienName)
		local obj = Core.ResolvePath(Core.GetLocalPlayer(), "atributos", "Aliens_Mastery", alienName)
		return (obj and obj:IsA("ValueBase")) and (tonumber(obj.Value) or 0) or 0
	end

	function M.GetOwnedAliens()
		local list, seen = {}, {}
		local f = Core.ResolvePath(Core.GetLocalPlayer(), "atributos", "Aliens")
		if f then
			for _, c in ipairs(f:GetChildren()) do
				if not seen[c.Name] then
					seen[c.Name] = true
					table.insert(list, c.Name)
				end
			end
		end
		table.sort(list)
		return list
	end

	function M.GetAllKnownAliens()
		local list, seen = {}, {}
		local function add(n)
			if type(n) == "string" and n ~= "" then
				local lk = string.lower(n)
				if not seen[lk] then
					seen[lk] = true
					table.insert(list, n)
				end
			end
		end
		for _, n in ipairs(M.GetOwnedAliens()) do add(n) end
		local omiBal = Core.SafeRequireByPath("_OmiBal", "Modules", "Balanceamento", "Ominitrix_Balanceamento")
		if type(omiBal) == "table" and type(omiBal.AliensMastery) == "table" and type(omiBal.AliensMastery.Aliens) == "table" then
			for k, v in pairs(omiBal.AliensMastery.Aliens) do add(type(k) == "string" and k or v) end
		end
		local bal = Core.SafeRequireByPath("_Balanceamento", "Modules", "Balanceamento")
		if type(bal) == "table" and type(bal.AliensChances) == "table" then
			for k in pairs(bal.AliensChances) do add(k) end
		end
		local apr = ReplicatedStorage:FindFirstChild("AliensPowerRemotes")
		if apr then
			for _, c in ipairs(apr:GetChildren()) do add(c.Name) end
		end
		if #list == 0 then
			table.insert(list, "heatblast")
		end
		table.sort(list)
		return list
	end

	local function ensureAlienLoadoutsUnlocked(alien)
		if M.State.UnlockedLoadouts[alien] then
			return
		end
		M.State.UnlockedLoadouts[alien] = true
		local bal = Core.SafeRequireByPath("_Balanceamento", "Modules", "Balanceamento")
		local desb = Core.GetRemote("AttackLoadout", "Desbloquear")
		local alienData = type(bal) == "table" and (bal[alien] or bal[string.lower(alien)])
		if not desb or type(alienData) ~= "table" or type(alienData.Attacks) ~= "table" then
			return
		end
		task.spawn(function()
			for attackId in pairs(alienData.Attacks) do
				Core.SafeInvokeTimeout(desb, 2.5, alien, attackId)
				task.wait(0.04)
			end
		end)
	end

	local function stepAutoMastery()
		local alien = M.Config.SelectedAlien or "heatblast"
		if M.Config.AutoCycleAliens then
			for _, name in ipairs(M.GetOwnedAliens()) do
				if M.GetAlienMastery(name) < (M.Config.TargetMasteryLevel or 100) then
					alien = name
					M.Config.SelectedAlien = name
					break
				end
			end
		end

		local safeCF = M.GetMasterySafeCFrame()
		Core.SetMasteryPad(safeCF)
		clearMasteryFlight()

		local _, hum, hrp = Core.GetCharacterParts()
		if not hrp or not hum or hum.Health <= 0 then
			return true
		end
		if (hrp.Position - safeCF.Position).Magnitude > 10 then
			Core.TeleportTo(safeCF)
		end

		if M.Config.AutoMorphKeep or M.Config.InfiniteMorphEnabled then
			maintainInfiniteMorph(alien)
		end

		ensureAlienLoadoutsUnlocked(alien)

		local aimPos = safeCF.Position + safeCF.LookVector * 28
		local fired = Combat.PulseSkillsOnce(nil, nil, nil, aimPos)
		if fired == 0 then
			local folder = Core.FindChildCI(ReplicatedStorage:FindFirstChild("AliensPowerRemotes"), alien)
			if folder then
				for _, r in ipairs(folder:GetChildren()) do
					if not Combat.IsMovementOrUtilitySkill(r.Name, nil, r.Name) then
						if r:IsA("RemoteFunction") then
							task.spawn(Core.SafeInvokeTimeout, r, 1.5, aimPos)
						elseif r:IsA("RemoteEvent") then
							pcall(r.FireServer, r, aimPos)
						end
					end
				end
			end
		end

		if (os.clock() - M.State.LastMasteryPulse) >= 1.5 then
			M.State.LastMasteryPulse = os.clock()
			local mr = Core.GetRemote("Status_Utils", "Mastery_Up")
			if mr then
				Core.SafeFire(mr, alien)
			end
		end

		M.State.CurrentTarget = "Safe Spot"
		M.State.StatusText = "Mastery (" .. alien .. "): Safe Spot"
		return true
	end

	local function bindCharacterLifecycle(char)
		for _, c in ipairs(M.State.CharConnections) do
			pcall(c.Disconnect, c)
		end
		table.clear(M.State.CharConnections)
		if not char then
			return
		end
		local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 5)
		if hum then
			table.insert(M.State.CharConnections, hum.Died:Connect(function()
				M.State.LockedAlien = nil
				M.State.LastServerBattery = nil
				M.State.TriedMasterControl = false
				setUnmorphHookFlag(false)
			end))
		end
	end

	local function mainLoop()
		while M.State.Running do
			local cfg = M.Config
			local anyMove = cfg.AutoRaidEnabled or cfg.AutoBossEnabled or cfg.AutoMasteryEnabled or cfg.AutoQuestEnabled or cfg.FarmEnabled
			Combat.SetExternalPositioning(anyMove)

			if cfg.InfiniteMorphEnabled and not cfg.AutoMasteryEnabled then
				maintainInfiniteMorph(nil)
			elseif not cfg.InfiniteMorphEnabled and not cfg.AutoMasteryEnabled then
				if M.State.BatteryConn then
					disconnectBatteryGuard()
				end
				M.State.LockedAlien = nil
			end

			if anyMove then
				local _, hum, hrp = Core.GetCharacterParts()
				if hum and hrp then
					local useAntiFall = cfg.AutoRaidEnabled or cfg.AutoBossEnabled or cfg.FarmEnabled
					if cfg.AutoMasteryEnabled and not useAntiFall then
						Core.SetNoClip("Farm", false)
						Core.SetAntiFall(false)
					else
						Core.ClearMasteryPad()
						Core.SetNoClip("Farm", true)
						Core.SetAntiFall(true)
					end

					local handled = false
					if cfg.AutoRaidEnabled then
						handled = stepAutoRaid()
					end
					if not handled and cfg.AutoBossEnabled then
						handled = stepAutoBoss()
					end
					if not handled and cfg.AutoMasteryEnabled then
						handled = stepAutoMastery()
					end
					if not handled and cfg.AutoQuestEnabled then
						handled = stepAutoQuest()
					end
					if not handled and cfg.FarmEnabled then
						local target = M.ScanEnemies({ Filter = cfg.FarmFilter or "All", MaxDistance = 50000 })[1]
						if target then
							handled = engageTarget(target, "Farm (" .. (cfg.FarmFilter or "All") .. "): " .. target.Name)
						else
							M.State.CurrentTarget = "None"
							M.State.StatusText = "Farm (" .. (cfg.FarmFilter or "All") .. "): Scanning..."
						end
					end
				else
					Core.StopMove()
					M.State.StatusText = "Waiting for Character..."
				end
			else
				Core.ClearMasteryPad()
				Core.SetNoClip("Farm", false)
				Core.SetAntiFall(false)
				M.State.CurrentTarget = "None"
				M.State.StatusText = M.Config.InfiniteMorphEnabled and "Infinite Morph Active" or "Idle"
			end
			task.wait(cfg.LoopDelay or 0.06)
		end
	end

	function M.Start()
		if M.State.Running then
			return M
		end
		M.State.Running = true

		local lp = Core.GetLocalPlayer()
		bindCharacterLifecycle(lp and lp.Character)
		if lp then
			table.insert(M.State.Connections, lp.CharacterAdded:Connect(bindCharacterLifecycle))
		end

		local morphRem = Core.GetRemote("ClassUtils", "Ominitrix", "Morphed")
		if morphRem and morphRem:IsA("RemoteEvent") then
			table.insert(M.State.Connections, morphRem.OnClientEvent:Connect(function(alienName)
				if type(alienName) == "string" and alienName ~= "" and alienName ~= "Human" then
					M.State.LockedAlien = alienName
				end
			end))
		end

		local unmorphRem = Core.GetRemote("ClassUtils", "Ominitrix", "UnMorphed")
		if unmorphRem and unmorphRem:IsA("RemoteEvent") then
			table.insert(M.State.Connections, unmorphRem.OnClientEvent:Connect(function()
				if M.State.Running and (M.Config.InfiniteMorphEnabled or M.Config.AutoMasteryEnabled) then
					local _, hum = Core.GetCharacterParts()
					local target = M.Config.AutoMasteryEnabled and M.Config.SelectedAlien or M.State.LockedAlien
					if hum and hum.Health > 0 and target and target ~= "Human" then
						M.State.LastMorphTime = os.clock()
						local rem = Core.GetRemote("Character", "Morph", "AlienMorph")
						if rem then
							task.spawn(Core.SafeInvokeTimeout, rem, 3, target, 0.3)
						end
					end
				end
			end))
		end

		local sessRem = Core.GetRemote("UI", "Mission_Session")
		if sessRem and sessRem:IsA("RemoteEvent") then
			table.insert(M.State.Connections, sessRem.OnClientEvent:Connect(function(action, payload)
				if action == "Escolher" and M.Config.AutoRaidEnabled then
					local key = (type(payload) == "table" and payload.Key) or M.ResolveMissionKey(M.Config.SelectedMission)
					sendMissionChoice(key)
				end
			end))
		end

		local endRem = Core.GetRemote("UIManager", "EndMission")
		if endRem and endRem:IsA("RemoteEvent") then
			table.insert(M.State.Connections, endRem.OnClientEvent:Connect(function(action)
				if (action == "Show" or action == "Update") and M.Config.AutoRaidEnabled and M.Config.AutoRetry then
					task.delay(0.35, function()
						if M.State.Running and M.Config.AutoRaidEnabled and M.Config.AutoRetry then
							M.VoteReplay()
						end
					end)
				end
			end))
		end

		table.insert(M.State.Connections, Core.GetLocalPlayer().Idled:Connect(function()
			if VirtualUser then
				pcall(function()
					VirtualUser:CaptureController()
					VirtualUser:ClickButton2(Vector2.new())
				end)
			end
		end))

		M.State.LoopThread = task.spawn(mainLoop)
		return M
	end

	function M.Stop()
		M.State.Running = false
		if M.State.LoopThread then
			pcall(task.cancel, M.State.LoopThread)
			M.State.LoopThread = nil
		end
		for _, c in ipairs(M.State.Connections) do
			pcall(c.Disconnect, c)
		end
		table.clear(M.State.Connections)
		for _, c in ipairs(M.State.CharConnections) do
			pcall(c.Disconnect, c)
		end
		table.clear(M.State.CharConnections)
		disconnectBatteryGuard()
		M.State.LockedAlien = nil
		Core.ClearMasteryPad()
		Core.SetNoClip("Farm", false)
		Core.SetAntiFall(false)
		Core.StopMove()
		Combat.SetExternalPositioning(false)
		M.State.StatusText = "Stopped"
	end

	function M.GetStatus()
		local alien = M.GetActualAlien()
		local mastTarget = M.Config.SelectedAlien or "heatblast"
		local lv = M.GetAlienMastery(mastTarget)
		return {
			StatusText = M.State.StatusText,
			TargetName = M.State.CurrentTarget,
			EquippedAlien = alien,
			SelectedAlien = mastTarget,
			MasteryLevel = lv,
		}
	end

	return M
end)()

--------------------------------------------------------------------------------
-- Module 3: 4-Tab WindUI & OmniX_Settings Persistence
--------------------------------------------------------------------------------
local function bootOmniXHub()
	local globalEnv = (type(getgenv) == "function" and getgenv()) or (type(shared) == "table" and shared) or _G
	if type(globalEnv) == "table" and type(globalEnv.__OMNIX_HUB_CLEANUP) == "function" then
		pcall(globalEnv.__OMNIX_HUB_CLEANUP)
		globalEnv.__OMNIX_HUB_CLEANUP = nil
		task.wait(0.45)
	end

	SettingsStore.Load()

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
			local ok, lib = pcall(preloaded)
			if ok and type(lib) == "table" and type(lib.CreateWindow) == "function" then
				return lib, false
			end
		elseif type(preloaded) == "table" then
			return preloaded, true
		end

		local urls = {
			"https://github.com/Footagesus/WindUI/releases/download/1.6.66/main.lua",
			"https://github.com/Footagesus/WindUI/releases/latest/download/main.lua",
			"https://raw.githubusercontent.com/Footagesus/WindUI/main/dist/main.lua",
		}
		local loaderFn = (type(loadstring) == "function" and loadstring) or load
		if type(loaderFn) ~= "function" then
			error("[OmniX Hub] Neither preloaded WindUI nor loadstring() is available.")
		end
		for _, url in ipairs(urls) do
			local ok, src = Core.HttpGet(url)
			if ok and src then
				local chunk, err = loaderFn(src)
				if chunk then
					if type(getfenv) == "function" then
						local okE, ce = pcall(getfenv, chunk)
						if okE and type(ce) == "table" then
							SettingsStore.BeginWindUIGuard(ce)
						end
					end
					local execOk, lib = pcall(chunk)
					if execOk and type(lib) == "table" and type(lib.CreateWindow) == "function" then
						return lib, false
					end
				else
					warn("[OmniX Hub] WindUI compile error (" .. url .. "): " .. tostring(err))
				end
			end
		end
		error("[OmniX Hub] Failed to load WindUI.")
	end

	SettingsStore.BeginWindUIGuard()
	local okLoad, WindUI, isCachedWindUI = pcall(loadWindUI)
	if not okLoad or type(WindUI) ~= "table" then
		SettingsStore.EndWindUIGuard()
		error("[OmniX Hub] WindUI failed: " .. tostring(WindUI))
	end

	local function ensureWindUIContainers(lowerNotifications)
		local uiParent = Core.GetSafeUiParent()
		if not uiParent then return end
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
		local existingScale = WindUI.UIScaleObj
		local scaleOk = existingScale and existingScale:IsA("UIScale") and pcall(function()
			existingScale.Parent = sg
			existingScale.Parent = nil
		end)
		if not scaleOk then
			if existingScale then pcall(existingScale.Destroy, existingScale) end
			local ns = Instance.new("UIScale")
			ns.Scale = WindUI.Scale or 1
			WindUI.UIScaleObj = ns
		end
		local function mkGui(field, name, order)
			local cur = WindUI[field]
			if cur and cur.Parent then return false end
			local ng = Instance.new("ScreenGui")
			ng.Name = name
			ng.ResetOnSpawn = false
			ng.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
			ng.IgnoreGuiInset = true
			ng.ScreenInsets = Enum.ScreenInsets.None
			ng.DisplayOrder = order
			ng.Parent = uiParent
			WindUI[field] = ng
			return true
		end
		local notifRecreated = mkGui("NotificationGui", "WindUI/Notifications", 99999)
		mkGui("DropdownGui", "WindUI/Dropdowns", 99999)
		mkGui("TooltipGui", "WindUI/Tooltips", 99999)
		if notifRecreated and WindUI.NotificationModule and WindUI.Creator then
			pcall(function()
				local newHolder = WindUI.NotificationModule.Init(WindUI.NotificationGui)
				WindUI.Notify = function(cfg) return WindUI.NotificationModule.New(cfg) end
				WindUI.SetNotificationLower = function(v)
					newHolder.SetLower(v)
					WindUI.Creator.SetNotificationLower(v)
				end
				if lowerNotifications then WindUI.SetNotificationLower(true) end
			end)
		elseif lowerNotifications and type(WindUI.SetNotificationLower) == "function" then
			pcall(WindUI.SetNotificationLower, true)
		end
	end

	local function resetTabModule(tabMod, clearGuiRefs)
		if type(tabMod) ~= "table" then return end
		if type(tabMod.Tabs) == "table" then
			for _, t in pairs(tabMod.Tabs) do
				if type(t) == "table" then
					if t.UIElements and t.UIElements.Main then pcall(t.UIElements.Main.Destroy, t.UIElements.Main) end
					if t.UIElements and t.UIElements.ContainerFrame then pcall(t.UIElements.ContainerFrame.Destroy, t.UIElements.ContainerFrame) end
				end
			end
			table.clear(tabMod.Tabs)
		end
		if type(tabMod.Containers) == "table" then
			for _, c in pairs(tabMod.Containers) do
				if typeof(c) == "Instance" then pcall(c.Destroy, c) end
			end
			table.clear(tabMod.Containers)
		end
		tabMod.SelectedTab = nil
		tabMod.TabCount = 0
		if clearGuiRefs then tabMod.TabHolder = nil; tabMod.ContainerHolder = nil end
	end

	local function clearStaleWindUIState()
		local stale = WindUI.Window
		WindUI.Window = nil
		if type(stale) == "table" and type(stale.Destroy) == "function" and not stale.Destroyed then
			pcall(stale.Destroy, stale)
		end
		resetTabModule(WindUI.TabModule, true)
		WindUI.CurrentInput = nil
		for _, field in ipairs({ "ScreenGui", "NotificationGui", "DropdownGui", "TooltipGui" }) do
			local gui = WindUI[field]
			if typeof(gui) == "Instance" and gui.Parent then
				pcall(gui.Destroy, gui)
			end
		end
		local us = WindUI.UIScaleObj
		if typeof(us) == "Instance" then pcall(us.Destroy, us) end
		WindUI.UIScaleObj = nil
		WindUI.__OmniXLastDestroyClock = os.clock()
	end

	local isMobile, vp = Core.IsMobilePlatform()
	local winW = math.clamp(math.floor(vp.X * (isMobile and 0.84 or 0.52)), 360, 620)
	local winH = math.clamp(math.floor(vp.Y * (isMobile and 0.80 or 0.68)), 250, 420)
	local sideW = (isMobile or winW < 500) and 132 or 160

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

	Combat.Init()
	Combat.Start()
	AutoEngine.Start()

	if isCachedWindUI and type(WindUI.__OmniXLastDestroyClock) == "number" then
		local elapsed = os.clock() - WindUI.__OmniXLastDestroyClock
		if elapsed < 0.45 then task.wait(0.45 - elapsed) end
	end
	if WindUI.Window ~= nil then
		clearStaleWindUIState()
		task.wait(0.45)
	end
	ensureWindUIContainers(isMobile)

	local windowCfg = {
		Title = "OmniX Hub",
		Icon = "sparkles",
		Author = Core.DetectExecutorName() .. (isMobile and " (Mobile)" or " (PC)"),
		Folder = nil,
		Size = UDim2.fromOffset(winW, winH),
		MinSize = Vector2.new(360, 240),
		MaxSize = Vector2.new(720, 480),
		SideBarWidth = sideW,
		Theme = "OmniDark",
		Transparent = false,
		Acrylic = false,
		Resizable = true,
		AutoScale = true,
		HideSearchBar = true,
		ScrollBarEnabled = true,
		ToggleKey = Enum.KeyCode.RightShift,
		IgnoreAlerts = true,
		User = { Enabled = true, Anonymous = false },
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

	if type(getfenv) == "function" and type(WindUI.CreateWindow) == "function" then
		local okE, we = pcall(getfenv, WindUI.CreateWindow)
		if okE and type(we) == "table" then
			SettingsStore.BeginWindUIGuard(we)
		end
	end
	local okWin, Window = pcall(WindUI.CreateWindow, WindUI, windowCfg)
	if not okWin or type(Window) ~= "table" then
		clearStaleWindUIState()
		task.wait(0.45)
		ensureWindUIContainers(isMobile)
		okWin, Window = pcall(WindUI.CreateWindow, WindUI, windowCfg)
	end
	SettingsStore.EndWindUIGuard()

	if not okWin or type(Window) ~= "table" then
		warn("[OmniX Hub] CreateWindow failed: " .. tostring(Window))
		SettingsStore.IsApplying = false
		SettingsStore.EndWindUIGuard()
		pcall(Combat.Destroy)
		pcall(AutoEngine.Stop)
		Core.SetNoClip(nil, false)
		clearStaleWindUIState()
		if type(globalEnv) == "table" then globalEnv.__OMNIX_HUB_CLEANUP = nil end
		return
	end
	if isCachedWindUI then
		resetTabModule(Window.TabModule, false)
	end

	local alive = true
	local ActiveThreads = {}
	local function resolveSafeIcon(iconName)
		if type(iconName) ~= "string" or iconName == "" then
			return nil
		end
		local creator = type(WindUI.Creator) == "table" and WindUI.Creator or nil
		if creator and type(creator.Icon) == "function" then
			local ok, res = pcall(creator.Icon, iconName)
			if ok and res ~= nil then
				return iconName
			end
			return nil
		end
		return iconName
	end

	local function notify(title, content, icon, duration)
		if type(WindUI.Notify) == "function" then
			pcall(WindUI.Notify, { Title = title, Content = content, Icon = resolveSafeIcon(icon or "info"), Duration = duration or 2.5 })
		end
	end

	local function cleanShutdown()
		if not alive then return end
		alive = false
		SettingsStore.Save()
		for _, th in ipairs(ActiveThreads) do pcall(task.cancel, th) end
		table.clear(ActiveThreads)
		pcall(Combat.Destroy)
		pcall(AutoEngine.Stop)
		Core.ClearMasteryPad()
		Core.SetNoClip(nil, false)
		if type(Window) == "table" and type(Window.Destroy) == "function" and not Window.Destroyed then
			pcall(Window.Destroy, Window)
		end
		clearStaleWindUIState()
		if type(globalEnv) == "table" then globalEnv.__OMNIX_HUB_CLEANUP = nil end
	end

	if type(globalEnv) == "table" then globalEnv.__OMNIX_HUB_CLEANUP = cleanShutdown end
	if type(Window.OnDestroy) == "function" then pcall(Window.OnDestroy, Window, cleanShutdown) end

	local uiWarnings = {}
	local function safeCall(tag, fn, ...)
		local ok, res = pcall(fn, ...)
		if not ok then
			local msg = tostring(tag) .. ": " .. tostring(res)
			table.insert(uiWarnings, msg)
			warn("[OmniX Hub] " .. msg)
			return nil
		end
		return res
	end

	local function safeTab(title, icon)
		local validIcon = resolveSafeIcon(icon)
		local tab = safeCall("Tab:" .. tostring(title), function()
			local opts = { Title = title }
			if validIcon then opts.Icon = validIcon end
			return Window:Tab(opts)
		end)
		if not tab and validIcon ~= nil then
			tab = safeCall("TabNoIcon:" .. tostring(title), function()
				return Window:Tab({ Title = title })
			end)
		end
		return tab
	end

	local function safeSection(tab, title, icon)
		if not tab then return nil end
		local validIcon = resolveSafeIcon(icon)
		local sec = safeCall("Section:" .. tostring(title), function()
			local opts = { Title = title, Box = true, Opened = true }
			if validIcon then opts.Icon = validIcon end
			return tab:Section(opts)
		end)
		if not sec then
			sec = safeCall("SectionSimple:" .. tostring(title), function()
				return tab:Section({ Title = title, Opened = true })
			end)
		end
		return sec or tab
	end

	local function addSavedToggle(sec, key, cfg)
		local initVal = SettingsStore.Get(key, cfg.Default == true) == true
		if cfg.Apply then pcall(cfg.Apply, initVal) end
		local widget
		widget = safeCall("Toggle:" .. tostring(cfg.Title), function()
			return sec:Toggle({
				Title = cfg.Title,
				Value = initVal,
				Callback = function(v)
					local b = (v == true)
					if cfg.Apply then pcall(cfg.Apply, b) end
					SettingsStore.RecordChange(key, b, widget)
				end,
			})
		end)
		if widget then
			SettingsStore.RegisterBinding(key, {
				Widget = widget,
				Default = cfg.Default == true,
				ApplyEffect = cfg.Apply,
				ApplyToWidget = function(v) pcall(widget.Set, widget, v == true, false) end,
			})
		end
		return widget
	end

	local function addSavedDropdown(sec, key, cfg)
		local vals, seenVals = {}, {}
		if type(cfg.Values) == "table" then
			for _, rawItem in ipairs(cfg.Values) do
				local sItem = tostring(rawItem or "")
				if sItem ~= "" and not seenVals[sItem] then
					seenVals[sItem] = true
					table.insert(vals, sItem)
				end
			end
		end
		if #vals == 0 then
			vals[1] = tostring(cfg.Default or "None")
		end
		local fallback = (cfg.Default and table.find(vals, cfg.Default)) and cfg.Default or vals[1]
		local initVal = SettingsStore.Get(key, fallback)
		if type(initVal) ~= "string" or not table.find(vals, initVal) then
			initVal = fallback
		end
		if initVal ~= nil and cfg.Apply then pcall(cfg.Apply, initVal) end
		local widget
		widget = safeCall("Dropdown:" .. tostring(cfg.Title), function()
			return sec:Dropdown({
				Title = cfg.Title,
				Values = vals,
				Value = initVal,
				Callback = function(v)
					if cfg.Apply then pcall(cfg.Apply, v) end
					SettingsStore.RecordChange(key, v, widget)
				end,
			})
		end)
		if widget then
			SettingsStore.RegisterBinding(key, {
				Widget = widget,
				Default = cfg.Default or vals[1],
				ApplyEffect = cfg.Apply,
				ApplyToWidget = function(v)
					if v ~= nil and type(widget.Select) == "function" then
						pcall(widget.Select, widget, v)
					end
				end,
			})
		end
		return widget
	end

	local function safeButton(sec, title, icon, callback)
		if not sec then return nil end
		local validIcon = resolveSafeIcon(icon)
		return safeCall("Button:" .. tostring(title), function()
			local opts = { Title = title, Callback = callback }
			if validIcon then opts.Icon = validIcon end
			return sec:Button(opts)
		end)
	end

	local StatusParagraph = nil
	local countStats = { Quests = 0, Raids = 0, Aliens = 0 }

	-- Tab 1: Farm & Boss
	local function buildFarmBossTab()
		local tab = safeTab("Farm & Boss", "swords")
		if not tab then return nil end
		StatusParagraph = safeCall("Paragraph:Status", function()
			return tab:Paragraph({ Title = "Status", Desc = "Mode: Idle | Target: None\nAlien: Human (Lv 0)" })
		end)

		local faSec = safeSection(tab, "Fast Attack", "zap")
		addSavedToggle(faSec, "FastAttackEnabled", {
			Title = "Fast Attack",
			Default = false,
			Apply = function(v) Combat.Config({ FastAttack = { Enabled = v } }) end,
		})
		addSavedDropdown(faSec, "FastAttackMode", {
			Title = "Attack Mode",
			Values = { "Auto", "All", "Punch", "Sword", "Gun" },
			Default = "Auto",
			Apply = function(v) Combat.Config({ FastAttack = { Mode = v } }) end,
		})
		addSavedToggle(faSec, "HitboxExpandEnabled", {
			Title = "Hitbox Expander",
			Default = true,
			Apply = function(v) Combat.Config({ FastAttack = { HitboxExpand = v } }) end,
		})
		addSavedToggle(faSec, "LongRangeHitEnabled", {
			Title = "Long-Range Hit",
			Default = true,
			Apply = function(v) Combat.Config({ FastAttack = { LongRange = v } }) end,
		})
		addSavedToggle(faSec, "AutoSkillEnabled", {
			Title = "Auto Skills (Z X C V F)",
			Default = false,
			Apply = function(v) Combat.Config({ AutoSkill = { Enabled = v } }) end,
		})
		addSavedToggle(faSec, "ClientNoCooldowns", {
			Title = "No Cooldowns (Client)",
			Default = false,
			Apply = function(v) Combat.Config({ FastAttack = { ClientNoCooldowns = v } }) end,
		})

		local farmSec = safeSection(tab, "Farm Mobs & Boss", "crosshair")
		addSavedToggle(farmSec, "FarmEnabled", {
			Title = "Auto Farm",
			Default = false,
			Apply = function(v) AutoEngine.Config.FarmEnabled = v end,
		})
		addSavedDropdown(farmSec, "FarmFilter", {
			Title = "Target Filter",
			Values = { "All", "Mobs", "Boss" },
			Default = "All",
			Apply = function(v) AutoEngine.Config.FarmFilter = v end,
		})
		addSavedDropdown(farmSec, "PositionMode", {
			Title = "Position",
			Values = { "Behind", "Above" },
			Default = "Behind",
			Apply = function(v) AutoEngine.Config.PositionMode = v end,
		})

		local bossSec = safeSection(tab, "Auto Boss", "crown")
		addSavedToggle(bossSec, "AutoBossEnabled", {
			Title = "Auto Boss",
			Default = false,
			Apply = function(v) AutoEngine.Config.AutoBossEnabled = v end,
		})
		addSavedDropdown(bossSec, "SelectedBoss", {
			Title = "Select Boss",
			Values = AutoEngine.GetBossLabels(),
			Default = "All",
			Apply = function(v) AutoEngine.Config.SelectedBoss = AutoEngine.ResolveBossKey(v) end,
		})

		return tab
	end

	local function safeGetQuestLabels()
		local ok, res = pcall(AutoEngine.GetQuestLabels)
		if ok and type(res) == "table" and #res > 0 then
			return res
		end
		return { "Auto (Available)" }
	end

	local function safeGetAllAliens()
		local ok, res = pcall(AutoEngine.GetAllKnownAliens)
		if ok and type(res) == "table" and #res > 0 then
			return res
		end
		return { "heatblast" }
	end

	local questDrop = nil
	local alienDrop = nil

	-- Tab 2: Auto Quest (TP & Accept Only)
	local function buildAutoQuestTab()
		local tab = safeTab("Auto Quest", "scroll")
		if not tab then return nil end
		local qSec = safeSection(tab, "Auto Quest (TP & Accept)", "scroll")

		local questLabels = safeGetQuestLabels()
		countStats.Quests = #questLabels
		addSavedToggle(qSec, "AutoQuestEnabled", {
			Title = "Auto Quest",
			Default = false,
			Apply = function(v) AutoEngine.Config.AutoQuestEnabled = v end,
		})
		questDrop = addSavedDropdown(qSec, "SelectedQuest", {
			Title = "Select Quest",
			Values = questLabels,
			Default = questLabels[1] or "Auto (Available)",
			Apply = function(v) AutoEngine.Config.SelectedQuest = v end,
		})
		safeButton(qSec, "Accept Quest Now", "play", function()
			task.spawn(function()
				AutoEngine.AcceptQuestNow(AutoEngine.ResolveQuestId(AutoEngine.Config.SelectedQuest))
			end)
			notify("Auto Quest", "TP & Accept: " .. tostring(AutoEngine.Config.SelectedQuest), "scroll", 2)
		end)
		safeButton(qSec, "Refresh Quests", "refresh-cw", function()
			local refreshed = safeGetQuestLabels()
			countStats.Quests = #refreshed
			if questDrop and type(questDrop.Refresh) == "function" then
				pcall(questDrop.Refresh, questDrop, refreshed)
			end
			notify("Quests Refreshed", "Found " .. tostring(math.max(0, #refreshed - 1)) .. " quests.", "scroll", 2)
		end)

		return tab
	end

	-- Tab 3: Auto Raid
	local function buildAutoRaidTab(fallbackTab)
		local tab = safeTab("Auto Raid", "shield") or fallbackTab
		if not tab then return nil end
		local raidSec = safeSection(tab, "Auto Raid (Auto Retry)", "shield")

		local missionLabels = safeCall("GetMissionLabels", AutoEngine.GetMissionLabels) or { "Drones_1 (Lv 0)" }
		countStats.Raids = #missionLabels
		addSavedToggle(raidSec, "AutoRaidEnabled", {
			Title = "Auto Raid",
			Default = false,
			Apply = function(v) AutoEngine.Config.AutoRaidEnabled = v end,
		})
		addSavedToggle(raidSec, "AutoRetry", {
			Title = "Auto Retry (Replay)",
			Default = true,
			Apply = function(v) AutoEngine.Config.AutoRetry = v end,
		})
		addSavedDropdown(raidSec, "SelectedMission", {
			Title = "Select Raid",
			Values = missionLabels,
			Default = missionLabels[1] or "Drones_1 (Lv 0)",
			Apply = function(v) AutoEngine.Config.SelectedMission = AutoEngine.ResolveMissionKey(v) end,
		})
		addSavedDropdown(raidSec, "SessionMode", {
			Title = "Session Mode",
			Values = { "Local", "Public" },
			Default = "Local",
			Apply = function(v) AutoEngine.Config.SessionMode = v end,
		})
		safeButton(raidSec, "Join Raid Now", "play", function()
			task.spawn(function()
				AutoEngine.JoinSelectedRaidNow()
			end)
			notify("Auto Raid", "Queued: " .. tostring(AutoEngine.Config.SelectedMission), "shield", 2)
		end)

		return tab
	end

	-- Tab 4: Auto Mastery, Infinite Morph & Config
	local function buildAutoMasteryTab(fallbackTab)
		local tab = safeTab("Auto Mastery", "watch") or fallbackTab
		if not tab then return nil end
		local mastSec = safeSection(tab, "Auto Mastery & Morph", "watch")

		local knownAliens = safeGetAllAliens()
		countStats.Aliens = #knownAliens
		addSavedToggle(mastSec, "AutoMasteryEnabled", {
			Title = "Auto Mastery (Safe Spot)",
			Default = false,
			Apply = function(v) AutoEngine.Config.AutoMasteryEnabled = v end,
		})
		addSavedToggle(mastSec, "InfiniteMorphEnabled", {
			Title = "Infinite Morph (No Timer)",
			Default = false,
			Apply = function(v) AutoEngine.Config.InfiniteMorphEnabled = v end,
		})
		alienDrop = addSavedDropdown(mastSec, "SelectedAlien", {
			Title = "Select Alien",
			Values = knownAliens,
			Default = knownAliens[1] or "heatblast",
			Apply = function(v)
				if type(v) == "string" and v ~= "" then
					AutoEngine.Config.SelectedAlien = v
				end
			end,
		})
		addSavedToggle(mastSec, "AutoCycleAliens", {
			Title = "Auto Cycle (< Lv 100)",
			Default = false,
			Apply = function(v) AutoEngine.Config.AutoCycleAliens = v end,
		})
		addSavedToggle(mastSec, "AutoMorphKeep", {
			Title = "Auto Morph",
			Default = true,
			Apply = function(v) AutoEngine.Config.AutoMorphKeep = v end,
		})
		safeButton(mastSec, "Refresh Aliens", "refresh-cw", function()
			local refreshed = safeGetAllAliens()
			countStats.Aliens = #refreshed
			if alienDrop and type(alienDrop.Refresh) == "function" then
				pcall(alienDrop.Refresh, alienDrop, refreshed)
			end
			notify("Aliens Refreshed", "Found " .. tostring(#refreshed) .. " aliens.", "watch", 2)
		end)

		local cfgSec = safeSection(tab, "Config", "save")
		safeButton(cfgSec, "Save Config", "save", function()
			SettingsStore.Save()
			notify("Config Saved", SettingsStore.FilePath, "check", 2)
		end)
		safeButton(cfgSec, "Reset Config", "rotate-ccw", function()
			SettingsStore.ResetDefaults()
			notify("Config Reset", "All toggles reset & saved.", "rotate-ccw", 2)
		end)
		safeButton(cfgSec, "Unload Hub", "power", cleanShutdown)

		return tab
	end

	SettingsStore.IsApplying = true
	local builtNames = {}
	local firstTab = safeCall("Tab:Farm & Boss", buildFarmBossTab)
	if firstTab then table.insert(builtNames, "Farm") end
	local questTab = safeCall("Tab:Auto Quest", buildAutoQuestTab)
	if questTab then table.insert(builtNames, "Quest") end
	local raidTab = safeCall("Tab:Auto Raid", buildAutoRaidTab, firstTab)
	if raidTab and raidTab ~= firstTab then table.insert(builtNames, "Raid") end
	local mastTab = safeCall("Tab:Auto Mastery", buildAutoMasteryTab, firstTab)
	if mastTab and mastTab ~= firstTab then table.insert(builtNames, "Mastery") end
	SettingsStore.IsApplying = false

	if firstTab and type(firstTab.Select) == "function" then
		pcall(firstTab.Select, firstTab)
	elseif type(Window.SelectTab) == "function" then
		pcall(Window.SelectTab, Window, 1)
	end

	table.insert(ActiveThreads, task.spawn(function()
		task.wait(3.0)
		if not alive then return end
		if questDrop and type(questDrop.Refresh) == "function" then
			local ql = safeGetQuestLabels()
			countStats.Quests = #ql
			if #ql > 1 then
				pcall(questDrop.Refresh, questDrop, ql)
			end
		end
		if alienDrop and type(alienDrop.Refresh) == "function" then
			local al = safeGetAllAliens()
			countStats.Aliens = #al
			if #al > 1 then
				pcall(alienDrop.Refresh, alienDrop, al)
			end
		end
	end))

	SettingsStore.Save()

	table.insert(ActiveThreads, task.spawn(function()
		while alive do
			pcall(function()
				if StatusParagraph then
					local ae = AutoEngine.GetStatus()
					local desc = string.format(
						"Mode: %s | Target: %s\nAlien: %s (%s Lv %d)\nTabs: %d/4 [%s] | Q:%d R:%d A:%d",
						tostring(ae.StatusText),
						tostring(ae.TargetName),
						tostring(ae.EquippedAlien),
						tostring(ae.SelectedAlien),
						tonumber(ae.MasteryLevel) or 0,
						#builtNames,
						table.concat(builtNames, ","),
						countStats.Quests,
						countStats.Raids,
						countStats.Aliens
					)
					if #uiWarnings > 0 then
						desc = desc .. "\nUI Warn: " .. tostring(uiWarnings[1])
					end
					StatusParagraph:SetDesc(desc)
				end
			end)
			task.wait(0.75)
		end
	end))

	notify("OmniX Hub v3.1", "Loaded (4 tabs, OmniX_Settings).", "sparkles", 3)
end

local okBoot, bootErr = pcall(bootOmniXHub)
if not okBoot then
	warn("[OmniX Hub] Boot Error: " .. tostring(bootErr))
	SettingsStore.IsApplying = false
	SettingsStore.EndWindUIGuard()
	local gEnv = (type(getgenv) == "function" and getgenv()) or (type(shared) == "table" and shared) or _G
	if type(gEnv) == "table" and type(gEnv.__OMNIX_HUB_CLEANUP) == "function" then
		pcall(gEnv.__OMNIX_HUB_CLEANUP)
		gEnv.__OMNIX_HUB_CLEANUP = nil
	end
	pcall(Combat.Destroy)
	pcall(AutoEngine.Stop)
	Core.ClearMasteryPad()
	Core.SetNoClip(nil, false)
	local okUi, uiParent = pcall(Core.GetSafeUiParent)
	if okUi and typeof(uiParent) == "Instance" then
		for _, gName in ipairs({ "WindUI", "WindUI/Notifications", "WindUI/Dropdowns", "WindUI/Tooltips" }) do
			local orphan = uiParent:FindFirstChild(gName)
			if orphan and orphan:IsA("ScreenGui") then
				pcall(orphan.Destroy, orphan)
			end
		end
	end
end

-- OmniX Hub v2.0 | OmniX - Copy.rbxl | DeltaX Mobile / PC Executors / Studio Playtest

--------------------------------------------------------------------------------
-- Module 0: Core (Shared Services, Remote Helpers, Movement, Zones & Target Utils)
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
	M.TweenService = safeCloneref(game:GetService("TweenService"))
	M.HttpService = safeCloneref(game:GetService("HttpService"))
	M.UserInputService = safeCloneref(game:GetService("UserInputService"))
	M.TeleportService = safeCloneref(game:GetService("TeleportService"))
	M.GuiService = safeCloneref(game:GetService("GuiService"))
	M.Workspace = safeCloneref(workspace)

	M.VirtualUser = nil
	pcall(function()
		M.VirtualUser = safeCloneref(game:GetService("VirtualUser"))
	end)

	M.Logs = {}
	M.MaxLogs = 120
	M.OnLog = nil

	local modCache = {}
	local noclipConn = nil
	local noclipSources = {}
	local antiFallPart = nil

	function M.Log(tag, msg)
		local line = string.format("[%s] %s", tostring(tag), tostring(msg))
		table.insert(M.Logs, 1, line)
		if #M.Logs > M.MaxLogs then
			table.remove(M.Logs)
		end
		if type(M.OnLog) == "function" then
			pcall(M.OnLog, tag, msg, line)
		end
		return line
	end

	function M.GetLogs()
		return M.Logs
	end

	function M.ClearLogs()
		table.clear(M.Logs)
	end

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

	function M.SafeRequire(inst)
		if typeof(inst) ~= "Instance" or not inst:IsA("ModuleScript") then
			return nil
		end
		if modCache[inst] ~= nil then
			return modCache[inst] or nil
		end
		local ok, mod = pcall(require, inst)
		if ok and mod ~= nil then
			modCache[inst] = mod
			return mod
		end
		modCache[inst] = false
		return nil
	end

	function M.SafeRequireByPath(cacheKey, ...)
		if modCache[cacheKey] ~= nil then
			return modCache[cacheKey] or nil
		end
		local inst = M.ResolvePath(M.ReplicatedStorage, ...)
		if inst and inst:IsA("ModuleScript") then
			local ok, res = pcall(require, inst)
			if ok and res ~= nil then
				modCache[cacheKey] = res
				return res
			end
		end
		modCache[cacheKey] = false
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

	function M.ResolveEnemyModel(inst)
		if typeof(inst) ~= "Instance" then
			return nil
		end
		if inst:IsA("Model") then
			if inst:FindFirstChildOfClass("Humanoid") then
				return inst
			end
			for _, child in ipairs(inst:GetChildren()) do
				if child:IsA("Model") and child:FindFirstChildOfClass("Humanoid") then
					return child
				end
			end
		elseif inst:IsA("Folder") then
			for _, child in ipairs(inst:GetChildren()) do
				if child:IsA("Model") and child:FindFirstChildOfClass("Humanoid") then
					return child
				end
			end
		end
		return nil
	end

	function M.IsDummyOrBoss(model)
		local lower = string.lower(model.Name)
		local parentName = model.Parent and string.lower(model.Parent.Name) or ""
		local inRaid = M.Workspace:GetAttribute("Raid_Place") == true
		local isDummy = string.find(lower, "dummy", 1, true) ~= nil
			or string.find(parentName, "dummy", 1, true) ~= nil
			or (not inRaid and (string.find(lower, "wall", 1, true) ~= nil or string.find(parentName, "wall", 1, true) ~= nil))
		local isBoss = model:GetAttribute("IsBoss") == true
			or model:GetAttribute("Boss") == true
			or (model.Parent ~= nil and model.Parent:GetAttribute("Boss") == true)
			or string.find(lower, "addwaitya", 1, true) ~= nil
			or string.find(lower, "boss", 1, true) ~= nil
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
					if typeof(cf) == "CFrame" and typeof(sz) == "Vector3" then
						if M.IsPointInBox(pos, cf, sz) then
							return true
						end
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

	function M.IsSameTeamOrParty(lp, targetPlayer, targetModel)
		if lp == targetPlayer then
			return true
		end
		local safeUsers = M.SafeRequireByPath("_SafeUsers", "Modules", "AuroraV4.5", "SafeUsers")
		if type(safeUsers) == "table" then
			if type(safeUsers.FindUserInList) == "function" then
				local okS, isSafe = pcall(safeUsers.FindUserInList, targetPlayer, lp)
				if okS and isSafe == true then
					return true
				end
			elseif safeUsers[targetPlayer.Name] or safeUsers[targetPlayer.UserId] then
				return true
			end
		end
		local aurora = M.SafeRequireByPath("_Aurora", "Modules", "AuroraV4.5")
			or M.SafeRequireByPath("_Aurora4", "Modules", "AuroraV4")
		if type(aurora) == "table" and type(aurora.SemAliados) == "function" and lp.Character and targetModel then
			local ok, list = pcall(aurora.SemAliados, lp.Character, { targetModel })
			if ok and type(list) == "table" then
				local hostile = false
				for _, m in ipairs(list) do
					if m == targetModel then
						hostile = true
						break
					end
				end
				if not hostile then
					return true
				end
			end
		end
		if lp.Team ~= nil and targetPlayer.Team ~= nil and lp.Team == targetPlayer.Team then
			if not lp.Neutral and not targetPlayer.Neutral then
				return true
			end
		end
		local lpParty = lp:GetAttribute("PartyId") or lp:GetAttribute("Party")
		local tpParty = targetPlayer:GetAttribute("PartyId") or targetPlayer:GetAttribute("Party")
		return lpParty ~= nil and lpParty == tpParty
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
		if not antiFallPart or not antiFallPart.Parent then
			local p = Instance.new("Part")
			p.Name = "__OmniXAntiFall"
			p.Size = Vector3.new(20, 2, 20)
			p.Anchored = true
			p.CanCollide = true
			p.Transparency = 1
			p.Parent = M.Workspace
			antiFallPart = p
		end
		antiFallPart.CFrame = CFrame.new(hrp.Position.X, hrp.Position.Y - 4.5, hrp.Position.Z)
	end

	function M.StopMove()
		local _, hum, hrp = M.GetCharacterParts(nil, true)
		if hrp then
			hrp.AssemblyLinearVelocity = Vector3.zero
			hrp.AssemblyAngularVelocity = Vector3.zero
			local bv = hrp:FindFirstChild("__OmniXMoveBV")
			if bv then
				bv:Destroy()
			end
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

	function M.MoveToCFrame(destCF, method, tweenSpeed)
		if typeof(destCF) ~= "CFrame" then
			return false
		end
		local _, _, hrp = M.GetCharacterParts(nil, true)
		if not hrp then
			return false
		end
		local dist = (hrp.Position - destCF.Position).Magnitude
		if dist <= 6 then
			hrp.AssemblyLinearVelocity = Vector3.zero
			return true
		end
		if method == "Tween" then
			local speed = tweenSpeed or 180
			local dur = math.clamp(dist / speed, 0.05, 8)
			local info = TweenInfo.new(dur, Enum.EasingStyle.Linear)
			local tw = M.TweenService:Create(hrp, info, { CFrame = destCF })
			tw:Play()
			tw.Completed:Wait()
			return true
		end
		return M.TeleportTo(destCF)
	end

	function M.TriggerPrompt(prompt, fireRadius)
		if not prompt or not prompt:IsA("ProximityPrompt") or not prompt.Enabled then
			return false
		end
		local _, _, hrp = M.GetCharacterParts(nil, true)
		local pPos = prompt.Parent:IsA("Attachment") and prompt.Parent.WorldPosition
			or (prompt.Parent:IsA("BasePart") and prompt.Parent.Position or nil)
		if hrp and pPos and (hrp.Position - pPos).Magnitude > (fireRadius or prompt.MaxActivationDistance + 8) then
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
-- Module 0.5: SettingsStore (STRICTLY ONE Folder: "OmniX_Settings")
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

	-- Blocks WindUI from creating "WindUI/", Title/, Folder/, or assets/ folders
	function S.BeginWindUIGuard(extraEnv)
		local envs = guardActive and {} or collectEnvTables()
		if type(extraEnv) == "table" then
			table.insert(envs, extraEnv)
		end
		-- Pass 1: snapshot rawget originals before mutating any environment table
		local pending = {}
		for _, envTbl in ipairs(envs) do
			if not savedEnvHandlers[envTbl] then
				local raw = rawget(envTbl, "makefolder")
				if type(raw) == "function" then
					pending[envTbl] = raw
				end
			end
		end
		-- Pass 2: install isolated per-table wrappers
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
						if S.Data.__AutoSave ~= nil then
							S.AutoSave = (S.Data.__AutoSave == true)
						end
						S.LastSaveStatus = "Loaded from " .. S.FilePath
						return true
					end
				end
			end
			S.LastSaveStatus = "New profile (" .. S.FilePath .. ")"
			return false
		elseif type(shared) == "table" and type(shared.__OMNIX_SETTINGS) == "table" then
			S.Data = copyValue(shared.__OMNIX_SETTINGS)
			if S.Data.__AutoSave ~= nil then
				S.AutoSave = (S.Data.__AutoSave == true)
			end
			S.LastSaveStatus = "Loaded from Studio memory"
			return true
		end
		S.LastSaveStatus = "Studio memory fallback"
		return false
	end

	function S.Save()
		S.HasFileSystem = hasFS()
		if S.Data.__AutoSave ~= nil then
			S.AutoSave = S.Data.__AutoSave == true
		end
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
			S.LastSaveStatus = "Saved to Studio memory"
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

	function S.SetBoundValue(key, value)
		local cloned = copyValue(value)
		S.Data[key] = cloned
		if S.Bindings[key] then
			S.IsApplying = true
			for _, entry in ipairs(S.Bindings[key]) do
				if entry.ApplyToWidget then pcall(entry.ApplyToWidget, copyValue(cloned)) end
				if entry.ApplyEffect then pcall(entry.ApplyEffect, copyValue(cloned)) end
			end
			S.IsApplying = false
		end
		S.ScheduleSave()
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

	return S
end)()

--------------------------------------------------------------------------------
-- Module 1: Combat (0s Physics Kill + Max-DPS Simultaneous Burst + Fixed Gun CFrame)
--------------------------------------------------------------------------------
local Combat = (function()
	local M = {}

	local Players = Core.Players
	local ReplicatedStorage = Core.ReplicatedStorage
	local RunService = Core.RunService
	local Workspace = Core.Workspace

	local SLOT_ORDER = { "Z", "X", "C", "V", "F" }
	local SLOT_TO_ATTACK_INDEX = { Z = "Attack1", X = "Attack2", C = "Attack3", V = "Attack4", F = "Attack5" }

	local DEFAULT_CONFIG = {
		InFlightLimit = 64,
		ChannelSafeFallbackTimeout = 2.0,
		FastAttack = {
			Enabled = false,
			Mode = "Auto", -- "Auto", "All", "Punch", "Sword", "Gun"
			Interval = 0.02,
			MaxComboStep = 4,
			AutoEquipWeapon = true,
			BypassClientDebounce = true,
			ClientNoCooldowns = false,
			ClearCooldownService = false,
			FireBindables = false,
		},
		KillAura = {
			Enabled = false,
			ZeroSecPhysicsKill = true,
			Range = 60,
			Interval = 0, -- Every Heartbeat
			TriggerFastAttack = true,
			TriggerAutoSkill = false,
			AutoSnap = false,
			SnapMode = "Above", -- "Above", "Behind", "Teleport", "None"
			HoverOffsetAbove = Vector3.new(0, 6, 0),
			HoverOffsetBehind = Vector3.new(0, 0, 5),
			FaceTarget = true,
			AutoLockTarget = true,
			UseMagnetSync = true,
			AutoHeadshotCFrame = true,
			NoClipDuringAura = false,
			Priority = "Closest", -- "Closest", "LowestHealth", "BossFirst"
			TargetPlayers = false,
			TargetEnemies = true,
			TargetBosses = true,
			TargetDummy = false,
			RespectSafeZones = true,
			RespectTeamsAndParty = true,
			RespectCanDamaged = true,
			UseGameMagnetFilter = true,
			MaxTargets = 6,
		},
		MultiHit = {
			Enabled = true,
			HitsPerAttack = 5,
			AoEMaxTargets = 6,
			SweepInterval = 0,
			BurstAllTargetsSimultaneously = true,
			PassTargetOnBasic = true,
			UseAimTargetPos = true,
		},
		AutoSkill = {
			Enabled = false,
			Slots = { Z = true, X = true, C = true, V = true, F = true },
			UseAlienSkills = true,
			UseSwordSpecial = true,
			UseGrimoireSkills = true,
			Interval = 0.08,
			SkillsPerPulse = 2,
			Range = 75,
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
		LastAuraTime = 0,
		LastSkillTime = 0,
		LastSimRadiusTime = 0,
		LastPhysicsKillCount = 0,
		InFlight = 0,
		LastFlightChange = 0,
		TotalDispatched = 0,
		TotalSkillCasts = 0,
		TotalPhysicsKills = 0,
		CachedTargets = {},
		PrimaryTarget = nil,
		SkillCooldowns = {},
		Connections = {},
		ActiveThreads = {},
	}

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
			local ok, err = pcall(fn)
			state.ActiveThreads[th] = nil
			if not ok then
				Core.Log("Combat", tostring(err))
			end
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

		if char then
			for _, attr in ipairs({ "CanAttack", "CanUseHability" }) do
				if char:GetAttribute(attr) ~= nil then
					pcall(char.SetAttribute, char, attr, true)
				end
			end
			for _, attr in ipairs({ "Attacking", "Stun", "Stuned", "UsingHability" }) do
				if char:GetAttribute(attr) ~= nil then
					pcall(char.SetAttribute, char, attr, false)
				end
			end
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

		if state.Config and state.Config.FastAttack and state.Config.FastAttack.ClearCooldownService then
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

	function M.IsValidTarget(candidate, maxRange, originPos, opts)
		local model = Core.ResolveEnemyModel(candidate)
		if not model or not model.Parent then
			return false, nil
		end
		local lp = Core.GetLocalPlayer()
		if lp and lp.Character == model then
			return false, nil
		end
		local hum = model:FindFirstChildOfClass("Humanoid")
		local root = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
		if not hum or hum.Health <= 0 or not root or not root:IsA("BasePart") then
			return false, nil
		end

		local cfg = opts or state.Config.KillAura or DEFAULT_CONFIG.KillAura
		local targetPlr = Players:GetPlayerFromCharacter(model)
		local isPlr = targetPlr ~= nil
		local isDummy, isBoss = Core.IsDummyOrBoss(model)

		if isPlr then
			if not cfg.TargetPlayers then
				return false, nil
			end
			if cfg.RespectTeamsAndParty and lp and targetPlr and Core.IsSameTeamOrParty(lp, targetPlr, model) then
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
			local magnet = Core.SafeRequireByPath("_M1Magnet", "Modules", "M1_Magnet")
			if type(magnet) == "table" and type(magnet.AlvoValido) == "function" then
				local magArg = targetPlr or ((model.Parent and model.Parent:IsA("Folder") and model.Parent.Parent and model.Parent.Parent.Name == "Enemys") and model.Parent or nil)
				if magArg and magArg:GetAttribute("CanDamaged") ~= nil then
					local okV, valid = pcall(magnet.AlvoValido, magArg, lp)
					if okV and valid == nil then
						return false, nil
					end
				end
			end
		end

		if cfg.RespectCanDamaged then
			local cd = model:GetAttribute("CanDamaged")
			if cd == nil and model.Parent then
				cd = model.Parent:GetAttribute("CanDamaged")
			end
			if cd == false then
				return false, nil
			end
			if isPlr and cd ~= nil and cd ~= true then
				return false, nil
			end
		end

		if cfg.RespectSafeZones and Core.IsInSafeZone(model) then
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
			Head = model:FindFirstChild("Head"),
			Distance = dist,
			IsPlayer = isPlr,
			IsBoss = isBoss,
			IsDummy = isDummy,
			Player = targetPlr,
		}
	end

	function M.GetValidTargets(maxRange, opts)
		local cfg = opts or state.Config.KillAura or DEFAULT_CONFIG.KillAura
		local _, myHum, myRoot = Core.GetCharacterParts()
		if not myRoot or not myHum or myHum.Health <= 0 then
			return {}
		end

		local range = maxRange or cfg.Range or 60
		local origin = myRoot.Position
		local seen, results = {}, {}

		if cfg.TargetEnemies then
			local enemysFolder = Workspace:FindFirstChild("Enemys")
			if enemysFolder then
				for _, entry in ipairs(enemysFolder:GetChildren()) do
					local ok, rec = M.IsValidTarget(entry, range, origin, cfg)
					if ok and rec and not seen[rec.Model] then
						seen[rec.Model] = true
						table.insert(results, rec)
					end
				end
			end
		end

		if cfg.TargetPlayers then
			for _, plr in ipairs(Players:GetPlayers()) do
				if plr.Character then
					local ok, rec = M.IsValidTarget(plr.Character, range, origin, cfg)
					if ok and rec and not seen[rec.Model] then
						seen[rec.Model] = true
						table.insert(results, rec)
					end
				end
			end
		end

		local priority = cfg.Priority or "Closest"
		table.sort(results, function(a, b)
			if priority == "LowestHealth" and a.Humanoid.Health ~= b.Humanoid.Health then
				return a.Humanoid.Health < b.Humanoid.Health
			elseif priority == "BossFirst" and a.IsBoss ~= b.IsBoss then
				return a.IsBoss
			end
			return a.Distance < b.Distance
		end)

		local maxT = cfg.MaxTargets or #results
		if #results > maxT then
			local trimmed = {}
			for i = 1, maxT do
				trimmed[i] = results[i]
			end
			return trimmed
		end
		return results
	end

	local function expandSimulationRadius()
		local lp = Core.GetLocalPlayer()
		if not lp then
			return
		end
		if type(sethiddenproperty) == "function" then
			pcall(sethiddenproperty, lp, "SimulationRadius", 1000)
			pcall(sethiddenproperty, lp, "MaximumSimulationRadius", 1000)
		end
		pcall(function()
			lp.SimulationRadius = 1000
		end)
	end

	-- Layer 1: 0s Network-Ownership Physics Kill on client-owned / unanchored NPCs
	local function runZeroSecPhysicsKill(targets)
		local ka = state.Config.KillAura
		if not (ka.Enabled and ka.ZeroSecPhysicsKill) or #targets == 0 then
			return targets
		end

		local now = os.clock()
		if (now - state.LastSimRadiusTime) >= 0.5 then
			state.LastSimRadiusTime = now
			expandSimulationRadius()
		end

		local hasOwnerCheck = type(isnetworkowner) == "function"
		local voidY = math.min(-1500, (Workspace.FallenPartsDestroyHeight or -500) - 100)
		local surviving = {}

		for _, rec in ipairs(targets) do
			local killedByPhysics = false
			if not rec.IsPlayer and rec.Root and rec.Root.Parent and not rec.Root.Anchored then
				if hasOwnerCheck then
					local okO, resO = pcall(isnetworkowner, rec.Root)
					if okO and resO == true then
						local okKill = pcall(function()
							rec.Humanoid.Health = 0
							rec.Humanoid:ChangeState(Enum.HumanoidStateType.Dead)
							rec.Model:BreakJoints()
							rec.Root.CFrame = CFrame.new(rec.Root.Position.X, voidY, rec.Root.Position.Z)
						end)
						if okKill then
							killedByPhysics = true
							state.TotalPhysicsKills += 1
						end
					end
				else
					-- Without isnetworkowner(), keep target in Layer 2 burst so server-owned NPCs still take full damage
					pcall(function()
						rec.Model:BreakJoints()
						rec.Root.CFrame = CFrame.new(rec.Root.Position.X, voidY, rec.Root.Position.Z)
					end)
				end
			end
			if not killedByPhysics then
				table.insert(surviving, rec)
			end
		end
		return surviving
	end

	function M.SyncTargetLock(targetModel)
		local tl = Core.SafeRequireByPath("_TargetLock", "Modules", "TargetLock")
		if type(tl) ~= "table" then
			return
		end
		local cur = type(tl.GetTarget) == "function" and tl.GetTarget() or nil
		if targetModel then
			if cur ~= targetModel and type(tl.Enable) == "function" then
				pcall(tl.Enable, targetModel)
			end
		elseif cur ~= nil and type(tl.Disable) == "function" then
			pcall(tl.Disable)
		end
	end

	function M.ApplyMagnetAndPosition(targetRecord)
		if not targetRecord or not targetRecord.Root or not targetRecord.Root.Parent then
			return
		end
		local char, hum, myRoot = Core.GetCharacterParts()
		if not char or not hum or not myRoot then
			return
		end
		local ka = state.Config.KillAura

		if ka.UseMagnetSync and not ka.AutoSnap then
			local magnet = Core.SafeRequireByPath("_M1Magnet", "Modules", "M1_Magnet")
			if type(magnet) == "table" and type(magnet.BaseServidor) == "function" then
				local mTarget = targetRecord.Player or ((targetRecord.Model.Parent and targetRecord.Model.Parent:IsA("Folder")) and targetRecord.Model.Parent or targetRecord.Model)
				local okM, snapCF = pcall(magnet.BaseServidor, char, myRoot, mTarget, 4)
				if okM and typeof(snapCF) == "CFrame" then
					myRoot.CFrame = snapCF
				end
			end
		end

		local tRoot = targetRecord.Root
		local tPos = tRoot.Position
		if ka.AutoSnap and ka.SnapMode ~= "None" then
			if ka.SnapMode == "Above" then
				local dest = tPos + (ka.HoverOffsetAbove or Vector3.new(0, 6, 0))
				myRoot.AssemblyLinearVelocity = Vector3.zero
				myRoot.CFrame = CFrame.lookAt(dest, tPos)
			elseif ka.SnapMode == "Behind" then
				local backPos = tRoot.CFrame:PointToWorldSpace(ka.HoverOffsetBehind or Vector3.new(0, 0, 5))
				myRoot.AssemblyLinearVelocity = Vector3.zero
				myRoot.CFrame = CFrame.lookAt(backPos, tPos)
			elseif ka.SnapMode == "Teleport" then
				local nearPos = tPos + Vector3.new(0, 2.5, 3)
				myRoot.AssemblyLinearVelocity = Vector3.zero
				myRoot.CFrame = CFrame.lookAt(nearPos, tPos)
			end
		elseif ka.FaceTarget then
			local flat = Vector3.new(tPos.X, myRoot.Position.Y, tPos.Z)
			if (flat - myRoot.Position).Magnitude > 0.1 then
				myRoot.CFrame = CFrame.lookAt(myRoot.Position, flat)
			end
		end
	end

	local function spawnRemoteInvoke(remote, ...)
		local now = os.clock()
		local limit = state.Config.InFlightLimit or 64
		if state.InFlight > 0 and (now - state.LastFlightChange) > 4 then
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
			return ok
		elseif remote:IsA("RemoteFunction") then
			state.InFlight += 1
			state.LastFlightChange = now
			local args = table.pack(...)
			trackThread(function()
				local ok = pcall(function()
					remote:InvokeServer(table.unpack(args, 1, args.n))
				end)
				state.InFlight = math.max(0, state.InFlight - 1)
				state.LastFlightChange = os.clock()
				if ok then
					state.TotalDispatched += 1
				end
			end)
			return true
		end
		return false
	end

	local function dispatchBasicWithArgs(remote, step, targetRecord)
		local targetModel = targetRecord and targetRecord.Model or nil
		if targetModel and state.Config.MultiHit.PassTargetOnBasic then
			return spawnRemoteInvoke(remote, targetModel, step)
		end
		return spawnRemoteInvoke(remote, step)
	end

	function M.DispatchPunch(comboStep, targetRecord)
		local punchRemote = Core.GetRemote("Character", "PVP", "Punch")
		if not punchRemote then
			return false
		end
		if state.Config.FastAttack.BypassClientDebounce then
			M.ResetClientCombatLocks()
		end
		return dispatchBasicWithArgs(punchRemote, comboStep or state.ComboStep, targetRecord)
	end

	function M.DispatchSwordAttack(comboStep, targetRecord)
		local swordRemote = Core.GetRemote("Character", "PVP", "Sword_Attack")
		if not swordRemote then
			return false
		end
		if state.Config.FastAttack.BypassClientDebounce then
			M.ResetClientCombatLocks()
		end
		return dispatchBasicWithArgs(swordRemote, comboStep or state.ComboStep, targetRecord)
	end

	-- Fixed WeaponServer protocol: CallFire expects close-range CFrame pointing at Head (2x multiplier)
	function M.DispatchGunAttack(_, targetRecord)
		local gunRemote = Core.GetRemote("Guns", "CallFire")
		if not gunRemote then
			return false
		end
		if state.Config.FastAttack.BypassClientDebounce then
			M.ResetClientCombatLocks()
		end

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
			local aimPart = (state.Config.KillAura.AutoHeadshotCFrame and targetRecord.Head and targetRecord.Head.Parent)
				and targetRecord.Head or targetRecord.Root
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
			local forward = myRoot.CFrame.LookVector
			fireCF = CFrame.lookAt(pivotPos, pivotPos + forward * 30)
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

		for h = 1, hits do
			for ti = 1, targetCap do
				if state.InFlight >= (state.Config.InFlightLimit or 64) then
					break
				end
				dispatchFn(state.ComboStep, targets[ti])
			end
			state.ComboStep = (state.ComboStep % maxStep) + 1
			if (mh.SweepInterval or 0) > 0 and h < hits then
				task.wait(mh.SweepInterval)
			end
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
		local autoCfg = state.Config.AutoSkill
		local out = {}

		local alienKey = (info.ActualAlien ~= "Human" and info.ActualAlien) or info.AbsorbedAlien
		if autoCfg.UseAlienSkills and alienKey and alienKey ~= "" and alienKey ~= "Human" then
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
					local apr = ReplicatedStorage:FindFirstChild("AliensPowerRemotes")
					local af = Core.FindChildCI(apr, alienKey)
					for _, slot in ipairs(SLOT_ORDER) do
						local idxKey = SLOT_TO_ATTACK_INDEX[slot]
						local skillName = slotMap[slot] or slotMap[idxKey] or ""
						local sCfg = skillName ~= "" and entry.Attacks[skillName] or nil
						if not sCfg then
							for k, v in pairs(entry.Attacks) do
								if type(v) == "table" and (v.Attack_Position_ID == idxKey or v.Key == slot) then
									sCfg, skillName = v, tostring(k)
									break
								end
							end
						end
						if type(sCfg) == "table" then
							local rem = resolveRemoteFromEntry(sCfg) or (af and Core.FindChildCI(af, skillName))
							if rem and (rem:IsA("RemoteEvent") or rem:IsA("RemoteFunction")) then
								resolvedAny = true
								table.insert(out, {
									Slot = slot, Source = "Alien", Name = skillName, Remote = rem,
									LiveRemote = sCfg.LiveRemote, Balance = sCfg, IsAttack5 = (slot == "F"),
									Cooldown = tonumber(sCfg.Cooldown) or 1.5,
								})
							end
						end
					end
				end
			end
			if not resolvedAny then
				local af = Core.FindChildCI(ReplicatedStorage:FindFirstChild("AliensPowerRemotes"), alienKey)
				if af then
					local list = {}
					for _, c in ipairs(af:GetChildren()) do
						if c:IsA("RemoteEvent") or c:IsA("RemoteFunction") then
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

		if autoCfg.UseSwordSpecial and info.ActualSword ~= "None" and info.ActualSword ~= "" then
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

		if autoCfg.UseGrimoireSkills and info.ActualGrimoire ~= "None" and info.ActualGrimoire ~= "" then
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
		if state.Config.FastAttack.BypassClientDebounce then
			M.ResetClientCombatLocks()
		end
		local autoCfg = state.Config.AutoSkill
		local bal = desc.Balance or {}
		local alpha = holdAlphaOverride or autoCfg.HoldChargeAlpha or 1.0
		local targetPos
		if targetRecord and targetRecord.Root then
			targetPos = targetRecord.Root.Position
		else
			local _, _, myRoot = Core.GetCharacterParts()
			targetPos = myRoot and (myRoot.Position + myRoot.CFrame.LookVector * 30) or Vector3.zero
		end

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

		local hasAim = (bal.Aim == true) or (type(bal.Aim) == "table" and bal.Aim.Enabled == true)
		local hasHold = (bal.Holding == true) or (type(bal.Holding) == "table" and bal.Holding.Enabled == true)
		local extra = bal.ExtraArg
		if desc.LiveRemote and desc.LiveRemote:IsA("RemoteEvent") then
			if desc.Source == "Grimoire" then
				pcall(desc.LiveRemote.FireServer, desc.LiveRemote, "Start", targetPos)
				pcall(desc.LiveRemote.FireServer, desc.LiveRemote, "Aim", targetPos)
			elseif desc.Source == "Sword" then
				pcall(desc.LiveRemote.FireServer, desc.LiveRemote, "Start")
			end
		end

		local ok = false
		if hasAim and hasHold then
			ok = spawnRemoteInvoke(desc.Remote, targetPos, alpha)
		elseif hasAim then
			ok = spawnRemoteInvoke(desc.Remote, targetPos)
		elseif hasHold then
			ok = desc.IsAttack5 and spawnRemoteInvoke(desc.Remote, extra, alpha) or spawnRemoteInvoke(desc.Remote, alpha, extra)
		elseif extra ~= nil then
			ok = spawnRemoteInvoke(desc.Remote, extra)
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

	function M.PulseAttackOnce(explicitModel, explicitRoot)
		local targets = M.GetValidTargets(state.Config.KillAura.Range)
		if #targets == 0 and explicitModel and explicitModel.Parent then
			local hum = explicitModel:FindFirstChildOfClass("Humanoid")
			local root = explicitRoot or explicitModel:FindFirstChild("HumanoidRootPart") or explicitModel.PrimaryPart
			if hum and root and hum.Health > 0 then
				targets = { {
					Model = explicitModel, Humanoid = hum, Root = root,
					Head = explicitModel:FindFirstChild("Head"), Distance = 0,
					IsPlayer = false, IsBoss = false, IsDummy = false,
				} }
			end
		end
		targets = runZeroSecPhysicsKill(targets)
		local dispatcher = selectBasicDispatcher()
		if state.Config.MultiHit.Enabled then
			M.RunMultiHitBurst(dispatcher, targets)
		else
			dispatcher(state.ComboStep, targets[1])
			state.ComboStep = (state.ComboStep % math.max(1, state.Config.FastAttack.MaxComboStep or 4)) + 1
		end
	end

	function M.PulseSkillsOnce()
		local autoCfg = state.Config.AutoSkill
		local targets = M.GetValidTargets(autoCfg.Range or state.Config.KillAura.Range)
		local primary = targets[1] or state.PrimaryTarget
		local skills = M.ResolveActiveSkillConfigs()
		local bypass = state.Config.FastAttack.ClientNoCooldowns or state.Config.FastAttack.ClearCooldownService
		local now = os.clock()
		local fired = 0

		for _, desc in ipairs(skills) do
			if autoCfg.Slots[desc.Slot] then
				local key = desc.Remote:GetFullName()
				local ready = state.SkillCooldowns[key] or 0
				if bypass or now >= ready then
					M.RunMultiHitBurst(function(_, rec)
						return M.DispatchSkillConfig(desc, rec or primary)
					end, targets)
					state.SkillCooldowns[key] = now + (bypass and 0.08 or math.max(0.15, desc.Cooldown))
					fired += 1
					if fired >= (autoCfg.SkillsPerPulse or 2) then
						break
					end
				end
			end
		end
	end

	local function stepHeartbeat()
		if not state.Running or state.Destroyed then
			return
		end
		local _, hum, root = Core.GetCharacterParts()
		if not hum or hum.Health <= 0 or not root then
			return
		end

		local now = os.clock()
		local fa = state.Config.FastAttack
		local ka = state.Config.KillAura
		local ask = state.Config.AutoSkill

		if fa.ClientNoCooldowns then
			applyNoCooldownsAttribute(true)
		end

		if ka.Enabled then
			Core.SetNoClip("KillAura", ka.NoClipDuringAura == true)
			if (now - state.LastAuraTime) >= (ka.Interval or 0) then
				state.LastAuraTime = now
				local targets = M.GetValidTargets(ka.Range)
				targets = runZeroSecPhysicsKill(targets)
				state.CachedTargets = targets
				state.PrimaryTarget = targets[1]
				if ka.AutoLockTarget then
					M.SyncTargetLock(targets[1] and targets[1].Model or nil)
				end
				if targets[1] then
					M.ApplyMagnetAndPosition(targets[1])
					if ka.TriggerAutoSkill and not ask.Enabled and (now - state.LastSkillTime) >= math.max(0.05, ask.Interval or 0.08) then
						state.LastSkillTime = now
						M.PulseSkillsOnce()
					end
				end
			end
		end

		local auraNeedsBurst = ka.Enabled and ka.TriggerFastAttack and (#state.CachedTargets > 0)
		if fa.Enabled or auraNeedsBurst then
			local interval = fa.Enabled and math.max(0.02, fa.Interval or 0.02) or 0.02
			if (now - state.LastAttackTime) >= interval then
				state.LastAttackTime = now
				local targets = (ka.Enabled and state.CachedTargets) or M.GetValidTargets(ka.Range)
				state.CachedTargets = targets
				state.PrimaryTarget = targets[1]
				local dispatcher = selectBasicDispatcher()
				if state.Config.MultiHit.Enabled then
					M.RunMultiHitBurst(dispatcher, targets)
				else
					dispatcher(state.ComboStep, targets[1])
					state.ComboStep = (state.ComboStep % math.max(1, fa.MaxComboStep or 4)) + 1
				end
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
			if patch.KillAura then
				if not (state.Config.KillAura.Enabled and state.Config.KillAura.NoClipDuringAura) then
					Core.SetNoClip("KillAura", false)
				end
				if patch.KillAura.Enabled == false then
					M.SyncTargetLock(nil)
					table.clear(state.CachedTargets)
					state.PrimaryTarget = nil
				end
			end
		end
		return state.Config
	end

	function M.GetConfig()
		if not state.Initialized then
			state.Config = deepCopy(DEFAULT_CONFIG)
			state.Initialized = true
		end
		return deepCopy(state.Config)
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
		table.insert(state.Connections, RunService.Heartbeat:Connect(stepHeartbeat))
		return M
	end

	function M.Stop()
		state.Running = false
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
		applyNoCooldownsAttribute(false)
		M.SyncTargetLock(nil)
		Core.SetNoClip("KillAura", false)
	end

	function M.Destroy()
		state.Destroyed = true
		M.Stop()
	end

	function M.GetStatus()
		local info = M.GetEquippedCombatInfo()
		return {
			Running = state.Running,
			InFlight = state.InFlight,
			TotalDispatched = state.TotalDispatched,
			TotalSkillCasts = state.TotalSkillCasts,
			TotalPhysicsKills = state.TotalPhysicsKills,
			CombatType = info.CombatType,
			TargetName = state.PrimaryTarget and state.PrimaryTarget.Model.Name or "None",
			TargetCount = #state.CachedTargets,
			ActiveConfig = state.Config,
		}
	end

	return M
end)()

--------------------------------------------------------------------------------
-- Module 2: FarmRaid (46 Teleports, 21 Raids, Quests, World Bosses, Events, Story)
--------------------------------------------------------------------------------
local FarmRaid = (function()
	local M = {}

	local Players = Core.Players
	local ReplicatedStorage = Core.ReplicatedStorage
	local RunService = Core.RunService
	local Workspace = Core.Workspace

	M.Config = {
		FarmEnabled = false,
		AutoWorldBoss = false,
		AutoTeamEvent = false,
		AutoQuest = false,
		AutoDialogues = true,
		AutoBezelCharms = false,
		AutoMaxRV = false,
		AutoMercado = false,
		AutoIncendio = false,
		AutoAnimoAndAssalto = false,
		AutoChests = false,
		AutoRaidEnabled = false,
		SelectedMission = "Drones_1",
		SessionMode = "Private",
		AutoHostStart = true,
		AutoClearEnemies = true,
		AutoClearObjectives = true,
		AutoEndAction = "Replay",
		EndVoteDelay = 0.6,
		HoverEnabled = true,
		HoverOffset = Vector3.new(0, 6, 0),
		AttackMethod = "Auto",
		TravelMethod = "Instant",
		TweenSpeed = 180,
		NoClip = true,
		AntiFall = true,
		RespectSafeZones = true,
		MaxTargetSearchDist = 2000,
		LoopTickDelay = 0.08,
		RaidLoopTickDelay = 0.25,
		SelectedBossKey = "All",
		SelectedTeamEventId = "All",
		AttackCallback = nil,
		StatusCallback = nil,
	}

	M.State = {
		Running = false,
		CurrentTarget = nil,
		CurrentTargetDist = 0,
		StatusText = "Idle",
		InRaid = false,
		LastHostStartTime = 0,
		LastEndVoteTime = 0,
		LastPromptTime = 0,
		ActiveWorldBosses = {},
		ActiveTeamEvents = {},
		Connections = {},
		LoopThread = nil,
	}

	M.Data = {
		PlaceIds = {
			Production = { Main = 131073412590872, Raids = 101026405220822, D23 = 85122831959289, Tutorial = 138454270554803 },
			Testing = { Main = 77253923166437, Raids = 136605918770615, D23 = 112678598550308, Tutorial = 138454270554803 },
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
			Drones_1 = { Key = "Drones_1", Title = "Defense of the Earth", Type = "Raid", Difficulty = "Easy", Lv_Min = 0, MinPlayers = 1, MaxPlayers = 10, XP = 250, Cash = 50, Location = CFrame.new(-1173, 7.086, -3452) },
			Minigames = { Key = "Minigames", Title = "Minigames", Type = "Minigame", Difficulty = "Funny", Lv_Min = 10, MinPlayers = 1, MaxPlayers = 10, XP = 100, Cash = 100, Location = CFrame.new(-1075.89, 7.52, -6623.723) },
			Drones_2 = { Key = "Drones_2", Title = "Defense of the Earth 2", Type = "Raid", Difficulty = "Easy", Lv_Min = 25, MinPlayers = 1, MaxPlayers = 10, XP = 500, Cash = 50, Location = CFrame.new(-1013.778, 7.09, -3290.481) },
			Animal_1 = { Key = "Animal_1", Title = "Primary instinct", Type = "Raid", Difficulty = "Medium", Lv_Min = 50, MinPlayers = 1, MaxPlayers = 5, XP = 550, Cash = 150, Location = CFrame.new(254, 5.584, -915) },
			Limaxes_1 = { Key = "Limaxes_1", Title = "Limaxes", Type = "Tower_Attack", Difficulty = "Easy", Lv_Min = 75, MinPlayers = 1, MaxPlayers = 10, XP = 600, Cash = 200, Location = CFrame.new(-394, -139.75, 1112) },
			Beetle_1 = { Key = "Beetle_1", Title = "The big beetle", Type = "Tower_Attack", Difficulty = "Easy", Lv_Min = 125, MinPlayers = 1, MaxPlayers = 10, XP = 650, Cash = 0, Location = CFrame.new(4384.668, -35.617, -6212.431) },
			Terror_Florest = { Key = "Terror_Florest", Title = "The Florest of Terror", Type = "Tower_Attack", Difficulty = "Easy", Lv_Min = 150, MinPlayers = 1, MaxPlayers = 10, XP = 700, Cash = 0, Location = CFrame.new(4178.377, 3.732, -4207.266) },
			Circus_1 = { Key = "Circus_1", Title = "Cracking Up Laughing", Type = "Dungeon", Difficulty = "Medium", Lv_Min = 250, MinPlayers = 1, MaxPlayers = 10, XP = 750, Cash = 400, Location = CFrame.new(8906.88, 87.415, -11457.5) },
			Vilgax_Attack_1 = { Key = "Vilgax_Attack_1", Title = "Vilgax Attack", Type = "Raid", Difficulty = "Medium", Lv_Min = 500, MinPlayers = 1, MaxPlayers = 10, XP = 800, Cash = 0, Location = CFrame.new(-19900, 3557.222, -16050) },
			Knights_1 = { Key = "Knights_1", Title = "On our honor!", Type = "Raid", Difficulty = "Medium", Lv_Min = 800, MinPlayers = 1, MaxPlayers = 10, XP = 900, Cash = 300, Location = CFrame.new(2503.4, 297.104, -7037.7) },
			Maya_Temple = { Key = "Maya_Temple", Title = "Temple of the Sun", Type = "Dungeon", Difficulty = "Medium", Lv_Min = 1000, MinPlayers = 1, MaxPlayers = 4, XP = 1250, Cash = 2000, Location = CFrame.new(6214.55, 4.386, -7592.23) },
			Dna_Aliens_1 = { Key = "Dna_Aliens_1", Title = "Supreme invasion!", Type = "Raid", Difficulty = "Medium", Lv_Min = 1700, MinPlayers = 1, MaxPlayers = 10, XP = 1400, Cash = 450, Location = CFrame.new(6014.76, 391.893, -1279.24) },
			Infinity_1 = { Key = "Infinity_1", Title = "Infinity 1", Type = "Dungeon", Difficulty = "Hard", Lv_Min = 2500, MinPlayers = 1, MaxPlayers = 4, XP = 1750, Cash = 3000, Location = CFrame.new(-919.019, 22.061, 91980.609) },
			Perplexahedron = { Key = "Perplexahedron", Title = "Perplexahedron", Type = "Dungeon", Difficulty = "Hard", Lv_Min = 2750, MinPlayers = 1, MaxPlayers = 4, XP = 3500, Cash = 10000, Location = CFrame.new(78694.359, 2495.141, -3054.519) },
			Malware = { Key = "Malware", Title = "Malware", Type = "Raid", Difficulty = "Hard", Lv_Min = 3500, MinPlayers = 1, MaxPlayers = 3, XP = 3200, Cash = 4000, Location = CFrame.new(89439.531, 129.209, -75254.328) },
			Vilgax_AF = { Key = "Vilgax_AF", Title = "The revenge", Type = "Raid", Difficulty = "Very Hard", Lv_Min = 5000, MinPlayers = 1, MaxPlayers = 5, XP = 4000, Cash = 5000, Location = CFrame.new(-6257.912, 120.72, 2195.376) },
			Albedo_1 = { Key = "Albedo_1", Title = "Turnaround", Type = "Dungeon", Difficulty = "Very Hard", Lv_Min = 5500, MinPlayers = 1, MaxPlayers = 1, XP = 4500, Cash = 5500, Location = CFrame.new(18264.557, 4139.349, 9042.296) },
			Aggregor_1 = { Key = "Aggregor_1", Title = "United", Type = "Dungeon", Difficulty = "Very Hard", Lv_Min = 16000, MinPlayers = 1, MaxPlayers = 1, XP = 13000, Cash = 12000, Location = CFrame.new(-4270.084, 8.073, 2508.297) },
			Zombie_Girls = { Key = "Zombie_Girls", Title = "Zombie Girls", Type = "Raid", Difficulty = "Very Hard", Lv_Min = 17000, MinPlayers = 1, MaxPlayers = 4, XP = 14000, Cash = 15000, Location = CFrame.new(605.332, 130.517, -1840.94) },
			Deja_Vu = { Key = "Deja_Vu", Title = "Deja Vu", Type = "Raid", Difficulty = "Very Hard", Lv_Min = 20000, MinPlayers = 1, MaxPlayers = 4, XP = 17000, Cash = 18000, Location = CFrame.new(-4038.362, 36.543, 2213.513) },
			Ultimate_Sacrifice = { Key = "Ultimate_Sacrifice", Title = "Ultimate Sacrifice", Type = "Raid", Difficulty = "Very Hard", Lv_Min = 28500, MinPlayers = 1, MaxPlayers = 5, XP = 26000, Cash = 34000, Location = CFrame.new(79348.344, 25.588, -79508.828) },
		},
		WorldBosses = {
			{ Key = "Kraken", Name = "Kraken", BossId = "1", Place = "Prime", Level = 180, SpawnCF = CFrame.new(2104, 32.199, 27) },
			{ Key = "Ah_Puch_Totem", Name = "Ah Puch Totem", BossId = "2", Place = "Prime", Level = 500, SpawnCF = CFrame.new(6286.56, 17.159, -7723.66) },
			{ Key = "Rojo_OS", Name = "Rojo", BossId = "4", Place = "Prime", Level = 800, SpawnCF = CFrame.new(-10441, 11.387, -6212) },
			{ Key = "Temporal_Monster", Name = "Trans Dimensional Monster", BossId = "3", Place = "Prime", Level = 1500, SpawnCF = CFrame.new(-4592.51, 8.311, 2017.76) },
			{ Key = "Ship", Name = "Ship [ Ferris Wheel Form ]", BossId = "6", Place = "Prime", Level = 2500, SpawnCF = CFrame.new(8994.048, 12.768, -11991.051) },
			{ Key = "Addwaitya", Name = "Addwaitya", BossId = "5", Place = "Prime", Level = 3000, SpawnCF = CFrame.new(1072.96, -2641.054, -1539.036) },
			{ Key = "Bivalvan", Name = "Bivalvan", BossId = "1", Place = "D23", Level = 7000 },
			{ Key = "Galapagus", Name = "Galapagus", BossId = "2", Place = "D23", Level = 8000 },
			{ Key = "Pandor", Name = "P'Andor", BossId = "3", Place = "D23", Level = 10000 },
			{ Key = "Andreas", Name = "Andreas", BossId = "4", Place = "D23", Level = 12500 },
			{ Key = "Raad", Name = "Ra'ad", BossId = "5", Place = "D23", Level = 15000 },
			{ Key = "Black_Knight", Name = "Black Knight", BossId = "6", Place = "D23", Level = 20000 },
			{ Key = "Vulkanus", Name = "Vulkanus", BossId = "7", Place = "D23", Level = 32000 },
		},
		TeamEvents = {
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
		},
		QuestGivers = {
			Max = { GiverId = "Max", Name = "Max Tennyson", NPC = "Max" },
			Mayor = { GiverId = "Mayor", Name = "The Mayor", NPC = "Mayor" },
			Police = { GiverId = "Police", Name = "Police Officer", NPC = "Police Officer", FallbackCF = CFrame.new(-1013.8, 7.1, -3290.5) },
			Camper = { GiverId = "Camper", Name = "Camper", NPC = "Camper", FallbackCF = CFrame.new(-1173, 7.1, -3452) },
			Smuggler = { GiverId = "Smuggler", Name = "Hoverboard Smuggler", NPC = "Illegal Hoverboard Seller" },
			Viktor = { GiverId = "Viktor", Name = "Dr. Viktor", NPC = "Dr. Viktor", FallbackCF = CFrame.new(25766, 25166, 1009) },
		},
		BezelCharms = {
			{ Indice = 1, Item = "Bezel_Charm_Luck", Name = "Charm of Luck", Planet = "Mars", Position = Vector3.new(64572, 374, 64384) },
			{ Indice = 2, Item = "Bezel_Charm_Telekinesis", Name = "Charm of Telekinesis", Planet = "Moon", Position = Vector3.new(-1650, 35061, 49568) },
			{ Indice = 3, Item = "Bezel_Charm_Pyrokinesis", Name = "Charm of Pyrokinesis", Planet = "Mikd'lty", Position = Vector3.new(-925, 293, 92960) },
			{ Indice = 4, Item = "Bezel_Charm_Resurrection", Name = "Charm of Resurrection", Planet = "Ledgerdomain", Position = Vector3.new(913, -2513, -1567) },
			{ Indice = 5, Item = "Bezel_Charm_Electrokinesis", Name = "Charm of Electrokinesis", Planet = "Academy Space Station", Position = Vector3.new(72991, 3519, -3135) },
		},
		StorySpots = {
			MaxRV = { MaxCF = CFrame.lookAt(Vector3.new(-1062, 7.1, -3326), Vector3.new(-1058, 7.1, -3316)), Porta = Vector3.new(-1068, 7, -3327.5) },
			Mercado = {
				MaxEntrada = CFrame.lookAt(Vector3.new(603.5, 5.09, 322.5), Vector3.new(613.5, 5.09, 322.5)),
				MaxCaixa = CFrame.lookAt(Vector3.new(598, 5.09, 377.8), Vector3.new(608, 5.09, 377.8)),
				Aisle5 = Vector3.new(566, 6.1, 299.8),
				Items = {
					Milk = Vector3.new(531, 7.9, 421.8), Bread = Vector3.new(556, 10.12, 453.1),
					Steak = Vector3.new(514, 10.12, 453.1), Apples = Vector3.new(552, 9.5, 223.2),
					Pizza = Vector3.new(534, 7.9, 255.8), Sardines = Vector3.new(595.5, 8.95, 338.8),
				},
			},
			Incendio = {
				Entrada = Vector3.new(-758.8, 8.1, -480),
				Centro = Vector3.new(-770.9, 40, -451.1),
				Hospital = Vector3.new(238, 5.09, -545),
				Paredes = {
					Vector3.new(-760.45, 27.14, -452.2), Vector3.new(-785.65, 40.79, -445.9),
					Vector3.new(-760.45, 54.44, -452.2), Vector3.new(-785.65, 68.09, -452.2),
					Vector3.new(-765.7, 68.09, -445.9),
				},
				Refens = {
					Vector3.new(-751, 25.94, -468), Vector3.new(-793, 39.59, -433),
					Vector3.new(-751, 53.24, -468), Vector3.new(-793, 66.89, -468),
					Vector3.new(-760, 66.89, -432),
				},
			},
			Animo = {
				Frog = Vector3.new(592, 6.1, 339), AnimoStore = Vector3.new(598, 6.1, 345),
				ParakeetOrbit = Vector3.new(410, 82, -250), Museum = Vector3.new(240, 5.1, -915),
				MuseumDoor = Vector3.new(272, 5.1, -915), MonumentTop = Vector3.new(-66, 552, -1598.8),
				MonumentMax = Vector3.new(163, 4.1, -1588), FinaleVan = Vector3.new(194, 5.1, -906),
			},
		},
		Teleports = {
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
		},
	}

	local function setStatus(text)
		M.State.StatusText = text
		if type(M.Config.StatusCallback) == "function" then
			pcall(M.Config.StatusCallback, text)
		end
	end

	local function isInRaidPlace()
		if Workspace:GetAttribute("Raid_Place") == true then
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
					or (p and p:IsA("Model") and (p.PrimaryPart and p.PrimaryPart.Position))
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

	function M.MoveToCFrame(destCF)
		return Core.MoveToCFrame(destCF, M.Config.TravelMethod, M.Config.TweenSpeed)
	end

	function M.TeleportTo(keyOrCFrame)
		local destCF = nil
		if typeof(keyOrCFrame) == "CFrame" then
			destCF = keyOrCFrame
		elseif typeof(keyOrCFrame) == "Vector3" then
			destCF = CFrame.new(keyOrCFrame)
		elseif type(keyOrCFrame) == "string" then
			destCF = M.Data.Teleports.IslandsAndLandmarks[keyOrCFrame]
			if not destCF and M.Data.Missions[keyOrCFrame] then
				destCF = M.Data.Missions[keyOrCFrame].Location
			end
			if not destCF then
				for _, sz in ipairs(M.Data.SafeZones) do
					if sz.Zone_ID == keyOrCFrame then
						destCF = sz.Zone_CF
						break
					end
				end
			end
			if not destCF then
				for _, b in ipairs(M.Data.WorldBosses) do
					if b.Key == keyOrCFrame or b.Name == keyOrCFrame then
						destCF = b.SpawnCF
						break
					end
				end
			end
			if not destCF then
				for _, ev in ipairs(M.Data.TeamEvents) do
					if ev.Name == keyOrCFrame then
						destCF = ev.Waypoint
						break
					end
				end
			end
			if not destCF then
				for _, ch in ipairs(M.Data.BezelCharms) do
					if ch.Item == keyOrCFrame or ch.Name == keyOrCFrame then
						destCF = CFrame.new(ch.Position + Vector3.new(0, 4, 0))
						break
					end
				end
			end
		end
		return destCF and Core.TeleportTo(destCF) or false
	end

	function M.GetLiveNPCs()
		local npcs = {}
		local f = Workspace:FindFirstChild("NPCS")
		if not f then
			return npcs
		end
		for _, child in ipairs(f:GetChildren()) do
			local p = child:IsA("Model") and (child:FindFirstChild("HumanoidRootPart") or child.PrimaryPart or child:FindFirstChildWhichIsA("BasePart"))
				or (child:IsA("BasePart") and child)
			if p then
				table.insert(npcs, {
					Name = child.Name, Instance = child, Part = p, CFrame = p.CFrame,
					Prompt = child:FindFirstChildWhichIsA("ProximityPrompt", true),
				})
			end
		end
		return npcs
	end

	function M.ScanEnemies(filterOpts)
		filterOpts = filterOpts or {}
		local _, _, hrp = Core.GetCharacterParts(nil, true)
		local origin = hrp and hrp.Position or Vector3.zero
		local out = {}
		local f = Workspace:FindFirstChild("Enemys")
		if not f then
			return out
		end
		local maxDist = filterOpts.MaxDistance or M.Config.MaxTargetSearchDist or 2000

		for _, child in ipairs(f:GetChildren()) do
			local mdl = Core.ResolveEnemyModel(child)
			if mdl then
				local hum = mdl:FindFirstChildOfClass("Humanoid")
				local root = mdl:FindFirstChild("HumanoidRootPart") or mdl.PrimaryPart
				if hum and root and root:IsA("BasePart") and hum.Health > 0 then
					local isDummy, isBoss = Core.IsDummyOrBoss(mdl)
					local skip = (isDummy and filterOpts.IncludeDummy ~= true)
						or (mdl.Name:lower():find("wall", 1, true) and filterOpts.IncludeWalls ~= true)
						or (filterOpts.OnlyWorldBoss and not isBoss)
					if not skip and filterOpts.NameFilter then
						skip = not string.find(string.lower(mdl.Name), string.lower(filterOpts.NameFilter), 1, true)
					end
					if not skip then
						local dist = (root.Position - origin).Magnitude
						local inSafe = (filterOpts.RespectSafeZones ~= false and M.Config.RespectSafeZones)
							and Core.IsInSafeZone(root.Position, M.Data.SafeZones) or false
						if not inSafe and dist <= maxDist then
							table.insert(out, {
								Model = mdl, Container = child, Humanoid = hum, Root = root,
								Distance = dist, IsWorldBoss = isBoss, Name = mdl.Name,
							})
						end
					end
				end
			end
		end
		table.sort(out, function(a, b) return a.Distance < b.Distance end)
		return out
	end

	function M.GetBestEnemy(filterOpts)
		return M.ScanEnemies(filterOpts)[1]
	end

	local function engageTarget(record, label)
		if not record or not record.Root then
			return false
		end
		M.State.CurrentTarget = record.Model
		M.State.CurrentTargetDist = record.Distance
		setStatus(label or ("Attacking: " .. tostring(record.Name)))

		local pos = record.Root.Position
		if M.Config.HoverEnabled then
			local dest = CFrame.lookAt(pos + (M.Config.HoverOffset or Vector3.new(0, 6, 0)), pos)
			M.MoveToCFrame(dest)
		elseif record.Distance > 14 then
			M.MoveToCFrame(record.Root.CFrame * CFrame.new(0, 0, 5))
		end

		if type(M.Config.AttackCallback) == "function" then
			pcall(M.Config.AttackCallback, record.Model, record.Root, record.Container)
		else
			Combat.PulseAttackOnce()
		end
		return true
	end

	function M.GetActiveWorldBosses()
		local bosses = M.ScanEnemies({ OnlyWorldBoss = true, MaxDistance = 50000 })
		M.State.ActiveWorldBosses = bosses
		return bosses
	end

	function M.GetActiveTeamEvents()
		local evs = {}
		local f = Workspace:FindFirstChild("Eventos_Enemys")
		if f then
			for _, child in ipairs(f:GetChildren()) do
				table.insert(evs, { Name = child.Name, Instance = child })
			end
		end
		M.State.ActiveTeamEvents = evs
		return evs
	end

	function M.TalkQuestGiver(giverId)
		return Core.SendUIManager("Quests", "Talk", giverId)
	end

	function M.ChooseDialogue(idx)
		return Core.SendUIManager("Dialogues", "Choose", idx or 1)
	end

	function M.QueueMission(missionKey, mode)
		local key = missionKey or M.Config.SelectedMission
		if not M.Data.Missions[key] then
			return false
		end
		setStatus("Queueing Mission: " .. key)
		return Core.SafeFire(Core.GetRemote("UI", "Mission_Session"), key, mode or M.Config.SessionMode or "Private")
	end

	function M.StartHostedMission(missionKey)
		local key = missionKey or M.Config.SelectedMission
		local rem = Core.GetRemote("UI", "Mission_HostStart")
		if M.Config.SessionMode == "Public" then
			local lp = Core.GetLocalPlayer()
			local btn = Core.ResolvePath(lp, "PlayerGui", "HUD2", "Missions", "Mission_1", "HostStartArea", "HostStart")
			if btn and not btn:GetAttribute("IsHost") then
				return false
			end
		end
		return Core.SafeFire(rem, key)
	end

	function M.VoteEndMission(choice)
		local vote = choice or M.Config.AutoEndAction
		if vote ~= "Replay" and vote ~= "Return" then
			return false
		end
		M.State.LastEndVoteTime = os.clock()
		setStatus("Voting EndMission: " .. vote)
		return Core.SendUIManager("EndMission", "Choose", vote)
	end

	local function stepWorldBoss()
		local sel = M.Config.SelectedBossKey
		local bosses = M.GetActiveWorldBosses()
		local chosen = nil
		if sel and sel ~= "All" then
			for _, b in ipairs(bosses) do
				if b.Name:lower():find(sel:lower(), 1, true) then
					chosen = b
					break
				end
			end
			if not chosen then
				for _, def in ipairs(M.Data.WorldBosses) do
					if (def.Key == sel or def.Name == sel) and def.SpawnCF then
						setStatus("Waiting at Boss Spawn: " .. def.Name)
						M.MoveToCFrame(def.SpawnCF * CFrame.new(0, 6, 0))
						return true
					end
				end
			end
		else
			chosen = bosses[1]
		end
		return chosen and engageTarget(chosen, "World Boss: " .. tostring(chosen.Name)) or false
	end

	local function stepTeamEvent()
		local sel = M.Config.SelectedTeamEventId
		local evRoot = Workspace:FindFirstChild("Eventos_Enemys")
		if evRoot and #evRoot:GetChildren() > 0 then
			local _, _, hrp = Core.GetCharacterParts()
			local myPos = hrp and hrp.Position or Vector3.zero
			local bestMdl, bestRoot, bestDist = nil, nil, math.huge
			for _, desc in ipairs(evRoot:GetDescendants()) do
				if desc:IsA("Model") then
					local hum = desc:FindFirstChildOfClass("Humanoid")
					local r = desc:FindFirstChild("HumanoidRootPart") or desc.PrimaryPart
					if hum and r and hum.Health > 0 then
						local d = (r.Position - myPos).Magnitude
						if d < bestDist then
							bestDist, bestMdl, bestRoot = d, desc, r
						end
					end
				end
			end
			if bestMdl and bestRoot then
				return engageTarget({ Model = bestMdl, Root = bestRoot, Distance = bestDist, Name = bestMdl.Name }, "Team Event: " .. bestMdl.Name)
			end
		end
		if type(sel) == "string" and sel ~= "All" then
			for _, ev in ipairs(M.Data.TeamEvents) do
				if ev.Name == sel and ev.Waypoint then
					M.MoveToCFrame(ev.Waypoint * CFrame.new(0, 4, 0))
					return true
				end
			end
		end
		return false
	end

	local function stepAutoQuest()
		local qMod = Core.SafeRequireByPath("_QuestList", "Modules", "MissionFunction", "Quests")
		if type(qMod) ~= "table" or type(qMod.List) ~= "table" then
			return false
		end
		local uiQuests = Core.SafeRequireByPath("_UIQuests", "Modules", "UIManager", "Quests")
		if type(uiQuests) == "table" and uiQuests.State == nil then
			Core.SendUIManager("Quests", "Sync")
			task.wait(0.2)
		end
		local activeMap = (type(uiQuests) == "table" and type(uiQuests.State) == "table" and type(uiQuests.State.Active) == "table")
			and uiQuests.State.Active or {}
		local chosenId = nil
		for id in pairs(activeMap) do
			chosenId = id
			break
		end
		if not chosenId then
			local maxG = M.Data.QuestGivers.Max
			if maxG and maxG.FallbackCF then
				M.MoveToCFrame(maxG.FallbackCF)
			end
			M.TalkQuestGiver("Max")
			if M.Config.AutoDialogues then
				task.wait(0.2)
				M.ChooseDialogue(1)
			end
			return true
		end
		local qDef = qMod.List[chosenId]
		if not qDef or not qDef.Objectives then
			return false
		end
		local counts = type(activeMap[chosenId]) == "table" and (activeMap[chosenId].Objectives or activeMap[chosenId].Progress or {}) or {}
		local nextObj = nil
		for idx, obj in ipairs(qDef.Objectives) do
			if (tonumber(counts[idx]) or 0) < (obj.Amount or 1) then
				nextObj = obj
				break
			end
		end
		if not nextObj then
			return false
		end
		if nextObj.Type == "Kill" then
			local enemy = M.GetBestEnemy({ NameFilter = nextObj.Target })
			if enemy then
				return engageTarget(enemy, "Quest Kill: " .. enemy.Name)
			elseif typeof(nextObj.Position) == "Vector3" then
				M.MoveToCFrame(CFrame.new(nextObj.Position + Vector3.new(0, 6, 0)))
				return true
			end
		elseif nextObj.Type == "Boss" then
			local boss = M.GetBestEnemy({ OnlyWorldBoss = true, NameFilter = nextObj.Target })
			if boss then
				return engageTarget(boss, "Quest Boss: " .. boss.Name)
			end
		elseif nextObj.Type == "Talk" and nextObj.Target then
			local giver = M.Data.QuestGivers[nextObj.Target]
			if giver then
				for _, npc in ipairs(M.GetLiveNPCs()) do
					if npc.Name == giver.NPC then
						M.MoveToCFrame(npc.CFrame * CFrame.new(0, 0, 4))
						if npc.Prompt then
							Core.TriggerPrompt(npc.Prompt)
						end
						break
					end
				end
				if giver.FallbackCF then
					M.MoveToCFrame(giver.FallbackCF * CFrame.new(0, 0, 4))
				end
			end
			M.TalkQuestGiver(nextObj.Target)
			if M.Config.AutoDialogues then
				task.wait(0.2)
				M.ChooseDialogue(1)
			end
			return true
		elseif typeof(nextObj.Position) == "Vector3" then
			M.MoveToCFrame(CFrame.new(nextObj.Position + Vector3.new(0, 3, 0)))
			local _, _, hrp = Core.GetCharacterParts()
			if hrp then
				local p = findNearestPrompt(hrp.Position, 16)
				if p then
					Core.TriggerPrompt(p)
				end
			end
			return true
		end
		return false
	end

	local function stepChestsAndBezel()
		if M.Config.AutoChests then
			local chestsFolder = Workspace:FindFirstChild("Chests") or Workspace:FindFirstChild("Baus")
			if chestsFolder then
				for _, item in ipairs(chestsFolder:GetDescendants()) do
					if item:IsA("ProximityPrompt") and item.Enabled then
						setStatus("Collecting Chest")
						Core.TriggerPrompt(item)
						return true
					end
				end
			end
		end
		if M.Config.AutoBezelCharms then
			local inv = Core.GetLocalPlayer():FindFirstChild("Inventory")
			for _, ch in ipairs(M.Data.BezelCharms) do
				if not (inv and inv:FindFirstChild(ch.Item)) then
					setStatus("Collecting Bezel Charm: " .. ch.Name)
					M.MoveToCFrame(CFrame.new(ch.Position + Vector3.new(0, 4, 0)))
					task.wait(0.15)
					local p = findNearestPrompt(ch.Position, 30)
					if p then
						Core.TriggerPrompt(p)
					end
					return true
				end
			end
		end
		return false
	end

	local function stepStoryEvents()
		local _, _, hrp = Core.GetCharacterParts()
		if not hrp then
			return false
		end
		if M.Config.AutoMaxRV then
			local rem = Core.GetRemote("Historia", "MaxRV")
			if rem then
				M.MoveToCFrame(M.Data.StorySpots.MaxRV.MaxCF)
				Core.SafeFire(rem, "Interagir")
				return true
			end
		end
		if M.Config.AutoMercado then
			local rem = Core.GetRemote("Historia", "Mercado")
			if rem then
				M.MoveToCFrame(M.Data.StorySpots.Mercado.MaxCaixa)
				for itemName, pos in pairs(M.Data.StorySpots.Mercado.Items) do
					if not M.Config.AutoMercado then break end
					M.MoveToCFrame(CFrame.new(pos + Vector3.new(0, 3, 0)))
					local p = findNearestPrompt(pos, 14)
					if p then Core.TriggerPrompt(p) end
					Core.SafeFire(rem, "Coletar", itemName)
					task.wait(0.1)
				end
				return true
			end
		end
		if M.Config.AutoIncendio then
			for _, pos in ipairs(M.Data.StorySpots.Incendio.Refens) do
				if not M.Config.AutoIncendio then break end
				M.MoveToCFrame(CFrame.new(pos + Vector3.new(0, 2.5, 0)))
				local p = findNearestPrompt(pos, 16)
				if p then Core.TriggerPrompt(p) end
				task.wait(0.1)
			end
			return true
		end
		if M.Config.AutoAnimoAndAssalto then
			local rem = Core.GetRemote("Historia", "Animo")
			if rem then
				M.MoveToCFrame(CFrame.new(M.Data.StorySpots.Animo.Museum + Vector3.new(0, 4, 0)))
				Core.SafeFire(rem, "Avancar")
				local e = M.GetBestEnemy({ MaxDistance = 250 })
				if e then engageTarget(e, "Animo Event") end
				return true
			end
		end
		return false
	end

	local function stepAutoRaid()
		local inRaid = isInRaidPlace()
		M.State.InRaid = inRaid
		local lp = Core.GetLocalPlayer()

		if inRaid then
			local endFrame = Core.ResolvePath(lp, "PlayerGui", "HUD2", "Fim_Missao")
			if endFrame and endFrame.Visible then
				local now = os.clock()
				if now - M.State.LastEndVoteTime >= 2.0 and M.Config.AutoEndAction ~= "None" then
					task.wait(M.Config.EndVoteDelay or 0.6)
					M.VoteEndMission(M.Config.AutoEndAction)
				end
				return true
			end
			if M.Config.AutoClearEnemies then
				local e = M.GetBestEnemy({ RespectSafeZones = false, IncludeWalls = true })
				if e then
					return engageTarget(e, "Raid Clear: " .. e.Name)
				end
			end
			if M.Config.AutoClearObjectives then
				local _, _, hrp = Core.GetCharacterParts()
				if hrp and (os.clock() - M.State.LastPromptTime) >= 0.45 then
					local p = findNearestPrompt(hrp.Position, 600)
					if p then
						M.State.LastPromptTime = os.clock()
						Core.TriggerPrompt(p, 600)
						return true
					end
				end
			end
			setStatus("Raid: Waiting wave/end")
			return true
		end

		local hostBtn = Core.ResolvePath(lp, "PlayerGui", "HUD2", "Missions", "Mission_1", "HostStartArea", "HostStart")
		if hostBtn and hostBtn.Visible and hostBtn:GetAttribute("MissionKey") then
			local activeKey = hostBtn:GetAttribute("MissionKey")
			local isHost = hostBtn:GetAttribute("IsHost") == true
			local playersIn = tonumber(hostBtn:GetAttribute("Players")) or 0
			local minPlayers = tonumber(hostBtn:GetAttribute("MinPlayers")) or 1
			if hostBtn:GetAttribute("Found") == true then
				setStatus("Public Raid Found! Teleporting...")
				return true
			end
			if M.Config.AutoHostStart and isHost and playersIn >= minPlayers and (os.clock() - M.State.LastHostStartTime) >= 3.5 then
				M.State.LastHostStartTime = os.clock()
				M.StartHostedMission(activeKey)
				return true
			end
			setStatus(("Lobby (%s): %d/%d"):format(tostring(activeKey), playersIn, minPlayers))
			return true
		end

		local key = M.Config.SelectedMission or "Drones_1"
		M.QueueMission(key, M.Config.SessionMode)
		task.wait(1.0)
		return true
	end

	local function mainLoop()
		while M.State.Running do
			local anyActive = M.Config.FarmEnabled or M.Config.AutoWorldBoss or M.Config.AutoTeamEvent
				or M.Config.AutoQuest or M.Config.AutoBezelCharms or M.Config.AutoMaxRV
				or M.Config.AutoMercado or M.Config.AutoIncendio or M.Config.AutoAnimoAndAssalto
				or M.Config.AutoChests or M.Config.AutoRaidEnabled

			if anyActive then
				local _, hum, hrp = Core.GetCharacterParts()
				if hum and hrp then
					Core.SetNoClip("Farm", M.Config.NoClip == true)
					if M.Config.AntiFall then Core.SetAntiFall(true) end
					local handled = false
					if M.Config.AutoRaidEnabled then
						handled = stepAutoRaid()
					end
					if not handled and M.Config.AutoWorldBoss then
						handled = stepWorldBoss()
					end
					if not handled and M.Config.AutoTeamEvent then
						handled = stepTeamEvent()
					end
					if not handled and (M.Config.AutoChests or M.Config.AutoBezelCharms) then
						handled = stepChestsAndBezel()
					end
					if not handled and (M.Config.AutoMaxRV or M.Config.AutoMercado or M.Config.AutoIncendio or M.Config.AutoAnimoAndAssalto) then
						handled = stepStoryEvents()
					end
					if not handled and M.Config.AutoQuest then
						handled = stepAutoQuest()
					end
					if not handled and M.Config.FarmEnabled then
						local e = M.GetBestEnemy()
						if e then
							handled = engageTarget(e, "Farming: " .. e.Name)
						else
							M.State.CurrentTarget = nil
							setStatus("Farming: Scanning...")
						end
					end
				else
					Core.StopMove()
					setStatus("Waiting for Character...")
				end
			else
				if M.State.CurrentTarget ~= nil then
					M.State.CurrentTarget = nil
					Core.StopMove()
				end
				Core.SetNoClip("Farm", false)
				Core.SetAntiFall(false)
				setStatus("Idle")
			end
			task.wait(M.Config.AutoRaidEnabled and M.Config.RaidLoopTickDelay or M.Config.LoopTickDelay)
		end
	end

	function M.Init(opts)
		M.Configure(opts)
		if not M.State.Running then
			M.State.Running = true
			M.State.LoopThread = task.spawn(mainLoop)
		end
		return M
	end

	function M.Configure(opts)
		if type(opts) == "table" then
			for k, v in pairs(opts) do
				if M.Config[k] ~= nil or k == "AttackCallback" or k == "StatusCallback" then
					M.Config[k] = v
				end
			end
		end
		return M.Config
	end

	function M.Cleanup()
		M.State.Running = false
		if M.State.LoopThread then
			pcall(task.cancel, M.State.LoopThread)
			M.State.LoopThread = nil
		end
		for _, c in ipairs(M.State.Connections) do
			pcall(c.Disconnect, c)
		end
		table.clear(M.State.Connections)
		Core.StopMove()
		Core.SetNoClip("Farm", false)
		Core.SetAntiFall(false)
		M.State.CurrentTarget = nil
		setStatus("Stopped")
	end

	return M
end)()

--------------------------------------------------------------------------------
-- Module 3: MasteryExtras (Mastery, Economy, Stress Tests, Movement, ESP, Server)
--------------------------------------------------------------------------------
local MasteryExtras = (function()
	local M = {}

	local Players = Core.Players
	local ReplicatedStorage = Core.ReplicatedStorage
	local RunService = Core.RunService
	local TeleportService = Core.TeleportService
	local HttpService = Core.HttpService
	local UserInputService = Core.UserInputService
	local VirtualUser = Core.VirtualUser
	local Workspace = Core.Workspace

	local State = {
		Initialized = false,
		Running = false,
		Connections = {},
		Threads = {},
		SelectedAlien = "heatblast",
		AutoMasteryEnabled = false,
		AutoCycleAliens = false,
		AutoMorphKeep = false,
		AutoMasteryRemotePulse = false,
		AutoUnlockLoadouts = false,
		AutoPositionForMastery = false,
		TargetMasteryLevel = 100,
		MasteryInterval = 0.15,
		BurstCount = 10,
		SelectedItemId = "",
		SelectedTargetPlayer = nil,
		TransferAmount = 100,
		InfStamina = false,
		HookStaminaRemote = false,
		NoCooldowns = false,
		AntiStun = false,
		WalkSpeedEnabled = false,
		WalkSpeedValue = 36,
		JumpPowerEnabled = false,
		JumpPowerValue = 75,
		FlyEnabled = false,
		FlySpeed = 90,
		InfJump = false,
		NoClip = false,
		AntiAFK = true,
		EspEnemies = false,
		EspBosses = false,
		EspNPCs = false,
		EspPlayers = false,
		EspMaxDistance = 1200,
	}

	M.Config = State
	local ESPFolder, ESPCache = nil, {}
	local FlyObjs = { bv = nil, bg = nil, conn = nil }
	local StaminaHookInstalled, StaminaHookActive = false, false

	local function LocalPlayer()
		return Core.GetLocalPlayer()
	end

	function M.GetActualAlien()
		local t = Core.ResolvePath(LocalPlayer(), "atributos", "Temporary", "Ominitrix_Properties_Temporary", "ActualAlien")
		return (t and t:IsA("ValueBase")) and tostring(t.Value) or "Human"
	end

	function M.GetAlienMastery(alienName)
		local obj = Core.ResolvePath(LocalPlayer(), "atributos", "Aliens_Mastery", alienName)
		local lvl = (obj and obj:IsA("ValueBase")) and (tonumber(obj.Value) or 0) or 0
		local xp = obj and (tonumber(obj:GetAttribute("XP")) or 0) or 0
		local bal = Core.SafeRequireByPath("_OmiBal", "Modules", "Balanceamento", "Ominitrix_Balanceamento")
		local maxXp = 0
		if type(bal) == "table" and type(bal.MasteryXPForLevel) == "function" then
			local ok, req = pcall(bal.MasteryXPForLevel, lvl)
			if ok and type(req) == "number" then
				maxXp = req
			end
		end
		return lvl, xp, maxXp
	end

	function M.GetOwnedAliens()
		local list, seen = {}, {}
		local f = Core.ResolvePath(LocalPlayer(), "atributos", "Aliens")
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
		table.sort(list)
		return list
	end

	function M.MorphAlien(alienName)
		local r = Core.GetRemote("Character", "Morph", "AlienMorph")
		return Core.SafeInvokeTimeout(r, 3, alienName, 0.3)
	end

	function M.Unmorph()
		return Core.SafeInvoke(Core.GetRemote("Character", "Morph", "AlienUnMorph"))
	end

	function M.PulseMasteryUp(alienName)
		local r = Core.GetRemote("Status_Utils", "Mastery_Up")
		if not r then
			return false
		end
		local target = alienName or State.SelectedAlien
		local ok1 = Core.SafeFire(r, target)
		local ok2 = Core.SafeFire(r)
		return ok1 or ok2
	end

	function M.UnlockAlien(alienName)
		return Core.SafeInvoke(Core.GetRemote("ClassUtils", "Ominitrix", "Request_Unlock"), alienName)
	end

	function M.UnlockAllAvailableAliens()
		local owned = {}
		for _, n in ipairs(M.GetOwnedAliens()) do owned[n] = true end
		local r = Core.GetRemote("ClassUtils", "Ominitrix", "Request_Unlock")
		local unlocked = 0
		for _, name in ipairs(M.GetAllKnownAliens()) do
			if not owned[name] then
				local ok, res = Core.SafeInvokeTimeout(r, 2.5, name)
				if ok and res == true then
					unlocked += 1
				end
				task.wait(0.05)
			end
		end
		return unlocked
	end

	function M.SetMasterControl(enabled)
		local omi = Core.GetRemote("ClassUtils", "Ominitrix")
		local rP = omi and omi:FindFirstChild("Power_MasterControl")
		local rR = omi and omi:FindFirstChild("Request_Change_Master_Control")
		local ok1, res1 = Core.SafeInvoke(rP, enabled == true)
		local ok2, res2 = Core.SafeInvoke(rR, enabled == true)
		local ok3 = Core.SendUIManager("MasterControl", "SetPartial", enabled == true)
		return (ok1 and res1) or (ok2 and res2) or ok3
	end

	function M.SetMasterControlKeybind(alienName, slot)
		local r = Core.GetRemote("ClassUtils", "Ominitrix", "Change_MasterControl_Keybind")
		return Core.SafeInvoke(r, alienName, math.clamp(tonumber(slot) or 1, 1, 5))
	end

	function M.ResetPlaylist()
		return Core.SafeInvoke(Core.GetRemote("ClassUtils", "Ominitrix", "Request_PlayList_Reset"))
	end

	function M.UnlockAllAttackLoadouts(alienName)
		local targetAlien = alienName or State.SelectedAlien
		local bal = Core.SafeRequireByPath("_Balanceamento", "Modules", "Balanceamento")
		local desb = Core.GetRemote("AttackLoadout", "Desbloquear")
		local alienData = type(bal) == "table" and bal[targetAlien]
		if not desb or type(alienData) ~= "table" or type(alienData.Attacks) ~= "table" then
			return 0
		end
		local count = 0
		for attackId in pairs(alienData.Attacks) do
			local ok, res = Core.SafeInvokeTimeout(desb, 2.5, targetAlien, attackId)
			if ok and res == true then
				count += 1
			end
			task.wait(0.04)
		end
		return count
	end

	function M.EquipAttackSlot(alienName, attackId, slotKey)
		return Core.SafeInvoke(Core.GetRemote("AttackLoadout", "Equipar"), alienName, attackId, slotKey)
	end

	function M.runAutoMasteryStep()
		if not State.AutoMasteryEnabled then
			return
		end
		local alien = State.SelectedAlien
		if State.AutoCycleAliens then
			for _, name in ipairs(M.GetOwnedAliens()) do
				if M.GetAlienMastery(name) < State.TargetMasteryLevel then
					alien = name
					State.SelectedAlien = name
					break
				end
			end
		end
		if State.AutoMorphKeep and M.GetActualAlien():lower() ~= alien:lower() then
			M.MorphAlien(alien)
			task.wait(0.25)
		end
		if State.AutoUnlockLoadouts then
			M.UnlockAllAttackLoadouts(alien)
		end
		local enemy = FarmRaid.GetBestEnemy({ IncludeDummy = false })
		if enemy and enemy.Root then
			if State.AutoPositionForMastery then
				Core.TeleportTo(CFrame.lookAt(enemy.Root.Position + Vector3.new(0, 7, 0), enemy.Root.Position))
			end
			local folder = Core.FindChildCI(ReplicatedStorage:FindFirstChild("AliensPowerRemotes"), alien)
			if folder then
				for _, r in ipairs(folder:GetChildren()) do
					if r:IsA("RemoteFunction") then
						task.spawn(Core.SafeInvokeTimeout, r, 1.5, enemy.Root.Position)
					elseif r:IsA("RemoteEvent") then
						pcall(r.FireServer, r, enemy.Root.Position)
					end
				end
			end
			Combat.PulseAttackOnce()
		end
		if State.AutoMasteryRemotePulse then
			M.PulseMasteryUp(alien)
		end
	end

	function M.GetInventorySnapshot()
		local inv = LocalPlayer():FindFirstChild("Inventory")
		local items = {}
		if not inv then
			return items
		end
		local tr = Core.SafeRequireByPath("_TradeRules", "Modules", "TradeRules")
		for _, folder in ipairs(inv:GetChildren()) do
			local amt = folder:FindFirstChild("Amount")
			local eq = folder:FindFirstChild("Equipped")
			local flt = folder:FindFirstChild("Filter")
			local tradeable = false
			if tr and type(tr.Trocavel) == "function" then
				local ok, t = pcall(tr.Trocavel, folder.Name)
				tradeable = ok and t == true
			end
			table.insert(items, {
				id = folder.Name,
				amount = (amt and amt:IsA("ValueBase")) and (tonumber(amt.Value) or 1) or 1,
				equipped = (eq and eq:IsA("ValueBase")) and (eq.Value == true) or false,
				filter = (flt and flt:IsA("ValueBase")) and tostring(flt.Value) or "Item",
				tradeable = tradeable,
			})
		end
		table.sort(items, function(a, b) return a.id < b.id end)
		return items
	end

	function M.GetMoney()
		local m = Core.ResolvePath(LocalPlayer(), "leaderstats", "Money")
		return (m and m:IsA("ValueBase")) and (tonumber(m.Value) or 0) or 0
	end

	function M.EquipItemById(itemId, equip)
		local r = Core.GetRemote("Character", equip == false and "Unequip_Item" or "Equip_Item")
		return Core.SafeInvoke(r, itemId)
	end

	function M.ClaimDailyReward()
		Core.SendUIManager("DailyRewards", "Sync")
		task.wait(0.15)
		return Core.SendUIManager("DailyRewards", "Claim")
	end

	function M.ClaimGroupReward()
		return Core.SendUIManager("GroupRewards", "Check")
	end

	function M.RedeemCode(code)
		return Core.SafeInvoke(Core.GetRemote("Codes", "RedeemCode"), tostring(code or ""))
	end

	function M.TransferMoney(targetPlayer, amount)
		return Core.SafeInvoke(Core.GetRemote("Balance", "Transfer_Money"), targetPlayer, tonumber(amount) or 0)
	end

	function M.GuildBankDeposit(amount)
		return Core.SendUIManager("Guilds", "BankDeposit", tonumber(amount) or 0)
	end

	function M.GuildBankPay(userId, amount)
		return Core.SendUIManager("Guilds", "BankPay", tonumber(userId) or 0, tonumber(amount) or 0)
	end

	function M.RunInventoriaStress(itemId, burstCount)
		local acao = Core.GetRemote("Inventoria", "Acao")
		local eq = Core.GetRemote("Character", "Equip_Item")
		local ueq = Core.GetRemote("Character", "Unequip_Item")
		if not acao then return false end
		local count = math.clamp(tonumber(burstCount) or State.BurstCount, 1, 25)
		Core.SafeInvokeTimeout(acao, 2.5, "Entrar")
		local done = 0
		for i = 1, count do
			task.spawn(function()
				Core.SafeInvoke(acao, "Definir", ((i - 1) % 40) + 1, itemId)
				Core.SafeInvoke(eq, itemId)
				done += 1
			end)
		end
		local t0 = os.clock()
		while done < count and os.clock() - t0 < 5 do task.wait(0.05) end
		for i = 1, math.min(count, 40) do
			task.spawn(Core.SafeInvoke, acao, "Definir", i, "")
		end
		if ueq then task.spawn(Core.SafeInvoke, ueq, itemId) end
		task.wait(0.2)
		Core.SafeInvokeTimeout(acao, 2.5, "Sair")
		return true
	end

	function M.RunEquipStress(itemId, burstCount)
		local eq = Core.GetRemote("Character", "Equip_Item")
		local ueq = Core.GetRemote("Character", "Unequip_Item")
		if not eq or not ueq then return false end
		local count = math.clamp(tonumber(burstCount) or State.BurstCount, 1, 25)
		local done = 0
		for _ = 1, count do
			task.spawn(function()
				Core.SafeInvoke(eq, itemId)
				Core.SafeInvoke(ueq, itemId)
				done += 1
			end)
		end
		local t0 = os.clock()
		while done < count and os.clock() - t0 < 5 do task.wait(0.05) end
		return true
	end

	function M.RunTradeStress(itemId, amount, burstCount)
		local tr = Core.SafeRequireByPath("_UITrade", "Modules", "UIManager", "Trade")
		local ver = (type(tr) == "table" and type(tr.State) == "table" and tr.State.Versao) or 1
		local count = math.clamp(tonumber(burstCount) or State.BurstCount, 1, 25)
		local amt = tonumber(amount) or 1
		for _ = 1, count do
			task.spawn(function()
				Core.SendUIManager("Trade", "Item", itemId, amt)
				Core.SendUIManager("Trade", "Accept", ver)
			end)
		end
		task.wait(0.15)
		Core.SendUIManager("Trade", "Unaccept")
		return true
	end

	function M.RunBankTransferStress(targetPlayer, amount, burstCount)
		local r = Core.GetRemote("Balance", "Transfer_Money")
		local count = math.clamp(tonumber(burstCount) or State.BurstCount, 1, 25)
		local amt = tonumber(amount) or 100
		for _ = 1, count do
			task.spawn(function()
				if r and targetPlayer then
					Core.SafeInvoke(r, targetPlayer, amt)
				else
					Core.SendUIManager("Guilds", "BankDeposit", amt)
				end
			end)
		end
		task.wait(0.35)
		return true
	end

	function M.RunSpawnsAndRewardsStress(burstCount)
		local sa = Core.GetRemote("Spawns", "Acao")
		local count = math.clamp(tonumber(burstCount) or State.BurstCount, 1, 20)
		for _ = 1, count do
			task.spawn(function()
				Core.SendUIManager("DailyRewards", "Claim")
				if sa then Core.SafeInvoke(sa, "Claim") end
			end)
		end
		task.wait(0.35)
		return true
	end

	local function installStaminaHook()
		if StaminaHookInstalled or type(hookmetamethod) ~= "function" or type(getnamecallmethod) ~= "function" then
			return StaminaHookInstalled
		end
		local isChk = (type(checkcaller) == "function" and checkcaller) or function() return false end
		local wrap = (type(newcclosure) == "function" and newcclosure) or function(fn) return fn end
		local rem = Core.GetRemote("Status_Utils", "Remove_Stamina")
		local ok = pcall(function()
			local old
			old = hookmetamethod(game, "__namecall", wrap(function(self, ...)
				if StaminaHookActive and not isChk() and getnamecallmethod() == "FireServer" then
					if self == rem or (typeof(self) == "Instance" and self.Name == "Remove_Stamina") then
						return nil
					end
				end
				return old(self, ...)
			end))
		end)
		StaminaHookInstalled = ok
		return ok
	end

	function M.SetInfStamina(enabled)
		State.InfStamina = enabled == true
		if State.InfStamina and State.HookStaminaRemote then
			installStaminaHook()
			StaminaHookActive = true
		else
			StaminaHookActive = false
		end
	end

	function M.SetNoCooldowns(enabled)
		State.NoCooldowns = enabled == true
		pcall(LocalPlayer().SetAttribute, LocalPlayer(), "NoCooldowns", State.NoCooldowns)
		local cdMod = Core.SafeRequireByPath("_CooldownService", "Modules", "CooldownService")
		if State.NoCooldowns and type(cdMod) == "table" and type(cdMod.Data) == "table" then
			table.clear(cdMod.Data)
		end
	end

	function M.SetAntiStun(enabled)
		State.AntiStun = enabled == true
	end

	function M.SetWalkSpeed(enabled, val)
		if enabled ~= nil then State.WalkSpeedEnabled = enabled == true end
		if val ~= nil then State.WalkSpeedValue = tonumber(val) or State.WalkSpeedValue end
		local _, hum = Core.GetCharacterParts(nil, true)
		if hum and State.WalkSpeedEnabled then
			hum.WalkSpeed = State.WalkSpeedValue
		end
	end

	function M.SyncServerWalkSpeed(val)
		local r = Core.GetRemote("Character", "ChangePlayerWalkSpeed")
		return Core.SafeFire(r, LocalPlayer(), tonumber(val) or State.WalkSpeedValue)
	end

	function M.SetFly(enabled, speed)
		State.FlyEnabled = enabled == true
		if speed then State.FlySpeed = tonumber(speed) or State.FlySpeed end
		if not State.FlyEnabled then
			if FlyObjs.conn then FlyObjs.conn:Disconnect(); FlyObjs.conn = nil end
			if FlyObjs.bv then pcall(FlyObjs.bv.Destroy, FlyObjs.bv); FlyObjs.bv = nil end
			if FlyObjs.bg then pcall(FlyObjs.bg.Destroy, FlyObjs.bg); FlyObjs.bg = nil end
			local _, hum = Core.GetCharacterParts(nil, true)
			if hum then hum.PlatformStand = false end
			return
		end
		local _, hum, hrp = Core.GetCharacterParts()
		if not hum or not hrp then return end
		local bv = Instance.new("BodyVelocity")
		bv.MaxForce = Vector3.new(9e9, 9e9, 9e9)
		bv.Velocity = Vector3.zero
		bv.Parent = hrp
		local bg = Instance.new("BodyGyro")
		bg.MaxTorque = Vector3.new(9e9, 9e9, 9e9)
		bg.P = 9e4
		bg.CFrame = hrp.CFrame
		bg.Parent = hrp
		FlyObjs.bv, FlyObjs.bg = bv, bg
		FlyObjs.conn = RunService.RenderStepped:Connect(function()
			if not State.FlyEnabled then return end
			local _, cHum, cHrp = Core.GetCharacterParts()
			local cam = Workspace.CurrentCamera
			if not cHum or not cHrp or not cam then return end
			cHum.PlatformStand = true
			local dir = Vector3.zero
			if UserInputService:IsKeyDown(Enum.KeyCode.W) then dir += cam.CFrame.LookVector end
			if UserInputService:IsKeyDown(Enum.KeyCode.S) then dir -= cam.CFrame.LookVector end
			if UserInputService:IsKeyDown(Enum.KeyCode.A) then dir -= cam.CFrame.RightVector end
			if UserInputService:IsKeyDown(Enum.KeyCode.D) then dir += cam.CFrame.RightVector end
			if UserInputService:IsKeyDown(Enum.KeyCode.Space) then dir += Vector3.new(0, 1, 0) end
			if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) then dir -= Vector3.new(0, 1, 0) end
			if dir.Magnitude == 0 and cHum.MoveDirection.Magnitude > 0.05 then
				dir = cHum.MoveDirection
			end
			bv.Velocity = dir.Magnitude > 0 and (dir.Unit * State.FlySpeed) or Vector3.zero
			bg.CFrame = cam.CFrame
		end)
	end

	function M.SetInfJump(enabled) State.InfJump = enabled == true end
	function M.SetNoClip(enabled) State.NoClip = enabled == true; Core.SetNoClip("Player", State.NoClip) end
	function M.SetAntiAFK(enabled) State.AntiAFK = enabled == true end

	local function ensureESPFolder()
		if ESPFolder and ESPFolder.Parent then return ESPFolder end
		local container = Core.GetSafeUiParent()
		local f = Instance.new("Folder")
		f.Name = "__OmniX_ESP"
		f.Parent = container
		ESPFolder = f
		return f
	end

	local function clearESP()
		for inst, rec in pairs(ESPCache) do
			if rec.gui then pcall(rec.gui.Destroy, rec.gui) end
			if rec.hl then pcall(rec.hl.Destroy, rec.hl) end
			ESPCache[inst] = nil
		end
	end

	local function updateESPLoop()
		if not (State.EspEnemies or State.EspBosses or State.EspNPCs or State.EspPlayers) then
			if next(ESPCache) ~= nil then clearESP() end
			return
		end
		local _, _, myHrp = Core.GetCharacterParts(nil, true)
		local origin = myHrp and myHrp.Position or Vector3.zero
		local wanted = {}
		local folder = ensureESPFolder()

		local function mark(model, labelText, color)
			local r = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart")
			if not r then return end
			local dist = (r.Position - origin).Magnitude
			if dist > State.EspMaxDistance then return end
			wanted[model] = true
			local rec = ESPCache[model]
			if not rec then
				local bb = Instance.new("BillboardGui")
				bb.Size = UDim2.fromOffset(140, 28)
				bb.AlwaysOnTop = true
				bb.StudsOffset = Vector3.new(0, 3.2, 0)
				bb.Adornee = r
				bb.Parent = folder
				local tl = Instance.new("TextLabel")
				tl.Size = UDim2.fromScale(1, 1)
				tl.BackgroundTransparency = 1
				tl.TextColor3 = color
				tl.TextStrokeTransparency = 0.2
				tl.Font = Enum.Font.GothamBold
				tl.TextSize = 12
				tl.Parent = bb
				local hl = Instance.new("Highlight")
				hl.FillColor = color
				hl.FillTransparency = 0.72
				hl.OutlineColor = color
				hl.Adornee = model
				hl.Parent = folder
				rec = { gui = bb, lbl = tl, hl = hl }
				ESPCache[model] = rec
			end
			rec.lbl.Text = string.format("%s [%dm]", labelText, math.floor(dist))
		end

		if State.EspEnemies or State.EspBosses then
			local ef = Workspace:FindFirstChild("Enemys")
			if ef then
				for _, child in ipairs(ef:GetChildren()) do
					local mdl = Core.ResolveEnemyModel(child)
					if mdl then
						local hum = mdl:FindFirstChildOfClass("Humanoid")
						if hum and hum.Health > 0 then
							local _, isBoss = Core.IsDummyOrBoss(mdl)
							if (isBoss and State.EspBosses) or (not isBoss and State.EspEnemies) then
								mark(mdl, mdl.Name, isBoss and Color3.fromRGB(255, 85, 85) or Color3.fromRGB(250, 204, 21))
							end
						end
					end
				end
			end
		end
		if State.EspPlayers then
			local lp = LocalPlayer()
			for _, p in ipairs(Players:GetPlayers()) do
				if p ~= lp and p.Character then
					mark(p.Character, p.Name, Color3.fromRGB(56, 189, 248))
				end
			end
		end
		if State.EspNPCs then
			local chests = Workspace:FindFirstChild("Chests") or Workspace:FindFirstChild("Baus")
			if chests then
				for _, item in ipairs(chests:GetChildren()) do
					if item:IsA("Model") or item:IsA("BasePart") then
						mark(item, "Chest: " .. item.Name, Color3.fromRGB(34, 197, 94))
					end
				end
			end
		end
		for inst, rec in pairs(ESPCache) do
			if not wanted[inst] or not inst.Parent then
				if rec.gui then pcall(rec.gui.Destroy, rec.gui) end
				if rec.hl then pcall(rec.hl.Destroy, rec.hl) end
				ESPCache[inst] = nil
			end
		end
	end

	function M.Rejoin()
		return pcall(TeleportService.TeleportToPlaceInstance, TeleportService, game.PlaceId, game.JobId, LocalPlayer())
	end

	function M.ServerHop()
		local ok, err = pcall(function()
			local url = string.format("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100", game.PlaceId)
			local okG, raw = Core.HttpGet(url)
			if not okG or not raw then error("HTTP failed") end
			local data = HttpService:JSONDecode(raw)
			for _, srv in ipairs(data.data or {}) do
				if srv.id ~= game.JobId and (srv.playing or 0) < (srv.maxPlayers or 99) then
					TeleportService:TeleportToPlaceInstance(game.PlaceId, srv.id, LocalPlayer())
					return
				end
			end
			error("No available server")
		end)
		return ok, err
	end

	function M.ProbeAdminConsole()
		local lp = LocalPlayer()
		local rk = lp:FindFirstChild("Rank")
		local ok, payload = Core.SafeInvoke(Core.GetRemote("Admin", "ConsoleData"))
		return (rk and tostring(rk.Value) or "Regular"), ok, payload
	end

	function M.Init()
		State.Initialized = true
		return M
	end

	function M.Start()
		if State.Running then return M end
		State.Running = true
		local lastEsp, lastMastery = 0, 0
		table.insert(State.Connections, RunService.Heartbeat:Connect(function()
			local lp = LocalPlayer()
			local char, hum = Core.GetCharacterParts(lp, true)
			if State.InfStamina then
				local st = Core.ResolvePath(lp, "atributos", "Temporary", "Stamina")
				if st and st:IsA("NumberValue") then st.Value = 100 end
			end
			if State.AntiStun and char then
				for _, a in ipairs({ "Stun", "Stuned" }) do
					if char:GetAttribute(a) == true then pcall(char.SetAttribute, char, a, false) end
				end
			end
			if hum and State.WalkSpeedEnabled and hum.WalkSpeed ~= State.WalkSpeedValue then
				hum.WalkSpeed = State.WalkSpeedValue
			end
			local now = os.clock()
			if now - lastEsp >= 0.35 then
				lastEsp = now
				updateESPLoop()
			end
			if State.AutoMasteryEnabled and (now - lastMastery) >= (State.MasteryInterval or 0.15) then
				lastMastery = now
				task.spawn(M.runAutoMasteryStep)
			end
		end))
		table.insert(State.Connections, UserInputService.JumpRequest:Connect(function()
			if State.InfJump then
				local _, hum = Core.GetCharacterParts()
				if hum then hum:ChangeState(Enum.HumanoidStateType.Jumping) end
			end
		end))
		table.insert(State.Connections, LocalPlayer().Idled:Connect(function()
			if State.AntiAFK and VirtualUser then
				pcall(function()
					VirtualUser:CaptureController()
					VirtualUser:ClickButton2(Vector2.new())
				end)
			end
		end))
		return M
	end

	function M.Stop()
		State.Running = false
		State.AutoMasteryEnabled = false
		StaminaHookActive = false
		M.SetFly(false)
		M.SetNoClip(false)
		clearESP()
		if ESPFolder then pcall(ESPFolder.Destroy, ESPFolder); ESPFolder = nil end
		for _, c in ipairs(State.Connections) do pcall(c.Disconnect, c) end
		table.clear(State.Connections)
	end

	return M
end)()

--------------------------------------------------------------------------------
-- Module 4: WindUI Boot, 6 Merged Tabs, Strictly 3 Sliders & OmniX_Settings Sync
--------------------------------------------------------------------------------
local function bootOmniXHub()
	local globalEnv = (type(getgenv) == "function" and getgenv()) or (type(shared) == "table" and shared) or _G
	if type(globalEnv) == "table" and type(globalEnv.__OMNIX_HUB_CLEANUP) == "function" then
		pcall(globalEnv.__OMNIX_HUB_CLEANUP)
		globalEnv.__OMNIX_HUB_CLEANUP = nil
		task.wait(0.45)
	end

	local cloneref = Core.Cloneref
	local Players = Core.Players
	local RunService = Core.RunService
	local LocalPlayer = Core.GetLocalPlayer()

	-- Load strictly from OmniX_Settings/config.json before UI creation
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
			"https://github.com/Footagesus/WindUI/releases/latest/download/main.lua",
			"https://github.com/Footagesus/WindUI/releases/download/1.6.66/main.lua",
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

	-- Block WindUI folder creation during load + CreateWindow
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
	local winW = math.clamp(math.floor(vp.X * (isMobile and 0.86 or 0.60)), 360, 740)
	local winH = math.clamp(math.floor(vp.Y * (isMobile and 0.82 or 0.72)), 250, 500)
	local sideW = (isMobile or winW < 520) and 136 or 172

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
		pcall(WindUI.SetTheme, WindUI, SettingsStore.Get("Theme", "OmniDark"))
	end

	local UIState = {
		Alive = true,
		NotifyEnabled = SettingsStore.Get("NotifyEnabled", true),
		UseSkillDuringFarm = SettingsStore.Get("UseSkillDuringFarm", false),
		SelectedTeleportLandmark = nil,
		SelectedTeleportSafeZone = nil,
		SelectedStorySpot = "MaxRV",
		SelectedItemId = "",
		SelectedTargetPlayerName = "",
		SelectedQuestGiver = "Max",
		PromoCode = "",
		CustomAmount = "100",
		SelectedStressMode = "Inventoria",
		StressLoopEnabled = false,
		MasterControlSlot = tonumber(SettingsStore.Get("MasterControlSlot", "1")) or 1,
		SelectedLoadoutSlot = "1",
		SelectedLoadoutAttack = "",
	}

	Combat.Init()
	Combat.Start()
	FarmRaid.Init({
		AttackCallback = function(targetModel, rootPart)
			Combat.PulseAttackOnce(targetModel, rootPart)
			if UIState.UseSkillDuringFarm then
				Combat.PulseSkillsOnce()
			end
		end,
	})
	MasteryExtras.Init()
	MasteryExtras.Start()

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
		Folder = nil, -- Never let WindUI create extra folders
		Size = UDim2.fromOffset(winW, winH),
		MinSize = Vector2.new(360, 240),
		MaxSize = Vector2.new(850, 560),
		SideBarWidth = sideW,
		Theme = SettingsStore.Get("Theme", "OmniDark"),
		Transparent = false,
		Acrylic = false,
		Resizable = true,
		AutoScale = true,
		HideSearchBar = false,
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
		pcall(FarmRaid.Cleanup)
		pcall(MasteryExtras.Stop)
		Core.SetNoClip(nil, false)
		clearStaleWindUIState()
		if type(globalEnv) == "table" then globalEnv.__OMNIX_HUB_CLEANUP = nil end
		return
	end
	resetTabModule(Window.TabModule, false)

	local function notify(title, content, icon, duration)
		if UIState.NotifyEnabled and type(WindUI.Notify) == "function" then
			pcall(WindUI.Notify, { Title = title, Content = content, Icon = icon or "info", Duration = duration or 3 })
		end
	end

	local ActiveThreads = {}
	local ActiveConns = {}
	local function runAsyncAction(label, fn, timeoutSec)
		local th = task.spawn(function()
			local done, ok, err = false, false, nil
			local worker = task.spawn(function()
				ok, err = pcall(fn)
				done = true
			end)
			local t0 = os.clock()
			while not done and UIState.Alive and os.clock() - t0 < (timeoutSec or 8) do
				task.wait(0.05)
			end
			if not done then
				pcall(task.cancel, worker)
				notify(label, "Timed out.", "clock", 2.5)
			elseif not ok then
				notify(label, tostring(err), "alert-triangle", 3)
			end
		end)
		table.insert(ActiveThreads, th)
	end

	local function cleanShutdown()
		if not UIState.Alive then return end
		UIState.Alive = false
		UIState.StressLoopEnabled = false
		SettingsStore.Save()
		for _, c in ipairs(ActiveConns) do pcall(c.Disconnect, c) end
		table.clear(ActiveConns)
		for _, th in ipairs(ActiveThreads) do pcall(task.cancel, th) end
		table.clear(ActiveThreads)
		pcall(Combat.Destroy)
		pcall(FarmRaid.Cleanup)
		pcall(MasteryExtras.Stop)
		Core.SetNoClip(nil, false)
		clearStaleWindUIState()
		if type(globalEnv) == "table" then globalEnv.__OMNIX_HUB_CLEANUP = nil end
	end

	if type(globalEnv) == "table" then globalEnv.__OMNIX_HUB_CLEANUP = cleanShutdown end
	if type(Window.OnDestroy) == "function" then pcall(Window.OnDestroy, Window, cleanShutdown) end

	-- Unified UI builders wired directly to SettingsStore + instant startup apply
	local function addSavedToggle(sec, key, cfg)
		local initVal = SettingsStore.Get(key, cfg.Default == true) == true
		if cfg.Apply then pcall(cfg.Apply, initVal) end
		local widget
		widget = sec:Toggle({
			Title = cfg.Title,
			Desc = cfg.Desc,
			Value = initVal,
			Callback = function(v)
				local b = (v == true)
				if cfg.Apply then pcall(cfg.Apply, b) end
				SettingsStore.RecordChange(key, b, widget)
			end,
		})
		SettingsStore.RegisterBinding(key, {
			Widget = widget,
			Default = cfg.Default == true,
			ApplyEffect = cfg.Apply,
			ApplyToWidget = function(v) pcall(widget.Set, widget, v == true, false) end,
		})
		return widget
	end

	local function addSavedDropdown(sec, key, cfg)
		local initVal = SettingsStore.Get(key, cfg.Default)
		if initVal ~= nil and cfg.Apply then pcall(cfg.Apply, initVal) end
		local widget
		widget = sec:Dropdown({
			Title = cfg.Title,
			Values = cfg.Values,
			Value = initVal,
			Multi = cfg.Multi,
			AllowNone = cfg.AllowNone,
			Callback = function(v)
				if cfg.Apply then pcall(cfg.Apply, v) end
				SettingsStore.RecordChange(key, v, widget)
			end,
		})
		SettingsStore.RegisterBinding(key, {
			Widget = widget,
			Default = cfg.Default,
			ApplyEffect = cfg.Apply,
			ApplyToWidget = function(v)
				if v ~= nil and type(widget.Select) == "function" then
					pcall(widget.Select, widget, v)
				end
			end,
		})
		return widget
	end

	local function addSavedSlider(sec, key, cfg)
		local initNum = tonumber(SettingsStore.Get(key, cfg.Default)) or cfg.Default
		initNum = math.clamp(initNum, cfg.Min, cfg.Max)
		if cfg.Apply then pcall(cfg.Apply, initNum) end
		local widget
		widget = sec:Slider({
			Title = cfg.Title,
			Desc = cfg.Desc,
			Step = cfg.Step or 1,
			Value = { Min = cfg.Min, Max = cfg.Max, Default = initNum },
			Callback = function(v)
				local num = tonumber(v) or cfg.Default
				if cfg.Apply then pcall(cfg.Apply, num) end
				SettingsStore.RecordChange(key, num, widget)
			end,
		})
		SettingsStore.RegisterBinding(key, {
			Widget = widget,
			Default = cfg.Default,
			ApplyEffect = cfg.Apply,
			ApplyToWidget = function(v)
				if type(widget.Set) == "function" then
					pcall(widget.Set, widget, tonumber(v) or cfg.Default)
				end
			end,
		})
		return widget
	end

	local function sortedKeys(tbl)
		local keys = {}
		for k in pairs(tbl) do table.insert(keys, k) end
		table.sort(keys)
		return keys
	end

	local TelemetryRefs = {}

	-- Tab 1: Home
	local function buildHomeTab()
		local tab = Window:Tab({ Title = "Home", Icon = "home" })
		local infoSec = tab:Section({ Title = "Overview & Live Telemetry", Icon = "activity", Box = true, Opened = true })
		TelemetryRefs.HomeStatus = infoSec:Paragraph({ Title = "OmniX Status", Desc = "Loading..." })
		infoSec:Button({
			Title = "Refresh Telemetry",
			Icon = "refresh-cw",
			Callback = function()
				if TelemetryRefs.RefreshNow then TelemetryRefs.RefreshNow() end
			end,
		})

		local quickSec = tab:Section({ Title = "Quick Master Switches & Presets", Icon = "zap", Box = true, Opened = true })
		quickSec:Button({
			Title = "Enable Max DPS + Auto Farm Preset",
			Icon = "flame",
			Callback = function()
				SettingsStore.SetBoundValue("KillAuraEnabled", true)
				SettingsStore.SetBoundValue("ZeroSecPhysicsKill", true)
				SettingsStore.SetBoundValue("FastAttackEnabled", true)
				SettingsStore.SetBoundValue("AttackMode", "All")
				SettingsStore.SetBoundValue("BypassClientLocks", true)
				SettingsStore.SetBoundValue("MultiHitEnabled", true)
				SettingsStore.SetBoundValue("AutoFarmEnabled", true)
				notify("Preset", "Max DPS + Auto Farm enabled.", "flame", 2.5)
			end,
		})
		quickSec:Button({
			Title = "Disable All Loops",
			Icon = "square",
			Callback = function()
				for _, k in ipairs({
					"KillAuraEnabled", "FastAttackEnabled", "AutoSkillsEnabled",
					"AutoFarmEnabled", "AutoRaidEnabled", "AutoWorldBoss",
					"AutoTeamEvent", "AutoQuestEnabled", "AutoMasteryEnabled",
				}) do
					SettingsStore.SetBoundValue(k, false)
				end
				notify("Stopped", "All active automation paused.", "power", 2)
			end,
		})
		addSavedToggle(quickSec, "KillAuraEnabled", {
			Title = "Kill Aura (0s + Burst)",
			Default = false,
			Apply = function(v) Combat.Config({ KillAura = { Enabled = v } }) end,
		})
		addSavedToggle(quickSec, "FastAttackEnabled", {
			Title = "Fast Attack",
			Default = false,
			Apply = function(v) Combat.Config({ FastAttack = { Enabled = v } }) end,
		})
		addSavedToggle(quickSec, "AutoFarmEnabled", {
			Title = "Auto Farm",
			Default = false,
			Apply = function(v) FarmRaid.Configure({ FarmEnabled = v }) end,
		})
		addSavedToggle(quickSec, "AutoRaidEnabled", {
			Title = "Auto Raid",
			Default = false,
			Apply = function(v) FarmRaid.Configure({ AutoRaidEnabled = v }) end,
		})
		addSavedToggle(quickSec, "AutoMasteryEnabled", {
			Title = "Auto Mastery Farm",
			Default = false,
			Apply = function(v) MasteryExtras.Config.AutoMasteryEnabled = v end,
		})
		return tab
	end

	-- Tab 2: Combat
	local function buildCombatTab()
		local tab = Window:Tab({ Title = "Combat", Icon = "swords" })

		local kaSec = tab:Section({ Title = "Kill Aura (0s Physics + Max-DPS)", Icon = "crosshair", Box = true, Opened = true })
		addSavedToggle(kaSec, "KillAuraEnabled", {
			Title = "Kill Aura Enabled",
			Default = false,
			Apply = function(v) Combat.Config({ KillAura = { Enabled = v } }) end,
		})
		addSavedToggle(kaSec, "ZeroSecPhysicsKill", {
			Title = "0s Network-Ownership Physics Kill",
			Desc = "Void-drops & breaks joints on unanchored network-owned NPCs",
			Default = true,
			Apply = function(v) Combat.Config({ KillAura = { ZeroSecPhysicsKill = v } }) end,
		})
		-- Slider 1 of 3
		addSavedSlider(kaSec, "KillAuraRange", {
			Title = "Kill Aura Range",
			Min = 10, Max = 120, Default = 60, Step = 1,
			Apply = function(v) Combat.Config({ KillAura = { Range = v } }) end,
		})
		addSavedDropdown(kaSec, "AttackMode", {
			Title = "Attack Source Mode",
			Values = { "Auto", "All", "Punch", "Sword", "Gun" },
			Default = "Auto",
			Apply = function(v) Combat.Config({ FastAttack = { Mode = v } }) end,
		})
		addSavedDropdown(kaSec, "KillAuraPriority", {
			Title = "Target Priority",
			Values = { "Closest", "LowestHealth", "BossFirst" },
			Default = "Closest",
			Apply = function(v) Combat.Config({ KillAura = { Priority = v } }) end,
		})
		addSavedDropdown(kaSec, "KillAuraSnapMode", {
			Title = "Hover / Snap Mode",
			Values = { "Above", "Behind", "Teleport", "None" },
			Default = "Above",
			Apply = function(v) Combat.Config({ KillAura = { SnapMode = v } }) end,
		})
		addSavedToggle(kaSec, "KillAuraAutoSnap", {
			Title = "Snap to Target",
			Default = false,
			Apply = function(v) Combat.Config({ KillAura = { AutoSnap = v } }) end,
		})
		addSavedToggle(kaSec, "GunHeadshotCFrame", {
			Title = "Gun Headshot CFrame Aim + Ammo Refill",
			Default = true,
			Apply = function(v) Combat.Config({ KillAura = { AutoHeadshotCFrame = v } }) end,
		})
		addSavedToggle(kaSec, "KillAuraUseMagnet", {
			Title = "Force M1 Magnet & TargetLock",
			Default = true,
			Apply = function(v) Combat.Config({ KillAura = { UseMagnetSync = v, AutoLockTarget = v } }) end,
		})
		addSavedToggle(kaSec, "KillAuraNoClip", {
			Title = "NoClip During Aura",
			Default = false,
			Apply = function(v) Combat.Config({ KillAura = { NoClipDuringAura = v } }) end,
		})
		addSavedToggle(kaSec, "TargetEnemies", { Title = "Target Enemies", Default = true, Apply = function(v) Combat.Config({ KillAura = { TargetEnemies = v } }) end })
		addSavedToggle(kaSec, "TargetBosses", { Title = "Target Bosses", Default = true, Apply = function(v) Combat.Config({ KillAura = { TargetBosses = v } }) end })
		addSavedToggle(kaSec, "TargetDummy", { Title = "Target Dummies", Default = false, Apply = function(v) Combat.Config({ KillAura = { TargetDummy = v } }) end })
		addSavedToggle(kaSec, "TargetPlayers", { Title = "Target Players (PvP)", Default = false, Apply = function(v) Combat.Config({ KillAura = { TargetPlayers = v } }) end })
		kaSec:Button({ Title = "Single Burst Pulse", Icon = "zap", Callback = Combat.PulseAttackOnce })

		local faSec = tab:Section({ Title = "Fast Attack & Auto Skills", Icon = "flame", Box = true, Opened = true })
		addSavedToggle(faSec, "FastAttackEnabled", {
			Title = "Fast Attack (0.02s Cadence)",
			Default = false,
			Apply = function(v) Combat.Config({ FastAttack = { Enabled = v } }) end,
		})
		addSavedToggle(faSec, "MultiHitEnabled", {
			Title = "Multi-Hit Sweep (5x AoE Burst)",
			Default = true,
			Apply = function(v) Combat.Config({ MultiHit = { Enabled = v } }) end,
		})
		addSavedToggle(faSec, "AutoEquipWeapon", {
			Title = "Auto-Equip Selected Weapon",
			Default = true,
			Apply = function(v) Combat.Config({ FastAttack = { AutoEquipWeapon = v } }) end,
		})
		addSavedToggle(faSec, "BypassClientLocks", {
			Title = "Bypass Client Locks & CooldownService",
			Default = true,
			Apply = function(v)
				Combat.Config({ FastAttack = { BypassClientDebounce = v, ClearCooldownService = v, ClientNoCooldowns = v } })
				MasteryExtras.SetNoCooldowns(v)
			end,
		})
		addSavedToggle(faSec, "AutoSkillsEnabled", {
			Title = "Auto Skills (Z/X/C/V/F)",
			Default = false,
			Apply = function(v) Combat.Config({ AutoSkill = { Enabled = v }, KillAura = { TriggerAutoSkill = v } }) end,
		})
		addSavedDropdown(faSec, "SkillSlots", {
			Title = "Skill Keys",
			Values = { "Z", "X", "C", "V", "F" },
			Multi = true,
			AllowNone = true,
			Default = { "Z", "X", "C", "V", "F" },
			Apply = function(sel)
				local map = { Z = false, X = false, C = false, V = false, F = false }
				if type(sel) == "table" then
					for _, k in ipairs(sel) do if map[k] ~= nil then map[k] = true end end
				end
				Combat.Config({ AutoSkill = { Slots = map } })
			end,
		})
		addSavedToggle(faSec, "UseAlienSkills", { Title = "Alien Skills", Default = true, Apply = function(v) Combat.Config({ AutoSkill = { UseAlienSkills = v } }) end })
		addSavedToggle(faSec, "UseSwordSpecial", { Title = "Sword Special", Default = true, Apply = function(v) Combat.Config({ AutoSkill = { UseSwordSpecial = v } }) end })
		addSavedToggle(faSec, "UseGrimoireSkills", { Title = "Grimoire Skills", Default = true, Apply = function(v) Combat.Config({ AutoSkill = { UseGrimoireSkills = v } }) end })
		faSec:Button({ Title = "Pulse Skills Once", Icon = "sparkles", Callback = Combat.PulseSkillsOnce })

		return tab
	end

	-- Tab 3: Farm & Raid
	local function buildFarmRaidTab()
		local tab = Window:Tab({ Title = "Farm & Raid", Icon = "bot" })
		local fSec = tab:Section({ Title = "Auto Farm & Quests", Icon = "bot", Box = true, Opened = true })
		TelemetryRefs.FarmStatus = fSec:Paragraph({ Title = "Farm & Raid Status", Desc = "Idle" })
		addSavedToggle(fSec, "AutoFarmEnabled", { Title = "Auto Farm Mobs", Default = false, Apply = function(v) FarmRaid.Configure({ FarmEnabled = v }) end })
		addSavedToggle(fSec, "UseSkillDuringFarm", { Title = "Cast Skills While Farming", Default = false, Apply = function(v) UIState.UseSkillDuringFarm = v end })
		addSavedToggle(fSec, "AutoQuestEnabled", { Title = "Auto Quest Progression", Default = false, Apply = function(v) FarmRaid.Configure({ AutoQuest = v }) end })
		addSavedToggle(fSec, "AutoDialogues", { Title = "Auto Skip Dialogues", Default = true, Apply = function(v) FarmRaid.Configure({ AutoDialogues = v }) end })

		local qKeys = sortedKeys(FarmRaid.Data.QuestGivers)
		addSavedDropdown(fSec, "SelectedQuestGiver", {
			Title = "Quest Giver",
			Values = qKeys,
			Default = "Max",
			Apply = function(v) UIState.SelectedQuestGiver = v end,
		})
		fSec:Button({
			Title = "Talk Selected Quest Giver",
			Icon = "message-circle",
			Callback = function()
				runAsyncAction("Quest Giver", function()
					FarmRaid.TalkQuestGiver(UIState.SelectedQuestGiver)
					task.wait(0.2)
					FarmRaid.ChooseDialogue(1)
				end)
			end,
		})

		local evSec = tab:Section({ Title = "World Bosses, Events & Story", Icon = "crown", Box = true, Opened = true })
		local bossValues = { "All" }
		for _, b in ipairs(FarmRaid.Data.WorldBosses) do table.insert(bossValues, b.Name) end
		addSavedDropdown(evSec, "SelectedBossKey", {
			Title = "Target World Boss",
			Values = bossValues,
			Default = "All",
			Apply = function(v) FarmRaid.Configure({ SelectedBossKey = v }) end,
		})
		addSavedToggle(evSec, "AutoWorldBoss", { Title = "Auto World Bosses (13 Bosses)", Default = false, Apply = function(v) FarmRaid.Configure({ AutoWorldBoss = v }) end })

		local evValues = { "All" }
		for _, ev in ipairs(FarmRaid.Data.TeamEvents) do table.insert(evValues, ev.Name) end
		addSavedDropdown(evSec, "SelectedTeamEventId", {
			Title = "Target Team Event",
			Values = evValues,
			Default = "All",
			Apply = function(v) FarmRaid.Configure({ SelectedTeamEventId = v }) end,
		})
		addSavedToggle(evSec, "AutoTeamEvent", { Title = "Auto Team Events (11 Events)", Default = false, Apply = function(v) FarmRaid.Configure({ AutoTeamEvent = v }) end })
		addSavedToggle(evSec, "AutoChests", { Title = "Auto Collect Chests", Default = false, Apply = function(v) FarmRaid.Configure({ AutoChests = v }) end })
		addSavedToggle(evSec, "AutoBezelCharms", { Title = "Auto Bezel Charms (5 Planets)", Default = false, Apply = function(v) FarmRaid.Configure({ AutoBezelCharms = v }) end })
		addSavedToggle(evSec, "AutoMaxRV", { Title = "Auto Story: Max RV", Default = false, Apply = function(v) FarmRaid.Configure({ AutoMaxRV = v }) end })
		addSavedToggle(evSec, "AutoMercado", { Title = "Auto Story: Supermarket", Default = false, Apply = function(v) FarmRaid.Configure({ AutoMercado = v }) end })
		addSavedToggle(evSec, "AutoIncendio", { Title = "Auto Story: Building Fire", Default = false, Apply = function(v) FarmRaid.Configure({ AutoIncendio = v }) end })
		addSavedToggle(evSec, "AutoAnimoAndAssalto", { Title = "Auto Story: Dr. Animo", Default = false, Apply = function(v) FarmRaid.Configure({ AutoAnimoAndAssalto = v }) end })

		local raidSec = tab:Section({ Title = "Auto Raid (21 Missions)", Icon = "shield", Box = true, Opened = true })
		local missionKeys = sortedKeys(FarmRaid.Data.Missions)
		addSavedDropdown(raidSec, "SelectedMission", {
			Title = "Raid Mission",
			Values = missionKeys,
			Default = "Drones_1",
			Apply = function(v) FarmRaid.Configure({ SelectedMission = v }) end,
		})
		addSavedDropdown(raidSec, "SessionMode", {
			Title = "Session Mode",
			Values = { "Private", "Public" },
			Default = "Private",
			Apply = function(v) FarmRaid.Configure({ SessionMode = v }) end,
		})
		addSavedDropdown(raidSec, "AutoEndAction", {
			Title = "End Screen Action",
			Values = { "Replay", "Return", "None" },
			Default = "Replay",
			Apply = function(v) FarmRaid.Configure({ AutoEndAction = v }) end,
		})
		addSavedToggle(raidSec, "AutoRaidEnabled", { Title = "Auto Raid Full Loop", Default = false, Apply = function(v) FarmRaid.Configure({ AutoRaidEnabled = v }) end })
		addSavedToggle(raidSec, "AutoHostStart", { Title = "Auto Start Host", Default = true, Apply = function(v) FarmRaid.Configure({ AutoHostStart = v }) end })
		addSavedToggle(raidSec, "AutoClearEnemies", { Title = "Auto Clear Enemies", Default = true, Apply = function(v) FarmRaid.Configure({ AutoClearEnemies = v }) end })
		addSavedToggle(raidSec, "AutoClearObjectives", { Title = "Auto Interact Objectives", Default = true, Apply = function(v) FarmRaid.Configure({ AutoClearObjectives = v }) end })
		raidSec:Button({ Title = "Queue Selected Raid Now", Icon = "play", Callback = function() runAsyncAction("Queue Raid", function() FarmRaid.QueueMission() end) end })
		raidSec:Button({ Title = "Teleport to Selected Raid Entrance", Icon = "map-pin", Callback = function() FarmRaid.TeleportTo(FarmRaid.Config.SelectedMission) end })
		raidSec:Button({ Title = "Start Hosted Raid", Icon = "zap", Callback = function() runAsyncAction("Start Raid", function() FarmRaid.StartHostedMission() end) end })
		raidSec:Button({ Title = "Vote End / Replay", Icon = "rotate-cw", Callback = function() runAsyncAction("Vote End", function() FarmRaid.VoteEndMission() end) end })

		return tab
	end

	-- Tab 4: Mastery & Economy
	local function buildMasteryEconTab()
		local tab = Window:Tab({ Title = "Mastery & Economy", Icon = "watch" })

		local mSec = tab:Section({ Title = "Alien Mastery & Omnitrix", Icon = "watch", Box = true, Opened = true })
		TelemetryRefs.MasteryStatus = mSec:Paragraph({ Title = "Omnitrix & Mastery", Desc = "Loading..." })
		local aliens = MasteryExtras.GetAllKnownAliens()
		if #aliens == 0 then aliens = { "heatblast", "xrl8", "fourarms", "diamond", "alienx" } end
		local alienDrop = addSavedDropdown(mSec, "SelectedAlien", {
			Title = "Select Alien (" .. #aliens .. "+)",
			Values = aliens,
			Default = aliens[1] or "heatblast",
			Apply = function(v) MasteryExtras.Config.SelectedAlien = v end,
		})
		mSec:Button({
			Title = "Refresh Alien List",
			Icon = "refresh-cw",
			Callback = function()
				local list = MasteryExtras.GetAllKnownAliens()
				if #list > 0 then alienDrop:Refresh(list) end
			end,
		})
		addSavedToggle(mSec, "AutoMasteryEnabled", { Title = "Auto Mastery Farm", Default = false, Apply = function(v) MasteryExtras.Config.AutoMasteryEnabled = v end })
		addSavedToggle(mSec, "AutoCycleAliens", { Title = "Auto Cycle Low-Mastery Aliens", Default = false, Apply = function(v) MasteryExtras.Config.AutoCycleAliens = v end })
		addSavedToggle(mSec, "AutoMorphKeep", { Title = "Auto Keep Morphed", Default = false, Apply = function(v) MasteryExtras.Config.AutoMorphKeep = v end })
		addSavedToggle(mSec, "AutoPositionForMastery", { Title = "Auto Position on Enemy", Default = false, Apply = function(v) MasteryExtras.Config.AutoPositionForMastery = v end })
		addSavedToggle(mSec, "AutoMasteryRemotePulse", { Title = "Auto Pulse Mastery_Up", Default = false, Apply = function(v) MasteryExtras.Config.AutoMasteryRemotePulse = v end })
		addSavedToggle(mSec, "AutoUnlockLoadouts", { Title = "Auto Unlock Loadouts", Default = false, Apply = function(v) MasteryExtras.Config.AutoUnlockLoadouts = v end })

		mSec:Button({ Title = "Morph Selected Alien", Icon = "sparkles", Callback = function() runAsyncAction("Morph", function() MasteryExtras.MorphAlien(MasteryExtras.Config.SelectedAlien) end) end })
		mSec:Button({ Title = "Unmorph", Icon = "user", Callback = function() runAsyncAction("Unmorph", MasteryExtras.Unmorph) end })
		mSec:Button({ Title = "Pulse Mastery Up Once", Icon = "trending-up", Callback = function() runAsyncAction("Mastery Up", function() MasteryExtras.PulseMasteryUp(MasteryExtras.Config.SelectedAlien) end) end })
		mSec:Button({ Title = "Unlock Selected Alien", Icon = "unlock", Callback = function() runAsyncAction("Unlock", function() MasteryExtras.UnlockAlien(MasteryExtras.Config.SelectedAlien) end) end })
		mSec:Button({ Title = "Unlock ALL Available Aliens", Icon = "key", Callback = function() runAsyncAction("Unlock All", function() notify("Omnitrix", "Unlocked " .. tostring(MasteryExtras.UnlockAllAvailableAliens()) .. " aliens", "check", 3) end, 25) end })
		mSec:Button({ Title = "Unlock All Attack Loadouts", Icon = "grid", Callback = function() runAsyncAction("Loadouts", function() MasteryExtras.UnlockAllAttackLoadouts(MasteryExtras.Config.SelectedAlien) end, 15) end })

		addSavedDropdown(mSec, "MasterControlSlot", {
			Title = "Master Control Slot",
			Values = { "1", "2", "3", "4", "5" },
			Default = "1",
			Apply = function(v) UIState.MasterControlSlot = tonumber(v) or 1 end,
		})
		mSec:Button({ Title = "Enable Master Control", Icon = "zap", Callback = function() runAsyncAction("MC Enable", function() MasteryExtras.SetMasterControl(true) end) end })
		mSec:Button({ Title = "Disable Master Control", Icon = "power", Callback = function() runAsyncAction("MC Disable", function() MasteryExtras.SetMasterControl(false) end) end })
		mSec:Button({ Title = "Bind Alien to MC Slot", Icon = "link", Callback = function() runAsyncAction("MC Bind", function() MasteryExtras.SetMasterControlKeybind(MasteryExtras.Config.SelectedAlien, UIState.MasterControlSlot) end) end })
		mSec:Button({ Title = "Reset Playlist", Icon = "rotate-ccw", Callback = function() runAsyncAction("Reset Playlist", MasteryExtras.ResetPlaylist) end })

		local ecSec = tab:Section({ Title = "Inventory, Rewards & Economy", Icon = "package", Box = true, Opened = true })
		TelemetryRefs.EconStatus = ecSec:Paragraph({ Title = "Money & Inventory", Desc = "Loading..." })
		local itemVals = { "(Refresh Inventory)" }
		local itemDrop = ecSec:Dropdown({
			Title = "Inventory Item",
			Values = itemVals,
			Value = itemVals[1],
			Callback = function(v)
				if v ~= "(Refresh Inventory)" then UIState.SelectedItemId = v end
			end,
		})
		ecSec:Button({ Title = "Equip Selected Item", Icon = "check", Callback = function() runAsyncAction("Equip", function() MasteryExtras.EquipItemById(UIState.SelectedItemId, true) end) end })
		ecSec:Button({ Title = "Unequip Selected Item", Icon = "x", Callback = function() runAsyncAction("Unequip", function() MasteryExtras.EquipItemById(UIState.SelectedItemId, false) end) end })
		ecSec:Button({ Title = "Claim Daily Reward", Icon = "calendar", Callback = function() runAsyncAction("Daily Reward", MasteryExtras.ClaimDailyReward) end })
		ecSec:Button({ Title = "Claim Group Reward", Icon = "users", Callback = function() runAsyncAction("Group Reward", MasteryExtras.ClaimGroupReward) end })
		ecSec:Input({ Title = "Promo Code", InputIcon = "ticket", Placeholder = "Enter code...", Value = "", Callback = function(txt) UIState.PromoCode = tostring(txt or ""):gsub("%s+", "") end })
		ecSec:Button({ Title = "Redeem Code", Icon = "gift", Callback = function() if UIState.PromoCode ~= "" then runAsyncAction("Redeem", function() MasteryExtras.RedeemCode(UIState.PromoCode) end) end end })

		ecSec:Input({ Title = "Transfer / Bank Amount", InputIcon = "dollar-sign", Placeholder = "100", Value = "100", Callback = function(txt) UIState.CustomAmount = tostring(txt or "100") end })
		local plrVals = {}
		for _, p in ipairs(Players:GetPlayers()) do if p ~= LocalPlayer then table.insert(plrVals, p.Name) end end
		if #plrVals == 0 then table.insert(plrVals, "(No Other Players)") end
		local plrDrop = ecSec:Dropdown({
			Title = "Target Player",
			Values = plrVals,
			Value = plrVals[1],
			Callback = function(v) UIState.SelectedTargetPlayerName = v end,
		})
		ecSec:Button({
			Title = "Refresh Inventory & Players",
			Icon = "refresh-cw",
			Callback = function()
				local names = {}
				for _, it in ipairs(MasteryExtras.GetInventorySnapshot()) do table.insert(names, it.id) end
				if #names == 0 then table.insert(names, "(Empty)") end
				itemDrop:Refresh(names)
				itemDrop:Select(names[1])
				UIState.SelectedItemId = names[1]
				local pNames = {}
				for _, p in ipairs(Players:GetPlayers()) do if p ~= LocalPlayer then table.insert(pNames, p.Name) end end
				if #pNames == 0 then table.insert(pNames, "(No Other Players)") end
				plrDrop:Refresh(pNames)
				plrDrop:Select(pNames[1])
				UIState.SelectedTargetPlayerName = pNames[1]
				if TelemetryRefs.RefreshNow then TelemetryRefs.RefreshNow() end
			end,
		})
		ecSec:Button({ Title = "Transfer Money", Icon = "send", Callback = function()
			local amt = tonumber(UIState.CustomAmount) or 100
			local t = Players:FindFirstChild(UIState.SelectedTargetPlayerName)
			if t then runAsyncAction("Transfer", function() MasteryExtras.TransferMoney(t, amt) end) end
		end })
		ecSec:Button({ Title = "Deposit Guild Bank", Icon = "landmark", Callback = function()
			local amt = tonumber(UIState.CustomAmount) or 100
			runAsyncAction("Guild Deposit", function() MasteryExtras.GuildBankDeposit(amt) end)
		end })
		ecSec:Button({ Title = "Pay Guild Bank to Player", Icon = "dollar-sign", Callback = function()
			local amt = tonumber(UIState.CustomAmount) or 100
			local t = Players:FindFirstChild(UIState.SelectedTargetPlayerName)
			if t then runAsyncAction("Guild Pay", function() MasteryExtras.GuildBankPay(t.UserId, amt) end) end
		end })

		addSavedDropdown(ecSec, "SelectedStressMode", {
			Title = "Burst Stress Test Routine",
			Values = { "Inventoria", "EquipSwap", "Trade", "Bank", "SpawnsRewards" },
			Default = "Inventoria",
			Apply = function(v) UIState.SelectedStressMode = v end,
		})
		ecSec:Button({
			Title = "Run Selected Burst Test (10x)",
			Icon = "activity",
			Callback = function()
				local amt = tonumber(UIState.CustomAmount) or 100
				local target = Players:FindFirstChild(UIState.SelectedTargetPlayerName)
				runAsyncAction("Burst Test", function()
					local mode = UIState.SelectedStressMode
					if mode == "Inventoria" then MasteryExtras.RunInventoriaStress(UIState.SelectedItemId, 10)
					elseif mode == "EquipSwap" then MasteryExtras.RunEquipStress(UIState.SelectedItemId, 10)
					elseif mode == "Trade" then MasteryExtras.RunTradeStress(UIState.SelectedItemId, amt, 10)
					elseif mode == "Bank" then MasteryExtras.RunBankTransferStress(target, amt, 10)
					else MasteryExtras.RunSpawnsAndRewardsStress(10) end
				end, 12)
			end,
		})
		return tab
	end

	-- Tab 5: World & Player
	local function buildWorldPlayerTab()
		local tab = Window:Tab({ Title = "World & Player", Icon = "map-pin" })

		local tpSec = tab:Section({ Title = "Teleports (46 Landmarks & Safe Zones)", Icon = "map-pin", Box = true, Opened = true })
		addSavedDropdown(tpSec, "TravelMethod", {
			Title = "Travel Method",
			Values = { "Instant", "Tween" },
			Default = "Instant",
			Apply = function(v) FarmRaid.Configure({ TravelMethod = v }) end,
		})
		local landmarks = sortedKeys(FarmRaid.Data.Teleports.IslandsAndLandmarks)
		UIState.SelectedTeleportLandmark = landmarks[1]
		tpSec:Dropdown({
			Title = "Island / Landmark (" .. #landmarks .. ")",
			Values = landmarks,
			Value = landmarks[1],
			Callback = function(v) UIState.SelectedTeleportLandmark = v end,
		})
		tpSec:Button({ Title = "Teleport to Landmark", Icon = "navigation", Callback = function() FarmRaid.TeleportTo(UIState.SelectedTeleportLandmark) end })

		local szNames = {}
		for _, sz in ipairs(FarmRaid.Data.SafeZones) do table.insert(szNames, sz.Zone_ID) end
		UIState.SelectedTeleportSafeZone = szNames[1]
		tpSec:Dropdown({
			Title = "Safe Zone",
			Values = szNames,
			Value = szNames[1],
			Callback = function(v) UIState.SelectedTeleportSafeZone = v end,
		})
		tpSec:Button({ Title = "Teleport to Safe Zone", Icon = "shield", Callback = function() FarmRaid.TeleportTo(UIState.SelectedTeleportSafeZone) end })

		local tpPlrs = {}
		for _, p in ipairs(Players:GetPlayers()) do if p ~= LocalPlayer then table.insert(tpPlrs, p.Name) end end
		if #tpPlrs == 0 then table.insert(tpPlrs, "(None)") end
		local tpPlrDrop = tpSec:Dropdown({
			Title = "Warp to Player",
			Values = tpPlrs,
			Value = tpPlrs[1],
			Callback = function(v) UIState.SelectedTargetPlayerName = v end,
		})
		tpSec:Button({ Title = "Refresh Players & Teleport", Icon = "users", Callback = function()
			local list = {}
			for _, p in ipairs(Players:GetPlayers()) do if p ~= LocalPlayer then table.insert(list, p.Name) end end
			if #list == 0 then table.insert(list, "(None)") end
			tpPlrDrop:Refresh(list)
			local t = Players:FindFirstChild(UIState.SelectedTargetPlayerName)
			if t and t ~= LocalPlayer then
				local _, _, r = Core.GetCharacterParts(t)
				if r then Core.TeleportTo(r.CFrame * CFrame.new(0, 2, 4)) end
			end
		end })

		local mvSec = tab:Section({ Title = "Movement & Player Buffs", Icon = "wind", Box = true, Opened = true })
		addSavedToggle(mvSec, "WalkSpeedEnabled", { Title = "Custom WalkSpeed", Default = false, Apply = function(v) MasteryExtras.SetWalkSpeed(v) end })
		-- Slider 2 of 3
		addSavedSlider(mvSec, "WalkSpeedValue", {
			Title = "WalkSpeed",
			Min = 16, Max = 200, Default = 36, Step = 1,
			Apply = function(v) MasteryExtras.SetWalkSpeed(nil, v) end,
		})
		mvSec:Button({ Title = "Sync Server WalkSpeed", Icon = "upload", Callback = function() MasteryExtras.SyncServerWalkSpeed() end })

		addSavedToggle(mvSec, "FlyEnabled", { Title = "Fly", Default = false, Apply = function(v) MasteryExtras.SetFly(v) end })
		-- Slider 3 of 3
		addSavedSlider(mvSec, "FlySpeed", {
			Title = "Fly Speed",
			Min = 20, Max = 300, Default = 90, Step = 1,
			Apply = function(v) MasteryExtras.Config.FlySpeed = v end,
		})
		addSavedToggle(mvSec, "InfStamina", { Title = "Infinite Stamina", Default = false, Apply = function(v) MasteryExtras.SetInfStamina(v) end })
		addSavedToggle(mvSec, "HookStaminaRemote", { Title = "Hook Remove_Stamina Remote", Default = false, Apply = function(v) MasteryExtras.Config.HookStaminaRemote = v; MasteryExtras.SetInfStamina(MasteryExtras.Config.InfStamina) end })
		addSavedToggle(mvSec, "AntiStun", { Title = "Anti-Stun", Default = false, Apply = function(v) MasteryExtras.SetAntiStun(v) end })
		addSavedToggle(mvSec, "PlayerNoClip", { Title = "NoClip", Default = false, Apply = function(v) MasteryExtras.SetNoClip(v) end })
		addSavedToggle(mvSec, "InfJump", { Title = "Infinite Jump", Default = false, Apply = function(v) MasteryExtras.SetInfJump(v) end })

		local espSec = tab:Section({ Title = "ESP & Server Utilities", Icon = "eye", Box = true, Opened = true })
		addSavedToggle(espSec, "EspEnemies", { Title = "Enemy ESP", Default = false, Apply = function(v) MasteryExtras.Config.EspEnemies = v end })
		addSavedToggle(espSec, "EspBosses", { Title = "Boss ESP", Default = false, Apply = function(v) MasteryExtras.Config.EspBosses = v end })
		addSavedToggle(espSec, "EspNPCs", { Title = "Chest / Interactable ESP", Default = false, Apply = function(v) MasteryExtras.Config.EspNPCs = v end })
		addSavedToggle(espSec, "EspPlayers", { Title = "Player ESP", Default = false, Apply = function(v) MasteryExtras.Config.EspPlayers = v end })
		addSavedToggle(espSec, "AntiAFK", { Title = "Anti-AFK (Anti-Idle)", Default = true, Apply = function(v) MasteryExtras.SetAntiAFK(v) end })
		espSec:Button({ Title = "Rejoin Current Server", Icon = "rotate-cw", Callback = function() runAsyncAction("Rejoin", MasteryExtras.Rejoin, 10) end })
		espSec:Button({ Title = "Server Hop (Best Server)", Icon = "globe", Callback = function() runAsyncAction("Server Hop", MasteryExtras.ServerHop, 12) end })
		espSec:Button({ Title = "Probe Admin Console", Icon = "terminal", Callback = function()
			runAsyncAction("Admin Probe", function()
				local rk, ok = MasteryExtras.ProbeAdminConsole()
				notify("Admin Probe", string.format("Rank=%s ConsoleData=%s", tostring(rk), tostring(ok)), "terminal", 3)
			end)
		end })

		return tab
	end

	-- Tab 6: Settings (Single Folder: OmniX_Settings)
	local function buildSettingsTab()
		local tab = Window:Tab({ Title = "Settings", Icon = "settings" })

		local cfgSec = tab:Section({ Title = "OmniX_Settings Storage (Single Folder)", Icon = "save", Box = true, Opened = true })
		TelemetryRefs.StorageStatus = cfgSec:Paragraph({
			Title = "Single-Folder Config",
			Desc = string.format("Path: %s | Mode: %s | %s",
				SettingsStore.FilePath,
				SettingsStore.HasFileSystem and "Executor FS" or "Studio Memory",
				SettingsStore.LastSaveStatus),
		})
		addSavedToggle(cfgSec, "__AutoSave", {
			Title = "Auto-Save Changes to OmniX_Settings/config.json",
			Default = true,
			Apply = function(v) SettingsStore.AutoSave = v == true end,
		})
		cfgSec:Button({
			Title = "Save Config Now",
			Icon = "save",
			Callback = function()
				SettingsStore.Save()
				if TelemetryRefs.RefreshNow then TelemetryRefs.RefreshNow() end
				notify("Settings", SettingsStore.LastSaveStatus, "check", 2.5)
			end,
		})
		cfgSec:Button({
			Title = "Reload Saved Config",
			Icon = "download",
			Callback = function()
				SettingsStore.Load()
				SettingsStore.ApplyAllToUI(false)
				if TelemetryRefs.RefreshNow then TelemetryRefs.RefreshNow() end
				notify("Settings", "Reloaded from " .. SettingsStore.FilePath, "refresh-cw", 2.5)
			end,
		})
		cfgSec:Button({
			Title = "Reset All Settings to Default",
			Icon = "trash-2",
			Callback = function()
				SettingsStore.ApplyAllToUI(true)
				if TelemetryRefs.RefreshNow then TelemetryRefs.RefreshNow() end
				notify("Settings", "Defaults restored & saved.", "rotate-ccw", 2.5)
			end,
		})

		local uiSec = tab:Section({ Title = "Appearance & Hub Controls", Icon = "sliders", Box = true, Opened = true })
		local themes = { "OmniDark" }
		if type(WindUI.GetThemes) == "function" then
			local okT, map = pcall(WindUI.GetThemes, WindUI)
			if okT and type(map) == "table" then
				for k in pairs(map) do
					if k ~= "OmniDark" then table.insert(themes, k) end
				end
				table.sort(themes)
			end
		end
		addSavedDropdown(uiSec, "Theme", {
			Title = "Theme",
			Values = themes,
			Default = "OmniDark",
			Apply = function(v)
				if type(v) == "string" and type(WindUI.SetTheme) == "function" then
					pcall(WindUI.SetTheme, WindUI, v)
				end
			end,
		})
		addSavedDropdown(uiSec, "ToggleKey", {
			Title = "Menu Toggle Key",
			Values = { "RightShift", "Insert", "K", "RightControl" },
			Default = "RightShift",
			Apply = function(v)
				local ok, code = pcall(function() return Enum.KeyCode[v] end)
				if ok and code and type(Window.SetToggleKey) == "function" then
					pcall(Window.SetToggleKey, Window, code)
				end
			end,
		})
		addSavedToggle(uiSec, "NotifyEnabled", {
			Title = "Show Status Notifications",
			Default = true,
			Apply = function(v) UIState.NotifyEnabled = v == true end,
		})
		uiSec:Button({ Title = "Unload & Destroy Hub UI", Icon = "power", Callback = cleanShutdown })

		return tab
	end

	-- Construct strictly 6 Tabs with IsApplying = true so initial Dropdown builds don't bypass __AutoSave = false
	SettingsStore.IsApplying = true
	local homeTab = buildHomeTab()
	buildCombatTab()
	buildFarmRaidTab()
	buildMasteryEconTab()
	buildWorldPlayerTab()
	buildSettingsTab()
	SettingsStore.IsApplying = false

	if type(homeTab.Select) == "function" then
		pcall(homeTab.Select, homeTab)
	elseif type(Window.SelectTab) == "function" then
		pcall(Window.SelectTab, Window, 1)
	end

	TelemetryRefs.RefreshNow = function()
		local cStat = Combat.GetStatus()
		local alien = MasteryExtras.GetActualAlien()
		local mastLvl = MasteryExtras.GetAlienMastery(MasteryExtras.Config.SelectedAlien)
		if TelemetryRefs.HomeStatus then
			TelemetryRefs.HomeStatus:SetDesc(string.format(
				"Alien: %s | Target: %s (%d in range)\nPhysics Kills: %d | Remote Dispatches: %d | Skills: %d\nFarm/Raid: %s",
				tostring(alien), tostring(cStat.TargetName), cStat.TargetCount,
				cStat.TotalPhysicsKills, cStat.TotalDispatched, cStat.TotalSkillCasts,
				tostring(FarmRaid.State.StatusText)
			))
		end
		if TelemetryRefs.FarmStatus then
			TelemetryRefs.FarmStatus:SetDesc(string.format(
				"Status: %s\nMission: %s | Bosses Found: %d | Events: %d",
				tostring(FarmRaid.State.StatusText),
				tostring(FarmRaid.Config.SelectedMission),
				#FarmRaid.State.ActiveWorldBosses,
				#FarmRaid.State.ActiveTeamEvents
			))
		end
		if TelemetryRefs.MasteryStatus then
			TelemetryRefs.MasteryStatus:SetDesc(string.format(
				"Equipped: %s | Selected: %s (Lv.%d)\nOwned Aliens: %d | Known: %d",
				tostring(alien), tostring(MasteryExtras.Config.SelectedAlien), mastLvl,
				#MasteryExtras.GetOwnedAliens(), #MasteryExtras.GetAllKnownAliens()
			))
		end
		if TelemetryRefs.EconStatus then
			TelemetryRefs.EconStatus:SetDesc(string.format(
				"Money: %d | Inventory Items: %d | Stress Routine: %s",
				MasteryExtras.GetMoney(), #MasteryExtras.GetInventorySnapshot(), tostring(UIState.SelectedStressMode)
			))
		end
		if TelemetryRefs.StorageStatus then
			TelemetryRefs.StorageStatus:SetDesc(string.format(
				"Path: %s | Mode: %s | %s",
				SettingsStore.FilePath,
				SettingsStore.HasFileSystem and "Executor FS" or "Studio Memory",
				SettingsStore.LastSaveStatus
			))
		end
	end

	-- Save initial defaults/merged keys to OmniX_Settings/config.json if created fresh
	if SettingsStore.AutoSave then
		SettingsStore.Save()
	end

	table.insert(ActiveThreads, task.spawn(function()
		while UIState.Alive do
			pcall(TelemetryRefs.RefreshNow)
			task.wait(0.75)
		end
	end))

	notify("OmniX Hub v2.0", "Loaded with 6 tabs, 0s Kill Aura, fixed Gun CFrame & OmniX_Settings.", "sparkles", 4)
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
	pcall(FarmRaid.Cleanup)
	pcall(MasteryExtras.Stop)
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

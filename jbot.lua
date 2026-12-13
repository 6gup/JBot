do
	local Players = game:GetService("Players")
	local RunService = game:GetService("RunService")
	local UserInputService = game:GetService("UserInputService")

	local localPlayer = Players.LocalPlayer
	if not localPlayer then
		Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
		localPlayer = Players.LocalPlayer
	end

	local playerGui = localPlayer:WaitForChild("PlayerGui")

	-- Clean up any prior GUI instance before creating a new one
	local priorGui = playerGui:FindFirstChild("JumpbotGui")
	if priorGui then
		priorGui:Destroy()
	end

	---------------------------------------------------------------------
	-- CONFIG & VALIDATION
	---------------------------------------------------------------------
	local DEFAULT_CONFIG = {
		Enabled = false,
		BindKind = "KeyCode", -- "KeyCode" or "MouseButton"
		BindName = "E",
		TimingMode = "Fixed", -- "Fixed" or "Random"
		FixedDelayMs = 100,
		MinDelayMs = 50,
		MaxDelayMs = 200,
		FovSize = 50, -- 0 to 100
		FovVisible = true,
	}

	local function clampMs(val: any, fallback: number): number
		if typeof(val) ~= "number" or val ~= val then
			return fallback
		end
		return math.clamp(math.floor(val + 0.5), 0, 500)
	end

	local function clampFov(val: any, fallback: number): number
		if typeof(val) ~= "number" or val ~= val then
			return fallback
		end
		return math.clamp(math.floor(val + 0.5), 0, 100)
	end

	local function isSupportedMouse(inputType: Enum.UserInputType): boolean
		return inputType == Enum.UserInputType.MouseButton1
			or inputType == Enum.UserInputType.MouseButton2
			or inputType == Enum.UserInputType.MouseButton3
	end

	local function formatBinding(kind: string, name: string): string
		if kind == "MouseButton" then
			if name == "MouseButton1" then
				return "LMB"
			elseif name == "MouseButton2" then
				return "RMB"
			elseif name == "MouseButton3" then
				return "MMB"
			end
			return name
		end

		local ok, kc = pcall(function()
			return (Enum.KeyCode :: any)[name]
		end)
		if ok and typeof(kc) == "Enum.KeyCode" then
			local str = UserInputService:GetStringForKeyCode(kc)
			if str and str ~= "" then
				return string.upper(str)
			end
			return kc.Name
		end
		return "E"
	end

	local function sanitizeConfig(raw: any): {[string]: any}
		if typeof(raw) ~= "table" then
			raw = {}
		end

		local enabled = if typeof(raw.Enabled) == "boolean" then raw.Enabled else DEFAULT_CONFIG.Enabled
		local mode = if raw.TimingMode == "Fixed" or raw.TimingMode == "Random" then raw.TimingMode else DEFAULT_CONFIG.TimingMode
		local fixedMs = clampMs(raw.FixedDelayMs, DEFAULT_CONFIG.FixedDelayMs)
		local minMs = clampMs(raw.MinDelayMs, DEFAULT_CONFIG.MinDelayMs)
		local maxMs = clampMs(raw.MaxDelayMs, DEFAULT_CONFIG.MaxDelayMs)
		local fovSize = clampFov(raw.FovSize, DEFAULT_CONFIG.FovSize)
		local fovVisible = if typeof(raw.FovVisible) == "boolean" then raw.FovVisible else DEFAULT_CONFIG.FovVisible

		if minMs > maxMs then
			minMs, maxMs = maxMs, minMs
		end

		local kind = if raw.BindKind == "KeyCode" or raw.BindKind == "MouseButton" then raw.BindKind else DEFAULT_CONFIG.BindKind
		local name = if typeof(raw.BindName) == "string" and raw.BindName ~= "" and raw.BindName ~= "Insert" then raw.BindName else DEFAULT_CONFIG.BindName

		if kind == "KeyCode" then
			local ok, kc = pcall(function()
				return (Enum.KeyCode :: any)[name]
			end)
			if not ok or typeof(kc) ~= "Enum.KeyCode" or kc == Enum.KeyCode.Insert then
				kind = "KeyCode"
				name = "E"
			end
		else
			local ok, mt = pcall(function()
				return (Enum.UserInputType :: any)[name]
			end)
			if not ok or typeof(mt) ~= "Enum.UserInputType" or not isSupportedMouse(mt) then
				kind = "KeyCode"
				name = "E"
			end
		end

		return {
			Enabled = enabled,
			BindKind = kind,
			BindName = name,
			TimingMode = mode,
			FixedDelayMs = fixedMs,
			MinDelayMs = minMs,
			MaxDelayMs = maxMs,
			FovSize = fovSize,
			FovVisible = fovVisible,
		}
	end

	local state = sanitizeConfig(DEFAULT_CONFIG)
	local savedConfigs: {[string]: {[string]: any}} = {}

	---------------------------------------------------------------------
	-- RUNTIME INPUT & SYNC STATE
	---------------------------------------------------------------------
	local isActivationHeld = false
	local isShootingHeld = false
	local isBindingMode = false
	local onBindCaptured: ((kind: string, name: string) -> ())? = nil

	local watchedHumanoid: Humanoid? = nil
	local jumpStateConn: RBXScriptConnection? = nil
	local lastJumpBool = false
	local pendingJumpThread: thread? = nil

	local function cancelPendingJump()
		if pendingJumpThread then
			pcall(task.cancel, pendingJumpThread)
			pendingJumpThread = nil
		end
	end

	local function disconnectTargetWatcher()
		if jumpStateConn then
			jumpStateConn:Disconnect()
			jumpStateConn = nil
		end
		watchedHumanoid = nil
		lastJumpBool = false
	end

	local function resetSync()
		cancelPendingJump()
		disconnectTargetWatcher()
	end

	local function getLocalHumanoid(): Humanoid?
		local char = localPlayer.Character
		if not char or not char.Parent then
			return nil
		end
		local hum = char:FindFirstChildOfClass("Humanoid")
		if not hum or hum.Health <= 0 then
			return nil
		end
		return hum
	end

	local function canSynchronize(): boolean
		if not state.Enabled then
			return false
		end
		if isBindingMode then
			return false
		end
		if not isActivationHeld then
			return false
		end
		if not isShootingHeld then
			return false
		end
		if not getLocalHumanoid() then
			return false
		end
		return true
	end

	local function computeDelaySeconds(): number
		local ms: number
		if state.TimingMode == "Random" then
			local lo = math.min(state.MinDelayMs, state.MaxDelayMs)
			local hi = math.max(state.MinDelayMs, state.MaxDelayMs)
			ms = math.random(lo, hi)
		else
			ms = state.FixedDelayMs
		end
		return ms / 1000
	end

	local function executeJump()
		if not canSynchronize() then
			return
		end
		local hum = getLocalHumanoid()
		if hum and hum.Health > 0 then
			hum.Jump = true
			if hum.FloorMaterial ~= Enum.Material.Air then
				hum:ChangeState(Enum.HumanoidStateType.Jumping)
			end
		end
	end

	local function scheduleJumpReaction()
		cancelPendingJump()
		local delaySec = computeDelaySeconds()
		pendingJumpThread = task.delay(delaySec, function()
			pendingJumpThread = nil
			if canSynchronize() then
				executeJump()
			end
		end)
	end

	local function setWatchedTarget(hum: Humanoid?)
		if hum == watchedHumanoid then
			return
		end

		disconnectTargetWatcher()
		cancelPendingJump()

		if not hum then
			return
		end

		watchedHumanoid = hum
		lastJumpBool = (hum:GetState() == Enum.HumanoidStateType.Jumping)

		jumpStateConn = hum.StateChanged:Connect(function(_oldState, newState)
			local jumpingNow = (newState == Enum.HumanoidStateType.Jumping)
			if jumpingNow and not lastJumpBool then
				if canSynchronize() then
					scheduleJumpReaction()
				end
			end
			lastJumpBool = jumpingNow
		end)
	end

	---------------------------------------------------------------------
	-- FOV & TARGET SELECTION (CURSOR PROXIMITY)
	---------------------------------------------------------------------
	-- Maps 0..100 FOV setting to screen-space radius in pixels (0..300 px)
	local function getFovRadiusPx(): number
		return state.FovSize * 3
	end

	local function isEligibleTarget(player: Player): (boolean, Humanoid?, BasePart?)
		if player == localPlayer then
			return false, nil, nil
		end
		if localPlayer.Team and player.Team and localPlayer.Team == player.Team then
			return false, nil, nil
		end

		local char = player.Character
		if not char or not char.Parent then
			return false, nil, nil
		end

		local hum = char:FindFirstChildOfClass("Humanoid")
		if not hum or hum.Health <= 0 then
			return false, nil, nil
		end

		local root = char:FindFirstChild("HumanoidRootPart") :: BasePart?
		if not root then
			return false, nil, nil
		end

		return true, hum, root
	end

	local function findClosestTargetToCursor(cursorPos: Vector2, cam: Camera?): Humanoid?
		if not cam then
			return nil
		end

		local maxRadius = getFovRadiusPx()
		local maxDistSq = maxRadius * maxRadius
		local bestHum: Humanoid? = nil
		local bestDistSq = maxDistSq

		for _, plr in ipairs(Players:GetPlayers()) do
			local ok, hum, root = isEligibleTarget(plr)
			if ok and hum and root then
				local viewportPos, onScreen = cam:WorldToViewportPoint(root.Position)
				if onScreen and viewportPos.Z > 0 then
					local dx = viewportPos.X - cursorPos.X
					local dy = viewportPos.Y - cursorPos.Y
					local distSq = dx * dx + dy * dy
					if distSq <= bestDistSq then
						bestDistSq = distSq
						bestHum = hum
					end
				end
			end
		end

		return bestHum
	end

	---------------------------------------------------------------------
	-- GUI CONSTRUCTION (MAIN & CONFIG TABS + FOV CIRCLE)
	---------------------------------------------------------------------
	local gui = Instance.new("ScreenGui")
	gui.Name = "JumpbotGui"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.Enabled = false
	gui.Parent = playerGui

	-- FOV Circle overlay (GUI-based so it works across environments without Drawing API)
	local fovCircle = Instance.new("Frame")
	fovCircle.Name = "FovCircle"
	fovCircle.AnchorPoint = Vector2.new(0.5, 0.5)
	fovCircle.BackgroundTransparency = 1
	fovCircle.Visible = false
	fovCircle.Parent = gui

	local fovCorner = Instance.new("UICorner")
	fovCorner.CornerRadius = UDim.new(1, 0)
	fovCorner.Parent = fovCircle

	local fovStroke = Instance.new("UIStroke")
	fovStroke.Color = Color3.fromRGB(90, 175, 255)
	fovStroke.Thickness = 1.5
	fovStroke.Transparency = 0.25
	fovStroke.Parent = fovCircle

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.Size = UDim2.fromOffset(440, 470)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.BackgroundColor3 = Color3.fromRGB(24, 27, 34)
	panel.BorderSizePixel = 0
	panel.Parent = gui

	Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 8)

	local header = Instance.new("TextLabel")
	header.Size = UDim2.new(1, -24, 0, 32)
	header.Position = UDim2.fromOffset(12, 8)
	header.BackgroundTransparency = 1
	header.Text = "JUMPBOT  [INSERT TO TOGGLE]"
	header.TextColor3 = Color3.fromRGB(235, 240, 250)
	header.Font = Enum.Font.GothamBold
	header.TextSize = 14
	header.TextXAlignment = Enum.TextXAlignment.Left
	header.Parent = panel

	local mainTabBtn = Instance.new("TextButton")
	mainTabBtn.Size = UDim2.new(0.5, -14, 0, 30)
	mainTabBtn.Position = UDim2.fromOffset(12, 44)
	mainTabBtn.Text = "Main"
	mainTabBtn.Font = Enum.Font.GothamBold
	mainTabBtn.TextSize = 13
	mainTabBtn.TextColor3 = Color3.new(1, 1, 1)
	mainTabBtn.Parent = panel

	local configTabBtn = Instance.new("TextButton")
	configTabBtn.Size = UDim2.new(0.5, -14, 0, 30)
	configTabBtn.Position = UDim2.new(0.5, 2, 0, 44)
	configTabBtn.Text = "Config"
	configTabBtn.Font = Enum.Font.GothamBold
	configTabBtn.TextSize = 13
	configTabBtn.TextColor3 = Color3.new(1, 1, 1)
	configTabBtn.Parent = panel

	local mainPage = Instance.new("Frame")
	mainPage.Size = UDim2.new(1, -24, 1, -114)
	mainPage.Position = UDim2.fromOffset(12, 82)
	mainPage.BackgroundTransparency = 1
	mainPage.Visible = true
	mainPage.Parent = panel

	local configPage = Instance.new("Frame")
	configPage.Size = UDim2.new(1, -24, 1, -114)
	configPage.Position = UDim2.fromOffset(12, 82)
	configPage.BackgroundTransparency = 1
	configPage.Visible = false
	configPage.Parent = panel

	local statusLbl = Instance.new("TextLabel")
	statusLbl.Size = UDim2.new(1, -24, 0, 22)
	statusLbl.Position = UDim2.new(0, 12, 1, -26)
	statusLbl.BackgroundTransparency = 1
	statusLbl.Text = "Status: Ready"
	statusLbl.TextColor3 = Color3.fromRGB(165, 176, 196)
	statusLbl.Font = Enum.Font.Gotham
	statusLbl.TextSize = 11
	statusLbl.TextXAlignment = Enum.TextXAlignment.Left
	statusLbl.Parent = panel

	local function setStatus(msg: string)
		statusLbl.Text = msg
	end

	-- Main Tab Widgets
	local toggleBtn = Instance.new("TextButton")
	toggleBtn.Size = UDim2.new(1, 0, 0, 34)
	toggleBtn.Position = UDim2.fromOffset(0, 0)
	toggleBtn.Font = Enum.Font.GothamBold
	toggleBtn.TextSize = 13
	toggleBtn.TextColor3 = Color3.new(1, 1, 1)
	toggleBtn.Parent = mainPage

	local bindRowLbl = Instance.new("TextLabel")
	bindRowLbl.Size = UDim2.new(0.55, 0, 0, 30)
	bindRowLbl.Position = UDim2.fromOffset(0, 44)
	bindRowLbl.BackgroundTransparency = 1
	bindRowLbl.Text = "Activation Key (Hold):"
	bindRowLbl.TextColor3 = Color3.fromRGB(220, 226, 238)
	bindRowLbl.Font = Enum.Font.Gotham
	bindRowLbl.TextSize = 12
	bindRowLbl.TextXAlignment = Enum.TextXAlignment.Left
	bindRowLbl.Parent = mainPage

	local bindBtn = Instance.new("TextButton")
	bindBtn.Size = UDim2.new(0.45, 0, 0, 30)
	bindBtn.Position = UDim2.new(0.55, 0, 0, 44)
	bindBtn.BackgroundColor3 = Color3.fromRGB(46, 52, 66)
	bindBtn.TextColor3 = Color3.new(1, 1, 1)
	bindBtn.Font = Enum.Font.GothamBold
	bindBtn.TextSize = 12
	bindBtn.Parent = mainPage

	local fixedModeBtn = Instance.new("TextButton")
	fixedModeBtn.Size = UDim2.new(0.5, -4, 0, 28)
	fixedModeBtn.Position = UDim2.fromOffset(0, 84)
	fixedModeBtn.Text = "Fixed Delay"
	fixedModeBtn.Font = Enum.Font.GothamBold
	fixedModeBtn.TextSize = 12
	fixedModeBtn.TextColor3 = Color3.new(1, 1, 1)
	fixedModeBtn.Parent = mainPage

	local randomModeBtn = Instance.new("TextButton")
	randomModeBtn.Size = UDim2.new(0.5, -4, 0, 28)
	randomModeBtn.Position = UDim2.new(0.5, 4, 0, 84)
	randomModeBtn.Text = "Randomized Delay"
	randomModeBtn.Font = Enum.Font.GothamBold
	randomModeBtn.TextSize = 12
	randomModeBtn.TextColor3 = Color3.new(1, 1, 1)
	randomModeBtn.Parent = mainPage

	local fixedLbl = Instance.new("TextLabel")
	fixedLbl.Size = UDim2.new(0.68, 0, 0, 24)
	fixedLbl.Position = UDim2.fromOffset(0, 122)
	fixedLbl.BackgroundTransparency = 1
	fixedLbl.Text = "Fixed Delay (0–500 ms):"
	fixedLbl.TextColor3 = Color3.fromRGB(220, 226, 238)
	fixedLbl.Font = Enum.Font.Gotham
	fixedLbl.TextSize = 12
	fixedLbl.TextXAlignment = Enum.TextXAlignment.Left
	fixedLbl.Parent = mainPage

	local fixedBox = Instance.new("TextBox")
	fixedBox.Size = UDim2.new(0.32, 0, 0, 24)
	fixedBox.Position = UDim2.new(0.68, 0, 0, 122)
	fixedBox.BackgroundColor3 = Color3.fromRGB(38, 42, 52)
	fixedBox.TextColor3 = Color3.new(1, 1, 1)
	fixedBox.Font = Enum.Font.GothamBold
	fixedBox.TextSize = 12
	fixedBox.Parent = mainPage

	local sliderTrack = Instance.new("TextButton")
	sliderTrack.Size = UDim2.new(1, 0, 0, 14)
	sliderTrack.Position = UDim2.fromOffset(0, 154)
	sliderTrack.BackgroundColor3 = Color3.fromRGB(46, 52, 66)
	sliderTrack.Text = ""
	sliderTrack.AutoButtonColor = false
	sliderTrack.Parent = mainPage

	local sliderFill = Instance.new("Frame")
	sliderFill.Size = UDim2.fromScale(0.2, 1)
	sliderFill.BackgroundColor3 = Color3.fromRGB(64, 130, 235)
	sliderFill.BorderSizePixel = 0
	sliderFill.Parent = sliderTrack

	local minLbl = Instance.new("TextLabel")
	minLbl.Size = UDim2.new(0.24, 0, 0, 26)
	minLbl.Position = UDim2.fromOffset(0, 180)
	minLbl.BackgroundTransparency = 1
	minLbl.Text = "Min (ms):"
	minLbl.TextColor3 = Color3.fromRGB(220, 226, 238)
	minLbl.Font = Enum.Font.Gotham
	minLbl.TextSize = 12
	minLbl.TextXAlignment = Enum.TextXAlignment.Left
	minLbl.Parent = mainPage

	local minBox = Instance.new("TextBox")
	minBox.Size = UDim2.new(0.24, 0, 0, 26)
	minBox.Position = UDim2.new(0.24, 0, 0, 180)
	minBox.BackgroundColor3 = Color3.fromRGB(38, 42, 52)
	minBox.TextColor3 = Color3.new(1, 1, 1)
	minBox.Font = Enum.Font.GothamBold
	minBox.TextSize = 12
	minBox.Parent = mainPage

	local maxLbl = Instance.new("TextLabel")
	maxLbl.Size = UDim2.new(0.24, 0, 0, 26)
	maxLbl.Position = UDim2.new(0.52, 0, 0, 180)
	maxLbl.BackgroundTransparency = 1
	maxLbl.Text = "Max (ms):"
	maxLbl.TextColor3 = Color3.fromRGB(220, 226, 238)
	maxLbl.Font = Enum.Font.Gotham
	maxLbl.TextSize = 12
	maxLbl.TextXAlignment = Enum.TextXAlignment.Left
	maxLbl.Parent = mainPage

	local maxBox = Instance.new("TextBox")
	maxBox.Size = UDim2.new(0.24, 0, 0, 26)
	maxBox.Position = UDim2.new(0.76, 0, 0, 180)
	maxBox.BackgroundColor3 = Color3.fromRGB(38, 42, 52)
	maxBox.TextColor3 = Color3.new(1, 1, 1)
	maxBox.Font = Enum.Font.GothamBold
	maxBox.TextSize = 12
	maxBox.Parent = mainPage

	-- FOV Controls (0–100 + Visible Toggle)
	local fovLbl = Instance.new("TextLabel")
	fovLbl.Size = UDim2.new(0.68, 0, 0, 24)
	fovLbl.Position = UDim2.fromOffset(0, 218)
	fovLbl.BackgroundTransparency = 1
	fovLbl.Text = "FOV Radius (0–100):"
	fovLbl.TextColor3 = Color3.fromRGB(220, 226, 238)
	fovLbl.Font = Enum.Font.Gotham
	fovLbl.TextSize = 12
	fovLbl.TextXAlignment = Enum.TextXAlignment.Left
	fovLbl.Parent = mainPage

	local fovBox = Instance.new("TextBox")
	fovBox.Size = UDim2.new(0.32, 0, 0, 24)
	fovBox.Position = UDim2.new(0.68, 0, 0, 218)
	fovBox.BackgroundColor3 = Color3.fromRGB(38, 42, 52)
	fovBox.TextColor3 = Color3.new(1, 1, 1)
	fovBox.Font = Enum.Font.GothamBold
	fovBox.TextSize = 12
	fovBox.Parent = mainPage

	local fovSliderTrack = Instance.new("TextButton")
	fovSliderTrack.Size = UDim2.new(1, 0, 0, 14)
	fovSliderTrack.Position = UDim2.fromOffset(0, 248)
	fovSliderTrack.BackgroundColor3 = Color3.fromRGB(46, 52, 66)
	fovSliderTrack.Text = ""
	fovSliderTrack.AutoButtonColor = false
	fovSliderTrack.Parent = mainPage

	local fovSliderFill = Instance.new("Frame")
	fovSliderFill.Size = UDim2.fromScale(0.5, 1)
	fovSliderFill.BackgroundColor3 = Color3.fromRGB(64, 130, 235)
	fovSliderFill.BorderSizePixel = 0
	fovSliderFill.Parent = fovSliderTrack

	local fovVisBtn = Instance.new("TextButton")
	fovVisBtn.Size = UDim2.new(1, 0, 0, 28)
	fovVisBtn.Position = UDim2.fromOffset(0, 270)
	fovVisBtn.Font = Enum.Font.GothamBold
	fovVisBtn.TextSize = 12
	fovVisBtn.TextColor3 = Color3.new(1, 1, 1)
	fovVisBtn.Parent = mainPage

	-- Config Tab Widgets
	local cfgNameBox = Instance.new("TextBox")
	cfgNameBox.Size = UDim2.new(1, 0, 0, 30)
	cfgNameBox.Position = UDim2.fromOffset(0, 0)
	cfgNameBox.BackgroundColor3 = Color3.fromRGB(38, 42, 52)
	cfgNameBox.TextColor3 = Color3.new(1, 1, 1)
	cfgNameBox.PlaceholderText = "Config name..."
	cfgNameBox.Text = ""
	cfgNameBox.Font = Enum.Font.Gotham
	cfgNameBox.TextSize = 12
	cfgNameBox.Parent = configPage

	local saveBtn = Instance.new("TextButton")
	saveBtn.Size = UDim2.new(0.32, 0, 0, 30)
	saveBtn.Position = UDim2.fromOffset(0, 36)
	saveBtn.BackgroundColor3 = Color3.fromRGB(45, 145, 90)
	saveBtn.TextColor3 = Color3.new(1, 1, 1)
	saveBtn.Text = "Save"
	saveBtn.Font = Enum.Font.GothamBold
	saveBtn.TextSize = 12
	saveBtn.Parent = configPage

	local loadBtn = Instance.new("TextButton")
	loadBtn.Size = UDim2.new(0.32, 0, 0, 30)
	loadBtn.Position = UDim2.new(0.34, 0, 0, 36)
	loadBtn.BackgroundColor3 = Color3.fromRGB(64, 130, 235)
	loadBtn.TextColor3 = Color3.new(1, 1, 1)
	loadBtn.Text = "Load"
	loadBtn.Font = Enum.Font.GothamBold
	loadBtn.TextSize = 12
	loadBtn.Parent = configPage

	local delBtn = Instance.new("TextButton")
	delBtn.Size = UDim2.new(0.32, 0, 0, 30)
	delBtn.Position = UDim2.new(0.68, 0, 0, 36)
	delBtn.BackgroundColor3 = Color3.fromRGB(175, 55, 60)
	delBtn.TextColor3 = Color3.new(1, 1, 1)
	delBtn.Text = "Delete"
	delBtn.Font = Enum.Font.GothamBold
	delBtn.TextSize = 12
	delBtn.Parent = configPage

	local confirmFrame = Instance.new("Frame")
	confirmFrame.Size = UDim2.new(1, 0, 0, 30)
	confirmFrame.Position = UDim2.fromOffset(0, 72)
	confirmFrame.BackgroundColor3 = Color3.fromRGB(68, 28, 32)
	confirmFrame.Visible = false
	confirmFrame.Parent = configPage

	local confirmLbl = Instance.new("TextLabel")
	confirmLbl.Size = UDim2.new(0.6, -6, 1, 0)
	confirmLbl.Position = UDim2.fromOffset(6, 0)
	confirmLbl.BackgroundTransparency = 1
	confirmLbl.Text = "Confirm delete?"
	confirmLbl.TextColor3 = Color3.new(1, 1, 1)
	confirmLbl.Font = Enum.Font.GothamBold
	confirmLbl.TextSize = 11
	confirmLbl.TextXAlignment = Enum.TextXAlignment.Left
	confirmLbl.Parent = confirmFrame

	local confirmYesBtn = Instance.new("TextButton")
	confirmYesBtn.Size = UDim2.new(0.18, 0, 0, 22)
		confirmYesBtn.Position = UDim2.new(0.62, 0, 0.5, -11)
	confirmYesBtn.BackgroundColor3 = Color3.fromRGB(195, 48, 55)
	confirmYesBtn.TextColor3 = Color3.new(1, 1, 1)
	confirmYesBtn.Text = "Yes"
	confirmYesBtn.Font = Enum.Font.GothamBold
	confirmYesBtn.TextSize = 11
	confirmYesBtn.Parent = confirmFrame

	local confirmNoBtn = Instance.new("TextButton")
	confirmNoBtn.Size = UDim2.new(0.18, 0, 0, 22)
	confirmNoBtn.Position = UDim2.new(0.81, 0, 0.5, -11)
	confirmNoBtn.BackgroundColor3 = Color3.fromRGB(55, 62, 76)
	confirmNoBtn.TextColor3 = Color3.new(1, 1, 1)
	confirmNoBtn.Text = "No"
	confirmNoBtn.Font = Enum.Font.GothamBold
	confirmNoBtn.TextSize = 11
	confirmNoBtn.Parent = confirmFrame

	local listScroll = Instance.new("ScrollingFrame")
	listScroll.Size = UDim2.new(1, 0, 1, -112)
	listScroll.Position = UDim2.fromOffset(0, 108)
	listScroll.BackgroundColor3 = Color3.fromRGB(18, 20, 26)
	listScroll.ScrollBarThickness = 4
	listScroll.Parent = configPage

	local listLayout = Instance.new("UIListLayout")
	listLayout.Padding = UDim.new(0, 4)
	listLayout.Parent = listScroll

	local function renderSavedList()
		for _, child in ipairs(listScroll:GetChildren()) do
			if child:IsA("TextButton") then
				child:Destroy()
			end
		end

		local names = {}
		for k in pairs(savedConfigs) do
			table.insert(names, k)
		end
		table.sort(names)

		for _, name in ipairs(names) do
			local rowBtn = Instance.new("TextButton")
			rowBtn.Size = UDim2.new(1, -6, 0, 26)
			rowBtn.BackgroundColor3 = Color3.fromRGB(34, 38, 48)
			rowBtn.TextColor3 = Color3.fromRGB(225, 232, 244)
			rowBtn.Text = name
			rowBtn.Font = Enum.Font.Gotham
			rowBtn.TextSize = 12
			rowBtn.Parent = listScroll

			rowBtn.MouseButton1Click:Connect(function()
				cfgNameBox.Text = name
			end)
		end

		listScroll.CanvasSize = UDim2.fromOffset(0, #names * 30)
	end

	local function updateFovVisuals()
		local radiusPx = getFovRadiusPx()
		fovCircle.Size = UDim2.fromOffset(radiusPx * 2, radiusPx * 2)
		fovCircle.Visible = state.FovVisible and radiusPx > 0
	end

	local function syncUi()
		toggleBtn.Text = if state.Enabled then "ENABLED" else "DISABLED"
		toggleBtn.BackgroundColor3 = if state.Enabled then Color3.fromRGB(42, 148, 86) else Color3.fromRGB(145, 48, 54)

		if isBindingMode then
			bindBtn.Text = "[ PRESS KEY / MOUSE ]"
		else
			bindBtn.Text = "[ " .. formatBinding(state.BindKind, state.BindName) .. " ]"
		end

		local isFixed = (state.TimingMode ~= "Random")
		fixedModeBtn.BackgroundColor3 = if isFixed then Color3.fromRGB(64, 130, 235) else Color3.fromRGB(38, 42, 52)
		randomModeBtn.BackgroundColor3 = if not isFixed then Color3.fromRGB(64, 130, 235) else Color3.fromRGB(38, 42, 52)

		fixedBox.Text = tostring(state.FixedDelayMs)
		sliderFill.Size = UDim2.fromScale(math.clamp(state.FixedDelayMs / 500, 0, 1), 1)

		minBox.Text = tostring(state.MinDelayMs)
		maxBox.Text = tostring(state.MaxDelayMs)

		fovBox.Text = tostring(state.FovSize)
		fovSliderFill.Size = UDim2.fromScale(math.clamp(state.FovSize / 100, 0, 1), 1)

		fovVisBtn.Text = if state.FovVisible then "FOV CIRCLE: VISIBLE" else "FOV CIRCLE: HIDDEN"
		fovVisBtn.BackgroundColor3 = if state.FovVisible then Color3.fromRGB(52, 108, 185) else Color3.fromRGB(46, 52, 66)

		updateFovVisuals()
	end

	local function setActiveTab(tab: "Main" | "Config")
		local onMain = (tab == "Main")
		mainPage.Visible = onMain
		configPage.Visible = not onMain
		mainTabBtn.BackgroundColor3 = if onMain then Color3.fromRGB(64, 130, 235) else Color3.fromRGB(38, 42, 52)
		configTabBtn.BackgroundColor3 = if not onMain then Color3.fromRGB(64, 130, 235) else Color3.fromRGB(38, 42, 52)
		if not onMain then
			renderSavedList()
		end
	end

	setActiveTab("Main")
	syncUi()

	---------------------------------------------------------------------
	-- UI EVENT WIRING
	---------------------------------------------------------------------
	mainTabBtn.MouseButton1Click:Connect(function()
		setActiveTab("Main")
	end)

	configTabBtn.MouseButton1Click:Connect(function()
		setActiveTab("Config")
	end)

	toggleBtn.MouseButton1Click:Connect(function()
		state.Enabled = not state.Enabled
		if not state.Enabled then
			isActivationHeld = false
			resetSync()
		end
		syncUi()
		setStatus(if state.Enabled then "Jumpbot enabled." else "Jumpbot disabled.")
	end)

	bindBtn.MouseButton1Click:Connect(function()
		isBindingMode = true
		isActivationHeld = false
		cancelPendingJump()
		syncUi()
		setStatus("Press any key or mouse button (Esc to cancel)...")

		onBindCaptured = function(kind: string, name: string)
			state.BindKind = kind
			state.BindName = name
			isBindingMode = false
			onBindCaptured = nil
			syncUi()
			setStatus("Activation bind set to " .. formatBinding(kind, name) .. ".")
		end
	end)

	fixedModeBtn.MouseButton1Click:Connect(function()
		state.TimingMode = "Fixed"
		cancelPendingJump()
		syncUi()
		setStatus("Timing mode: Fixed (" .. tostring(state.FixedDelayMs) .. " ms).")
	end)

	randomModeBtn.MouseButton1Click:Connect(function()
		state.TimingMode = "Random"
		cancelPendingJump()
		syncUi()
		setStatus("Timing mode: Random (" .. tostring(state.MinDelayMs) .. "–" .. tostring(state.MaxDelayMs) .. " ms).")
	end)

	local draggingDelaySlider = false
	local draggingFovSlider = false

	local function updateDelaySliderFromX(xPos: number)
		local ratio = math.clamp((xPos - sliderTrack.AbsolutePosition.X) / math.max(1, sliderTrack.AbsoluteSize.X), 0, 1)
		state.FixedDelayMs = math.floor(ratio * 500 + 0.5)
		cancelPendingJump()
		syncUi()
	end

	local function updateFovSliderFromX(xPos: number)
		local ratio = math.clamp((xPos - fovSliderTrack.AbsolutePosition.X) / math.max(1, fovSliderTrack.AbsoluteSize.X), 0, 1)
		state.FovSize = math.floor(ratio * 100 + 0.5)
		syncUi()
	end

	sliderTrack.InputBegan:Connect(function(input: InputObject)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			draggingDelaySlider = true
			updateDelaySliderFromX(input.Position.X)
		end
	end)

	fovSliderTrack.InputBegan:Connect(function(input: InputObject)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			draggingFovSlider = true
			updateFovSliderFromX(input.Position.X)
		end
	end)

	fixedBox.FocusLost:Connect(function()
		local n = tonumber(fixedBox.Text)
		if n then
			state.FixedDelayMs = clampMs(n, state.FixedDelayMs)
			cancelPendingJump()
		end
		syncUi()
	end)

	fovBox.FocusLost:Connect(function()
		local n = tonumber(fovBox.Text)
		if n then
			state.FovSize = clampFov(n, state.FovSize)
		end
		syncUi()
	end)

	fovVisBtn.MouseButton1Click:Connect(function()
		state.FovVisible = not state.FovVisible
		syncUi()
		setStatus(if state.FovVisible then "FOV circle visible." else "FOV circle hidden.")
	end)

	local function commitMinMax()
		local rawMin = tonumber(minBox.Text)
		local rawMax = tonumber(maxBox.Text)
		local nMin = if rawMin then clampMs(rawMin, state.MinDelayMs) else state.MinDelayMs
		local nMax = if rawMax then clampMs(rawMax, state.MaxDelayMs) else state.MaxDelayMs
		if nMin > nMax then
			nMin, nMax = nMax, nMin
		end
		state.MinDelayMs = nMin
		state.MaxDelayMs = nMax
		cancelPendingJump()
		syncUi()
	end

	minBox.FocusLost:Connect(commitMinMax)
	maxBox.FocusLost:Connect(commitMinMax)

	saveBtn.MouseButton1Click:Connect(function()
		confirmFrame.Visible = false
		local trimmed = string.match(cfgNameBox.Text or "", "^%s*(.-)%s*$") or ""
		if trimmed == "" or #trimmed > 40 then
			setStatus("Enter a config name (1–40 chars).")
			return
		end
		savedConfigs[trimmed] = sanitizeConfig(state)
		renderSavedList()
		setStatus("Saved config '" .. trimmed .. "'.")
	end)

	loadBtn.MouseButton1Click:Connect(function()
		confirmFrame.Visible = false
		local trimmed = string.match(cfgNameBox.Text or "", "^%s*(.-)%s*$") or ""
		local found = savedConfigs[trimmed]
		if not found then
			setStatus("Config '" .. trimmed .. "' not found.")
			return
		end
		state = sanitizeConfig(found)
		isActivationHeld = false
		if not state.Enabled then
			resetSync()
		else
			cancelPendingJump()
		end
		syncUi()
		setStatus("Loaded config '" .. trimmed .. "'.")
	end)

	local pendingDeleteTarget: string? = nil

	delBtn.MouseButton1Click:Connect(function()
		local trimmed = string.match(cfgNameBox.Text or "", "^%s*(.-)%s*$") or ""
		if trimmed == "" or not savedConfigs[trimmed] then
			setStatus("Select an existing config to delete.")
			return
		end
		pendingDeleteTarget = trimmed
		confirmLbl.Text = "Delete '" .. trimmed .. "'?"
		confirmFrame.Visible = true
	end)

	confirmYesBtn.MouseButton1Click:Connect(function()
		local target = pendingDeleteTarget
		pendingDeleteTarget = nil
		confirmFrame.Visible = false
		if target and savedConfigs[target] then
			savedConfigs[target] = nil
			if cfgNameBox.Text == target then
				cfgNameBox.Text = ""
			end
			renderSavedList()
			setStatus("Deleted config '" .. target .. "'.")
		end
	end)

	confirmNoBtn.MouseButton1Click:Connect(function()
		pendingDeleteTarget = nil
		confirmFrame.Visible = false
	end)

	---------------------------------------------------------------------
	-- INPUT & LOOP LIFECYCLE
	---------------------------------------------------------------------
	local function matchesActivationInput(input: InputObject): boolean
		if state.BindKind == "MouseButton" then
			return input.UserInputType.Name == state.BindName
		end
		return input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode.Name == state.BindName
	end

	local connections: {RBXScriptConnection} = {}
	local alive = true

	local function shutdown()
		if not alive then
			return
		end
		alive = false
		resetSync()
		for _, conn in ipairs(connections) do
			conn:Disconnect()
		end
		table.clear(connections)
	end

	table.insert(connections, UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
		if not alive then
			return
		end
		if input.KeyCode == Enum.KeyCode.Insert then
			gui.Enabled = not gui.Enabled
			return
		end

		if isBindingMode then
			if input.KeyCode == Enum.KeyCode.Escape then
				isBindingMode = false
				onBindCaptured = nil
				syncUi()
				setStatus("Keybind cancelled.")
				return
			end
			if input.KeyCode == Enum.KeyCode.Insert then
				return
			end

			if input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode ~= Enum.KeyCode.Unknown then
				if onBindCaptured then
					onBindCaptured("KeyCode", input.KeyCode.Name)
				end
				return
			elseif isSupportedMouse(input.UserInputType) then
				if onBindCaptured then
					onBindCaptured("MouseButton", input.UserInputType.Name)
				end
				return
			end
			return
		end

		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			isShootingHeld = true
		end

		if matchesActivationInput(input) and not gameProcessed then
			isActivationHeld = true
		end
	end))

	table.insert(connections, UserInputService.InputEnded:Connect(function(input: InputObject, _gameProcessed: boolean)
		if not alive then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			draggingDelaySlider = false
			draggingFovSlider = false
			isShootingHeld = false
			cancelPendingJump()
		end

		if matchesActivationInput(input) then
			isActivationHeld = false
			resetSync()
		end
	end))

	table.insert(connections, UserInputService.InputChanged:Connect(function(input: InputObject)
		if not alive then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseMovement then
			local cursorPos = UserInputService:GetMouseLocation()
			fovCircle.Position = UDim2.fromOffset(cursorPos.X, cursorPos.Y)

			if draggingDelaySlider then
				updateDelaySliderFromX(cursorPos.X)
			elseif draggingFovSlider then
				updateFovSliderFromX(cursorPos.X)
			end
		end
	end))

	table.insert(connections, UserInputService.WindowFocusReleased:Connect(function()
		if not alive then
			return
		end
		draggingDelaySlider = false
		draggingFovSlider = false
		isActivationHeld = false
		isShootingHeld = false
		resetSync()
	end))

	table.insert(connections, localPlayer.CharacterAdded:Connect(function()
		if not alive then
			return
		end
		isActivationHeld = false
		resetSync()
	end))

	table.insert(connections, localPlayer.CharacterRemoving:Connect(function()
		if not alive then
			return
		end
		isActivationHeld = false
		resetSync()
	end))

	table.insert(connections, Players.PlayerRemoving:Connect(function()
		if not alive then
			return
		end
		if not canSynchronize() then
			resetSync()
		end
	end))

	table.insert(connections, RunService.Heartbeat:Connect(function()
		if not alive then
			return
		end

		local cursorPos = UserInputService:GetMouseLocation()
		fovCircle.Position = UDim2.fromOffset(cursorPos.X, cursorPos.Y)
		updateFovVisuals()

		if not canSynchronize() then
			resetSync()
			return
		end

		local targetHum = findClosestTargetToCursor(cursorPos, workspace.CurrentCamera)
		setWatchedTarget(targetHum)
	end))

	gui.Destroying:Connect(shutdown)
end

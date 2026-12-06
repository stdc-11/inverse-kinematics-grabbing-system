local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

local module = {}

local STEP_INTERVAL = 1 / 15
local MAX_REACH = 14
local MAX_MASS = 300
local MIN_STATE_INTERVAL = 1 / 30
local NON_INTERACTABLE_TAG = "NonInteractable"

local HANDS = {
	Left = {
		armName = "Left Arm",
		pivot = CFrame.new(-1.5, 0.5, 0),
		roll = CFrame.Angles(0, 0, math.rad(35)),
		idle = Vector3.new(0, 0, math.rad(-30)),
		raise = Vector3.new(math.rad(100), math.rad(15), math.rad(20)),
	},
	Right = {
		armName = "Right Arm",
		pivot = CFrame.new(1.5, 0.5, 0),
		roll = CFrame.Angles(0, 0, math.rad(-35)),
		idle = Vector3.new(0, 0, math.rad(30)),
		raise = Vector3.new(math.rad(100), math.rad(-15), math.rad(-20)),
	},
}

local lastState = {}
local states = {}
local rigs = {}
local grabs = {}
local claimed = {}
local started = false
local stepTimer = 0

local function isCharacterPart(part)
	local model = part:FindFirstAncestorWhichIsA("Model")
	return model ~= nil and Players:GetPlayerFromCharacter(model) ~= nil
end

local function releaseHand(player, hand)
	local playerGrabs = grabs[player]
	if not playerGrabs then return end
	local part = playerGrabs[hand]
	if not part then return end
	playerGrabs[hand] = nil
	claimed[part] = nil
	if part.Parent and not part.Anchored then
		pcall(part.SetNetworkOwnershipAuto, part)
	end
end

local function releaseAll(player)
	releaseHand(player, "Left")
	releaseHand(player, "Right")
end

local function detachArm(character, arm)
	for _, joint in character:GetDescendants() do
		if joint:IsA("Motor6D") or joint:IsA("Weld") or joint:IsA("WeldConstraint") then
			if joint.Part0 == arm or joint.Part1 == arm then
				joint:Destroy()
			end
		end
	end
	arm.CanCollide = false
	arm.Anchored = true
end

local function createRig(player, character)
	rigs[player] = nil
	states[player] = { pitch = 0, Left = false, Right = false }

	local torso = character:WaitForChild("Torso", 10)
	local leftArm = character:WaitForChild("Left Arm", 10)
	local rightArm = character:WaitForChild("Right Arm", 10)
	if not (torso and leftArm and rightArm) then return end
	if player.Character ~= character then return end

	detachArm(character, leftArm)
	detachArm(character, rightArm)

	rigs[player] = {
		character = character,
		torso = torso,
		arms = { Left = leftArm, Right = rightArm },
	}
end

local function setupPlayer(player)
	grabs[player] = {}
	states[player] = { pitch = 0, Left = false, Right = false }

	player.CharacterAdded:Connect(function(character)
		task.spawn(createRig, player, character)
	end)

	player.CharacterRemoving:Connect(function()
		releaseAll(player)
		rigs[player] = nil
	end)

	if player.Character then
		task.spawn(createRig, player, player.Character)
	end
end

local function stepRigs()
	for player, rig in rigs do
		if not rig.character.Parent then
			rigs[player] = nil
		else
			local state = states[player]
			local torsoLook = rig.torso.CFrame.LookVector
			local flatLook = Vector3.new(torsoLook.X, 0, torsoLook.Z)
			local yawCFrame = flatLook.Magnitude > 0.001 and CFrame.lookAt(Vector3.zero, flatLook) or CFrame.new()
			local baseWorldCFrame = CFrame.new(rig.torso.Position) * yawCFrame

			for name, hand in HANDS do
				local arm = rig.arms[name]
				if grabs[player] and grabs[player][name] then continue end
				
				local angles = state[name] and hand.raise or hand.idle
				local shoulderCFrame = baseWorldCFrame
					* hand.pivot
					* CFrame.Angles(state.pitch, 0, 0)
					* hand.roll
					* CFrame.Angles(angles.X, angles.Y, angles.Z)
				arm.CFrame = shoulderCFrame * CFrame.new(0, -arm.Size.Y / 2, 0)
			end
		end
	end
end

function module:start()
	if started then return end
	started = true
	print("InteractionIKHandler")

	local remotes = Instance.new("Folder")
	remotes.Name = "ArmRemotes"
	remotes.Parent = ReplicatedStorage

	local stateRemote = Instance.new("UnreliableRemoteEvent")
	stateRemote.Name = "ArmState"
	stateRemote.Parent = remotes

	local grabRemote = Instance.new("RemoteFunction")
	grabRemote.Name = "ArmGrab"
	grabRemote.Parent = remotes

	local releaseRemote = Instance.new("RemoteEvent")
	releaseRemote.Name = "ArmRelease"
	releaseRemote.Parent = remotes

	stateRemote.OnServerEvent:Connect(function(player, pitch, left, right)
		if typeof(pitch) ~= "number" or pitch ~= pitch then return end
		if typeof(left) ~= "boolean" or typeof(right) ~= "boolean" then return end

		local now = os.clock()
		if now - (lastState[player] or 0) < MIN_STATE_INTERVAL then return end
		lastState[player] = now

		pitch = math.clamp(pitch, -math.pi / 2, math.pi / 2)

		local state = states[player]
		if state then
			state.pitch = pitch
			state.Left = left
			state.Right = right
		end

		for _, other in Players:GetPlayers() do
			if other ~= player then
				stateRemote:FireClient(other, player, pitch, left, right)
			end
		end
	end)

	grabRemote.OnServerInvoke = function(player, hand, part)
		if hand ~= "Left" and hand ~= "Right" then return false end
		if typeof(part) ~= "Instance" or not part:IsA("BasePart") then return false end
		if not part:IsDescendantOf(workspace) then return false end

		local playerGrabs = grabs[player]
		if not playerGrabs or playerGrabs[hand] then return false end
		if claimed[part] then return false end

		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not humanoid or humanoid.Health <= 0 or not root then return false end

		if part.Anchored then return false end
		if CollectionService:HasTag(part, NON_INTERACTABLE_TAG) then return false end
		if isCharacterPart(part) then return false end
		if part.AssemblyMass > MAX_MASS then return false end
		if (part.Position - root.Position).Magnitude > MAX_REACH then return false end
		if not part:CanSetNetworkOwnership() then return false end

		part:SetNetworkOwner(player)
		playerGrabs[hand] = part
		claimed[part] = true

		part.Destroying:Once(function()
			if claimed[part] then
				claimed[part] = nil
				for _, handName in { "Left", "Right" } do
					if playerGrabs[handName] == part then
						playerGrabs[handName] = nil
					end
				end
			end
		end)

		return true
	end

	releaseRemote.OnServerEvent:Connect(function(player, hand)
		if hand ~= "Left" and hand ~= "Right" then return end
		releaseHand(player, hand)
	end)

	Players.PlayerAdded:Connect(setupPlayer)
	for _, player in Players:GetPlayers() do
		setupPlayer(player)
	end

	Players.PlayerRemoving:Connect(function(player)
		releaseAll(player)
		grabs[player] = nil
		lastState[player] = nil
		states[player] = nil
		rigs[player] = nil
	end)

	RunService.Heartbeat:Connect(function(dt)
		stepTimer = stepTimer + dt
		if stepTimer < STEP_INTERVAL then return end
		stepTimer = 0
		stepRigs()
	end)
end

return module

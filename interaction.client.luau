local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local remotes = ReplicatedStorage:WaitForChild("ArmRemotes")
local stateRemote = remotes:WaitForChild("ArmState")
local grabRemote = remotes:WaitForChild("ArmGrab")
local releaseRemote = remotes:WaitForChild("ArmRelease")

local module = {}

module.Config = {
	IDLE_BOB_SPEED = 4,
	MOVE_BOB_SPEED = 14,
	IDLE_BOB_AMOUNT = 0.05,
	MOVE_BOB_AMOUNT = 1.5,
	RAISE_WOBBLE_SPEED = 9,
	RAISE_WOBBLE_AMOUNT = 0.5,

	FORWARD_DRAG_SCALE = 5.5,
	STRAFE_DRAG_SCALE = 5.5,
	VERTICAL_DRAG_SCALE = 5.5,
	DRAG_MAX = 22,

	ACCEL_DRAG_SCALE = 5.5,
	ACCEL_DRAG_MAX = 14,

	SPRING_STIFFNESS = 260,
	SPRING_DAMPING = 15,
	RAISE_KICK_STRENGTH = 9,
	RELEASE_KICK_STRENGTH = 5,

	GRAB_RADIUS = 0.1,
	GRAB_RETRY_DELAY = 0.25,
	GRAB_RESPONSIVENESS = 10000,
	GRAB_FORCE_PER_MASS = 8000,
	GRAB_TORQUE_PER_MASS = 8000,

	SEND_RATE = 20,
	REMOTE_PITCH_SMOOTHING = 15,

	NON_INTERACTABLE_TAG = "NonInteractable",

	FALL_VELOCITY = -15,
	FALL_BLEND_SPEED = 8,
	FALL_WOBBLE_SPEED = 4,
	FALL_WOBBLE_AMOUNT = 12,

	LEFT_IDLE_ANGLES = Vector3.new(0, 0, math.rad(-30)),
	RIGHT_IDLE_ANGLES = Vector3.new(0, 0, math.rad(30)),
	LEFT_RAISE_ANGLES = Vector3.new(math.rad(100), math.rad(15), math.rad(20)),
	RIGHT_RAISE_ANGLES = Vector3.new(math.rad(100), math.rad(-15), math.rad(-20)),
	LEFT_FALL_ANGLES = Vector3.new(math.rad(-120), math.rad(0), math.rad(20)),
	RIGHT_FALL_ANGLES = Vector3.new(math.rad(-120), math.rad(0), math.rad(-20)),
}

local cfg = module.Config
local plr = Players.LocalPlayer
local cam = workspace.CurrentCamera

local overlap = OverlapParams.new()
overlap.FilterType = Enum.RaycastFilterType.Exclude

local rigs = {}
local localRig = nil
local sendTimer = 0

local function randomKick(strength)
	return Vector3.new(
		math.rad(math.random(-strength, strength)),
		math.rad(math.random(-strength, strength)),
		math.rad(math.random(-strength, strength))
	)
end

local function springStep(current, velocity, target, dt)
	local accel = (target - current) * cfg.SPRING_STIFFNESS - velocity * cfg.SPRING_DAMPING
	velocity = velocity + accel * dt
	current = current + velocity * dt
	return current, velocity
end

local function isCharacterPart(part)
	local model = part:FindFirstAncestorWhichIsA("Model")
	return model ~= nil and Players:GetPlayerFromCharacter(model) ~= nil
end

local function isInteractable(part)
	if not part:IsA("BasePart") then return false end
	if part.Anchored then return false end
	if CollectionService:HasTag(part, cfg.NON_INTERACTABLE_TAG) then return false end
	if isCharacterPart(part) then return false end
	return true
end

local function findNearestGrabbable(gripAttachment)
	local origin = gripAttachment.WorldPosition
	local parts = workspace:GetPartBoundsInRadius(origin, cfg.GRAB_RADIUS, overlap)

	local nearestPart = nil
	local nearestDistance = math.huge

	for _, part in parts do
		if isInteractable(part) then
			local distance = (part.Position - origin).Magnitude
			if distance < nearestDistance then
				nearestDistance = distance
				nearestPart = part
			end
		end
	end

	return nearestPart
end

local function createGrabConstraints(target, gripAttachment)
	local grabAttachment = Instance.new("Attachment")
	grabAttachment.Name = "GrabAttachment"
	grabAttachment.CFrame = target.CFrame:ToObjectSpace(gripAttachment.WorldCFrame)
	grabAttachment.Parent = target

	local alignPosition = Instance.new("AlignPosition")
	alignPosition.Name = "GrabAlignPosition"
	alignPosition.Attachment0 = grabAttachment
	alignPosition.Attachment1 = gripAttachment
	alignPosition.RigidityEnabled = false
	alignPosition.MaxForce = math.sqrt(target.AssemblyMass) * cfg.GRAB_FORCE_PER_MASS
	alignPosition.Responsiveness = cfg.GRAB_RESPONSIVENESS
	alignPosition.Parent = target

	local alignOrientation = Instance.new("AlignOrientation")
	alignOrientation.Name = "GrabAlignOrientation"
	alignOrientation.Attachment0 = grabAttachment
	alignOrientation.Attachment1 = gripAttachment
	alignOrientation.RigidityEnabled = false
	alignOrientation.MaxTorque = target.AssemblyMass * cfg.GRAB_TORQUE_PER_MASS
	alignOrientation.Responsiveness = cfg.GRAB_RESPONSIVENESS
	alignOrientation.Parent = target

	return { attachment = grabAttachment, position = alignPosition, orientation = alignOrientation }
end

local function destroyGrabConstraints(grabData)
	if not grabData then return end
	if grabData.position then grabData.position:Destroy() end
	if grabData.orientation then grabData.orientation:Destroy() end
	if grabData.attachment then grabData.attachment:Destroy() end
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


local function createHand(name, arm, grip, isLocal)
	local isLeft = name == "Left"
	local key = string.upper(name)

	local hand = {
		name = name,
		arm = arm,
		grip = grip,
		pivot = isLeft and CFrame.new(-1.5, 0.5, 0) or CFrame.new(1.5, 0.5, 0),
		roll = isLeft and CFrame.Angles(0, 0, math.rad(35)) or CFrame.Angles(0, 0, math.rad(-35)),
		idle = cfg[key .. "_IDLE_ANGLES"],
		raise = cfg[key .. "_RAISE_ANGLES"],
		fall = cfg[key .. "_FALL_ANGLES"],
		phase = isLeft and 0 or 2,
		angles = cfg[key .. "_IDLE_ANGLES"],
		vel = Vector3.zero,
		raised = false,
		grabbedPart = nil,
		grabData = nil,
		pending = false,
		retryAt = 0,
	}

	return hand
end

local function setRaised(rig, hand, raised)
	if hand.raised == raised then return end
	hand.raised = raised

	if raised then
		hand.vel = hand.vel
			+ Vector3.new(math.rad(-cfg.RAISE_KICK_STRENGTH * 4), 0, 0)
			+ randomKick(cfg.RAISE_KICK_STRENGTH)
	else
		hand.vel = hand.vel + randomKick(cfg.RELEASE_KICK_STRENGTH)
	end
end

local function releaseHand(rig, hand)
	destroyGrabConstraints(hand.grabData)
	hand.grabData = nil
	if hand.grabbedPart and rig.isLocal then
		releaseRemote:FireServer(hand.name)
	end
	hand.grabbedPart = nil
end

local function requestGrab(rig, hand)
	local target = findNearestGrabbable(hand.grip)
	hand.retryAt = os.clock() + cfg.GRAB_RETRY_DELAY
	if not target then return end

	hand.grabbedPart = target
	hand.grabData = createGrabConstraints(target, hand.grip)

	task.spawn(function()
		local ok, approved = pcall(function()
			return grabRemote:InvokeServer(hand.name, target)
		end)

		if ok and approved then
			if hand.grabbedPart ~= target then
				releaseRemote:FireServer(hand.name)
			end
			return
		end

		if hand.grabbedPart == target then
			destroyGrabConstraints(hand.grabData)
			hand.grabData = nil
			hand.grabbedPart = nil
		end
	end)
end

local function removeRig(player)
	local rig = rigs[player]
	if not rig then return end
	rigs[player] = nil

	if rig.isLocal then
		localRig = nil
		for _, hand in rig.hands do
			releaseHand(rig, hand)
		end
	end
end

local function createRig(player, character)
	removeRig(player)

	local isLocal = player == plr
	local root = character:WaitForChild("HumanoidRootPart", 10)
	local torso = character:WaitForChild("Torso", 10)
	local leftArm = character:WaitForChild("Left Arm", 10)
	local rightArm = character:WaitForChild("Right Arm", 10)
	if not (root and torso and leftArm and rightArm) then return end

	local leftGrip = leftArm:WaitForChild("LeftGripAttachment", 10)
	local rightGrip = rightArm:WaitForChild("RightGripAttachment", 10)
	if not (leftGrip and rightGrip) then return end

	if player.Character ~= character then return end

	detachArm(character, leftArm)
	detachArm(character, rightArm)

	local rig = {
		player = player,
		character = character,
		isLocal = isLocal,
		root = root,
		torso = torso,
		hands = {
			Left = createHand("Left", leftArm, leftGrip, isLocal),
			Right = createHand("Right", rightArm, rightGrip, isLocal),
		},
		pitch = 0,
		targetPitch = 0,
		lastLocalVelocity = Vector3.zero,
		fallIntensity = 0,
	}

	rigs[player] = rig

	if isLocal then
		localRig = rig
		overlap.FilterDescendantsInstances = { character }
	end
end

local function stepRig(rig, dt, now)
	local root = rig.root
	local velocity = root.AssemblyLinearVelocity
	local localVelocity = root.CFrame:VectorToObjectSpace(velocity)

	local horizontalSpeed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
	local isMoving = horizontalSpeed > 1

	local bobSpeed = isMoving and cfg.MOVE_BOB_SPEED or cfg.IDLE_BOB_SPEED
	local bobAmount = isMoving and cfg.MOVE_BOB_AMOUNT or cfg.IDLE_BOB_AMOUNT

	local bobX = math.rad(math.sin(now * bobSpeed) * bobAmount)
	local bobZ = math.rad(math.cos(now * bobSpeed) * bobAmount)

	local forwardDrag = math.rad(math.clamp(localVelocity.Z * cfg.FORWARD_DRAG_SCALE, -cfg.DRAG_MAX, cfg.DRAG_MAX))
	local strafeDrag = math.rad(math.clamp(-localVelocity.X * cfg.STRAFE_DRAG_SCALE, -cfg.DRAG_MAX, cfg.DRAG_MAX))
	local verticalDrag = math.rad(math.clamp(localVelocity.Y * cfg.VERTICAL_DRAG_SCALE, -cfg.DRAG_MAX, cfg.DRAG_MAX))

	local localAcceleration = dt > 0 and (localVelocity - rig.lastLocalVelocity) / dt or Vector3.zero
	rig.lastLocalVelocity = localVelocity

	local forwardInertia = math.rad(math.clamp(-localAcceleration.Z * cfg.ACCEL_DRAG_SCALE, -cfg.ACCEL_DRAG_MAX, cfg.ACCEL_DRAG_MAX))
	local strafeInertia = math.rad(math.clamp(localAcceleration.X * cfg.ACCEL_DRAG_SCALE, -cfg.ACCEL_DRAG_MAX, cfg.ACCEL_DRAG_MAX))

	local bobOffset = Vector3.new(
		bobX + forwardDrag + forwardInertia,
		verticalDrag,
		bobZ + strafeDrag + strafeInertia
	)

	local targetFallIntensity = 0
	if velocity.Y < cfg.FALL_VELOCITY then
		local overshoot = (cfg.FALL_VELOCITY - velocity.Y) / math.abs(cfg.FALL_VELOCITY)
		targetFallIntensity = math.clamp(overshoot, 0, 1)
	end
	rig.fallIntensity = rig.fallIntensity
		+ (targetFallIntensity - rig.fallIntensity) * math.clamp(cfg.FALL_BLEND_SPEED * dt, 0, 1)

	local pitchAngle
	if rig.isLocal then
		pitchAngle = math.asin(math.clamp(cam.CFrame.LookVector.Y, -1, 1))
		rig.pitch = pitchAngle
	else
		rig.pitch = rig.pitch + (rig.targetPitch - rig.pitch) * math.min(1, cfg.REMOTE_PITCH_SMOOTHING * dt)
		pitchAngle = rig.pitch
	end

	local torsoLook = rig.torso.CFrame.LookVector
	local flatLook = Vector3.new(torsoLook.X, 0, torsoLook.Z)
	local yawCFrame = flatLook.Magnitude > 0.001 and CFrame.lookAt(Vector3.zero, flatLook) or CFrame.new()
	local baseWorldCFrame = CFrame.new(rig.torso.Position) * yawCFrame

	for _, hand in rig.hands do
		local base
		local wobble

		if hand.raised then
			base = hand.raise
			wobble = Vector3.new(
				math.rad(math.sin(now * cfg.RAISE_WOBBLE_SPEED + hand.phase) * cfg.RAISE_WOBBLE_AMOUNT),
				math.rad(math.sin(now * cfg.RAISE_WOBBLE_SPEED * 0.6 + hand.phase + 1) * cfg.RAISE_WOBBLE_AMOUNT * 0.5),
				math.rad(math.cos(now * cfg.RAISE_WOBBLE_SPEED * 0.8 + hand.phase) * cfg.RAISE_WOBBLE_AMOUNT)
			)
		else
			base = hand.idle:Lerp(hand.fall, rig.fallIntensity)
			wobble = Vector3.new(
				math.rad(math.sin(now * cfg.FALL_WOBBLE_SPEED + hand.phase) * cfg.FALL_WOBBLE_AMOUNT),
				math.rad(math.sin(now * cfg.FALL_WOBBLE_SPEED * 0.7 + hand.phase + 1) * cfg.FALL_WOBBLE_AMOUNT * 0.6),
				math.rad(math.cos(now * cfg.FALL_WOBBLE_SPEED * 0.5 + hand.phase) * cfg.FALL_WOBBLE_AMOUNT)
			) * rig.fallIntensity
		end

		hand.angles, hand.vel = springStep(hand.angles, hand.vel, base + bobOffset + wobble, dt)

		local shoulderCFrame = baseWorldCFrame
			* hand.pivot
			* CFrame.Angles(pitchAngle, 0, 0)
			* hand.roll
			* CFrame.Angles(hand.angles.X, hand.angles.Y, hand.angles.Z)

		hand.arm.CFrame = shoulderCFrame * CFrame.new(0, -hand.arm.Size.Y / 2, 0)

		if rig.isLocal and hand.raised and not hand.grabbedPart and not hand.pending and now >= hand.retryAt then
			requestGrab(rig, hand)
		end
	end
end

local function trackPlayer(player)
	if player.Character then
		task.spawn(createRig, player, player.Character)
	end

	player.CharacterAdded:Connect(function(character)
		task.spawn(createRig, player, character)
	end)

	player.CharacterRemoving:Connect(function()
		removeRig(player)
	end)
end

function module:enable()
	print("InteractionIKController")
	UserInputService.InputBegan:Connect(function(input, gp)
		if gp or not localRig then return end
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			setRaised(localRig, localRig.hands.Left, true)
		elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
			setRaised(localRig, localRig.hands.Right, true)
		end
	end)

	UserInputService.InputEnded:Connect(function(input)
		if not localRig then return end
		local hand
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			hand = localRig.hands.Left
		elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
			hand = localRig.hands.Right
		end
		if not hand then return end
		setRaised(localRig, hand, false)
		releaseHand(localRig, hand)
	end)

	stateRemote.OnClientEvent:Connect(function(player, pitch, left, right)
		local rig = rigs[player]
		if not rig or rig.isLocal then return end
		rig.targetPitch = pitch
		setRaised(rig, rig.hands.Left, left)
		setRaised(rig, rig.hands.Right, right)
	end)

	RunService.RenderStepped:Connect(function(dt)
		local now = os.clock()

		for player, rig in rigs do
			if not rig.character.Parent then
				removeRig(player)
			else
				stepRig(rig, dt, now)
			end
		end

		sendTimer = sendTimer + dt
		if localRig and sendTimer >= 1 / cfg.SEND_RATE then
			sendTimer = 0
			stateRemote:FireServer(localRig.pitch, localRig.hands.Left.raised, localRig.hands.Right.raised)
		end
	end)

	for _, player in Players:GetPlayers() do
		trackPlayer(player)
	end
	Players.PlayerAdded:Connect(trackPlayer)
	Players.PlayerRemoving:Connect(removeRig)
end

return module

export type AlignDriver = {
	part: BasePart,
	container: Camera,
	driverPart: BasePart,
	targetPart: BasePart,
	alignPosition: AlignPosition,
	alignOrientation: AlignOrientation,
	velocity: Vector3?,
	angularVelocity: Vector3?,
	velocityMode: Types.ESTIMATE_VELOCITY?, -- ESTIMATE_VELOCITY, nil when off
}

const Types = require(script.Parent.Parent.Shared.Types)
const Velocity = require(script.Parent.Velocity)

const CONTAINER_NAME = "__CHRONO_ALIGN"
const DRIVER_PART_NAME = "__CHRONO_ALIGN_PART"

const ROOT_PRIORITY = 127

const MAX_RESPONSIVENESS = 200

local velocityUpdates: { AlignDriver } = {}
const AlignDriver = {}

const function Create(part: BasePart): AlignDriver
	const previous = part:FindFirstChild(CONTAINER_NAME)
	if previous then
		previous:Destroy()
	end

	const initCF = part.CFrame

	const container = Instance.new("Camera")
	container.Archivable = false
	container.Name = CONTAINER_NAME
	container.Parent = part

	const driverPart = Instance.new("Part")
	driverPart.Name = DRIVER_PART_NAME

	driverPart.CustomPhysicalProperties = PhysicalProperties.new(0.0001, 0, 0, 0, 0)
	driverPart.Massless = false
	driverPart.RootPriority = ROOT_PRIORITY
	driverPart.Size = Vector3.zero
	driverPart.CanCollide = false
	driverPart.CanQuery = false
	driverPart.CanTouch = false
	driverPart.Transparency = 1
	driverPart.Color = Color3.new(0, 1, 0)

	driverPart.CFrame = initCF
	driverPart.Parent = container

	const targetPart = driverPart:Clone()
	targetPart.Name = "__CHRONO_ALIGN_TARGET"
	targetPart.Anchored = true
	targetPart.Parent = container

	const targetAttachment = Instance.new("Attachment")
	targetAttachment.Parent = targetPart

	const weld = Instance.new("Weld")
	weld.Name = "__CHRONO_ALIGN_WELD"
	weld.Part0 = driverPart
	weld.Part1 = part
	weld.Parent = container

	const attachment = Instance.new("Attachment")
	attachment.Name = "__CHRONO_ALIGN_ATTACHMENT"
	attachment.Parent = driverPart

	const alignPosition = Instance.new("AlignPosition")
	alignPosition.Mode = Enum.PositionAlignmentMode.TwoAttachment
	alignPosition.Attachment0 = attachment
	alignPosition.Attachment1 = targetAttachment

	alignPosition.ApplyAtCenterOfMass = false
	alignPosition.ReactionForceEnabled = false

	alignPosition.ForceRelativeTo = Enum.ActuatorRelativeTo.World
	alignPosition.ForceLimitMode = Enum.ForceLimitMode.Magnitude

	alignPosition.MaxForce = math.huge
	alignPosition.MaxVelocity = math.huge
	alignPosition.Responsiveness = MAX_RESPONSIVENESS

	alignPosition.RigidityEnabled = true
	alignPosition.Parent = driverPart

	const alignOrientation = Instance.new("AlignOrientation")
	alignOrientation.Mode = Enum.OrientationAlignmentMode.OneAttachment
	alignOrientation.Attachment0 = attachment

	alignOrientation.AlignType = Enum.AlignType.AllAxes
	alignOrientation.PrimaryAxisOnly = false
	alignOrientation.ReactionTorqueEnabled = false
	alignOrientation.MaxTorque = math.huge
	alignOrientation.MaxAngularVelocity = math.huge
	alignOrientation.Responsiveness = MAX_RESPONSIVENESS
	alignOrientation.RigidityEnabled = true
	alignOrientation.CFrame = initCF.Rotation
	alignOrientation.Parent = driverPart

	part.CFrame = initCF

	return {
		part = part,
		container = container,
		driverPart = driverPart,
		targetPart = targetPart,
		alignPosition = alignPosition,
		alignOrientation = alignOrientation,
	}
end

const function Update(driver: AlignDriver, cframe: CFrame)
	driver.targetPart.CFrame = cframe
	driver.alignOrientation.CFrame = cframe.Rotation
end

const function Destroy(driver: AlignDriver)
	if driver.container then
		driver.container:Destroy()
	end

	driver.part.AssemblyLinearVelocity = Vector3.zero
	driver.part.AssemblyAngularVelocity = Vector3.zero
end

const function UpdateVelocity(
	entity: Types.Entity,
	driver: AlignDriver,
	cframe: CFrame,
	renderTime: number,
	mode: Types.ESTIMATE_VELOCITY?
)
	driver.velocityMode = mode
	const linear, angular, valid = Velocity.Estimate(entity, cframe, renderTime, mode == "ANGULAR" or mode == "BOTH")
	driver.targetPart.AssemblyLinearVelocity = if valid then linear else Vector3.zero
	if valid and (mode or linear ~= Vector3.zero) then
		driver.velocity = linear
		driver.angularVelocity = angular
		table.insert(velocityUpdates, driver)
	end
end

const function Step(
	entity: Types.Entity,
	part: BasePart,
	cframe: CFrame,
	renderTime: number,
	velocityMode: Types.ESTIMATE_VELOCITY?
)
	local existing = entity._alignDriver
	if existing and existing.part ~= part then
		Destroy(existing)
		existing = nil
		entity._velocity = nil
	end
	if not existing then
		part.CFrame = cframe
	end
	const driver = existing or Create(part)
	entity._alignDriver = driver
	Update(driver, cframe)
	UpdateVelocity(entity, driver, cframe, renderTime, velocityMode)
end

const function Clear(entity: Types.Entity)
	const driver = entity._alignDriver
	if driver then
		Destroy(driver)
		entity._alignDriver = nil
		entity._velocity = nil
	end
end

const function ApplyVelocities()
	for _, driver in velocityUpdates do
		const mode = driver.velocityMode
		if not driver.container.Parent then
			continue
		end

		driver.targetPart.AssemblyLinearVelocity = Vector3.zero
		if mode then
			if mode ~= "ANGULAR" and driver.velocity then
				driver.part.AssemblyLinearVelocity = driver.velocity
			end
			if mode ~= "LINEAR" and driver.angularVelocity then
				driver.part.AssemblyAngularVelocity = driver.angularVelocity
			end
		end
	end
	velocityUpdates = {}
end

AlignDriver.Create = Create
AlignDriver.Update = Update
AlignDriver.Destroy = Destroy
AlignDriver.Step = Step
AlignDriver.Clear = Clear
AlignDriver.ApplyVelocities = ApplyVelocities

return AlignDriver

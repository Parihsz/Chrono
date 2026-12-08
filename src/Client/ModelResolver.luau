const CollectionService = game:GetService("CollectionService")
const Warn = require(script.Parent.Parent.Shared.Warn)
const Types = require(script.Parent.Parent.Shared.Types)
const Entity = require(script.Parent.Parent.Shared.Entity)
const ModelHelper = require(script.Parent.Parent.Shared.ModelHelper)
const TAG = ModelHelper.TAG
const CHRONO_META_NAME = ModelHelper.CHRONO_META_NAME

const RegisteredModels: { [string]: Model | BasePart } = {}

const function OnInstanceAdded(instance: Instance)
	const metaData: string? = instance:GetAttribute(CHRONO_META_NAME) :: any
	if metaData and instance.Parent then
		RegisteredModels[metaData] = instance.Parent :: any
	end
end

CollectionService:GetInstanceAddedSignal(TAG):Connect(OnInstanceAdded)
CollectionService:GetInstanceRemovedSignal(TAG):Connect(function(instance)
	const metaData: string? = instance:GetAttribute(CHRONO_META_NAME) :: any
	if metaData and (instance.Parent == nil or RegisteredModels[metaData] == instance.Parent) then
		RegisteredModels[metaData] = nil
	end
end)
for _, instance in CollectionService:GetTagged(TAG) do
	OnInstanceAdded(instance)
end

-- checks if models have been resolved for entities and sets them if they have
return function(entity: Types.Entity)
	const model = entity.model
	if model and model.Parent then
		return
	end

	local instance: (Model | BasePart)?
	const handle = entity._modelHandle
	if handle then
		const ok, resolved = ModelHelper.CheckHandle(handle)
		if ok then
			instance = resolved :: any
		else
			entity._modelHandle = nil
		end
	end
	if not instance then
		const metaData = entity._modelMetaData
		if metaData then
			instance = RegisteredModels[metaData]
		end
	end

	if instance and instance.Parent and (instance :: Instance) ~= (model :: Instance?) then
		Entity.SetModel(entity, instance)
		Entity._Load(entity)
		Warn.low(`Model {instance:GetFullName()} was resolved for entity {entity.id}.`)
	end
end

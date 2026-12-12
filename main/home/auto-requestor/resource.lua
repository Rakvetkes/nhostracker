local Resource = {}

local adapters = {
    item = require(
        "auto-requestor.resource.item"
    ),

    fluid = require(
        "auto-requestor.resource.fluid"
    ),

    essentia = require(
        "auto-requestor.resource.essentia"
    ),
}

local function adapterFor(resource)
    return assert(
        adapters[resource.kind],
        "Unsupported resource kind: "
            .. tostring(resource.kind)
    )
end

function Resource.key(resource)
    return adapterFor(resource).key(resource)
end

function Resource.stock(me, resource)
    return adapterFor(resource).stock(me, resource)
end

-- Delegate one binding step.
-- Resource adapters must perform at most
-- one synchronous ME API call per step.

function Resource.stepBinding(me, state)
    return adapterFor(state.resource)
        .stepBinding(me, state)
end

return Resource
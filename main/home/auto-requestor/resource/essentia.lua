local Essentia = {}

function Essentia.key(resource)
    return "essentia:" .. resource.name
end

function Essentia.stock(me, resource)
    local name = "gaseous"
        .. resource.name
        .. "essentia"

    local stacks, err = me.getEssentiaInNetwork()

    assert(stacks, err or "Essentia lookup failed")

    for _, stack in pairs(stacks) do
        if stack.name == name then
            assert(
                type(stack.amount) == "number",
                "Invalid essentia amount"
            )

            return stack.amount, resource.label
                or resource.name
        end
    end

    return 0, resource.label or resource.name
end

function Essentia.stepBinding(me, state)
    local resource = state.resource

    local candidates, err = me.getCraftables({
        aspect = resource.name,
    })

    assert(
        candidates,
        err or "Essentia craftable lookup failed"
    )

    if #candidates == 0 then
        return true, nil,
            "No essentia craftable match"
    end

    return true, candidates[1], nil,
        resource.label or resource.name
end

return Essentia
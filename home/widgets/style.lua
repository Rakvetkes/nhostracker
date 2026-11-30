
local ui = require("ocui")
local S = {}

S.defaults = {
    background       = 0x181818,
    foreground       = 0xE4E4E4,
    surface          = 0x262626,
    ["border"]       = 0x666666,
    ["border.focus"] = 0xFFFFFF,
    ["muted"]        = 0x929292,
    ["disabled"]     = 0x484848,
    ["selected"]     = 0x383838,
    ["accent"]       = 0x88BBAA,
    ["danger"]       = 0xCC7777,
}

function S.get(ctx, token)
    return ui.theme.get(
        ctx.theme, token, S.defaults[token]
    )
end

function S.frame(canvas, w, h, fg, bg)
    canvas:fill(1, 1, w, h, " ", fg, bg)

    if w < 2 or h < 2 then return end

    canvas:set(1, 1, "┌", fg, bg)
    canvas:set(w, 1, "┐", fg, bg)
    canvas:set(1, h, "└", fg, bg)
    canvas:set(w, h, "┘", fg, bg)

    canvas:fill(2, 1, w-2, 1, "─", fg, bg)
    canvas:fill(2, h, w-2, 1, "─", fg, bg)
    canvas:fill(1, 2, 1, h-2, "│", fg, bg)
    canvas:fill(w, 2, 1, h-2, "│", fg, bg)
end

function S.focused(node)
    return node.runtime.events:getFocus() == node
end

function S.resolve(node, ctx)
    local function get(key)
        return S.get(ctx, key)
    end

    if node.props.disabled then
        return get("background"),
               get("disabled"),
               get("disabled")
    end

    if S.focused(node) then
        return get("surface"),
               get("foreground"),
               get("border.focus")
    end

    return get("background"),
           get("foreground"),
           get("border")
end

return S


package.path =
    "/home/?.lua;" ..
    "/home/?/init.lua;" ..
    "/home/ocui-core/?.lua;" ..
    package.path

local ui = require("ocui")
local w = require("widgets")

local Catalog = require("auto-requestor.catalogue.catalog")
local Picker = require("auto-requestor.catalogue.item_picker")

local catalog = Catalog.open()
local picker = Picker.new(catalog)

local selected = ui.signal(nil)
local app

local function Label(text)
    return ui.node({
        layout = { height = 1 },

        paint = function(_, c, ctx)
            c:text(
                1, 1, text,
                w.Style.get(ctx, "foreground"),
                w.Style.get(ctx, "background")
            )
        end,
    })
end

app = ui.new({
    gpu = require("term").gpu(),
    theme = w.Style.defaults,

    view = function()
        local item = selected:get()

        return ui.stack({}, {
            ui.column({
                key = "main",
                disabled = picker:isOpen(),

                layout = {
                    padding = 2,
                    gap = 1,
                    align = "start",
                },
            }, {
                Label("AUTO REQUESTOR"),
                Label("Resource Picker Test"),

                w.Button({
                    text = "Select Resource",

                    onClick = function()
                        picker:open(function(resource)
                            selected:set(resource)
                        end)
                    end,
                }),

                Label(
                    item and item.label
                    or "No resource selected"
                ),

                Label(item and item.kind or ""),
                Label(item and item.name or ""),

                Label(
                    item and item.damage
                    and ("Metadata: " .. item.damage)
                    or ""
                ),

                w.Button({
                    text = "Exit",

                    onClick = function()
                        app:stop()
                    end,
                }),
            }),

            picker:view(),
        })
    end,
})

local ok, err = app:run()

catalog:close()

assert(ok, err)

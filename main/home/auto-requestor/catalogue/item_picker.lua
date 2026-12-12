
local ui = require("ocui")
local w = require("widgets")
local unicode = require("unicode")
local profiler = require("system.profiler")

local DisplayName = require(
    "auto-requestor.catalogue.display_name"
)

local Picker = {}
Picker.__index = Picker

local PAGE_SIZE = 12

local function Label(text, muted)
    return ui.node({
        layout = { height = 1 },

        measure = function()
            return unicode.wlen(text), 1
        end,

        paint = function(_, c, ctx)
            c:text(
                1, 1, text,
                w.Style.get(ctx,
                    muted and "muted" or "foreground"
                ),
                w.Style.get(ctx, "surface")
            )
        end,
    })
end

local function itemLabel(item)
    local prefix = "[" ..
        item.kind:sub(1, 1):upper() .. "] "

    local suffix = item.hasNBT and " [NBT]" or ""

    return prefix .. item.label .. suffix
end

function Picker.new(catalog)
    return setmetatable({
        catalog = catalog,

        visible = ui.signal(false),
        input = ui.signal(""),
        applied = ui.signal(""),
        kind = ui.signal("all"),
        selected = ui.signal(0),
        draft = ui.signal(nil),
        fromSearch = false,

        page = ui.signal({
            rows = {},
            number = 1,
        }),

        generation = 0,
        starts = {},
    }, Picker)
end

function Picker:isOpen()
    return self.visible:get()
end

function Picker:loadPage(number)
    local cursor = self.starts[number]

    if cursor == nil or not self.session then
        return
    end

    local e, wall, cpu = profiler.begin()

    local ok, rows, nextCursor, examined = pcall(
        self.session.page,
        self.session,
        cursor,
        PAGE_SIZE
    )

    profiler.finish("Catalogue.Page", e, wall, cpu)

    if ok and examined then
        profiler.observe(
            "Catalogue.Examined",
            e,
            examined
        )
    end

    if not ok then
        self.page:set({
            rows = {},
            number = number,
            error = tostring(rows),
        })
        self.selected:set(0)
        return
    end

    self.starts[number + 1] = nextCursor

    ui.batch(function()
        self.selected:set(0)

        self.page:set({
            rows = rows,
            number = number,
            hasNext = nextCursor ~= nil,
            examined = examined,
        })
    end)
end

function Picker:search(text, kind)
    self.generation = self.generation + 1

    self.applied:set(text)
    self.kind:set(kind)
    self.selected:set(0)

    self.session = nil
    self.starts = {}

    local e, wall, cpu = profiler.begin()

    local ok, session = pcall(
        self.catalog.query,
        self.catalog,
        text,
        kind
    )

    profiler.finish("Catalogue.Query", e, wall, cpu)

    if not ok then
        self.page:set({
            rows = {},
            number = 1,
            error = tostring(session),
        })
        return
    end

    self.session = session
    self.starts[1] = session.first

    self:loadPage(1)
end

function Picker:open(onSelect, kind)
    self.onSelect = onSelect

    ui.batch(function()
        self.input:set("")
        self:search("", kind or "all")
        self.visible:set(true)
        self.draft:set(nil)
        self.fromSearch = false
    end)
end

function Picker:close()
    self.session = nil
    self.starts = {}
    self.onSelect = nil

    ui.batch(function()
        self.visible:set(false)
        self.selected:set(0)
        self.page:set({
            rows = {},
            number = 1,
        })
        self.draft:set(nil)
        self.fromSearch = false
    end)
end

function Picker:finish(result)
    local callback = self.onSelect

    self:close()

    if callback then
        callback(result)
    end
end

function Picker:beginEdit(item, fromSearch)
    self.fromSearch = fromSearch

    self.draft:set({
        name = item.name,
        label = item.label or item.name,
        damage = tostring(item.damage or 0),

        mode = (item.hasNBT or item.nbt)
            and "nbt" or "none",

        customName = "",
        nbt = item.nbt or "",

        originalDamage = item.damage or 0,
        originalNBT = item.nbt,
        originalLabel = item.label,
    })
end

local function nameToNBT(name)
    if name == "" then return "" end

    local escaped = name
        :gsub("\\", "\\\\")
        :gsub('"', '\\"')

    return '{display:{Name:"' .. escaped .. '"}}'
end

function Picker:setDraft(key, value)
    local old = self.draft:get()

    if not old then return end

    local draft = {}

    for k, v in pairs(old) do
        draft[k] = v
    end

    draft[key] = value

    if key == "customName" then
        draft.nbt = nameToNBT(value)
    end

    self.draft:set(draft)
end

function Picker:choose(item)
    if not item then return end

    if self.input:get() ~= self.applied:get() then
        return
    end

    if item.kind == "item" then
        self:beginEdit(item, true)
        return
    end

    self:finish({
        kind = item.kind,
        name = item.name,
        label = item.label,
    })
end

local function buildResource(draft)
    local damage = tonumber(draft.damage)

    if not damage
        or damage < 0
        or damage > 2147483647
        or damage % 1 ~= 0 then

        return nil, "Invalid metadata"
    end

    local nbt

    if draft.mode == "name" then
        if draft.customName == "" then
            return nil, "Enter a custom name"
        end

        nbt = nameToNBT(draft.customName)

    elseif draft.mode == "nbt" then
        nbt = draft.nbt:match("^%s*(.-)%s*$")

        if not nbt:match("^%{.*%}$") then
            return nil, "Expected an NBT compound"
        end
    end

    return {
        kind = "item",
        name = draft.name,
        damage = damage,
        nbt = nbt,
    }
end

function Picker:confirm()
    local draft = self.draft:get()

    if not draft then return end

    local result = buildResource(draft)

    if result then
        result.label = DisplayName.fromNBT(result.nbt)

        if not result.label
            and result.damage == draft.originalDamage
            and (
                self.fromSearch
                or result.nbt == draft.originalNBT
            ) then

            result.label = draft.originalLabel
        end

        self:finish(result)
    end
end

function Picker:editorView()
    local draft = self.draft:get()
    local result, err = buildResource(draft)

    local function modeButton(text, mode)
        return w.Button({
            key = mode,

            text = draft.mode == mode
                and ("[" .. text .. "]")
                or text,

            onClick = function()
                self:setDraft("mode", mode)
            end,
        })
    end

    local children = {
        Label(draft.label),
        Label(draft.name, true),

        Label("Metadata"),

        w.TextInput({
            key = "metadata",
            value = draft.damage,
            numeric = true,

            onChange = function(value)
                self:setDraft("damage", value)
            end,
        }),

        Label("NBT Mode"),

        ui.row({
            layout = { gap = 1 },
        }, {
            modeButton("None", "none"),
            modeButton("Custom Name", "name"),
            modeButton("SNBT", "nbt"),
        }),
    }

    if draft.mode == "name" then
        children[#children + 1] =
            Label("Custom Name")

        children[#children + 1] =
            w.TextInput({
                key = "custom_name",
                value = draft.customName,
                placeholder = "Enter custom name...",

                onChange = function(value)
                    self:setDraft("customName", value)
                end,
            })

    elseif draft.mode == "nbt" then
        children[#children + 1] =
            Label("NBT Compound")

        children[#children + 1] =
            w.TextInput({
                key = "snbt",
                value = draft.nbt,
                placeholder = '{display:{Name:"..."}}',

                onChange = function(value)
                    self:setDraft("nbt", value)
                end,
            })
    end

    children[#children + 1] = Label(
        err or (
            result.nbt
                and "Custom NBT specified"
                or "No NBT"
        ),
        true
    )

    children[#children + 1] = ui.row({
        layout = {
            justify = "space-between",
            gap = 1,
        },
    }, {
        w.Button({
            text = "Back",
            disabled = not self.fromSearch,

            onClick = function()
                self.draft:set(nil)
            end,
        }),

        ui.row({
            layout = { gap = 1 },
        }, {
            w.Button({
                text = "Cancel",

                onClick = function()
                    self:close()
                end,
            }),

            w.Button({
                text = "Select",
                disabled = result == nil,

                onClick = function()
                    self:confirm()
                end,
            }),
        }),
    })

    return w.Dialog({
        key = "resource_editor",
        open = true,
        title = "Resource Properties",
        width = 76,

        onClose = function()
            self:close()
        end,
    }, children)
end

function Picker:view()
    if not self:isOpen() then return false end

    if self.draft:get() then
        return self:editorView()
    end

    local page = self.page:get()
    local kind = self.kind:get()
    local input = self.input:get()

    local item = page.rows[self.selected:get()]

    local pending =
        input ~= self.applied:get()

    local canSelect = item ~= nil
        and not pending

    local function categoryButton(text, value)
        return w.Button({
            key = value,

            text = kind == value
                and ("[" .. text .. "]")
                or text,

            onClick = function()
                if value ~= self.kind:get()
                    or self.input:get() ~=
                       self.applied:get() then

                    self:search(
                        self.input:get(), value
                    )
                end
            end,
        })
    end

    local categories = {
        categoryButton("All", "all"),
    }

    local categoryLabels = {
        item = "Items",
        fluid = "Fluids",
        essentia = "Essentia",
    }

    for _, entry in ipairs(self.catalog:getTypes()) do
        local name = entry.name

        local label = categoryLabels[name]
            or name:sub(1, 1):upper() .. name:sub(2)

        categories[#categories + 1] =
            categoryButton(label, name)
    end

    local information

    if pending then
        information = "Waiting for search..."

    elseif page.error then
        information = "Error: " .. page.error

    elseif not self.session then
        information = "No active search"

    elseif self.session:candidateCount() == 0 then
        information = "No matching resources"

    else
        information = string.format(
            "%d candidates | Page %d",
            self.session:candidateCount(),
            page.number
        )

        if #page.rows == 0 then
            information = information ..
                " | No verified results on this page"
        end
    end

    local detail = ""
    local identity = ""

    if item then
        detail = item.label
        identity = item.name

        if item.kind == "item" then
            identity = identity ..
                " / Meta " .. item.damage
        end

        if item.hasNBT then
            identity = identity ..
                " / Exact NBT unavailable"
        end
    end

    return w.Dialog({
        key = "resource_picker",
        open = true,
        title = "Select Resource",
        width = 76,

        onClose = function()
            self:close()
        end,
    }, {
        w.SearchInput({
            key = "search",
            value = input,
            placeholder = "Search resources...",
            debounce = 0.2,

            onChange = function(text)
                self.input:set(text)
                self.selected:set(0)
            end,

            onSearch = function(text)
                if self:isOpen()
                    and text ~= self.applied:get() then

                    self:search(
                        text, self.kind:get()
                    )
                end
            end,
        }),

        ui.row({
            layout = { gap = 1 },
        }, categories),

        Label(information, true),

        w.ListView({
            key = "results:" ..
                self.generation .. ":" .. page.number,

            items = page.rows,
            selected = self.selected:get(),

            layout = {
                height = PAGE_SIZE + 2,
            },

            getLabel = itemLabel,

            onChange = function(index)
                self.selected:set(index)
            end,

            onActivate = function(row)
                self:choose(row)
            end,
        }),

        Label(detail),
        Label(identity, true),

        ui.row({
            layout = {
                justify = "space-between",
                gap = 1,
            },
        }, {
            ui.row({
                layout = { gap = 1 },
            }, {
                w.Button({
                    text = "Previous",
                    disabled =
                        page.number <= 1 or pending,

                    onClick = function()
                        self:loadPage(page.number - 1)
                    end,
                }),

                w.Button({
                    text = "Next",
                    disabled =
                        not page.hasNext or pending,

                    onClick = function()
                        self:loadPage(page.number + 1)
                    end,
                }),
            }),

            ui.row({
                layout = { gap = 1 },
            }, {
                w.Button({
                    text = "Cancel",

                    onClick = function()
                        self:close()
                    end,
                }),

                w.Button({
                    text = item and item.kind == "item"
                        and "Next" or "Select",
                    disabled = not canSelect,

                    onClick = function()
                        self:choose(item)
                    end,
                }),
            }),
        }),
    })
end

function Picker:edit(resource, onSelect)
    assert(resource.kind == "item",
        "Expected an item resource")

    self.onSelect = onSelect

    ui.batch(function()
        self:beginEdit(resource, false)
        self.visible:set(true)
    end)
end

return Picker

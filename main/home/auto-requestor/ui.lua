
package.path =
    "/home/?.lua;" ..
    "/home/?/init.lua;" ..
    "/home/ocui-core/?.lua;" ..
    package.path

local ui = require("ocui")
local w = require("widgets")
local term = require("term")
local fs = require("filesystem")
local serialization = require("serialization")
local profiler = require("system.profiler")

local ar = require("auto-requestor.service")
local Rules = require("auto-requestor.rules")
local Catalog = require("auto-requestor.catalogue.catalog")
local Picker = require("auto-requestor.catalogue.item_picker")

local catalog = Catalog.open()
local picker = Picker.new(catalog)

local app

-- Application state

local data = ui.signal({
    status = ar.status(),
    groups = ar.getGroups(),
    rules = ar.getRules(),
})

local selected = ui.signal("")
local selection = ui.signal({})

local function setSingle(key)
    selected:set(key)
    selection:set({[key] = true})
end

local UI_PATH = "/home/auto-requestor/ui.dat"

local function readCollapsed(path)
    local f = assert(io.open(path, "r"))
    local raw, err = f:read("*a")
    f:close()
    assert(raw, err)

    local saved = serialization.unserialize(raw)
    assert(type(saved) == "table", "Invalid UI preferences")

    local result = {}

    for id, value in pairs(saved) do
        if type(id) == "number"
            and id >= 2
            and id % 1 == 0
            and value == true then

            result[id] = true
        end
    end

    return result
end

local function loadCollapsed()
    for _, path in ipairs({
        UI_PATH,
        UI_PATH .. ".bak",
    }) do
        if fs.exists(path) then
            local ok, result = pcall(readCollapsed, path)

            if ok then return result end
        end
    end

    return {}
end

local function saveCollapsed(state)
    local tmp = UI_PATH .. ".tmp"
    local backup = UI_PATH .. ".bak"

    local f = assert(io.open(tmp, "w"))

    local ok, err = f:write(
        serialization.serialize(state)
    )

    local flushed, flushErr = f:flush()
    local closed, closeErr = f:close()

    assert(ok, err)
    assert(flushed, flushErr)
    assert(
        closed ~= false and not closeErr,
        closeErr or "Close failed"
    )

    readCollapsed(tmp)

    if fs.exists(UI_PATH) then
        if fs.exists(backup) then
            assert(fs.remove(backup))
        end

        assert(fs.rename(UI_PATH, backup))
    end

    local renamed, reason = fs.rename(tmp, UI_PATH)

    if not renamed then
        if fs.exists(backup)
            and not fs.exists(UI_PATH) then

            fs.rename(backup, UI_PATH)
        end

        error(reason or "Could not save UI preferences")
    end
end

local collapsed = ui.signal(loadCollapsed())
local editor = ui.signal(nil)
local message = ui.signal("")
local busy = ui.signal(false)

local pending
local lastVersion
local lastRunning

-- Basic widgets

local function Label(text, colour)
    text = tostring(text or "")

    return ui.node({
        layout = {height = 1},

        paint = function(_, c, ctx)
            c:text(
                1, 1, text,
                w.Style.get(ctx, colour or "foreground"),
                w.Style.get(ctx, "background")
            )
        end,
    })
end

local function Button(text, fn, disabled)
    return w.Button({
        text = text,
        onClick = fn,
        disabled = disabled == true,
    })
end

local function Row(children)
    return ui.row({
        layout = {
            gap = 1,
            align = "center",
        },
    }, children)
end

local function formatAmount(n)
    if n == nil then return "?" end

    if n >= 1e9 then
        return string.format("%.2fG", n / 1e9)
    elseif n >= 1e6 then
        return string.format("%.2fM", n / 1e6)
    elseif n >= 1e3 then
        return string.format("%.2fk", n / 1e3)
    end

    return tostring(n)
end

local function resourceName(resource, label)
    if not resource then
        return "Not selected"
    end

    if label then return label end
    if resource.label then return resource.label end

    if resource.kind == "fluid"
        or resource.kind == "essentia" then

        return resource.name
    end

    return resource.name
        .. ":" .. tostring(resource.damage or 0)
end

local function resourceAmount(resource, n)
    local suffix = ""

    if resource then
        if resource.kind == "fluid" then
            suffix = " L"
        elseif resource.kind == "essentia" then
            suffix = " Ess"
        end
    end

    return formatAmount(n) .. suffix
end

-- Service communication

local function refresh()
    local status = ar.status()

    if status.version ~= lastVersion
        or status.running ~= lastRunning then

        data:set({
            status = status,
            groups = ar.getGroups(),
            rules = ar.getRules(),
        })

        lastVersion = status.version
        lastRunning = status.running
    end

    if not pending then return end

    local result = ar.getCommand(pending.ticket)

    if not result then
        if not status.running then
            pending = nil
            busy:set(false)
            message:set("Service stopped")
        end

        return
    end

    local command = pending

    pending = nil
    busy:set(false)

    if result.ok then
        message:set("Command completed")

        if command.closeEditor then
            editor:set(nil)
        end

        if command.selectPrefix then
            setSingle(
                command.selectPrefix
                .. tostring(result.value)
            )
        end
    else
        message:set(
            result.error or "Command failed"
        )
    end
end

local function submit(ticket, err, options)
    if not ticket then
        message:set(err or "Command rejected")
        return
    end

    options = options or {}

    pending = {
        ticket = ticket,
        closeEditor = options.closeEditor,
        selectPrefix = options.selectPrefix,
    }

    busy:set(true)
    message:set("Pending command #" .. ticket)
end

local function send(fn, options)
    if busy:get() then return end

    local ticket, err = fn()

    submit(ticket, err, options)
end

-- List construction

local function ruleRow(entry)
    return {
        key = "r" .. entry.id,
        kind = "rule",
        entry = entry,
    }
end

local function buildRows(snapshot)
    local rows = {}
    local closed = collapsed:get()
    local buckets = {}

    for _, entry in ipairs(snapshot.rules) do
        local id = entry.rule.groupId

        buckets[id] = buckets[id] or {}

        local bucket = buckets[id]
        bucket[#bucket + 1] = entry
    end

    -- Default group is displayed as ungrouped.

    for _, entry in ipairs(buckets[1] or {}) do
        rows[#rows + 1] = ruleRow(entry)
    end

    for _, entry in ipairs(snapshot.groups) do
        if entry.id ~= 1 then
            local members = buckets[entry.id] or {}

            local occupied = 0
            local reserved = 0
            local active = 0

            for _, member in ipairs(members) do
                local rt = member.runtime

                if rt.occupied then
                    occupied = occupied + 1
                end

                if rt.active then
                    active = active + 1
                end

                if rt.reserved and not rt.active then
                    reserved = reserved + 1
                end
            end

            rows[#rows + 1] = {
                key = "g" .. entry.id,
                kind = "group",
                entry = entry,
                count = #members,

                occupied = occupied,
                active = active,
                reserved = reserved,

                collapsed = closed[entry.id] == true,
            }

            if not closed[entry.id] then
                for _, member in ipairs(members) do
                    rows[#rows + 1] = ruleRow(member)
                end
            end
        end
    end

    return rows
end

local function toggleGroup(id)
    local nextState = Rules.copy(collapsed:get())

    nextState[id] = not nextState[id] or nil

    collapsed:set(nextState)

    local ok, err = pcall(saveCollapsed, nextState)

    if not ok then
        message:set(
            "Could not save UI preferences: "
            .. tostring(err)
        )
    end
end

local function conditionText(rule, rt)
    local c = rule.condition

    if c.kind == "always" then
        return "Always"
    end

    local op = c.kind == "above" and ">" or "<"

    return resourceName(c.resource, rt.conditionLabel)
        .. "  "
        .. resourceAmount(c.resource, rt.stock)
        .. " " .. op .. " "
        .. resourceAmount(c.resource, c.threshold)
end

local function requestText(rule, rt)
    return resourceName(rule.target, rt.targetLabel)
        .. " x" .. resourceAmount(rule.target, rule.amount)
end

local function renderRow(c, row, x, y, width, active, ctx)
    local S = w.Style

    local bg = S.get(ctx,
        active and "selected" or "background")

    local fg = S.get(ctx, "foreground")

    if row.kind == "group" then
        local group = row.entry.group
        local limit = group.maxActive or 0

        local capacity =
            tostring(row.occupied or 0)
            .. "/"
            .. (limit > 0
                and tostring(limit) or "-")

        local text =
            (row.collapsed and "[+] " or "[-] ")
            .. group.name
            .. " (" .. row.count .. ")"
            .. " [" .. capacity .. "]"
            .. (group.sticky and " [Sticky]" or "")
            .. (group.enabled and "" or " [Disabled]")

        local colour = S.get(ctx, "accent")

        if limit > 0
            and row.occupied > limit then

            colour = S.get(ctx, "danger")
        end

        c:text(x, y, text, colour, bg)
        return
    end

    local rule = row.entry.rule
    local rt = row.entry.runtime

    local a = math.floor(width * 0.43)
    local b = math.floor(width * 0.37)

    local function field(offset, size, text, colour)
        if size <= 0 then return end

        local cell = c:clip({
            x = x + offset,
            y = y,
            width = size,
            height = 1,
        })

        cell:text(
            x + offset, y, text,
            colour or fg, bg
        )
    end

    local status = rt.effectiveEnabled
        and rt.status or "disabled"

    local colour = fg

    if status == "crafting"
        or status == "computing"
        or status == "binding"
        or status == "ready" then

        colour = S.get(ctx, "accent")

    elseif status == "unbound"
        or status:find("error")
        or status == "failed" then

        colour = S.get(ctx, "danger")
    end

    local displayStatus = status

    if status == "queued"
        and rt.waitReason == "group_limit" then

        displayStatus = "group_limit"
    end

    if rt.reserved then
        displayStatus = "*" .. displayStatus
    end

    field(0, a - 1, conditionText(rule, rt))
    field(a, b - 1, requestText(rule, rt))
    field(a + b, width - a - b, displayStatus, colour)
end

-- Rule editor

local function openRule(entry)
    local rule = entry and entry.rule

    editor:set({
        kind = "rule",
        id = entry and entry.id,

        groupId = rule and rule.groupId or 1,
        order = tostring(rule and rule.order or 0),
        enabled = not rule or rule.enabled,

        conditionKind =
            rule and rule.condition.kind or "below",

        conditionResource =
            rule and rule.condition.resource,

        conditionLabel =
            entry and entry.runtime.conditionLabel,

        threshold = tostring(
            rule and rule.condition.threshold or 0
        ),

        target = rule and rule.target,

        targetLabel =
            entry and entry.runtime.targetLabel,

        amount = tostring(rule and rule.amount or 1),

        checkInterval = tostring(
            rule and rule.checkInterval or 10
        ),

        cooldown = tostring(
            rule and rule.cooldown or 30
        ),
    })

    message:set("")
end

local function changeDraft(key, value)
    local draft = editor:get()

    if not draft then return end

    local nextDraft = Rules.copy(draft)

    nextDraft[key] = value

    editor:set(nextDraft)
end

local function selectResource(key, labelKey)
    picker:open(function(resource)
        local draft = Rules.copy(editor:get())

        if not draft then return end

        draft[key] = resource
        draft[labelKey] = resource.label

        editor:set(draft)
    end, "all")
end

local function copyConditionToTarget()
    local draft = editor:get()

    if not draft or draft.conditionKind == "always"
        or not draft.conditionResource
        or busy:get() then
        return
    end

    local nextDraft = Rules.copy(draft)

    nextDraft.target = Rules.copy(draft.conditionResource)
    nextDraft.targetLabel = draft.conditionLabel
        or draft.conditionResource.label

    editor:set(nextDraft)
end

local function withLabel(resource, label)
    if not resource then return nil end

    local result = Rules.copy(resource)

    if label then
        result.label = label
    end

    return result
end

local function saveRule()
    local d = editor:get()

    local rule = {
        groupId = d.groupId,
        order = tonumber(d.order),
        enabled = d.enabled,

        condition = {
            kind = d.conditionKind,
            resource = withLabel(
                d.conditionResource,
                d.conditionLabel
            ),
            threshold = tonumber(d.threshold),
        },

        target = withLabel(
            d.target,
            d.targetLabel
        ),
        amount = tonumber(d.amount),
        checkInterval = tonumber(d.checkInterval),
        cooldown = tonumber(d.cooldown),
    }

    if not rule.order
        or (
            d.conditionKind ~= "always"
            and not rule.checkInterval
        ) then
        message:set("Invalid numeric field")
        return
    end

    send(function()
        if d.id then
            return ar.updateRule(d.id, rule)
        end

        return ar.addRule(rule)
    end, {
        closeEditor = true,
        selectPrefix = "r",
    })
end

local function Input(key, value, numeric)
    return w.TextInput({
        key = key,
        value = value,
        numeric = numeric == true,

        onChange = function(text)
            changeDraft(key, text)
        end,

        layout = {
            width = 20,
        },
    })
end

local function Field(label, key, value, numeric)
    return ui.column({
        layout = {gap = 0},
    }, {
        Label(label, "muted"),
        Input(key, value, numeric),
    })
end

local function closeEditor()
    if not busy:get() then
        editor:set(nil)
        message:set("")
    end
end

local function ruleEditor(d, snapshot)
    local groups = {}

    for _, entry in ipairs(snapshot.groups) do
        groups[#groups + 1] = {
            value = entry.id,

            label = entry.id == 1
                and "Ungrouped"
                or entry.group.name,
        }
    end

    local function modeButton(text, mode)
        return Button(
            d.conditionKind == mode
                and "[" .. text .. "]" or text,

            function()
                changeDraft("conditionKind", mode)
            end
        )
    end

    local children = {
        Row({
            w.Select({
                key = "group",
                value = d.groupId,
                options = groups,

                layout = {width = 32},

                onChange = function(value)
                    changeDraft("groupId", value)
                end,
            }),

            w.Checkbox({
                text = "Enabled",
                checked = d.enabled,

                onChange = function(value)
                    changeDraft("enabled", value)
                end,
            }),
        }),

        Label("CONDITION", "accent"),

        Row({
            modeButton("Above", "above"),
            modeButton("Below", "below"),
            modeButton("Always", "always"),
        }),
    }

    if d.conditionKind ~= "always" then
        children[#children + 1] = Label(
            resourceName(
                d.conditionResource,
                d.conditionLabel
            )
        )

        children[#children + 1] = Row({
            Button("Select resource", function()
                selectResource(
                    "conditionResource",
                    "conditionLabel"
                )
            end),

            Field(
                "Threshold",
                "threshold",
                d.threshold,
                true
            ),
        })
    end

    children[#children + 1] =
        Label("REQUEST", "accent")

    children[#children + 1] = Label(
        resourceName(d.target, d.targetLabel)
    )

    children[#children + 1] = Row({
        Button("Select target", function()
            selectResource("target", "targetLabel")
        end),

        Button(
            "Use Condition Resource",
            copyConditionToTarget,
            busy:get()
                or d.conditionKind == "always"
                or not d.conditionResource
        ),

        Field("Amount", "amount", d.amount, true),
    })

    children[#children + 1] =
        Label("SCHEDULING", "accent")

    local scheduling = {}

    if d.conditionKind ~= "always" then
        scheduling[#scheduling + 1] = Field(
            "Check interval (s)",
            "checkInterval",
            d.checkInterval
        )
    end

    scheduling[#scheduling + 1] = Field(
        "Cooldown (s)",
        "cooldown",
        d.cooldown
    )

    scheduling[#scheduling + 1] = Field(
        "Order",
        "order",
        d.order,
        true
    )

    children[#children + 1] = Row(scheduling)

    children[#children + 1] = Label(
        message:get(), "muted"
    )

    children[#children + 1] = Row({
        Button("Cancel", closeEditor, busy:get()),
        Button("Save", saveRule, busy:get()),
    })

    return w.Dialog({
        key = "rule_editor",
        title = d.id
            and ("Edit Rule #" .. d.id)
            or "New Rule",

        width = 76,
        onClose = closeEditor,
    }, children)
end

-- Group editor

local function openGroup(entry)
    editor:set({
        kind = "group",
        id = entry and entry.id,

        name = entry and entry.group.name or "",

        order = tostring(
            entry and entry.group.order or 0
        ),

        enabled = not entry or entry.group.enabled,

        maxActive = tostring(
            entry and entry.group.maxActive or 0
        ),

        sticky = entry ~= nil
            and entry.group.sticky == true,
    })

    message:set("")
end

local function saveGroup()
    local d = editor:get()

    local group = {
        name = d.name,
        order = tonumber(d.order),
        enabled = d.enabled,

        maxActive = tonumber(d.maxActive),
        sticky = d.sticky,
    }

    if not group.order then
        message:set("Invalid order")
        return
    end

    if not group.maxActive
        or group.maxActive < 0
        or group.maxActive >= math.huge
        or group.maxActive % 1 ~= 0 then

        message:set("Invalid max active")
        return
    end

    send(function()
        if d.id then
            return ar.updateGroup(d.id, group)
        end

        return ar.addGroup(group)
    end, {
        closeEditor = true,
        selectPrefix = "g",
    })
end

local function groupEditor(d)
    return w.Dialog({
        key = "group_editor",

        title = d.id
            and "Edit Group" or "New Group",

        width = 50,
        onClose = closeEditor,
    }, {
        Label("Group name"),

        w.TextInput({
            key = "group_name",
            value = d.name,

            onChange = function(value)
                changeDraft("name", value)
            end,
        }),

        Field("Order", "order", d.order, true),

        Field(
            "Max active (0 = unlimited)",
            "maxActive",
            d.maxActive,
            true
        ),

        w.Checkbox({
            text = "Sticky",
            checked = d.sticky,

            onChange = function(value)
                changeDraft("sticky", value)
            end,
        }),

        w.Checkbox({
            text = "Enabled",
            checked = d.enabled,

            onChange = function(value)
                changeDraft("enabled", value)
            end,
        }),

        Label(message:get(), "muted"),

        Row({
            Button("Cancel", closeEditor, busy:get()),
            Button("Save", saveGroup, busy:get()),
        }),
    })
end

-- Selected rule details

local function details(row)
    if not row then
        return ui.column({}, {
            Label("No selection", "muted"),
            Label(""),
            Label(""),
        })
    end

    local e = row.entry

    if row.kind == "group" then
        local group = e.group
        local limit = group.maxActive or 0

        return ui.column({}, {
            Label(
                "Group #" .. e.id
                .. ": " .. group.name
            ),

            Label(
                tostring(row.count) .. " rules | "
                .. "Active: " .. (row.active or 0)
                .. " | Reserved: " .. (row.reserved or 0)
                .. " | Max: "
                .. (limit > 0
                    and tostring(limit)
                    or "Unlimited")
            ),

            Label(
                (group.enabled
                    and "Enabled" or "Disabled")
                .. " | Sticky: "
                .. (group.sticky and "On" or "Off"),
                "muted"
            ),
        })
    end

    local r = e.rule
    local rt = e.runtime

    return ui.column({}, {
        Label(
            "Rule #" .. e.id
            .. " | Check: "
            .. (r.condition.kind == "always"
                and "N/A"
                or (tostring(r.checkInterval) .. "s"))
            .. " | Cooldown: " .. r.cooldown .. "s"
            .. " | Craftable: "
            .. (rt.bound and "Bound" or "Unbound")
            .. (rt.reserved and " | Reserved" or "")
        ),

        Label(
            "Requests: " .. (rt.requestCount or 0)
            .. " | Completed: " .. (rt.completedCount or 0)
            .. " | Cancelled: " .. (rt.cancelledCount or 0)
            .. " | Failed: " .. (rt.failureCount or 0)
            .. " | Simulated: " .. (rt.simulatedCount or 0)
        ),

        Label(
            rt.lastError
                and ("Error: " .. rt.lastError)
                or ("Last result: "
                    .. (rt.lastResult or "-")),

            rt.lastError and "danger" or "muted"
        ),
    })
end

-- Delete confirmation

local function confirmDelete(row)
    editor:set({
        kind = "delete",
        objectKind = row.kind,
        id = row.entry.id,
    })

    message:set("")
end

local function deleteEditor(d)
    return w.Dialog({
        key = "delete_editor",
        title = "Confirm deletion",
        width = 48,
        onClose = closeEditor,
    }, {
        Label(
            "Delete " .. d.objectKind
            .. " #" .. d.id .. "?"
        ),

        Label(message:get(), "danger"),

        Row({
            Button("Cancel", closeEditor, busy:get()),

            Button("Delete", function()
                send(function()
                    if d.objectKind == "group" then
                        return ar.removeGroup(d.id)
                    end

                    return ar.removeRule(d.id)
                end, {closeEditor = true})
            end, busy:get()),
        }),
    })
end

-- Batch editor

local function openBatch(ids, deleting)
    editor:set({
        kind = deleting and "batchDelete" or "batch",
        ids = Rules.copy(ids),

        groupId = 0,
        amount = "",
        checkInterval = "",
        cooldown = "",
        order = "",
    })

    message:set("")
end

local function saveBatch()
    local d = editor:get()
    local patch = {}

    if d.groupId ~= 0 then
        patch.groupId = d.groupId
    end

    for _, key in ipairs({
        "amount",
        "checkInterval",
        "cooldown",
        "order",
    }) do
        if d[key] ~= "" then
            local value = tonumber(d[key])

            if not value then
                message:set("Invalid field: " .. key)
                return
            end

            patch[key] = value
        end
    end

    send(function()
        return ar.batchUpdate(d.ids, patch)
    end, {closeEditor = true})
end

local function batchEditor(d, snapshot)
    local groups = {
        {
            value = 0,
            label = "Unchanged",
        },
    }

    for _, entry in ipairs(snapshot.groups) do
        groups[#groups + 1] = {
            value = entry.id,

            label = entry.id == 1
                and "Ungrouped"
                or entry.group.name,
        }
    end

    return w.Dialog({
        key = "batch_editor",
        title = "Batch Edit - " .. #d.ids .. " rules",
        width = 76,
        onClose = closeEditor,
    }, {
        Label(
            "Leave fields empty to keep existing values.",
            "muted"
        ),

        Label("GROUP", "accent"),

        w.Select({
            key = "batch_group",
            value = d.groupId,
            options = groups,

            layout = {width = 32},

            onChange = function(value)
                changeDraft("groupId", value)
            end,
        }),

        Label("SCHEDULING", "accent"),

        Row({
            Field(
                "Check interval (s)",
                "checkInterval",
                d.checkInterval
            ),

            Field(
                "Cooldown (s)",
                "cooldown",
                d.cooldown
            ),
        }),

        Row({
            Field("Amount", "amount", d.amount, true),
            Field("Order", "order", d.order, true),
        }),

        Label(message:get(), "muted"),

        Row({
            Button("Cancel", closeEditor, busy:get()),
            Button("Apply", saveBatch, busy:get()),
        }),
    })
end

local function batchDeleteEditor(d)
    return w.Dialog({
        key = "batch_delete_editor",
        title = "Confirm deletion",
        width = 48,
        onClose = closeEditor,
    }, {
        Label("Delete " .. #d.ids .. " rules?"),

        Label(
            "Rules with active jobs cannot be deleted.",
            "muted"
        ),

        Label(message:get(), "danger"),

        Row({
            Button("Cancel", closeEditor, busy:get()),

            Button("Delete", function()
                send(function()
                    return ar.batchRemove(d.ids)
                end, {closeEditor = true})
            end, busy:get()),
        }),
    })
end

-- Main view

local function view()
    local snapshot = data:get()
    local status = snapshot.status
    local d = editor:get()

    local rows = buildRows(snapshot)
    local keys = selection:get()

    local index = 0
    local current
    local ids = {}

    for i, row in ipairs(rows) do
        if row.key == selected:get() then
            index = i
        end

        if keys[row.key] and row.kind == "group" then
            current = row
        end
    end

    for _, entry in ipairs(snapshot.rules) do
        if keys["r" .. entry.id] then
            ids[#ids + 1] = entry.id
            current = ruleRow(entry)
        end
    end

    local multiple = #ids > 1

    if multiple then
        current = nil
    end

    local blocked = busy:get() or not status.running
    local enabledCount = 0
    local activeCount = 0

    for _, entry in ipairs(snapshot.rules) do
        if entry.runtime.effectiveEnabled then
            enabledCount = enabledCount + 1
        end

        if entry.runtime.active then
            activeCount = activeCount + 1
        end
    end

    local function editSelected()
        if not current then return end

        if current.kind == "group" then
            openGroup(current.entry)
        else
            openRule(current.entry)
        end
    end

    local main = ui.column({
        key = "main",
        disabled = d ~= nil or picker:isOpen(),

        layout = {
            padding = 2,
            gap = 1,
        },
    }, {
        Label(
            "AUTO REQUESTOR | "
            .. status.mode .. " | "
            .. (not status.running and "Stopped"
                or status.paused and "Paused"
                or "Running"),

            "accent"
        ),

        Label(
            #snapshot.rules .. " rules | "
            .. enabledCount .. " enabled | "
            .. activeCount .. " active jobs"
        ),

        Row({
            Button(
                status.paused and "Resume" or "Pause",

                function()
                    send(status.paused
                        and ar.resume or ar.pause)
                end,

                blocked
            ),

            Button("+ Rule", function()
                openRule()
            end, blocked),

            Button("+ Group", function()
                openGroup()
            end, blocked),

            Button("Exit", function()
                app:stop()
            end),
        }),

        w.ListView({
            key = "rules",
            items = rows,
            selected = index,
            renderRow = renderRow,

            multiSelect = true,
            selection = keys,

            getKey = function(row)
                return row.key
            end,

            rangeSelectable = function(row)
                return row.kind == "rule"
            end,

            toggleKeys = function(row)
                if row.kind == "rule" then
                    return {row.key}
                end

                local result = {}

                for _, entry in ipairs(snapshot.rules) do
                    if entry.rule.groupId == row.entry.id then
                        result[#result + 1] = "r" .. entry.id
                    end
                end

                return result
            end,

            layout = {
                basis = 10,
                flexGrow = 1,
                flexShrink = 1,
                minHeight = 4,
            },

            onSelectionChange = function(nextKeys, _, row, mode)
                nextKeys = Rules.copy(nextKeys)

                if mode ~= "single" then
                    -- Group headers are not batch-edit targets.
                    for key in pairs(nextKeys) do
                        if key:sub(1, 1) == "g" then
                            nextKeys[key] = nil
                        end
                    end
                end

                selected:set(row and row.key or "")
                selection:set(nextKeys)
            end,

            onRowClick = function(row, _, column)
                if row.kind == "group"
                    and column <= 3 then

                    toggleGroup(row.entry.id)
                end
            end,

            onActivate = function(row)
                if multiple then
                    if not blocked then
                        openBatch(ids)
                    end

                elseif current then
                    if current.kind == "group" then
                        toggleGroup(current.entry.id)
                    elseif not blocked then
                        openRule(current.entry)
                    end
                end
            end,
        }),

        multiple and ui.column({}, {
            Label(#ids .. " rules selected", "accent"),
            Label("Ctrl + Click to toggle selection", "muted"),
            Label("Shift + Click to select a range", "muted"),
        }) or details(current),

        multiple and Row({
            Button("Batch Edit", function()
                openBatch(ids)
            end, blocked),

            Button("Enable", function()
                send(function()
                    return ar.batchUpdate(ids, {
                        enabled = true,
                    })
                end)
            end, blocked),

            Button("Disable", function()
                send(function()
                    return ar.batchUpdate(ids, {
                        enabled = false,
                    })
                end)
            end, blocked),

            Button("Rebind", function()
                send(function()
                    return ar.batchRebind(ids)
                end)
            end, blocked),

            Button("Delete", function()
                openBatch(ids, true)
            end, blocked),

            Button("Clear", function()
                selected:set("")
                selection:set({})
            end),
        }) or Row({
            Button("Edit", editSelected,
                blocked or not current),

            Button("Enable/Disable", function()
                send(function()
                    local e = current.entry

                    if current.kind == "group" then
                        return ar.setGroupEnabled(
                            e.id, not e.group.enabled
                        )
                    end

                    return ar.setEnabled(
                        e.id, not e.rule.enabled
                    )
                end)
            end, blocked or not current),

            Button("Rebind", function()
                send(function()
                    return ar.rebind(current.entry.id)
                end)
            end, blocked or not current
                or current.kind ~= "rule"),

            Button("Delete", function()
                confirmDelete(current)
            end, blocked or not current),
        }),

        Label(message:get(), "muted"),
    })

    local modal = false

    -- Hide the editor while the picker owns
    -- the modal input layer.

    if d and not picker:isOpen() then
        if d.kind == "rule" then
            modal = ruleEditor(d, snapshot)
        elseif d.kind == "group" then
            modal = groupEditor(d)
        elseif d.kind == "delete" then
            modal = deleteEditor(d)
        elseif d.kind == "batch" then
            modal = batchEditor(d, snapshot)
        elseif d.kind == "batchDelete" then
            modal = batchDeleteEditor(d)
        end
    end

    return ui.stack({}, {
        main,
        modal,
        picker:view(),
    })
end

-- Runtime

app = ui.new({
    gpu = term.gpu(),
    term = term,
    theme = w.Style.defaults,
    view = view,
    profiler = profiler,
})

app:every(0.5, function()
    local e, w, c = profiler.begin()

    refresh()

    profiler.finish("AR.Refresh", e, w, c)
end)

local ok, err = app:run()

picker:close()
catalog:close()

assert(ok, err)

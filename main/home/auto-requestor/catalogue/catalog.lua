
local Catalog = {}
Catalog.__index = Catalog

local Session = {}
Session.__index = Session

local function lower(s)
    return (s:gsub("[A-Z]", string.lower))
end

local function readAll(path)
    local f = assert(io.open(path, "rb"))
    local chunks = {}

    while true do
        local data, err = f:read(8192)
        if err then
            f:close()
            error(err)
        end
        if not data or #data == 0 then break end
        chunks[#chunks + 1] = data
    end

    f:close()
    return table.concat(chunks)
end

local function readAt(f, offset, length)
    if length == 0 then return "" end

    assert(f:seek("set", offset))

    local chunks = {}
    local remaining = length

    while remaining > 0 do
        local data = assert(f:read(
            math.min(8192, remaining)
        ))

        assert(#data > 0, "Unexpected EOF")

        chunks[#chunks + 1] = data
        remaining = remaining - #data
    end

    return table.concat(chunks)
end

-- Packed ID arrays use zero-based positions.
local function idAt(data, index)
    return string.unpack("<I2", data, index * 2 + 1)
end

local function lowerBound(data, value)
    local lo = 0
    local hi = #data / 2

    while lo < hi do
        local mid = math.floor((lo + hi) / 2)

        if idAt(data, mid) < value then
            lo = mid + 1
        else
            hi = mid
        end
    end

    return lo
end

-- Intersect two sorted, packed uint16 arrays.
local function intersect(a, b)
    if #a > #b then a, b = b, a end

    local chunks = {}
    local buffer = {}

    local function emit(id)
        buffer[#buffer + 1] = string.pack("<I2", id)

        if #buffer >= 256 then
            chunks[#chunks + 1] = table.concat(buffer)
            buffer = {}
        end
    end

    if #a * 8 < #b then
        -- When one list is much smaller,
        -- binary-search the larger list.
        for i = 0, #a / 2 - 1 do
            local id = idAt(a, i)
            local j = lowerBound(b, id)

            if j < #b / 2 and idAt(b, j) == id then
                emit(id)
            end
        end
    else
        local i, j = 0, 0
        local na, nb = #a / 2, #b / 2

        while i < na and j < nb do
            local x = idAt(a, i)
            local y = idAt(b, j)

            if x == y then
                emit(x)
                i = i + 1
                j = j + 1
            elseif x < y then
                i = i + 1
            else
                j = j + 1
            end
        end
    end

    chunks[#chunks + 1] = table.concat(buffer)
    return table.concat(chunks)
end

local function gramKey(text)
    local padded = text ..
        string.rep("\0", 3 - #text)

    return string.unpack(">I3", padded)
end

function Catalog.open(path)
    path = path or
        dofile("/home/auto-requestor/config.lua").catalogue.root

    local self = setmetatable({}, Catalog)

    self.dictionary = readAll(path .. "/grams.idx")
    self.offsets = readAll(path .. "/offsets.bin")

    local magic, typeCount, total, pos =
        string.unpack("<c4BI4", self.dictionary)

    assert(magic == "AR02", "Unknown catalogue format")

    self.total = total

    self.types = {}
    self.typesById = {}
    self.typeOrder = {}

    local expectedFirst = 0

    for _ = 1, typeCount do
        local id, length, first, count

        id, length, first, count, pos =
            string.unpack("<BBI4I4", self.dictionary, pos)

        assert(length > 0, "Empty resource type")

        local name = self.dictionary:sub(
            pos, pos + length - 1
        )

        assert(#name == length, "Truncated type name")

        pos = pos + length

        assert(not self.types[name], "Duplicate type name")
        assert(not self.typesById[id], "Duplicate type ID")
        assert(first == expectedFirst, "Invalid type range")

        local entry = {
            id = id,
            name = name,
            first = first,
            count = count,
            stop = first + count,
        }

        self.types[name] = entry
        self.typesById[id] = entry

        self.typeOrder[#self.typeOrder + 1] = entry

        expectedFirst = entry.stop
    end

    assert(expectedFirst == self.total,
        "Invalid total record count")

    self.gramStart = pos

    local gramBytes = #self.dictionary - pos + 1

    assert(gramBytes >= 0 and gramBytes % 11 == 0,
        "Invalid gram dictionary")

    self.gramCount = gramBytes / 11

    assert(self.total <= 65536)
    assert(#self.offsets == (self.total + 1) * 4)

    self.records = assert(io.open(
        path .. "/records.bin", "rb"
    ))

    local postings, err = io.open(
        path .. "/postings.bin", "rb"
    )

    if not postings then
        self.records:close()
        error(err)
    end

    self.postings = postings

    -- Small FIFO record cache.
    self.cache = {}
    self.cacheSlots = {}
    self.cachePosition = 1
    self.cacheLimit = 96

    return self
end

function Catalog:getTypes()
    local result = {}

    for i, entry in ipairs(self.typeOrder) do
        result[i] = {
            name = entry.name,
            count = entry.count,
        }
    end

    return result
end

function Catalog:close()
    if self.records then
        self.records:close()
        self.records = nil
    end

    if self.postings then
        self.postings:close()
        self.postings = nil
    end

    self.cache = {}
    self.cacheSlots = {}
end

-- Binary search the packed gram dictionary.
function Catalog:lookup(key)
    local lo = 0
    local hi = self.gramCount - 1

    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local pos = self.gramStart + mid * 11

        local current = string.unpack(
            ">I3", self.dictionary, pos
        )

        if current == key then
            local offset, count = string.unpack(
                "<I4I4", self.dictionary, pos + 3
            )

            return {
                offset = offset,
                count = count,
            }

        elseif current < key then
            lo = mid + 1
        else
            hi = mid - 1
        end
    end

    return nil
end

function Catalog:record(id)
    assert(id >= 0 and id < self.total)

    local cached = self.cache[id]

    if cached then return cached end

    local start, finish = string.unpack(
        "<I4I4",
        self.offsets,
        id * 4 + 1
    )

    local data = readAt(
        self.records, start, finish - start
    )

    local kind, nbt, meta, nameLength,
          labelLength, pos = string.unpack(
        "<BBI4I2I2", data
    )

    local name = data:sub(
        pos, pos + nameLength - 1
    )

    local label = data:sub(
        pos + nameLength,
        pos + nameLength + labelLength - 1
    )

    local resourceType = assert(
        self.typesById[kind],
        "Unknown resource type ID"
    )

    assert(
        id >= resourceType.first
        and id < resourceType.stop,
        "Record outside resource type range"
    )

    local record = {
        id = id,
        kind = resourceType.name,
        name = name,
        damage = meta,
        hasNBT = nbt ~= 0,
        label = label,
        normalized = lower(label),
    }

    local slot = self.cachePosition
    local old = self.cacheSlots[slot]

    if old ~= nil then self.cache[old] = nil end

    self.cacheSlots[slot] = id
    self.cache[id] = record

    self.cachePosition =
        slot % self.cacheLimit + 1

    return record
end

function Catalog:query(text, kind)
    local terms = {}
    local keys = {}
    local seen = {}
    local verify = false

    for word in lower(text or ""):gmatch("%S+") do
        terms[#terms + 1] = word

        local n = math.min(3, #word)

        if #word > 3 then verify = true end

        for i = 1, #word - n + 1 do
            local key = gramKey(
                word:sub(i, i + n - 1)
            )

            if not seen[key] then
                seen[key] = true
                keys[#keys + 1] = key
            end
        end
    end

    local session = setmetatable({
        catalog = self,
        terms = terms,
        verify = verify,
    }, Session)

    local lo, hi = 0, self.total

    if kind and kind ~= "all" then
        local resourceType = assert(
            self.types[kind],
            "Unknown resource type: " .. tostring(kind)
        )

        lo = resourceType.first
        hi = resourceType.stop
    end

    -- Empty query: browse the catalogue by ID.
    if #keys == 0 then
        session.first = lo
        session.stop = hi
        return session
    end

    local entries = {}

    for _, key in ipairs(keys) do
        local entry = self:lookup(key)

        if not entry then
            session.ids = ""
            session.first = 0
            session.stop = 0
            return session
        end

        entries[#entries + 1] = entry
    end

    -- Always intersect the rarest grams first.
    table.sort(entries, function(a, b)
        return a.count < b.count
    end)

    local result

    for _, entry in ipairs(entries) do
        local data = readAt(
            self.postings,
            entry.offset,
            entry.count * 2
        )

        if result then
            result = intersect(result, data)
        else
            result = data
        end

        if #result == 0 then break end
    end

    session.ids = result
    session.first = lowerBound(result, lo)
    session.stop = lowerBound(result, hi)

    return session
end

function Session:candidateCount()
    return self.stop - self.first
end

function Session:page(cursor, limit)
    cursor = cursor or self.first
    limit = math.max(1, math.min(32, limit or 12))

    local rows = {}
    local examined = 0

    -- Limit random record reads per request.
    local budget = 64

    while cursor < self.stop
        and #rows < limit
        and examined < budget do

        local id

        if self.ids then
            id = idAt(self.ids, cursor)
        else
            id = cursor
        end

        cursor = cursor + 1
        examined = examined + 1

        local item = self.catalog:record(id)
        local match = true

        if self.verify then
            for _, term in ipairs(self.terms) do
                if not item.normalized:find(
                    term, 1, true
                ) then
                    match = false
                    break
                end
            end
        end

        if match then
            rows[#rows + 1] = item
        end
    end

    local nextCursor

    if cursor < self.stop then
        nextCursor = cursor
    end

    return rows, nextCursor, examined
end

return Catalog

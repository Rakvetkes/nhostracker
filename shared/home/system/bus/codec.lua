-- Bounded data-only wire format. No load(), no metatables or executable data.
local Codec = {}
local MAX_DEPTH, MAX_ENTRIES = 12, 256
local function finite(n)
    return n == n and n > -math.huge and n < math.huge
end

function Codec.encode(value, limit)
    local parts, bytes, entries, seen = {}, 0, 0, {}
    local function append(s)
        bytes = bytes + #s
        assert(bytes <= limit, "Packet too large")
        parts[#parts + 1] = s
    end
    local function field(tag, s)
        append(tag .. #s .. ":")
        append(s)
    end
    local function write(v, depth)
        assert(depth <= MAX_DEPTH, "Data too deep")
        local t = type(v)
        if t == "nil" then append("z")
        elseif t == "boolean" then append(v and "t" or "f")
        elseif t == "string" then field("s", v)
        elseif t == "number" then
            assert(finite(v), "Non-finite number")
            local s = math.type and math.type(v) == "integer"
                and tostring(v) or string.format("%.17g", v)
            field("n", s)
        elseif t == "table" then
            assert(not seen[v] and not getmetatable(v), "Invalid table")
            seen[v] = true
            local count = 0
            for k in pairs(v) do
                assert(type(k) == "string" or type(k) == "number"
                    or type(k) == "boolean", "Invalid key")
                count = count + 1
                entries = entries + 1
                assert(entries <= MAX_ENTRIES, "Too many entries")
            end
            append("a" .. count .. ":")
            for k, x in pairs(v) do
                write(k, depth + 1)
                write(x, depth + 1)
            end
            seen[v] = nil
        else error("Unsupported type: " .. t) end
    end
    local ok, err = pcall(write, value, 0)
    if not ok then return nil, tostring(err) end
    return table.concat(parts)
end

function Codec.decode(data, limit)
    if type(data) ~= "string" or #data > limit then
        return nil, "Invalid packet size"
    end
    local pos, entries = 1, 0
    local function length()
        local first, last, digits = data:find("^(%d+):", pos)
        assert(first and #digits <= 8, "Invalid length")
        pos = last + 1
        return tonumber(digits)
    end
    local function read(depth)
        assert(depth <= MAX_DEPTH, "Data too deep")
        local tag = data:sub(pos, pos)
        pos = pos + 1
        if tag == "z" then return nil
        elseif tag == "t" then return true
        elseif tag == "f" then return false
        elseif tag == "s" or tag == "n" then
            local n = length()
            assert(n <= #data - pos + 1, "Truncated data")
            local s = data:sub(pos, pos + n - 1)
            pos = pos + n
            if tag == "s" then return s end
            local v = tonumber(s)
            assert(v and finite(v), "Invalid number")
            return v
        elseif tag == "a" then
            local count = length()
            entries = entries + count
            assert(entries <= MAX_ENTRIES, "Too many entries")
            local result = {}
            for _ = 1, count do
                local k = read(depth + 1)
                assert(type(k) == "string" or type(k) == "number"
                    or type(k) == "boolean", "Invalid key")
                assert(result[k] == nil, "Duplicate key")
                local v = read(depth + 1)
                assert(v ~= nil, "Nil table entry")
                result[k] = v
            end
            return result
        end
        error("Invalid tag")
    end
    local ok, result = pcall(function()
        local v = read(0)
        assert(pos == #data + 1, "Trailing data")
        return v
    end)
    if not ok then return nil, tostring(result) end
    return result
end

return Codec


package.path = "/home/?.lua;" .. package.path

local computer = require("computer")
local Catalog = require("auto-requestor.catalogue.catalog")

local query = table.concat({...}, " ")

if query == "" then
    query = "small gear"
end

local memory = computer.freeMemory()
local start = computer.uptime()

local catalog = Catalog.open()

for _, entry in ipairs(catalog:getTypes()) do
    print(entry.name .. ":", entry.count)
end

print("Total:", catalog.total)
print("Grams:", catalog.gramCount)

print("Open time:",
    computer.uptime() - start, "s")

print("Memory delta:",
    (memory - computer.freeMemory()) / 1024,
    "KiB")

print("")
print("Searching:", query)

start = computer.uptime()

local session = catalog:query(query, "all")

print("Index time:",
    computer.uptime() - start, "s")

print("Candidates:", session:candidateCount())

start = computer.uptime()

local rows, nextCursor, examined =
    session:page(nil, 12)

print("Page time:",
    computer.uptime() - start, "s")

print("Examined:", examined)
print("Results:", #rows)

print("--------------------------")

for _, item in ipairs(rows) do
    print(item.kind, item.label)
end

print("--------------------------")
print("Has next page:", nextCursor ~= nil)

catalog:close()

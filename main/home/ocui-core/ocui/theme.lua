-- Tokens are flat semantic names; dotted names are ordinary string keys.
local M = {}
function M.extend(parent, overrides)
  local own = {}
  for k, v in pairs(overrides or {}) do own[k] = v end
  return setmetatable(own, {__index = parent})
end
function M.get(theme, token, fallback)
  local value = theme and theme[token]
  if value == nil then return fallback end
  return value
end
return M

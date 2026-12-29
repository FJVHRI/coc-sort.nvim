-- coc 匹配算法的纯 Lua 兜底（nvim-coc-lite completion/sorting.lua 的移植）
-- 排序语义：tier（0 前缀 / 1 模糊）→ cost（越低越好）→ bonus 由调用方并入。
-- sortd 不可用时，coc-sort 用这里的 match 保证同样的排序体验。
local M = {}

-- 位置 1、分隔符后、camelCase 驼峰处视为词首
local function at_boundary(text, index)
  if index <= 1 then return true end
  local prev = text:sub(index - 1, index - 1)
  if not prev:match("[%w]") or prev == "_" then return true end
  return text:sub(index, index):match("%u") ~= nil and prev:match("%l") ~= nil
end

--- 匹配 input 对 text：返回 tier（0 前缀 / 1 模糊）与 cost，不匹配返回 nil。
--- 前缀匹配 cost = #text - #input（越短越前，coc 的 defaultSortMethod）。
function M.match(text, input)
  text, input = tostring(text or ""), tostring(input or "")
  if input == "" then return 0, 0 end
  local lower_text, lower_input = text:lower(), input:lower()
  if lower_text:sub(1, #lower_input) == lower_input then
    return 0, math.max(0, #lower_text - #lower_input)
  end
  local pos, cost, last = 1, 0, 0
  for i = 1, #lower_input do
    local found = lower_text:find(lower_input:sub(i, i), pos, true)
    if not found then return nil end
    cost = cost + found - pos
    if found == last + 1 and i > 1 then cost = cost - 0.5 end
    if at_boundary(lower_text, found) then cost = cost - 1 end
    last, pos = found, found + 1
  end
  if last == 1 then cost = cost - 1 end
  return 1, math.max(0, cost)
end

return M

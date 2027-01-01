local STATUS = require("matchparen.enum").STATUS

local fn = vim.fn

local M = {}
local syntax_skip = {
   "string",
   "comment",
   "character",
   "singlequote",
   "doublequote",
   -- 'escape',
   -- 'symbol',
}

---Returns true when buffer has no syntax highlighting
---@return boolean
local function is_syntax_off()
   return vim.b.current_syntax == nil
end

---Returns name of the syntax id group
---@param synid integer
---@return string
local function get_synname(synid)
   return string.lower(fn.synIDattr(synid, "name"))
end

---Returns true when `str` contains any element from the `tbl`
---@param str string
---@param tbl string[]
---@return boolean
local function str_contains_any(str, tbl)
   for _, pattern in ipairs(tbl) do
      if str:find(pattern, 1, true) then
         return true
      end
   end
   return false
end

---Returns true when the cursor is inside any of `syntax_skip` groups
---@param line integer 0-based line number
---@param col integer 0-based column number
---@return boolean
local function is_skip_region(line, col)
   local synstack = fn.synstack(line + 1, col + 1)
   local len = #synstack
   -- Restrict long synstacks to only last 3 (it should be enough to determine String or Comment)
   for i = len, math.max(1, len - 2), -1 do
      if str_contains_any(get_synname(synstack[i]), syntax_skip) then
         return true
      end
   end
   return false
end

---Returns skip function for `search.match_pos()`
---@param line integer 0-based line number
---@param col integer 0-based column number
---@return matchparen.SkipFunction
function M.skip_by_region(line, col)
   if is_syntax_off() then
      return function()
         return STATUS.ok
      end
   end

   -- Fixes a bug when synstack() returns incorrect results on first invocation
   -- Known for `syntax sync match ... grouphere` which can be out of sync on CursorMoved
   -- Prime syntax state with synID() before calling synstack() inside is_skip_region()
   fn.synID(line + 1, col + 1, 0)

   local res = is_skip_region(line, col)
   return function(l, c)
      local match_res = is_skip_region(l, c)
      return res == match_res and STATUS.ok or STATUS.skip
   end
end

return M

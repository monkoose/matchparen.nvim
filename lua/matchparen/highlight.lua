local opts = require("matchparen.options")
local state = require("matchparen.state")
local syntax = require("matchparen.syntax")
local ts = require("matchparen.treesitter")
local STATUS = require("matchparen.enum").STATUS

local api = vim.api
local fn = vim.fn
local byte = string.byte

local M = {}
local namespace = api.nvim_create_namespace("matchparen.nvim")
local extmarks_bufnr = nil
local MAX_BATCH = 10

---Returns table of `count` lines starting from `start`
---@param start integer 0-based line number
---@param count integer number of lines to get
---@return string[]
local function get_lines(start, count)
   return api.nvim_buf_get_lines(0, start, start + count, false)
end

---Yields every bracket in `text` from `start` (1-based) in forward order.
---@param text string
---@param line integer 0-based line number
---@param start integer 1-based byte offset
---@param left_byte integer
---@param right_byte integer
local function yield_brackets(text, line, start, left_byte, right_byte)
   local i = start
   local length = #text
   while i <= length do
      local c = byte(text, i)
      if c == left_byte then
         coroutine.yield(line, i - 1, left_byte)
      elseif c == right_byte then
         coroutine.yield(line, i - 1, right_byte)
      end
      i = i + 1
   end
end

---Yields every bracket in `text` backwards from `start` (1-based).
---@param text string
---@param line integer 0-based line number
---@param start integer 1-based byte offset
---@param left_byte integer
---@param right_byte integer
local function yield_brackets_backward(text, line, start, left_byte, right_byte)
   local i = start
   while i >= 1 do
      local c = byte(text, i)
      if c == left_byte then
         coroutine.yield(line, i - 1, left_byte)
      elseif c == right_byte then
         coroutine.yield(line, i - 1, right_byte)
      end
      i = i - 1
   end
end

---Returns coroutine for finding matching brackets on the `line` and below
---Yields for each found bracket and after each line advance
---@param left_byte integer opening bracket byte
---@param right_byte integer closing bracket byte
---@param line integer 0-based line number
---@param col integer 0-based column number
---@param count integer number of lines to process
---@return thread
local function forward_matches(left_byte, right_byte, line, col, count)
   local curr_line = line
   local visible_count = 0
   local line_offset = col + 2
   local chunk_size = 2
   local lines = get_lines(curr_line, math.min(1, count))
   local idx = 1
   local text = lines[1]

   return coroutine.create(function()
      while text do
         yield_brackets(text, curr_line, line_offset, left_byte, right_byte)
         line_offset = 1

         visible_count = visible_count + 1
         curr_line = curr_line + 1
         idx = idx + 1

         if opts.skip_folds then
            local fold_end = fn.foldclosedend(curr_line + 1)
            while fold_end ~= -1 do
               local skipped = fold_end - curr_line
               curr_line = fold_end
               visible_count = visible_count + 1
               idx = idx + skipped
               fold_end = fn.foldclosedend(curr_line + 1)
            end
         else
            local fold_start = fn.foldclosed(curr_line + 1)
            if fold_start ~= -1 and fold_start ~= curr_line + 1 then
               visible_count = visible_count - 1
            end
         end

         text = lines[idx]
         if not text and visible_count < count then
            local fetch_count = math.min(chunk_size, count - visible_count)
            lines = get_lines(curr_line, fetch_count)
            chunk_size = chunk_size * 2
            idx = 1
            text = lines[1]
         end

         coroutine.yield()
      end
   end)
end

---Returns coroutine for finding matching brackets on the `line` and above
---Yields for each found bracket and after each line advance
---@param left_byte integer opening bracket byte
---@param right_byte integer closing bracket byte
---@param line integer 0-based line number
---@param col integer 0-based column number
---@param count integer number of lines to process
---@return thread
local function backward_matches(left_byte, right_byte, line, col, count)
   local curr_line = line
   local visible_count = 0
   local cursor_col = col
   local first_line = true
   local chunk_size = 2
   local lines = get_lines(curr_line, count > 0 and 1 or 0)
   local idx = #lines
   local text = lines[idx]

   return coroutine.create(function()
      while text do
         local start = first_line and cursor_col or #text
         yield_brackets_backward(text, curr_line, start, left_byte, right_byte)
         first_line = false

         visible_count = visible_count + 1
         curr_line = curr_line - 1
         idx = idx - 1

         if opts.skip_folds then
            local fold_start = fn.foldclosed(curr_line + 1)
            while fold_start ~= -1 do
               local target = fold_start - 2
               local skipped = curr_line - target
               curr_line = target
               visible_count = visible_count + 1
               idx = idx - skipped
               fold_start = fn.foldclosed(curr_line + 1)
            end
         else
            local fold_end = fn.foldclosedend(curr_line + 1)
            if fold_end ~= -1 and fold_end ~= curr_line + 1 then
               visible_count = visible_count - 1
            end
         end

         if curr_line < 0 then
            return
         end

         text = lines[idx]
         if not text and visible_count < count then
            local fetch_count = count - visible_count
            local fetch_size = math.min(chunk_size, fetch_count, curr_line + 1)
            local fetch_start = curr_line - fetch_size + 1
            lines = get_lines(fetch_start, fetch_size)
            chunk_size = chunk_size * 2
            idx = #lines
            text = lines[idx]
         end

         coroutine.yield()
      end
   end)
end

---Returns closure for finding balanced bracket
---@param left integer opening bracket byte
---@param right integer closing bracket byte
---@param backward boolean direction of the search
---@return fun(bracket: integer): SearchStatus
local function skip_same_bracket(left, right, backward)
   local count = 0
   local same_bracket = backward and right or left

   return function(bracket)
      if bracket == same_bracket then
         count = count + 1
      else
         if count == 0 then
            return STATUS.ok
         else
            count = count - 1
         end
      end
      return STATUS.skip
   end
end

---Returns 0-based current line and column
---@return integer, integer
local function get_cursor_pos()
   local pos = api.nvim_win_get_cursor(0)
   return pos[1] - 1, pos[2]
end

---Returns true if line is inside closed fold
---@param line integer 0-based line number
---@return boolean
local function is_inside_fold(line)
   return fn.foldclosed(line + 1) ~= -1
end

---Returns matched bracket option and its column or nil
---@return matchparen.MatchPairTable|nil # Searching bracket table
---@return integer # Line number
---@return integer # Column number
local function get_bracket()
   local line, col = get_cursor_pos()
   local text = api.nvim_get_current_line()

   if col > 0 and state.in_insert then
      local before_byte = byte(text, col)
      if before_byte and state.matchpairs[before_byte] then
         return state.matchpairs[before_byte], line, col - 1
      end
   end

   local cursor_byte = byte(text, col + 1)
   return cursor_byte and state.matchpairs[cursor_byte], line, col
end

---Searches for the matching bracket, uses lua coroutines and
---vim.schedule() to avoid blocking neovim ui
---@param id integer # Search id
---@param co thread
---@param skip_fn matchparen.SkipFunction
---@param callback fun(matchline?: integer, matchcol?: integer)
local function searchpair(id, co, skip_fn, callback)
   local batch_counter = 0

   local function step()
      local co_ok, found_line, found_col, bracket = coroutine.resume(co)
      if not co_ok then
         callback()
         return
      end

      if id ~= state.id then
         callback()
         return
      end

      if found_line then
         local res = skip_fn(found_line, found_col, bracket)
         if res == STATUS.abort then
            callback()
            return
         end

         if res == STATUS.ok then
            callback(found_line, found_col)
            return
         end
      end

      if batch_counter < MAX_BATCH then
         batch_counter = batch_counter + 1
         step()
      else
         batch_counter = 0

         M.remove()
         vim.schedule(function()
            if coroutine.status(co) == "dead" then
               callback()
               return
            end
            step()
         end)
      end
   end

   step()
end

---Wrapper for nvim_buf_set_extmark()
---@param bufnr integer # Buffer number
---@param line integer 0-based line number
---@param col integer 0-based column number
local function set_extmark(bufnr, line, col)
   return api.nvim_buf_set_extmark(
      bufnr,
      namespace,
      line,
      col,
      { end_col = col + 1, hl_group = opts.hl_group }
   )
end

---Add brackets highlight
---@param line integer 0-based line number
---@param col integer 0-based column number
---@param matchline integer 0-based line number
---@param matchcol integer 0-based column number
local function hl_add(line, col, matchline, matchcol)
   extmarks_bufnr = api.nvim_get_current_buf()
   set_extmark(extmarks_bufnr, line, col)
   set_extmark(extmarks_bufnr, matchline, matchcol)
end

---Removes brackets highlight by deleting buffer extmarks
function M.remove()
   if extmarks_bufnr then
      api.nvim_buf_clear_namespace(extmarks_bufnr, namespace, 0, -1)
      extmarks_bufnr = nil
   end
end

---Updates the highlight of brackets by first removing previous highlight
---and then if there is matching brackets pair at the new cursor position highlight them
function M.update()
   state.id = state.id + 1
   local id = state.id

   local mp, line, col = get_bracket()
   if not mp or is_inside_fold(line) then
      M.remove()
      return
   end

   local max_lines = api.nvim_win_get_height(0)
   local skip_bracket_fn = skip_same_bracket(mp.left, mp.right, mp.backward)
   local skip_region_fn = ts.skip_by_region(line, col, mp.backward)
      or syntax.skip_by_region(line, col)

   local skip_fn = function(l, c, bracket)
      local res = skip_region_fn(l, c)
      return res == STATUS.ok and skip_bracket_fn(bracket) or res
   end

   local matches = mp.backward and backward_matches or forward_matches
   local changedtick = api.nvim_buf_get_changedtick(0)
   local co = matches(mp.left, mp.right, line, col, max_lines)

   vim.schedule(function()
      searchpair(id, co, skip_fn, function(matchline, matchcol)
         if id ~= state.id or changedtick ~= api.nvim_buf_get_changedtick(0) then
            return
         end

         M.remove()
         if matchline then
            hl_add(line, col, matchline, matchcol)
         end
      end)
   end)
end

return M

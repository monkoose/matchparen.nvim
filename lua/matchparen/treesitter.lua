local state = require("matchparen.state")
local STATUS = require("matchparen.enum").STATUS

local api = vim.api
local ts = vim.treesitter

local M = {}

local SKIP_TYPES = {
   string = true,
   comment = true,
}

---@type matchparen.BufferCache|nil
local cache = nil

---@param sr integer
---@param sc integer
---@param er integer
---@param ec integer
---@param line integer
---@param col integer
---@return boolean
local function in_range(sr, sc, er, ec, line, col)
   if line < sr or line > er then
      return false
   end
   if line == sr and col < sc then
      return false
   end
   if line == er and col >= ec then
      return false
   end
   return true
end

---@param highlighter vim.treesitter.highlighter
---@return matchparen.TSTreeEntry[]
local function collect_trees(highlighter)
   local trees = {}
   if not highlighter.tree then
      return trees
   end

   highlighter.tree:for_each_tree(function(tree, langtree)
      if not tree then
         return
      end

      local qobj = highlighter:get_query(langtree:lang())
      local query = qobj and qobj:query()
      if not query then
         return
      end

      local skip_ids = {}
      local has_skip = false
      for id, name in ipairs(query.captures) do
         if SKIP_TYPES[name] then
            skip_ids[id] = true
            has_skip = true
         end
      end
      if not has_skip then
         return
      end

      local root = tree:root()
      local sr, _, er, ec = root:range()
      local last_line = (ec == 0 and er > sr) and (er - 1) or er

      trees[#trees + 1] = {
         root = root,
         query = query,
         skip_ids = skip_ids,
         sr = sr,
         er = last_line,
      }
   end)

   return trees
end

---@param c matchparen.BufferCache
---@param line integer
local function populate_line(c, line)
   local nodes = {}
   for i = 1, #c.trees do
      local entry = c.trees[i]
      if entry.sr <= line and entry.er >= line then
         for id, node in entry.query:iter_captures(entry.root, c.highlighter.bufnr, line, line + 1) do
            if entry.skip_ids[id] then
               local sr, sc, er, ec = node:range()
               local t = node:type()
               nodes[#nodes + 1] = {
                  node = node,
                  sr = sr,
                  sc = sc,
                  er = er,
                  ec = ec,
                  comment = t:find("comment", 1, true) ~= nil,
                  string = t:find("string", 1, true) ~= nil,
               }
            end
         end
      end
   end
   c.lines[line] = nodes
end

---@param c matchparen.BufferCache
---@param line integer
---@param col integer
---@return matchparen.SkipNode|nil
local function find_skip_node(c, line, col)
   local nodes = c.lines[line]
   if not nodes then
      populate_line(c, line)
      nodes = c.lines[line]
   end
   for i = 1, #nodes do
      local n = nodes[i]
      if in_range(n.sr, n.sc, n.er, n.ec, line, col) then
         return n
      end
   end
end

---@param skip_node matchparen.SkipNode
---@param backward boolean|nil
---@return matchparen.SkipFunction
local function make_stop_function(skip_node, backward)
   local sr, sc, er, ec = skip_node.sr, skip_node.sc, skip_node.er, skip_node.ec

   if not skip_node.comment then
      return function(l, c)
         if in_range(sr, sc, er, ec, l, c) then
            return STATUS.ok
         end
         return STATUS.abort
      end
   end

   -- Respect adjacent comments
   local chain = { sr, sc, er, ec }
   local cur = skip_node.node
   while true do
      local sib
      if backward then
         sib = cur:prev_sibling()
      else
         sib = cur:next_sibling()
      end
      if not sib or sib:type():find("comment", 1, true) == nil then
         break
      end
      local ssr, ssc, ser, sec = sib:range()
      chain[#chain + 1] = ssr
      chain[#chain + 1] = ssc
      chain[#chain + 1] = ser
      chain[#chain + 1] = sec
      cur = sib
   end

   local n = #chain
   return function(l, c)
      for i = 1, n, 4 do
         if in_range(chain[i], chain[i + 1], chain[i + 2], chain[i + 3], l, c) then
            return STATUS.ok
         end
      end
      return STATUS.abort
   end
end

---@param line integer # 0-based line number
---@param col integer # 0-based column number
---@param backward? boolean # direction of the search
---@return matchparen.SkipFunction|nil
function M.skip_by_region(line, col, backward)
   local bufnr = api.nvim_get_current_buf()
   local highlighter = ts.highlighter.active[bufnr]
   if not highlighter then
      return
   end

   local tick = api.nvim_buf_get_changedtick(bufnr)
   if
      not cache
      or cache.bufnr ~= bufnr
      or cache.tick ~= tick
      or cache.highlighter ~= highlighter
   then
      cache = {
         bufnr = bufnr,
         tick = tick,
         highlighter = highlighter,
         trees = collect_trees(highlighter),
         lines = {},
      }
   end

   local c = cache
   local skip_node = find_skip_node(c, line, col)

   -- FiXME: requires only to fix annoying bug for treesitter strings
   -- that still shows that char after the string belongs to this string
   if skip_node and skip_node.string and state.in_insert then
      if not in_range(skip_node.sr, skip_node.sc, skip_node.er, skip_node.ec, line, col + 1) then
         skip_node = nil
      end
   end

   if skip_node then
      return make_stop_function(skip_node, backward)
   end

   return function(l, col_i)
      if find_skip_node(c, l, col_i) then
         return STATUS.skip
      end
      return STATUS.ok
   end
end

return M

---@meta types

---Determines what to do with the search result for the position `line`, `col`.
---@alias matchparen.SkipFunction fun(line: integer, col: integer, bracket?: string): SearchStatus

---@alias matchparen.MatchPairTable { left: string, right: string, pattern: string, backward: boolean }

---@class matchparen.Options
---@field enabled boolean # Determines whether the plugin should be enabled at neovim startup
---@field hl_group string
---@field skip_folds boolean # Determines whether the plugin should skip closed folds

---@class matchparen.Config
---@field enabled? boolean # Determines whether the plugin should be enabled at neovim startup
---@field hl_group? string
---@field skip_folds? boolean # Determines whether the plugin should skip closed folds

---@class matchparen.TSTreeEntry
---@field root TSNode
---@field query vim.treesitter.Query
---@field skip_ids table<integer, boolean>
---@field sr integer
---@field er integer

---@class matchparen.SkipNode
---@field node TSNode
---@field sr integer
---@field sc integer
---@field er integer
---@field ec integer
---@field comment boolean
---@field string boolean

---@class matchparen.BufferCache
---@field bufnr integer
---@field tick integer
---@field highlighter vim.treesitter.highlighter
---@field trees matchparen.TSTreeEntry[]
---@field lines table<integer, matchparen.SkipNode[]>

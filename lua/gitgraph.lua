local log = require('gitgraph.log')
local config = require('gitgraph.config')
local highlights = require('gitgraph.highlights')

local M = {
  config = config.defaults,

  buf = nil, ---@type integer?
  graph = {}, ---@type I.Row[]
}

--- Setup
---@param user_config I.GGConfig
function M.setup(user_config)
  M.config = vim.tbl_deep_extend('force', M.config, user_config)

  highlights.set_highlights()

  math.randomseed(os.time())

  log.set_level(M.config.log_level)
end

--- Draws the gitgraph in buffer
---@param options I.DrawOptions
---@param args I.GitLogArgs
---@return nil
function M.draw(options, args)
  return require('gitgraph.draw').draw(M.config, options, args)
end

---@class I.RenderData
---@field graph I.Row[] Row model; `graph[i]` maps 1:1 to `lines[i]`.
---@field lines string[] Rendered rail text, one entry per row.
---@field highlights I.Highlight[] 1-based `row`/`start`/`stop` highlight spans.
---@field head_loc integer? Buffer line (1-based) of HEAD, if found.

--- Low-level render: compute the graph data without touching any buffer.
---
--- This is the stable surface for integrations (e.g. diffview) that want to
--- draw the rail themselves. Unlike `M.draw`, it creates no buffer, sets no
--- options, and installs no mappings -- it just returns the data tuple from
--- `core.gitgraph` packaged as `I.RenderData`.
---@param args? I.GitLogArgs Defaults to `{ all = true, max_count = 1024 }`.
---@param options? I.DrawOptions Defaults to `{}`.
---@return I.RenderData
function M.render_data(args, options)
  args = vim.tbl_extend('keep', args or {}, { all = true, max_count = 1024 })
  local graph, lines, highlights, head_loc = require('gitgraph.core').gitgraph(M.config, options or {}, args)
  return { graph = graph, lines = lines, highlights = highlights, head_loc = head_loc }
end

--- Tests the gitgraph plugin
function M.test()
  local lines, _failure = require('gitgraph.tests').run_tests(M.config.symbols, M.config.format.fields)

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(0, buf)

  vim.api.nvim_buf_set_lines(buf, 0, #lines, false, lines)

  local cursor_line = #lines
  vim.api.nvim_win_set_cursor(0, { cursor_line, 0 })
  vim.api.nvim_set_option_value('modifiable', false, { buf = buf })
end

--- Draws a random gitgraph
function M.random()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(0, buf)

  local lines = require('gitgraph.tests').run_random(M.config.symbols, M.config.format.fields)

  vim.api.nvim_buf_set_lines(buf, 0, #lines, false, lines)

  local cursor_line = 1
  vim.api.nvim_win_set_cursor(0, { cursor_line, 0 })
  vim.api.nvim_set_option_value('modifiable', false, { buf = buf })
end

return M

-- gitgraph.nvim <-> diffview-plus integration.
--
-- Renders the gitgraph commit rail inside diffview-plus's FileHistory panel by
-- using the public extension seams diffview-plus exposes -- no monkeypatching:
--
--   * `config.file_history_panel.entry_renderer` -- replaces the per-commit
--     `commit_format` loop with our rail renderer. The fold sign and the file
--     sub-rows stay diffview-owned, so folding, the cursor map, and <CR>/nav
--     keep working unchanged.
--   * `lib.file_history(range, args, { view_class, kind })` -- instantiates our
--     `GitGraphFileHistoryView` subclass and persists it under our own session
--     kind.
--   * `session_kinds.register(kind, { restore })` -- so a `:mksession` restore
--     reconstructs the graph view (not a plain FileHistoryView).
--
-- Cursor-follow comes for free: landing on a graph row (a `LogEntry`) routes
-- through the inherited `_install_pinned_cursor_follower` ->
-- `_resolve_pinned_target` -> `set_file`, so moving through the graph updates
-- the diff pane with no extra wiring here.

local M = {}

-- Per-view rail state: view -> { [hash] = { text, hls } }. Weak-keyed so a
-- closed view's rail is collected with it.
local rails = setmetatable({}, { __mode = "k" })

---@class GitGraph.Diffview.Config
---@field all? boolean Pass `--all` to git log (default: true).
---@field max_count? number Max commits to walk for the rail (default: 1024).
---@field hash_len? number Short-hash width drawn after the rail (default: 8).
local defaults = {
  all = true,
  max_count = 1024,
  hash_len = 8,
}

M.config = vim.deepcopy(defaults)

---Build a `hash -> { text, hls }` map from gitgraph's `render_data`.
---
---`render_data().graph[i]` maps 1:1 to `lines[i]`; the rail of a commit row
---already bakes in the vertical bars of branches passing through it, so a
---per-hash lookup stays faithful for diffview's one-line-per-entry model.
---Highlights from gitgraph are 1-based (`row`/`start`/`stop`); we rebase each
---row's spans to row-local 0 and 0-based columns for diffview's component API.
---@return table<string, { text: string, hls: { hg: string, start: integer, stop: integer }[] }>
local function build_rail()
  local gitgraph = require("gitgraph")
  local data = gitgraph.render_data({
    all = M.config.all,
    max_count = M.config.max_count,
  })

  local rail = {}
  for i, row in ipairs(data.graph) do
    local commit = row.commit
    if commit and commit.hash then
      local hls = {}
      for _, hl in ipairs(data.highlights) do
        if hl.row == i then -- gitgraph row is 1-based
          hls[#hls + 1] = {
            hg = hl.hg,
            start = hl.start - 1, -- 1-based -> 0-based column
            stop = hl.stop,
          }
        end
      end
      rail[commit.hash] = { text = data.lines[i], hls = hls }
    end
  end
  return rail
end

---`entry_renderer` for diffview-plus: draw the rail cell + short metadata into
---the commit component. Bound to a specific view so the rail lookup is
---per-view.
---@param view FileHistoryView
---@param comp RenderComponent
---@param entry LogEntry
local function render_entry(view, comp, entry)
  local rail = rails[view]
  local commit = entry.commit
  local cell = rail and commit and commit.hash and rail[commit.hash]

  if cell then
    -- `add_text` appends into the component's in-progress `line_buffer`;
    -- capture the line index and buffer offset *before* appending so the
    -- row-local highlight columns rebase correctly even if a fold sign was
    -- already emitted ahead of us.
    local line = #comp.lines
    local first = #comp.line_buffer
    comp:add_text(cell.text)
    for _, hl in ipairs(cell.hls) do
      comp:add_hl(hl.hg, line, first + hl.start, first + hl.stop)
    end
    comp:add_text(" ")
  end

  if commit and commit.hash then
    comp:add_text(commit.hash:sub(1, M.config.hash_len) .. " ", "DiffviewHash")
    -- gitgraph's `I.Commit` uses `msg` for the subject line.
    comp:add_text(commit.msg or commit.subject or "", "DiffviewFilePanelFileName")
  end
end

---Lazily build the `GitGraphFileHistoryView` subclass. Deferred to call time so
---requiring this module doesn't pull diffview in (it may not be installed).
---@return FileHistoryView
local function get_view_class()
  if M._view_class then
    return M._view_class
  end

  local oop = require("diffview.oop")
  local FileHistoryView = require("diffview.scene.views.file_history.file_history_view").FileHistoryView

  ---@class GitGraphFileHistoryView : FileHistoryView
  local GitGraphFileHistoryView = oop.create_class("GitGraphFileHistoryView", FileHistoryView)

  -- The only behavioural override: build the rail for this view and install
  -- the rail `entry_renderer` before the base view's panel renders. Everything
  -- else -- set_file, the pinned cursor follower, commit/file navigation -- is
  -- inherited, so moving through the graph drives the diff pane unchanged.
  function GitGraphFileHistoryView:post_open()
    rails[self] = build_rail()
    require("diffview.config").get_config().file_history_panel.entry_renderer = function(comp, entry, _ctx)
      render_entry(self, comp, entry)
    end
    GitGraphFileHistoryView.super_class.post_open(self)
  end

  function GitGraphFileHistoryView:close()
    rails[self] = nil
    -- Drop the shared hook so a subsequent plain FileHistory view renders
    -- normally. (Only one graph view is expected at a time.)
    local ok, dvconfig = pcall(require, "diffview.config")
    if ok then
      dvconfig.get_config().file_history_panel.entry_renderer = nil
    end
    GitGraphFileHistoryView.super_class.close(self)
  end

  M._view_class = GitGraphFileHistoryView
  return GitGraphFileHistoryView
end

M.KIND = "gitgraph_file_history"

---Register the session kind so `:mksession` restore rebuilds the graph view.
---Idempotent.
local function register_kind()
  local ok, kinds = pcall(require, "diffview.session_kinds")
  if not ok or kinds.get(M.KIND) then
    return
  end
  kinds.register(M.KIND, {
    records_cur_file = true, -- file-history-shaped: persist the active file path
    restore = function(lib, entry)
      if type(entry.args) ~= "table" then
        return
      end
      local range = type(entry.range) == "table" and entry.range or nil
      local view = lib.file_history(range, entry.args, {
        view_class = get_view_class(),
        kind = M.KIND,
      })
      if view then
        pcall(view.open, view)
      end
    end,
  })
end

---@param user_config? GitGraph.Diffview.Config
function M.setup(user_config)
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), user_config or {})
  register_kind()
end

---Open a FileHistory view with the gitgraph rail.
---@param args? string[] Extra `:DiffviewFileHistory` args.
function M.open(args)
  register_kind()
  local lib = require("diffview.lib")
  return lib.file_history(nil, args or {}, {
    view_class = get_view_class(),
    kind = M.KIND,
  })
end

return M

-- nvim --headless -u NONE -i NONE -l tests/relocate.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(root)
local move = require("agent_codex.relocate")
local uv, join, sha = vim.uv, vim.fs.joinpath, vim.fn.sha256
local tmp = assert(uv.fs_mkdtemp(vim.fn.tempname() .. "XXXXXX"))
local old, new = join(tmp, "old $HOME"), join(tmp, "new 目录")
local src, dst = join(tmp, "archive"), join(tmp, "fresh", "nvim", "codex-workbench")
local args = { source = src, target = dst, from = old, to = new, workspaces = { "A", "B" } }
local function file(base, kind, value)
  return join(base, kind, sha(value) .. ".json")
end
local function save(filename, obj)
  assert(vim.fn.writefile({ vim.json.encode(obj) }, filename, "b") == 0)
end
local function read(filename)
  return vim.json.decode(table.concat(vim.fn.readfile(filename), "\n"))
end

local function run()
  for _, dir in ipairs({ new, vim.fs.dirname(dst), src .. "/sessions", src .. "/documents", src .. "/presets" }) do
    assert(vim.fn.mkdir(dir, "p") == 1)
  end
  local source = file(src, "sessions", "A")
  local index = { projects = { [old] = "one" }, reviews = { [old] = { one = { "turn" } } },
    drafts = { [old] = { key = "draft-beef", name = old } },
    opened = { [old] = { one = { name = old }, two = {} } } }
  save(source, index)
  save(file(src, "sessions", "B"), { projects = { [old] = "one" } })
  local filename = file(src, "documents", old .. "\0thread:one")
  local doc = { format = "markdown", marker_version = 2, lines = { "## Draft <!-- codex:draft -->", "", old }, draft_row = 0,
    contexts = { { root = old, path = old .. "/$HOME.lua", row = 8, excerpt = old } } }
  save(filename, doc)
  save(file(src, "documents", old .. "\0draft-beef"), { lines = { "local draft" } })
  save(file(src, "presets", old), { test = old })
  local plan = assert(move.plan(args))
  assert(plan.sessions == 2 and plan.documents == 2 and plan.drafts == 1 and plan.presets == 1 and plan.missing == 1)
  assert(not uv.fs_lstat(dst) and not move.apply(plan, false) and not uv.fs_lstat(dst))
  save(filename, { lines = { "another edit" } })
  assert(not move.apply(plan, true) and not uv.fs_lstat(dst))
  save(filename, doc)
  assert(uv.fs_mkdir(dst, 448))
  assert(not move.apply(plan, true) and uv.fs_rmdir(dst))
  index.projects[new] = "conflict"
  save(source, index)
  assert(not move.plan(args))
  index.projects[new] = nil
  index.opened[old].two.has_draft = true
  save(source, index)
  assert(not move.plan(args))
  index.opened[old].two.has_draft = nil
  save(source, index)
  if package.config:sub(1, 1) == "/" then
    assert(uv.fs_symlink(filename, new .. "/$HOME.lua"))
    assert(not move.plan(args) and not move.apply(plan, true))
    assert(uv.fs_unlink(new .. "/$HOME.lua"))
    assert(uv.fs_symlink(src, dst))
    assert(not move.apply(plan, true) and uv.fs_unlink(dst))
  end
  assert(assert(move.apply(plan, true)).status == "imported")
  local moved = file(dst, "documents", new .. "\0thread:one")
  local copy = read(moved)
  assert(copy.lines[3] == old and copy.contexts[1].root == new and copy.contexts[1].path == new .. "/$HOME.lua")
  assert(copy.contexts[1].excerpt == old and read(file(dst, "presets", new)).test == old)
  assert(vim.deep_equal(read(source), index) and vim.deep_equal(read(filename), doc))
  local restored = read(file(dst, "sessions", "A"))
  assert(not restored.projects[old] and restored.projects[new] == "one" and restored.drafts[new].key == "draft-beef")
  assert(restored.reviews[new].one[1] == "turn" and restored.opened[new].one.name == old)
  -- Optional integration with a sibling Codex checkout, still on a private profile.
  if vim.env.CODEX_PLUGIN_DIR then
    local env = { XDG_STATE_HOME = tmp .. "/fresh", NVIM_APPNAME = "nvim", HOME = tmp, PATH = vim.env.PATH,
      TEST_PROJECT = new, TEST_OLD = old, TEST_PLUGIN = vim.env.CODEX_PLUGIN_DIR }
    local script = tmp .. "/verify.lua"
    vim.fn.writefile(vim.split([[
vim.opt.runtimepath:prepend(vim.env.TEST_PLUGIN)
local root = vim.env.TEST_PROJECT
local scope = require("codex_workbench.scope")
assert(scope.binding("A", root) == "one" and scope.binding("B", root) == "one")
assert(scope.draft_key("A", root) == "draft-beef")
assert(scope.reviews("A", root, "one")[1] == "turn")
local thread = { id = "one", root = root }
local buf = vim.api.nvim_get_current_buf()
vim.b[buf].codex_document_format = "markdown"
require("codex_workbench.document").load(thread, buf)
assert(thread.contexts[1].path == root .. "/$HOME.lua" and vim.fn.getline(3) == vim.env.TEST_OLD)
]], "\n"), script)
    local child = vim.system({ vim.v.progpath, "--headless", "-i", "NONE", "-u", "NONE", "-l", script },
      { env = env, clear_env = true }):wait(5000)
    assert(child.code == 0, child.stderr)
  end
  -- Start a fresh process for idempotence. The imported bytes may be in a
  -- different JSON key order from a new encoder, but no copy should be made.
  local function cli(action, checksum)
    return vim.system({ vim.v.progpath, "--headless", "-i", "NONE", "-u", "NONE", "-l",
      join(root, "lua/agent_codex/relocate.lua"), action, src, dst, old, new, "--confirm=" .. (checksum or plan.checksum), "A", "B" }):wait(5000)
  end
  assert(cli("apply", "stale").code ~= 0)
  local result = cli("apply")
  assert(result.code == 0 and result.stderr:find("unchanged"), result.stderr)
  local original = vim.fn.readfile(moved, "b")
  save(moved, { lines = { "user edit" } })
  assert(not move.apply(plan, true) and not move.rollback(plan, true))
  assert(read(moved).lines[1] == "user edit")
  assert(vim.fn.writefile(original, moved, "b") == 0)
  assert(not move.rollback(plan, false))
  local undo = cli("rollback")
  assert(undo.code == 0 and undo.stderr:find("withdrawn") and not uv.fs_lstat(dst), undo.stderr)
  assert(vim.deep_equal(read(filename), doc))
end

local ok, reason = xpcall(run, debug.traceback)
vim.fn.delete(tmp, "rf")
assert(ok, reason)
print("PASS: offline relocation, restart, draft and reference preservation, conflict and rollback")

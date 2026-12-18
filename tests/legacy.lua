-- nvim --headless -u NONE -i NONE -l tests/legacy.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(root)
local legacy = require("agent_codex.legacy")
local uv = vim.uv
local tmp = vim.fn.tempname() .. " 备份 $HOME"
local project, other = "/old path/工程", "/old path/elsewhere"

local function filename(value)
  return vim.fn.sha256(value) .. ".json"
end

local function store(kind, name, body)
  local path = tmp .. "/" .. kind .. "/" .. name
  assert(vim.fn.writefile({ body }, path, "b") == 0)
  return path
end

local function rows(items)
  local map = {}
  for _, item in ipairs(items) do
    assert(not map[item.file])
    map[item.file] = item
  end
  return map
end

local function snapshot()
  local entries = {}
  for _, kind in ipairs({ "sessions", "documents", "presets" }) do
    for _, file in ipairs(vim.fn.readdir(tmp .. "/" .. kind)) do
      local path = tmp .. "/" .. kind .. "/" .. file
      local stat = assert(uv.fs_lstat(path))
      entries[path] = { stat.ino, stat.mtime, vim.fn.readfile(path, "b") }
    end
  end
  return entries
end

local function tests()
  assert(not legacy.inspect(".", {}))
  assert(not legacy.inspect(tmp, { "A" }))
  assert(vim.fn.mkdir(tmp) == 1)
  assert(not legacy.inspect(tmp, {}))
  for _, dir in ipairs({ "sessions", "documents", "presets" }) do
    assert(vim.fn.mkdir(tmp .. "/" .. dir) == 1)
  end
  assert(legacy.inspect(tmp, {}).complete)
  store("sessions", filename("A"), vim.json.encode({
    projects = { [project] = "same" },
    opened = { [project] = { same = { name = "private" }, opened = {} } },
    drafts = { [project] = { name = "private", key = "draft-ba5e" } },
    reviews = { [project] = { reviewed = { "private" } } },
  }))
  store("sessions", filename("B"), vim.json.encode({
    projects = { [project] = "same" }, drafts = { [other] = "draft-abc" },
  }))

  local same = filename(project .. "\0thread:same")
  local bare = filename(other .. "\0draft-abc")
  local orphan = filename("unknown")
  store("documents", same, "private document")
  store("documents", bare, "private draft")
  store("documents", same .. ".before-apply.123", "backup")
  store("documents", orphan, "private orphan")
  store("presets", filename(project), "private presets")
  store("presets", orphan, "private orphan")

  local before = snapshot()
  local report = assert(legacy.inspect(tmp, { "B", "A", "A" }))
  assert(report.complete and #report.sessions == 2)
  assert(#report.documents == 6 and #report.presets == 3)
  local docs, presets = rows(report.documents), rows(report.presets)
  assert(docs[same].status == "present" and docs[same].key == "thread:same")
  assert(vim.deep_equal(docs[same].workspaces, { "A", "B" }))
  assert(docs[bare].status == "present" and docs[bare].root == other)
  assert(docs[filename(project .. "\0draft-ba5e")].status == "missing")
  assert(docs[filename(project .. "\0thread:reviewed")].status == "missing")
  assert(docs[filename(project .. "\0thread:opened")].status == "missing")
  assert(docs[orphan].status == "orphan" and presets[orphan].status == "orphan")
  assert(presets[filename(project)].status == "present" and presets[filename(other)].status == "missing")
  assert(not vim.inspect(report):find("private"))
  assert(vim.deep_equal(report, legacy.inspect(tmp, { "A", "B" })))
  assert(vim.deep_equal(before, snapshot()))

  local partial = legacy.inspect(tmp, { "A", "missing" })
  assert(not partial.complete)
  assert(rows(partial.sessions)[filename("missing")].status == "missing")
  assert(rows(partial.sessions)[filename("B")].status == "unmapped")
  assert(rows(partial.documents)[bare].status == "unmapped")

  store("sessions", filename("bad"), "{invalid")
  local broken = legacy.inspect(tmp, { "A", "B", "bad" })
  assert(not broken.complete and rows(broken.sessions)[filename("bad")].status == "invalid")
  assert(rows(broken.presets)[orphan].status == "unmapped")
  assert(uv.fs_rename(tmp .. "/sessions", tmp .. "/excluded"))
  local no_index = legacy.inspect(tmp, {})
  assert(not no_index.complete and rows(no_index.documents)[orphan].status == "unmapped")
  assert(uv.fs_rename(tmp .. "/excluded", tmp .. "/sessions"))
  if package.config:sub(1, 1) == "/" then
    local file = tmp .. "/sessions/" .. filename("link")
    assert(uv.fs_symlink(tmp .. "/sessions/" .. filename("A"), file))
    local unsafe = legacy.inspect(tmp, { "link" })
    assert(rows(unsafe.sessions)[filename("link")].status == "unsafe")
    assert(uv.fs_rename(tmp .. "/presets", tmp .. "/other"))
    assert(uv.fs_symlink(tmp .. "/other", tmp .. "/presets"))
    assert(not legacy.inspect(tmp, { "A" }))
  end
end

local ok, reason = xpcall(tests, debug.traceback)
vim.fn.delete(tmp, "rf")
assert(ok, reason)
print("PASS: offline legacy inventory, missing and unresolved records, no writes")

-- Offline import only. Publish a complete, independent codex-workbench tree
-- with one rename. No Workspace layout edits, backend requests or cwd overrides.
local uv, sha, join = vim.uv, vim.fn.sha256, vim.fs.joinpath
local M = {}
local manifest = ".codex-relocation.json"
local kinds = { "sessions", "documents", "presets" }

local function checked(fn, ...)
  local ok, value = pcall(fn, ...)
  if ok then return value end
  return nil, tostring(value)
end

local function path(p)
  local windows = package.config:sub(1, 1) == "\\"
  assert(type(p) == "string" and not p:find("%z") and (p:sub(1, 1) == "/" or windows and p:match("^%a:/"))
    and vim.fs.normalize(p, { expand_env = false }) == p, "expected a normalized absolute path")
  return p
end

local function directory(p)
  local real = uv.fs_realpath(path(p))
  local stat = uv.fs_lstat(p)
  assert(stat and stat.type == "directory" and real
    and vim.fs.normalize(real, { expand_env = false }) == p, "missing or aliased directory")
  return stat
end

local function read(file)
  local stat = assert(uv.fs_lstat(file))
  assert(stat.type == "file", "unsafe file")
  local fd = assert(uv.fs_open(file, "r", 0))
  local bytes = uv.fs_read(fd, stat.size, 0)
  assert(uv.fs_close(fd) and bytes and #bytes == stat.size and not bytes:find("%z"), "unreadable JSON file")
  return bytes
end

local function write(file, data)
  local fd = assert(uv.fs_open(file, "wx", 384))
  local n = uv.fs_write(fd, data, 0)
  local synced = uv.fs_fsync(fd)
  assert(uv.fs_close(fd) and synced and n == #data, "incomplete import")
end

-- Preserve user text, line positions and excerpts. Rewrite only typed paths.
local function relocate(data, kind, old, new)
  if kind == "sessions" then
    for _, field in ipairs({ "projects", "drafts", "reviews", "opened" }) do
      local entries = data[field]
      if entries and entries[old] then entries[new], entries[old] = entries[old], nil end
    end
    return true
  end
  if kind ~= "documents" then return false end
  assert(vim.islist(data.lines) and vim.islist(data.contexts or {}), "invalid local document")
  assert(not data.context_transaction, "finish or restore the pending context edit first")
  for _, ref in ipairs(data.contexts or {}) do
    assert(ref.root == old and vim.startswith(path(ref.path), old .. "/"), "foreign source reference")
    local file = new .. ref.path:sub(#old + 1)
    local at = file
    while at ~= new do
      local st, _, code = uv.fs_lstat(at)
      if st then
        assert(st.type ~= "link", "symlink in source reference")
      else
        assert(code == "ENOENT", "invalid source reference")
      end
      at = vim.fs.dirname(at)
    end
    ref.root, ref.path = new, file
  end
  return #(data.contexts or {}) > 0
end

local function scan(opts, stage)
  local source, target, old, new = path(opts.source), path(opts.target), path(opts.from), path(opts.to)
  directory(source)
  directory(vim.fs.dirname(target))
  local project = directory(new)
  assert(old ~= new and old ~= "/" and new ~= "/", "expected distinct project directories")
  assert(target ~= source and not vim.startswith(target, source .. "/")
    and not vim.startswith(source, target .. "/"), "source and target overlap")
  local report = assert(require("agent_codex.legacy").inspect(source, opts.workspaces))
  local plan = { source = source, target = target, from = old, to = new, workspaces = {},
    project = { dev = tostring(project.dev), ino = tostring(project.ino) },
    sessions = 0, documents = 0, drafts = 0, presets = 0, missing = 0, hashes = {} }
  local moved, required = false, {}
  for _, row in ipairs(report.presets) do
    if row.root == old then moved = true end
    assert(row.root ~= new, "destination project already recorded")
  end
  assert(moved, "source project absent from selected Workspaces")
  for _, kind in ipairs(kinds) do
    for _, row in ipairs(report[kind]) do
      if row.workspaces then
        local draft = kind == "documents" and vim.startswith(row.key, "draft-")
        if row.status == "missing" and kind ~= "sessions" and not draft then
          assert(not required[row.file], "missing thread snapshot with a saved draft")
          if kind == "documents" then plan.missing = plan.missing + 1 end
        else
          assert(row.status == "present", kind .. " record is " .. row.status)
          local bytes, name = read(join(source, kind, row.file)), row.file
          local data = vim.json.decode(bytes)
          assert(type(data) == "table", "invalid record")
          if kind == "sessions" then
            table.insert(plan.workspaces, row.workspaces[1])
            for root, opened in pairs(data.opened or {}) do
              for id, entry in pairs(opened) do
                if type(entry) == "table" and entry.has_draft then
                  required[sha(root .. "\0thread:" .. id) .. ".json"] = true
                end
              end
            end
          elseif row.root == old then
            name = sha(row.key and new .. "\0" .. row.key or new) .. ".json"
          end
          local key = kind .. "/" .. name
          assert(not plan.hashes[key], "duplicate output record")
          plan.hashes[key] = sha(bytes)
          plan[kind] = plan[kind] + 1
          if draft then plan.drafts = plan.drafts + 1 end
          if (kind == "sessions" or row.root == old) and relocate(data, kind, old, new) then
            bytes = vim.json.encode(data)
          end
          if stage then write(join(stage, key), bytes) end
        end
      end
    end
  end
  -- Bind CLI confirmation to the exact preview, including selected names
  -- and source bytes. JSON objects have unstable key order across restarts.
  local identity = { source, target, old, new, plan.project.dev, plan.project.ino, plan.workspaces }
  for _, key in ipairs(vim.fn.sort(vim.tbl_keys(plan.hashes))) do
    identity[#identity + 1] = { key, plan.hashes[key] }
  end
  plan.checksum = sha(vim.json.encode(identity))
  return plan
end

function M.plan(opts)
  return checked(scan, opts)
end

local function fingerprint(dir, plan)
  directory(dir)
  local remaining = { [manifest] = true }
  local hashes = {}
  for _, kind in ipairs(kinds) do
    remaining[kind] = true
    local folder = join(dir, kind)
    directory(folder)
    for _, file in ipairs(vim.fn.readdir(folder)) do
      local key = kind .. "/" .. file
      assert(plan.hashes[key], "unexpected target file")
      hashes[key] = sha(read(join(folder, file)))
    end
  end
  for _, file in ipairs(vim.fn.readdir(dir)) do assert(remaining[file], "unexpected target entry") end
  for key in pairs(plan.hashes) do assert(hashes[key], "missing target file") end
  return hashes
end

local function commit(plan, confirmed, undo)
  assert(confirmed == true, "explicit confirmation required")
  assert(vim.deep_equal(plan, scan(plan)), "source changed after preview")
  local target = plan.target
  local existing, _, code = uv.fs_lstat(target)
  if existing then
    local hashes = fingerprint(target, plan)
    local saved = vim.json.decode(read(join(target, manifest)))
    assert(vim.deep_equal(saved.plan, plan) and vim.deep_equal(hashes, saved.hashes), "target changed")
    if not undo then return { status = "unchanged", path = target } end
    local backup = target .. ".withdrawn-" .. tostring(uv.hrtime())
    assert(not uv.fs_lstat(backup) and uv.fs_rename(target, backup), "cannot withdraw import")
    return { status = "withdrawn", path = backup }
  end
  assert(code == "ENOENT" and not undo, "no matching import")
  -- A failed run can only leave a private, unpublished sibling directory.
  local stage = assert(uv.fs_mkdtemp(target .. ".stage-XXXXXX"))
  local ok, err = pcall(function()
    for _, kind in ipairs(kinds) do assert(uv.fs_mkdir(join(stage, kind), 448)) end
    assert(vim.deep_equal(plan, scan(plan, stage)), "source changed after preview")
    local hashes = fingerprint(stage, plan)
    write(join(stage, manifest), vim.json.encode({ plan = plan, hashes = hashes }))
    assert(not uv.fs_lstat(target) and uv.fs_rename(stage, target), "cannot publish import")
  end)
  if not ok then
    vim.fn.delete(stage, "rf")
    error(err, 0)
  end
  return { status = "imported", path = target }
end

function M.apply(plan, confirmed)
  return checked(commit, plan, confirmed, false)
end

function M.rollback(plan, confirmed)
  return checked(commit, plan, confirmed, true)
end

if ... ~= "agent_codex.relocate" and arg and arg[0] == debug.getinfo(1, "S").source:sub(2) then
  vim.opt.runtimepath:prepend(vim.fn.fnamemodify(arg[0], ":p:h:h:h"))
  local opts = { source = arg[2], target = arg[3], from = arg[4], to = arg[5], workspaces = {} }
  local action = arg[1]
  assert(action == "plan" or action == "apply" or action == "rollback", "expected plan, apply or rollback")
  for i = action == "plan" and 6 or 7, #arg do table.insert(opts.workspaces, arg[i]) end
  local plan = assert(M.plan(opts))
  if action == "plan" then
    plan.hashes = nil
    print(vim.inspect(plan))
  else
    local confirmed = arg[6] == "--confirm=" .. plan.checksum
    print(vim.inspect(assert(M[action](plan, confirmed))))
  end
end

return M

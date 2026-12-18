-- Inventory an explicit, offline copy. Only selected session indexes are read.
local uv = vim.uv
local M = {}

local function filename(value)
  return vim.fn.sha256(value) .. ".json"
end

local function text(value)
  return type(value) == "string" and value ~= "" and not value:find("%z")
end

local function absolute(path)
  return text(path) and (path:sub(1, 1) == "/" or path:match("^%a:[/\\]") or path:match("^\\\\"))
end

-- Skip temporary files, before-apply backups and non-legacy filenames.
local function inventory(path)
  local stat, _, code = uv.fs_lstat(path)
  if not stat and code == "ENOENT" then return {}, false end
  if not stat or stat.type ~= "directory" then return nil end
  local scan = uv.fs_scandir(path)
  if not scan then return nil end
  local files = {}
  while true do
    local name = uv.fs_scandir_next(scan)
    if not name then break end
    if #name == 69 and name:match("^[0-9a-f]+%.json$") then
      local info = uv.fs_lstat(vim.fs.joinpath(path, name))
      files[name] = info and info.type == "file" and "present" or "unsafe"
    end
  end
  return files, true
end

local function index(path)
  local ok, lines = pcall(vim.fn.readfile, path, "b")
  if not ok then return nil end
  local decoded, data = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not decoded or type(data) ~= "table" or vim.islist(data) then return nil end
  local projects, recognized = {}, false
  for _, field in ipairs({ "projects", "opened", "drafts", "reviews" }) do
    local entries = data[field]
    if entries ~= nil then
      if type(entries) ~= "table" then return nil end
      recognized = true
    end
    for root, value in pairs(entries or {}) do
      if not absolute(root) then return nil end
      local keys = projects[root] or {}
      projects[root] = keys
      if field == "projects" then
        if not text(value) then return nil end
        keys["thread:" .. value] = true
      elseif field == "drafts" then
        local key = type(value) == "table" and value.key or value
        if not text(key) or not key:match("^draft%-%x+$") then return nil end
        keys[key] = true
      else
        if type(value) ~= "table" then return nil end
        for id in pairs(value) do
          if not text(id) then return nil end
          keys["thread:" .. id] = true
        end
      end
    end
  end
  return recognized and projects or nil
end

local function record(rows, files, file, workspace, root, key)
  local row = rows[file]
  if not row then
    row = { file = file, status = files[file] or "missing", workspaces = {}, root = root, key = key }
    rows[file] = row
  end
  table.insert(row.workspaces, workspace)
  return row
end

function M.inspect(dir, workspace_names)
  if not absolute(dir) or (package.config:sub(1, 1) ~= "\\" and dir:sub(1, 1) ~= "/") then
    return nil, "expected an absolute archive directory"
  end
  if not vim.islist(workspace_names) then return nil, "expected workspace names" end
  local names = {}
  for _, name in ipairs(workspace_names) do
    if not text(name) then return nil, "invalid workspace name" end
    names[name] = true
  end
  local location = vim.fs.normalize(dir, { expand_env = false })
  local stat = uv.fs_lstat(location)
  if not stat or stat.type ~= "directory" then return nil, "archive unavailable" end

  local files, rows = {}, { sessions = {}, documents = {}, presets = {} }
  local found, complete = false, false
  for kind in pairs(rows) do
    local present
    files[kind], present = inventory(vim.fs.joinpath(location, kind))
    found = found or present
    if kind == "sessions" then complete = present end
    if not files[kind] then return nil, "cannot safely inspect " .. kind end
  end
  if not found then return nil, "no legacy directories" end
  for _, workspace in ipairs(vim.fn.sort(vim.tbl_keys(names))) do
    local file = filename(workspace)
    local row = record(rows.sessions, files.sessions, file, workspace)
    if row.status == "present" then
      local projects = index(vim.fs.joinpath(location, "sessions", file))
      if not projects then row.status = "invalid" end
      for root, keys in pairs(projects or {}) do
        record(rows.presets, files.presets, filename(root), workspace, root)
        for key in pairs(keys) do
          record(rows.documents, files.documents, filename(root .. "\0" .. key), workspace, root, key)
        end
      end
    end
    if row.status ~= "present" then complete = false end
  end
  for file in pairs(files.sessions) do
    if not rows.sessions[file] then complete = false end
  end

  local report = { complete = complete }
  for kind, entries in pairs(rows) do
    for file, status in pairs(files[kind]) do
      if not entries[file] then
        local unlinked = complete and "orphan" or "unmapped"
        entries[file] = { file = file, status = status == "unsafe" and status or unlinked }
      end
    end
    report[kind] = {}
    for _, file in ipairs(vim.fn.sort(vim.tbl_keys(entries))) do
      table.insert(report[kind], entries[file])
    end
  end
  return report
end

return M

-- Resolve one trusted Codex profile. No subprocess or UI is created here.
local M = { version = "0.2.0" }
local daemon_actions = { version = true, start = true, restart = true, stop = true }

local function invalid(reason)
  return function() return nil, reason end
end

local function absolute(path)
  if package.config:sub(1, 1) == "\\" then
    return path:match("^%a:[/\\]") or path:match("^[/\\][/\\]")
  end
  return path:sub(1, 1) == "/"
end

local function program(cache, name)
  if type(name) ~= "string" or name == "" or name:find("%z") then
    return nil, "Expected a Codex executable path or program name"
  end
  local path = cache[name]
  if not path then
    if not absolute(name) and name:find("[/\\]") then
      return nil, "Use an absolute Codex executable path or a program name on PATH"
    end
    path = absolute(name) and name or vim.fn.exepath(name)
  end
  if not absolute(path) or vim.fn.executable(path) ~= 1 then
    return nil, "Codex executable unavailable · " .. name
  end
  -- A later directory or PATH change must not silently switch binaries.
  cache[name] = path
  return path
end

function M.new(opts)
  if opts == nil then opts = {} end
  if type(opts) ~= "table" then return invalid("Expected a Codex profile") end
  if opts.env ~= nil then
    if type(opts.env) ~= "table" then return invalid("Expected environment overrides") end
    for key, value in pairs(opts.env) do
      if type(key) ~= "string" or key == "" or key:find("[=%z]")
        or type(value) ~= "string" or value:find("%z") then
        return invalid("Invalid Codex environment override")
      end
    end
  end
  local server = opts.executable
  local cli, args
  if opts.command ~= nil then
    if server ~= nil then return invalid("Configure either command or executable") end
    if not vim.islist(opts.command) or #opts.command == 0 then
      return invalid("Expected a non-empty Codex command array")
    end
    for _, arg in ipairs(opts.command) do
      if type(arg) ~= "string" or arg:find("%z") then return invalid("Invalid Codex command argument") end
    end
    server = opts.command[1]
    args = vim.list_slice(opts.command, 2)
    -- A custom RPC wrapper may be an interpreter, fixture or sandbox.
    cli = opts.cli_executable
    local basename = server:match("[^/\\]+$") or ""
    if cli == nil and args[1] == "app-server" and (basename == "codex" or basename == "codex.exe") then
      cli = server
    end
  else
    if opts.cli_executable ~= nil then return invalid("cli_executable requires a custom command") end
    if server == nil then server = "codex" end
    cli = server
    args = { "app-server", "--listen", "stdio://" }
    if opts.model ~= nil and opts.model ~= "" then
      if type(opts.model) ~= "string" then return invalid("Expected a Codex model name") end
      vim.list_extend(args, { "-c", "model=" .. vim.json.encode(opts.model) })
    end
  end

  local env, resolved = vim.deepcopy(opts.env), {}
  return function(purpose, action)
    local name, tail = server, args
    if purpose == "cli" or purpose == "daemon" then
      if cli == nil then return nil, "Set cli_executable for this custom Codex command" end
      name, tail = cli, {}
      if purpose == "daemon" then
        if not daemon_actions[action] then return nil, "Invalid Codex daemon action" end
        tail = { "app-server", "daemon", action }
      end
    elseif purpose ~= "server" then
      return nil, "Invalid Codex launch purpose"
    end
    local path, err = program(resolved, name)
    if not path then return nil, err end
    return { command = vim.list_extend({ path }, tail), env = vim.deepcopy(env) }
  end
end

return M

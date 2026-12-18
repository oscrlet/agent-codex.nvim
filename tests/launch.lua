-- nvim --headless -u NONE -i NONE -l tests/launch.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(root)
local launch = require("agent_codex.launch")
local tmp = vim.fn.tempname() .. " codex paths"
local saved_path = vim.env.PATH

local function fixture(dir, id)
  local bin = dir .. "/codex"
  assert(vim.fn.mkdir(dir, "p") == 1)
  assert(vim.fn.writefile({
    "#!/bin/sh",
    'printf "%s\\n" "' .. id .. '" "$LAUNCH_TEST" "$PWD" "$#"',
    'for arg do printf "%s\\n" "$arg"; done',
  }, bin) == 0)
  assert(vim.uv.fs_chmod(bin, 448))
  return bin
end

local function check(spec, name, args)
  local result = vim.system(spec.command, { env = spec.env, cwd = tmp, text = true }):wait(3000)
  assert(result.code == 0, result.stderr)
  local expected = { name, "profile", tmp, tostring(#args) }
  vim.list_extend(expected, args)
  assert(result.stdout == table.concat(expected, "\n") .. "\n", result.stdout)
end

local function tests()
  local direct = fixture(tmp .. "/路径 with spaces $HOME", "A")
  local other = fixture(tmp .. "/shadow", "B")
  vim.env.PATH = vim.fs.dirname(other)

  local opts = { executable = direct, model = 'a "model" $(id)', env = { LAUNCH_TEST = "profile" } }
  local resolve = launch.new(opts)
  opts.env.LAUNCH_TEST = "mutated"
  local spec = assert(resolve("server"))
  check(spec, "A", { "app-server", "--listen", "stdio://", "-c", "model=" .. vim.json.encode(opts.model) })
  spec.command[1], spec.env.LAUNCH_TEST = other, "mutated"
  check(assert(resolve("cli")), "A", {})
  check(assert(resolve("daemon", "restart")), "A", { "app-server", "daemon", "restart" })
  assert(not resolve("daemon", "unknown"))
  assert(not resolve("unknown"))

  local from_path = launch.new({ env = { LAUNCH_TEST = "profile" } })
  check(assert(from_path("server")), "B", { "app-server", "--listen", "stdio://" })
  vim.env.PATH = vim.fs.dirname(direct)
  check(assert(from_path("cli")), "B", {})
  assert(vim.uv.fs_unlink(other))
  assert(not from_path("daemon", "version"), "changed a previously resolved executable")
  for _, bad in ipairs({ other, "./codex", "", false, "missing-program" }) do
    local missing = launch.new({ executable = bad })
    for _, purpose in ipairs({ "cli", "server", "daemon" }) do
      local plan, err = missing(purpose, "version")
      assert(not plan and type(err) == "string")
    end
  end

  local cmd = { direct, "app-server", "--listen", "stdio://" }
  local legacy = launch.new({ command = cmd })
  assert(vim.deep_equal(assert(legacy("server")).command, cmd))
  assert(assert(legacy("cli")).command[1] == direct)
  local wrapper = { vim.v.progpath, "-l", "fixture script.lua" }
  local custom = launch.new({ command = wrapper })
  assert(vim.deep_equal(assert(custom("server")).command, wrapper))
  assert(not custom("cli") and not custom("daemon", "start"))
  local explicit = launch.new({ command = wrapper, cli_executable = direct })
  assert(assert(explicit("daemon", "stop")).command[1] == direct)
  for _, bad in ipairs({ {}, "codex", { direct, false }, { direct, "bad\0arg" } }) do
    assert(not launch.new({ command = bad })("server"))
  end
  assert(not launch.new({ executable = direct, command = wrapper })("server"))
  assert(not launch.new({ cli_executable = direct })("cli"))
  assert(not launch.new({ model = false })("server"))
  for _, bad in ipairs({ false, { true }, { X = true }, { ["X="] = "value" }, { X = "bad\0" } }) do
    assert(not launch.new({ env = bad })("server"))
  end
  local child = launch.new({ env = { PATH = "/missing" } })
  assert(assert(child("cli")).command[1] == direct)
end

local ok, reason = xpcall(tests, debug.traceback)
vim.env.PATH = saved_path
vim.fn.delete(tmp, "rf")
assert(ok, reason)
print("PASS: Codex launch profiles, argv, environment, legacy wrappers and missing executable")

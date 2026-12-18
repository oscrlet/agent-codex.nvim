-- One Neovim child emulates the stdio peer. No integration profile or Codex needed.
local script = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")
local function fixture(mode)
  local cwd = vim.uv.cwd()
  local threads, turns, requests = 0, 0, {}
  local function write(msg)
    io.stdout:write(vim.json.encode(msg), "\n")
    io.stdout:flush()
  end
  local function completed(remote, turn, status)
    write({ method = "turn/completed", params = { threadId = remote, turn = { id = turn, status = status } } })
  end
  for line in io.lines() do
    local msg = vim.json.decode(line)
    local p = msg.params or {}
    local function reply(result) write({ id = msg.id, result = result }) end
    if msg.method == "initialize" then
      reply({})
    elseif msg.method == "initialized" then
      assert(not msg.id)
    elseif msg.method == "thread/start" or msg.method == "thread/resume" then
      threads = threads + 1
      assert(p.threadId or p.cwd == cwd)
      reply({ thread = { id = p.threadId or "r" .. threads, cwd = mode == "mismatch" and "/" or cwd } })
    elseif msg.method == "turn/start" then
      turns = turns + 1
      local remote, turn, text = p.threadId, "t" .. turns, p.input[1].text
      local function event(method, extra, id)
        write({ id = id, method = method, params = vim.tbl_extend("force", { threadId = remote, turnId = turn }, extra) })
      end
      if text == "disconnect" then return end
      if text == "reject" then write({ id = msg.id, error = { code = -32602, message = "bad input" } })
      elseif text == "early" then
        event("item/agentMessage/delta", { itemId = "m", delta = "stale", turnId = "old" })
        event("item/agentMessage/delta", { itemId = "m", delta = "one" })
        event("item/agentMessage/delta", { itemId = "m", delta = " two" })
        event("item/completed", { item = { type = "agentMessage", id = "m", text = "one two!" } })
        completed(remote, turn, "completed")
        reply({ turn = { id = turn } })
      elseif text == "conflict" then
        reply({ turn = { id = turn } })
        event("item/agentMessage/delta", { itemId = "m", delta = "first" })
        event("item/completed", { item = { type = "agentMessage", id = "m", text = "different" } })
        completed(remote, turn, "completed")
      elseif text == "resolved" then
        event("item/fileChange/requestApproval", {}, "early")
        event("serverRequest/resolved", { requestId = "early" })
        reply({ turn = { id = turn } })
      elseif text == "account" then
        reply({ turn = { id = turn } })
        event("account/updated", {})
      elseif text == "late" then
        vim.wait(350)
        event("item/started", { item = { type = "userMessage", clientId = p.clientUserMessageId } })
        completed(remote, turn, "completed")
      else
        reply({ turn = { id = turn } })
        if text == "ask" then
          requests[turns] = { remote = remote, turn = turn }
          for _ = 1, 2 do
            event("item/commandExecution/requestApproval", {
              command = "test " .. remote, availableDecisions = { "accept", "cancel" },
            }, turns)
          end
        elseif text ~= "hold" then
          event("item/completed", { item = { type = "agentMessage", id = "a", text = text } })
          completed(remote, turn, "completed")
        end
      end
    elseif msg.method == "turn/interrupt" then
      reply({})
      vim.wait(80)
      completed(p.threadId, p.turnId, "interrupted")
    else
      local entry = assert(requests[msg.id])
      assert(msg.result.decision == "accept")
      requests[msg.id] = nil
      write({ method = "serverRequest/resolved", params = { threadId = entry.remote, requestId = msg.id } })
      completed(entry.remote, entry.turn, "completed")
    end
  end
end
if arg[1] == "fixture" then return fixture(arg[2]) end

local plugin = vim.fn.fnamemodify(script, ":h:h")
vim.opt.runtimepath:prepend(plugin)
local core = vim.env.NVIM_PLUGIN_DEV_AGENT
if not core and #vim.api.nvim_get_runtime_file("lua/agent/init.lua", false) == 0 then
  core = vim.fs.joinpath(vim.env.NVIM_PLUGIN_DEV_PATH or vim.fs.dirname(plugin), "agent.nvim")
end
if core then vim.opt.runtimepath:prepend(core) end
local adapter = require("agent_codex")
local function profile(mode)
  return { adapter = adapter.id, domain = "fixture", command = { vim.v.progpath, "-l", script, "fixture", mode },
    timeout = 220 }
end
local app = require("agent").setup({ adapters = { codex = adapter }, profiles = {
  work = profile("default"), other = profile("mismatch"),
  missing = { adapter = adapter.id, domain = "fixture", executable = "/no/such/codex" },
} })
local dir = vim.fn.tempname() .. " 中文"
assert(vim.fn.mkdir(dir, "p") == 1)
local function open(id, name)
  return assert(app:open({ profile = name or "work", project = "project-a", id = id, cwd = dir }))
end
local function send(ref, text)
  return app:submit(ref, { revision = 1, parts = { { kind = "text", text = text } } })
end
local function expect(ref, test)
  local ok = vim.wait(2000, function() return test(app:view(ref)) end)
  assert(ok, vim.inspect(app:view(ref)))
  return app:view(ref)
end
local function state(expected) return function(v) return v.status == expected end end
local a, b, wrong, missing = open("a"), open("b"), open("bad", "other"), open("missing", "missing")
assert(send(wrong, "wrong cwd") and send(missing, "missing binary"))
assert(expect(wrong, state("failed")).submission == "rejected")
assert(expect(missing, state("failed")).submission == "rejected")
assert(send(a, "early") and send(b, "ask"))
local first = expect(a, state("success"))
assert(first.messages[1].text == "one two!" and first.remote == "r1")
expect(b, function() return #app:pending() == 1 end)
local request = app:pending()[1]
assert(request.conversation == b and request.prompt:find("test r2"))
assert(vim.deep_equal(request.choices, { "cancel", "accept" }))
assert(not app:reply(request.id, "decline") and not app:reply(request.id, nil))
assert(app:reply(request.id, "accept") and not app:reply(request.id, "accept"))
expect(b, state("success"))
assert(#app:pending() == 0)
assert(send(a, "hold"))
expect(a, state("running"))
local conflicting = open("conflicting")
assert(send(conflicting, "conflict"))
assert(expect(conflicting, state("unknown")).error == "inconsistent_response")
assert(app:view(a).status == "running")
assert(app:interrupt(a) and not app:interrupt(a))
expect(a, function(v) return v.interrupt == "accepted" and v.status == "running" end)
expect(a, state("interrupted"))
assert(send(a, "resolved"))
expect(a, state("running"))
assert(#app:pending() == 0 and app:interrupt(a))
expect(a, state("interrupted"))
assert(send(a, "reject"))
assert(expect(a, state("failed")).submission == "rejected")
assert(send(a, "late"))
expect(a, state("unknown"))
assert(not send(a, "no retry"))
expect(a, state("success"))
assert(app:disconnect(a))
assert(send(a, "resumed"))
local resumed = expect(a, state("success"))
assert(resumed.remote == first.remote and resumed.messages[1].text == "resumed")
assert(send(b, "ask"))
expect(b, function() return #app:pending() == 1 end)
local old = app:pending()[1].id
assert(send(a, "disconnect"))
expect(a, state("unknown"))
assert(app:view(b).status == "unknown" and not app:reply(old, "accept") and not send(a, "again"))
local account = open("account")
assert(send(account, "account"))
expect(account, state("unknown"))
assert(not package.loaded.workbench and not package.loaded.codex_workbench and not package.loaded.router)
for _, ref in ipairs({ a, b, wrong, missing }) do app:disconnect(ref) end
vim.fn.delete(dir, "rf")
print("PASS: minimal Codex adapter, receipts, stream, approval, interrupt, resume and disconnect")

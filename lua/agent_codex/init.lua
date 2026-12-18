-- Adapter API 1. One stdio connection per project + backend profile.
-- Only thread IDs obtained from this connection can receive a turn.
local launch = require("agent_codex.launch")
local rpc = require("agent_codex.rpc")
local turns = require("agent_codex.turn")
local M = { id = "codex", api_version = 1, capabilities = { submit = true, reply = true, interrupt = true } }

local function valid(id)
  return type(id) == "string" and id ~= ""
end

local function rejected(reason)
  return { code = "rejected", message = reason }
end

local results = { completed = "success", failed = "failed", interrupted = "interrupted" }
local approvals = {
  ["item/commandExecution/requestApproval"] = "Command approval",
  ["item/fileChange/requestApproval"] = "File change approval",
}

local function approval(method, params)
  local title = approvals[method]
  if not title then return end
  local offered = params.availableDecisions
  if offered == nil or offered == vim.NIL then offered = { "decline", "accept" } end
  if type(offered) ~= "table" or not vim.islist(offered) then return end
  local choices = {}
  for _, value in ipairs({ "decline", "cancel", "accept" }) do
    if vim.tbl_contains(offered, value) then choices[#choices + 1] = value end
  end
  -- No automatic approval, session grants or policy amendments.
  if not choices[1] or choices[1] == "accept" then return end
  local prompt = { title }
  for _, field in ipairs({ "command", "cwd", "reason", "grantRoot", "kind" }) do
    if valid(params[field]) then prompt[#prompt + 1] = field .. "  " .. params[field] end
  end
  return table.concat(prompt, "\n"), choices
end

function M.connect(binding, emit, done)
  local cwd = vim.uv.fs_realpath(binding.cwd)
  if not cwd or vim.fn.isdirectory(cwd) ~= 1 then return done("invalid_cwd") end
  local opts = binding.launch
  local timeout = opts.timeout or 30000
  if type(timeout) ~= "number" or timeout <= 0 or timeout % 1 ~= 0 then return done("invalid_timeout") end
  local client, wire, closed = {}, nil, false
  local attached, active, pending = {}, {}, {}

  local function event(run, kind, data, message, seq)
    return emit({
      origin = "live", backend = binding.backend, project = binding.project, epoch = binding.epoch,
      conversation = run and run.conversation, operation = run and run.operation, turn = run and run.turn,
      kind = kind, data = data, message = message, seq = seq,
    })
  end

  local function release(run)
    active[run.remote] = nil
    for id, entry in pairs(pending) do
      if entry.run == run then pending[id] = nil end
    end
  end

  local function lost()
    if closed then return end
    closed = true
    event(nil, "connection.lost")
  end

  local function delta(run, id, text, final)
    if not valid(id) or type(text) ~= "string" then return end
    local stream = run.streams[id] or { seq = 0 }
    run.streams[id] = stream
    if final then
      -- A completed item is a full snapshot. Never append the emitted prefix twice.
      local prefix = table.concat(stream)
      if text:sub(1, #prefix) ~= prefix then run.inconsistent = true; return end
      text = text:sub(#prefix + 1)
    end
    if text == "" then return end
    stream[#stream + 1], stream.seq = text, stream.seq + 1
    event(run, "message.delta", { text = text }, id, stream.seq)
  end

  local function item(run, value)
    if type(value) == "table" and value.type == "agentMessage" then
      delta(run, value.id, value.text, true)
    end
  end

  local function deliver(run, method, params, id)
    if closed or active[run.remote] ~= run then return end
    local turn = method == "turn/completed" and type(params.turn) == "table" and params.turn
    if (turn and turn.id or params.turnId) ~= run.turn then
      if id then wire.reply(id, nil, { code = -32600, message = "Inactive Codex turn" }) end
      return
    end
    if id then
      if pending[id] or run.resolved[id] then return end
      local prompt, choices = approval(method, params)
      if not prompt then return wire.reply(id, nil, { code = -32601, message = "Unsupported Codex request" }) end
      pending[id] = { run = run, choices = choices }
      event(run, "pending.opened", { id = id, prompt = prompt, choices = choices })
    elseif method == "item/agentMessage/delta" then
      delta(run, params.itemId, params.delta)
    elseif method == "item/completed" then
      item(run, params.item)
    elseif turn then
      if type(turn.items) == "table" then
        for _, value in ipairs(turn.items) do item(run, value) end
      end
      release(run)
      local status = results[turn.status]
      if not status or run.inconsistent then
        return event(run, "turn.invalid", { reason = "inconsistent_response" })
      end
      event(run, "turn.finished", { status = status })
    end
  end

  local function accept(run, turn)
    if closed or active[run.remote] ~= run or not valid(turn) then return end
    if run.turn then
      if run.turn ~= turn then lost() end
      return
    end
    run.turn = turn
    local ack = { remote = run.remote, turn = turn }
    if run.uncertain then event(run, "submission.accepted", ack) else run.done(nil, ack) end
    for _, entry in ipairs(run.early) do deliver(run, unpack(entry)) end
    run.early = nil
  end

  local function receive(method, params, id)
    if closed then return end
    if method == "account/updated" and next(attached) then return lost() end
    local run = active[params.threadId]
    if method == "serverRequest/resolved" then
      local key = params.requestId
      if not valid(key) and type(key) ~= "number" then return end
      local entry = pending[key]
      if not run and not params.threadId and entry then run = entry.run end
      if not run or (run.turn and params.turnId and params.turnId ~= run.turn) then return end
      -- Resolution can race the turn receipt. Do not resurrect an earlier request.
      run.resolved[key] = true
      if entry and entry.run == run then
        pending[key] = nil
        if entry.callback then entry.callback(nil) end
        event(run, "pending.resolved", { id = key })
      end
      return
    end
    if not run then
      if id then wire.reply(id, nil, { code = -32600, message = "Inactive Codex thread" }) end
      return
    end
    if not id and method ~= "item/agentMessage/delta" and method ~= "turn/completed"
      and method ~= "item/started" and method ~= "item/completed" then return end
    -- turn/started alone is not evidence that this operation was accepted.
    local value = params.item
    if not id and type(value) == "table" and value.type == "userMessage" and value.clientId == run.clientId then
      return accept(run, params.turnId)
    end
    if not id and method == "item/started" then return end
    if run.turn then return deliver(run, method, params, id) end
    if #run.early >= 256 then return lost() end
    run.early[#run.early + 1] = { method, params, id }
  end

  wire = rpc.new({ cwd = cwd, launch = launch.new(opts), timeout = timeout, fast_exit = opts.fast_exit,
    on_message = receive, on_disconnect = lost })

  function client.submit(command, callback)
    if closed then return callback(rejected("disconnected")) end
    local function start(remote)
      if active[remote] or attached[remote] ~= command.conversation then return callback(rejected("thread_busy")) end
      local run = {
        remote = remote, conversation = command.conversation, operation = command.operation,
        clientId = turns.client_id(),
        done = callback, early = {}, streams = {}, resolved = {},
      }
      active[remote] = run
      turns.send(wire.request, { thread = remote, client_id = run.clientId, parts = command.parts },
        function(receipt, err, state)
          if closed or active[remote] ~= run then return end
          if receipt then return accept(run, receipt.turn) end
          if run.turn then return end
          if state == "rejected" then
            release(run)
            return callback(rejected(err))
          end
          run.uncertain = true
          callback("unconfirmed")
        end)
    end

    local remote = command.remote
    if remote and attached[remote] then return start(remote) end
    local params = remote and { threadId = remote, excludeTurns = true } or { cwd = cwd }
    wire.request(remote and "thread/resume" or "thread/start", params, function(result, err)
      if closed then return end
      local thread = type(result) == "table" and result.thread
      if err or type(thread) ~= "table" or not valid(thread.id) or not valid(thread.cwd)
        or vim.uv.fs_realpath(thread.cwd) ~= cwd or (remote and thread.id ~= remote)
        or (attached[thread.id] and attached[thread.id] ~= command.conversation) then
        return callback(rejected(err or "thread_mismatch"))
      end
      attached[thread.id] = command.conversation
      start(thread.id)
    end)
  end

  local function matches(run, request)
    return not closed and run and run.turn and run.turn == request.turn and run.operation == request.operation
      and run.conversation == request.conversation
  end

  function client.reply(request, callback)
    local entry = pending[request.id]
    if not entry or entry.sent or not matches(entry.run, request) or not vim.tbl_contains(entry.choices, request.choice) then
      return callback(rejected("expired"))
    end
    entry.sent = true
    if not wire.reply(request.id, { decision = request.choice }) then return callback("unconfirmed") end
    -- The core keeps a response in flight until serverRequest/resolved or turn completion.
    entry.callback = callback
  end

  function client.interrupt(request, callback)
    for remote, run in pairs(active) do
      if matches(run, request) then
        turns.interrupt(wire.request, remote, run.turn, function(err, state)
          if not err then return callback(nil) end
          callback(state == "rejected" and rejected(err) or "unconfirmed")
        end)
        return
      end
    end
    callback(rejected("expired"))
  end

  function client.close(_, callback)
    closed = true
    wire.stop()
    callback(nil)
  end
  done(nil, client)
end

return M

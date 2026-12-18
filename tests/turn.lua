-- No transport, session, backend, or workspace required.
local plugin = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(plugin)
local turn = require("agent_codex.turn")
local command = {
  thread = "thread", client_id = turn.client_id(), model = "sample", plan = true,
  parts = { { text = "a" }, { text = "b" } },
}
local function response(result, err, detail)
  local output
  turn.send(function(method, params, reply)
    assert(params.threadId == command.thread and params.clientUserMessageId == command.client_id)
    assert(vim.deep_equal(params.input, { { type = "text", text = "a" }, { type = "text", text = "b" } }))
    if command.steer then
      assert(method == "turn/steer" and params.expectedTurnId == command.steer and not params.collaborationMode)
    else
      assert(method == "turn/start" and not params.expectedTurnId)
      assert(params.collaborationMode.mode == (command.plan and "plan" or "default"))
      assert(params.collaborationMode.settings.model == command.model)
    end
    reply(result, err, detail)
  end, command, function(receipt, _, kind) output = receipt or kind end)
  return output
end
assert(vim.deep_equal(response({ turn = { id = "t", startedAt = 7 } }), { turn = "t", started_at = 7 }))
command.plan = false
assert(response({ turn = {} }) == "unknown")
assert(response(nil, "timeout", { written = true }) == "unknown")
assert(response(nil, "offline", { written = false }) == "rejected")
assert(response(nil, "reject", { written = true, kind = "server" }) == "rejected")
command.steer = "t"
assert(response({ turnId = "other" }) == "unknown")
assert(response({ turnId = "t" }).turn == "t")
local status
turn.interrupt(function(method, params, done)
  assert(method == "turn/interrupt" and params.turnId == "t" and params.threadId == "thread")
  done(nil, "timeout", { written = true })
end, "thread", "t", function(_, kind) status = kind end)
assert(status == "unknown")
print("PASS: turn start, steer, interrupted request and receipt classification")

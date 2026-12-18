-- Stateless App Server wire format shared by the workbench and Agent API 1.
-- Consumers own the pending operation, late events and reconciliation.
local M = {}

function M.client_id()
  return ("%s-%s"):format(vim.uv.os_getpid(), vim.uv.hrtime())
end

local function classify(detail)
  if detail and (detail.kind == "server" or detail.written == false) then return "rejected" end
  return "unknown"
end

function M.send(request, cmd, callback)
  local input = {}
  for i, part in ipairs(cmd.parts) do input[i] = { type = "text", text = part.text } end
  local steer = cmd.steer
  return request(steer and "turn/steer" or "turn/start", {
    threadId = cmd.thread, clientUserMessageId = cmd.client_id, expectedTurnId = steer, input = input,
    collaborationMode = not steer and cmd.plan ~= nil and cmd.model and {
      mode = cmd.plan and "plan" or "default",
      settings = { model = cmd.model, reasoning_effort = cmd.effort or vim.NIL, developer_instructions = vim.NIL },
    } or nil,
  }, function(result, err, detail)
    if err then return callback(nil, err, classify(detail)) end
    if type(result) == "table" then
      if steer and result.turnId == steer then return callback({ turn = steer }) end
      local turn = result.turn
      if not steer and type(turn) == "table" and type(turn.id) == "string" and turn.id ~= "" then
        return callback({ turn = turn.id, started_at = turn.startedAt })
      end
    end
    callback(nil, "Invalid turn response", "unknown")
  end)
end

function M.interrupt(request, thread, turn, callback)
  return request("turn/interrupt", { threadId = thread, turnId = turn }, function(_, err, detail)
    -- This acknowledges receipt of the request. Only turn/completed ends a turn.
    callback(err, err and classify(detail))
  end)
end

return M

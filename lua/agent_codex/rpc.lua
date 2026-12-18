local M = {}
local encode, decode = vim.json.encode, vim.json.decode

function M.new(opts)
  local client = { pending = {}, waiting = {}, seq = 0 }
  local job, ready, carry = nil, false, ""
  local generation = 0
  local last_stderr

  local function send(message)
    if not job then return false end
    local ok, written = pcall(function() return vim.fn.chansend(job, encode(message) .. "\n") end)
    return ok and written > 0
  end

  function client.generation()
    return job and generation or nil
  end

  function client.reply(id, result, err)
    return send({ id = id, result = result, error = err })
  end

  -- Release query callbacks and snippets promptly when a request finishes.
  local function clear_timer(entry)
    if entry.timer and not entry.timer:is_closing() then entry.timer:close() end
  end

  local function disconnect(reason)
    if not job then return end
    local previous = job
    local pending, waiting = client.pending, client.waiting
    job, ready, client.pending, client.waiting = nil, false, {}, {}
    pcall(vim.fn.jobstop, previous)
    opts.on_disconnect(reason, generation)
    for _, entry in pairs(pending) do
      clear_timer(entry)
      entry.callback(nil, reason, { kind = "disconnect", written = entry.written, method = entry.method })
    end
    for _, entry in ipairs(waiting) do
      entry.callback(nil, reason, { kind = "disconnect", written = false, method = entry.method })
    end
  end

  local function request(method, params, callback)
    client.seq = client.seq + 1
    local id = client.seq
    local entry = { callback = callback, method = method, written = false }
    client.pending[id] = entry
    entry.written = send({ id = id, method = method, params = params or vim.empty_dict() })
    if not entry.written then
      disconnect("Could not write to Codex App Server")
      return
    end
    entry.timer = vim.defer_fn(function()
      if client.pending[id] ~= entry then return end
      client.pending[id] = nil
      callback(nil, ("%s request timed out"):format(method), { kind = "timeout", written = true, method = method })
    end, opts.timeout)
    return function(cancel_method)
      if client.pending[id] ~= entry then return end
      client.pending[id] = nil
      clear_timer(entry)
      if cancel_method then request(cancel_method, { requestId = id }, function() end) end
    end
  end

  local function receive(line)
    if line == "" then return end
    local ok, msg = pcall(decode, line)
    if not ok or type(msg) ~= "table" then return end
    if msg.method then
      opts.on_message(msg.method, type(msg.params) == "table" and msg.params or {}, msg.id, client)
    elseif msg.id and client.pending[msg.id] then
      clear_timer(client.pending[msg.id])
      local callback = client.pending[msg.id].callback
      client.pending[msg.id] = nil
      local err = type(msg.error) == "table" and (msg.error.message or vim.inspect(msg.error))
        or (type(msg.error) == "string" and msg.error or nil)
      local detail = err and { kind = "server", code = type(msg.error) == "table" and msg.error.code or nil, written = true } or nil
      callback(msg.result, err, detail)
    end
  end

  function client.request(method, params, callback)
    if ready then return request(method, params, callback) end
    local queued = { method = method, params = params, callback = callback }
    client.waiting[#client.waiting + 1] = queued
    local function cancel(method_name)
      if queued.cancel then return queued.cancel(method_name) end
      for i, entry in ipairs(client.waiting) do
        if entry == queued then table.remove(client.waiting, i); break end
      end
    end
    if job then return cancel end

    generation = generation + 1
    local started = generation
    carry, last_stderr = "", nil
    local spec, reason = opts.launch("server")
    if not spec then
      client.waiting = {}
      callback(nil, reason, { kind = "disconnect", written = false, method = method })
      return
    end
    local ok, result = pcall(vim.fn.jobstart, spec.command, {
      -- VimLeavePre still calls stop() and signals the owned stdio job.
      -- Do not hold the TUI open while the server drains network requests.
      detach = opts.fast_exit == true,
      cwd = opts.cwd,
      env = spec.env,
      on_stdout = function(_, parts)
        if not parts or #parts == 0 or started ~= generation then return end
        parts[1] = carry .. parts[1]
        carry = table.remove(parts)
        if #parts == 0 then return end
        vim.schedule(function()
          if started ~= generation or not job then return end
          for _, line in ipairs(parts) do
            if not job or started ~= generation then break end
            receive(line)
          end
        end)
      end,
      on_stderr = function(_, parts)
        if started ~= generation then return end
        for _, line in ipairs(parts or {}) do
          if line ~= "" then last_stderr = line:sub(1, 300) end
        end
      end,
      on_exit = function(_, code)
        vim.schedule(function()
          if started ~= generation or not job then return end
          disconnect(("Codex App Server exited (%d)%s"):format(code, last_stderr and " · " .. last_stderr or ""))
        end)
      end,
    })
    if not ok or result <= 0 then
      local waiting = client.waiting
      client.waiting = {}
      for _, entry in ipairs(waiting) do
        entry.callback(nil, "Could not start Codex App Server · " .. tostring(result), { kind = "disconnect", written = false })
      end
      return
    end

    job = result
    request("initialize", {
      clientInfo = { name = "codex-nvim", title = "Codex for Neovim", version = "0.2.0" },
      capabilities = { experimentalApi = true },
    }, function(_, err)
      if err then disconnect(err) return end
      if not send({ method = "initialized" }) then
        disconnect("Could not initialize Codex App Server")
        return
      end
      ready = true
      local waiting = client.waiting
      client.waiting = {}
      for index, entry in ipairs(waiting) do
        if generation ~= started or not job then
          for i = index, #waiting do waiting[i].callback(nil, "Codex App Server disconnected", { kind = "disconnect", written = false }) end
          break
        end
        entry.cancel = request(entry.method, entry.params, entry.callback)
      end
    end)
    return cancel
  end

  function client.stop()
    disconnect("Codex App Server disconnected")
  end

  return client
end

return M

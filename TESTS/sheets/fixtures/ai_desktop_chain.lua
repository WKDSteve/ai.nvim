-- TESTS/sheets/fixtures/ai_desktop_chain.lua -- a stand-in of the ai-desktop server for the sheet
-- `ai.ai-desktop-fallback-chain`, run in its child editor: it listens on a free loopback port and answers
-- `POST /ask/stream` with the events of a fallback chain (each attempt announced by an event without `delta`,
-- `fallback_from` naming the models that failed), then the text. `_G.__chain.fail = true` makes every model
-- fail, which the server reports as an error event. No model, no key, no network beyond the loopback.

local M = {}

local OK_EVENTS = {
  'data: {"model":"qwen3"}',
  'data: {"model":"claude-sonnet","fallback_from":[{"model":"qwen3","error_kind":"unreachable"}]}',
  'data: {"delta":"Hello "}',
  'data: {"delta":"from the chain"}',
}

local FAIL_EVENTS = {
  'data: {"model":"qwen3"}',
  'data: {"error":{"message":"ollama: Could not establish connection (http://127.0.0.1:11434)"}}',
}

function M.start()
  local chain = { fail = false, requests = {} }
  _G.__chain = chain
  local server = assert(vim.uv.new_tcp())
  assert(server:bind("127.0.0.1", 0))
  assert(server:listen(8, function(err)
    assert(not err, err)
    local client = assert(vim.uv.new_tcp())
    server:accept(client)
    local buf = ""
    client:read_start(function(_, data)
      if not data then
        return
      end
      buf = buf .. data
      local head_end = buf:find("\r\n\r\n", 1, true)
      if not head_end then
        return
      end
      local length = tonumber(buf:lower():match("content%-length:%s*(%d+)")) or 0
      if #buf - head_end - 3 < length then
        return
      end
      client:read_stop()
      chain.requests[#chain.requests + 1] = buf:match("^([^\r\n]*)")
      local events = chain.fail and FAIL_EVENTS or OK_EVENTS
      local body = table.concat(events, "\n\n") .. "\n\n"
      client:write(
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: "
          .. #body
          .. "\r\nConnection: close\r\n\r\n"
          .. body,
        function()
          client:close()
        end
      )
    end)
  end))
  vim.env.AI_DESKTOP_HOST = "http://127.0.0.1:" .. server:getsockname().port
end

return M

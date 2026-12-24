---@module 'ai.providers.ollama'
--- Provider backend for a local Ollama daemon. Streaming responses are
--- NDJSON (one complete JSON object per line, no `data:` prefix and no
--- `[DONE]` sentinel -- the `done: true` field on the object itself is the
--- end marker) -- a different line shape than the SSE providers, which is
--- exactly why `lib.nvim.net.curl.fetch_stream` leaves line interpretation
--- to each provider instead of assuming one format.
---
--- Attachments: Ollama's chat endpoint takes images as a bare `images` array
--- of base64 strings on the message itself -- no media type, no per-image
--- role, no document equivalent. That is the narrowest of the four wire
--- formats `Ai.Attachment` maps onto, and the reason a *document* attachment
--- is rejected here rather than quietly rasterized into something else: what
--- a PDF should become for a vision model (how many pages, at what DPI) is a
--- decision belonging to the caller that has the PDF, not to a transport
--- backend guessing on its behalf. `capabilities.vision` says the endpoint
--- has a slot, not that the chosen model reads it -- `llava` does,
--- `llama3.2` accepts the field and ignores it.
---
--- Context window: `req.num_ctx` (filled from `config.ollama.num_ctx` by
--- `ai.resolve`) goes out as `options.num_ctx`. Without it Ollama uses a
--- default that depends on the GPU (4096 tokens on a 12 GB card, measured
--- 2026-11-10) and quietly drops the beginning of a longer prompt instead of
--- failing; a prompt that likely does not fit is warned about before sending.

require("ai.@types")

local attachments = require("ai.attachments")
local lib_error = require("lib.lua.error")
local transport = require("ai.providers.transport")
local util = require("ai.providers.util")

--- Declared as a class (not `---@type Ai.Provider`) so the `function M.*`
--- methods defined below the literal count as fulfilling the interface --
--- see `claude.lua`.
---@class Ai.Providers.Ollama : Ai.Provider
local M = {
  id = "ollama",
  name = "Ollama (local)",
  capabilities = {
    streaming = true,
    vision = true,
    documents = false,
    web = false,
    temperature = true,
  },
}

local DEFAULT_HOST = "http://127.0.0.1:11434"
local DEFAULT_MODEL = "llama3.2"
M.default_model = DEFAULT_MODEL

--- Deliberately AI_OLLAMA_HOST, not OLLAMA_HOST: the latter is already
--- Ollama's own env var for the *server*'s bind address (commonly something
--- like "0.0.0.0:11434", with no scheme and not a valid client target) --
--- reusing it here as a client override would silently break on any machine
--- that already sets it for that purpose. Same reasoning ai_desktop.lua applies
--- with AI_DESKTOP_HOST vs. AI_DESKTOP_OLLAMA_HOST.
---@param req? Ai.Request
---@return string
local function host(req)
  if req and req.host then
    return req.host
  end
  return util.env_value("AI_OLLAMA_HOST", DEFAULT_HOST)
end

---No network round trip here on purpose -- `available()` runs on every
---`"auto"` resolution and must stay cheap. The daemon binary being on PATH
---is a reasonable proxy for "ollama is set up on this machine"; an actually
---unreachable daemon still surfaces as a normal request failure.
---@return boolean
function M.available()
  return util.executable("curl") and util.executable("ollama")
end

---Characters per token used to estimate a prompt's length. Measured on Lua
---source with a Qwen tokenizer (2026-11-10: 42000 characters = 10800-11900
---tokens, 3.5-3.9 per token); prose runs longer per token, so 3.5 errs on the
---side of warning.
local CHARS_PER_TOKEN = 3.5

---At most one too-long warning in this many milliseconds.
local WARN_INTERVAL_MS = 30000

---@type integer|nil `vim.uv.now()` of the last too-long warning
local last_warned_at = nil

---Warn when the prompt likely does not fit `req.num_ctx`. Ollama does not
---fail such a request: it drops the beginning of the prompt and answers from
---the rest, which looks like a model that ignored the context. Nothing is
---checked without a `num_ctx` -- Ollama's own default depends on the GPU.
---@internal
---@param req Ai.Request
local function warn_if_too_long(req)
  local num_ctx = req.num_ctx
  if type(num_ctx) ~= "number" then
    return
  end
  local chars = #(req.prompt or "") + #(req.system or "")
  local estimate = math.ceil(chars / CHARS_PER_TOKEN)
  if estimate <= num_ctx then
    return
  end
  -- A bulk request sends many chunks in a row; one warning says it, one per chunk would bury the editor.
  local now = vim.uv.now()
  if last_warned_at and now - last_warned_at < WARN_INTERVAL_MS then
    return
  end
  last_warned_at = now
  require("lib.nvim.notify").create("[ai]").warn(
    ("ollama: the prompt is about %d tokens, more than num_ctx (%d) -- Ollama drops its beginning. "):format(
      estimate,
      num_ctx
    ) .. "Raise `ollama.num_ctx` in the config or send less context."
  )
end

---@internal
---@param req Ai.Request
---@return table|nil
local function build_options(req)
  local options = {}
  if req.temperature ~= nil then
    options.temperature = req.temperature
  end
  if req.num_ctx ~= nil then
    options.num_ctx = req.num_ctx
  end
  -- Ollama's name for the response-length cap; without it the inline completion's 512 meant nothing here.
  if req.max_tokens ~= nil then
    options.num_predict = req.max_tokens
  end
  return next(options) and options or nil
end

---@internal
---@param req Ai.Request
---@param stream boolean
---@return string json
local function build_body(req, stream)
  local messages = {}
  if req.system then
    messages[#messages + 1] = { role = "system", content = req.system }
  end
  local user = { role = "user", content = req.prompt }
  -- Only `kind == "image"` can reach this point: `M.capabilities.documents`
  -- is false, so a document attachment has already failed the request in
  -- `ask`/`stream` below.
  local images = {}
  for _, att in ipairs(req.attachments or {}) do
    images[#images + 1] = att.data
  end
  if #images > 0 then
    user.images = images
  end
  messages[#messages + 1] = user
  local body = {
    model = req.model or DEFAULT_MODEL,
    messages = messages,
    options = build_options(req),
    stream = stream,
  }
  -- effort "low" (the inline completion's default) switches a thinking model's thinking off: with a cap of 512
  -- tokens qwen3.6 spent all of them thinking and answered with nothing (measured 2026-11-17). Other levels send
  -- nothing, the model's own default; `think = false` is accepted by models without thinking too.
  if req.effort == "low" then
    body.think = false
  end
  return vim.json.encode(body)
end

---@param req Ai.Request
---@param cb fun(ok: boolean, res_or_err: Ai.Response|LibErrorValue)
function M.ask(req, cb)
  local rejected = attachments.unsupported("ollama", M.capabilities, req.attachments)
  if rejected then
    cb(false, rejected)
    return
  end
  warn_if_too_long(req)

  local timeout_ms = req.timeout_ms or 60000
  local prepare_err = transport.post_json(host(req) .. "/api/chat", {
    method = "POST",
    headers = { ["Content-Type"] = "application/json" },
    body = build_body(req, false),
    timeout_ms = timeout_ms,
  }, function(ok, data, obj)
    if not ok then
      cb(false, util.fetch_error("ollama", data, obj, timeout_ms))
      return
    end
    if type(data) ~= "table" then
      cb(false, lib_error.new("invalid_response", "ollama: invalid response", data))
      return
    end
    data = util.denil(data)
    if type(data.error) == "string" then
      cb(false, lib_error.new("api_error", "ollama error: " .. data.error, data.error))
      return
    end
    cb(true, {
      text = (data.message and data.message.content) or "",
      stop_reason = data.done_reason,
      provider = "ollama",
    })
  end)
  if prepare_err then
    cb(false, lib_error.new("network_error", "ollama: " .. prepare_err))
  end
end

---@param req Ai.Request
---@param handlers Ai.StreamHandlers
---@return vim.SystemObj|nil
function M.stream(req, handlers)
  local rejected = attachments.unsupported("ollama", M.capabilities, req.attachments)
  if rejected then
    if handlers.on_error then
      handlers.on_error(rejected)
    end
    return nil
  end
  warn_if_too_long(req)

  local timeout_ms = req.timeout_ms or 60000
  local text_parts = {}
  local done_reason
  -- Set once an error is reported mid-stream so `on_done` below doesn't
  -- also fire with an empty-but-"successful" response afterwards.
  local failed = false

  local process, prepare_err = transport.stream_json(host(req) .. "/api/chat", {
    method = "POST",
    headers = { ["Content-Type"] = "application/json" },
    body = build_body(req, true),
    timeout_ms = timeout_ms,
  }, {
    on_chunk = function(line)
      if line == "" then
        return
      end
      local ok, decoded = pcall(vim.json.decode, line)
      if not ok or type(decoded) ~= "table" then
        return
      end
      decoded = util.denil(decoded)
      if type(decoded.error) == "string" then
        failed = true
        if handlers.on_error then
          handlers.on_error(
            lib_error.new("api_error", "ollama error: " .. decoded.error, decoded.error)
          )
        end
        return
      end
      local delta = decoded.message and decoded.message.content
      if type(delta) == "string" and delta ~= "" then
        text_parts[#text_parts + 1] = delta
        if handlers.on_chunk then
          handlers.on_chunk(delta)
        end
      end
      if decoded.done then
        done_reason = decoded.done_reason
      end
    end,
    on_done = function(obj)
      if failed then
        return
      end
      if util.process_failed(obj) then
        if handlers.on_error then
          handlers.on_error(util.curl_exit_error("ollama", obj, timeout_ms))
        end
        return
      end
      if handlers.on_done then
        handlers.on_done({
          text = table.concat(text_parts, ""),
          stop_reason = done_reason,
          provider = "ollama",
        })
      end
    end,
    -- See claude.lua's identical comment: `fetch_stream`'s own `on_error` is
    -- `lib.nvim.net.curl`'s plain-string API, not `Ai.StreamHandlers`'s.
    --
    -- Also see claude.lua: this transport-level failure fires independently
    -- of the process exit callback, so `failed` must be set here too or a
    -- subsequent `on_done` with `obj.code == 0` calls `handlers.on_done`
    -- right after this already reported the request as failed.
    on_error = function(err)
      failed = true
      if handlers.on_error then
        handlers.on_error(lib_error.new("network_error", err))
      end
    end,
  })

  -- See claude.lua: a body that never reached curl fires none of the
  -- handlers above, so it has to be reported here.
  if prepare_err and handlers.on_error then
    handlers.on_error(lib_error.new("network_error", "ollama: " .. prepare_err))
  end
  return process
end

return M

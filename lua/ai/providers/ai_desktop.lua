---@module 'ai.providers.ai_desktop'
--- Provider backend for a local ai-desktop server (`POST /ask`, `POST
--- /ask/stream`). ai-desktop's own HTTP contract is specified in
--- `nvim/docs/ROADMAP/reports/ai-desktop-ai-nvim-integration.md` (Aufgabe B/C)
--- and implemented in ai-desktop's `src/main.cpp`. An ai-desktop error,
--- streaming or not, is always `{"error":{"message":...}}`. An error of a
--- running stream is a regular `data: {"error":...}` event; a request refused
--- before the stream starts (no proof, a malformed field, a project whose
--- profile it does not take) is answered with that JSON as a plain body and a
--- 4xx status, which curl does not report: `sse.recover_error_body` finds it.
---
--- Attachments: none. ai-desktop's `/ask` contract is prompt-and-system text,
--- and there is no field to smuggle bytes through -- so both capability
--- flags are false and any attachment fails the request outright. This is
--- the case `ai.attachments.unsupported` exists for: the alternative is a
--- request that succeeds having quietly discarded the one thing the prompt
--- was asking about.

require("ai.@types")

local attachments = require("ai.attachments")
local control_secret = require("ai.control_secret")
local lib_error = require("lib.lua.error")
local model_rule = require("ai.model_rule")
local sse = require("ai.providers.sse")
local transport = require("ai.providers.transport")
local util = require("ai.providers.util")

--- Declared as a class (not `---@type Ai.Provider`) so the `function M.*`
--- methods defined below the literal count as fulfilling the interface --
--- see `claude.lua`.
---@class Ai.Providers.AiDesktop : Ai.Provider
local M = {
  id = "ai_desktop",
  name = "ai-desktop (local)",
  capabilities = {
    streaming = true,
    vision = false,
    documents = false,
    web = false,
    temperature = false,
  },
}

local DEFAULT_HOST = "http://127.0.0.1:8080"

---The ai-desktop base URL when no request names one: `AI_DESKTOP_HOST`, else
---the old variable (the program was called loomAI), else the built-in default.
---Exported so `ai.usage` reports to the same server this provider talks to,
---without a second copy of the lookup.
---@return string
function M.default_host()
  return util.env_value("AI_DESKTOP_HOST", util.env_value("LOOMAI_HOST", DEFAULT_HOST))
end

---@param req? Ai.Request
---@return string
local function host(req)
  if req and req.host then
    return req.host
  end
  return M.default_host()
end

---ai-desktop is a locally-run server process, not a CLI binary on PATH -- there
---is no "is it installed" proxy the way `ollama.lua` has (the `ollama`
---binary). Per the design decision recorded in `nvim/docs/ROADMAP/reports/
---ai-desktop-ai-nvim-integration.md` (Abschnitt 9, Option a): this stays cheap
---and synchronous rather than making a network round trip against `/health`
----- an unreachable ai-desktop instance surfaces as a normal `ask`/`stream`
---failure instead, exactly like `ollama.lua`'s own comment describes for an
---unreachable Ollama daemon.
---@return boolean
function M.available()
  return util.executable("curl")
end

---@internal
---`data.error`/`decoded.error` is either a plain string or a table that
---*should* carry a `message` field -- but ai-desktop can send `{"error":{}}` or
---`{"error":{"message":null}}` (the latter already turned into Lua `nil` by
---`util.denil`), and `a and b or c` falls through to `c` (the whole table)
---as soon as `b` is falsy, independent of `a`. An explicit check avoids
---ever handing the raw table to `tostring()`.
---@param err table|string
---@return string
local function error_message(err)
  if type(err) == "table" then
    if type(err.message) == "string" then
      return err.message
    end
    return "unknown error"
  end
  return tostring(err)
end

---ai-desktop reports an Ollama that is not running as an HTTP error body (`/ask`) or an SSE error event
---(`/ask/stream`), e.g. "ollama: Could not establish connection (http://127.0.0.1:11434)". A curl-level failure
---(`network_error`) means ai-desktop itself is unreachable and says nothing about Ollama, so only this server
---message gets the hint -- no model-name routing table is duplicated here.
---@param message string
---@return string
local function with_ollama_hint(message)
  if message:lower():find("^ollama: could not establish connection") then
    return message .. " - is Ollama running?"
  end
  return message
end

---Whether a request may name a project: the folder is one of this machine and the server wants the control secret for
---it, which never leaves this machine, so only a loopback ai-desktop gets one.
---@param req? Ai.Request
---@return boolean
function M.takes_project(req)
  return control_secret.is_loopback(host(req))
end

---@internal
---Why `req` must not go out, or nil.
---@param req Ai.Request
---@return LibErrorValue|nil
local function reject(req)
  local rejected = attachments.unsupported("ai_desktop", M.capabilities, req.attachments)
  if rejected then
    return rejected
  end
  if req.project and not M.takes_project(req) then
    return lib_error.new(
      "invalid_request",
      "ai_desktop: `project` is a folder of this machine and goes to an ai-desktop on this machine only",
      { field = "project" }
    )
  end
  return nil
end

---@internal
---@param req Ai.Request
---@return string json
local function build_body(req)
  return vim.json.encode({
    prompt = req.prompt,
    system = req.system,
    model = req.model,
    timeout_ms = req.timeout_ms,
    project = req.project or nil,
    -- A person confirmed this one request against the model rule; the server applies the rule itself.
    confirm_rule = req.confirm_rule == true or nil,
  })
end

---@param req Ai.Request
---@param cb fun(ok: boolean, res_or_err: Ai.Response|LibErrorValue)
function M.ask(req, cb)
  local rejected = reject(req)
  if rejected then
    cb(false, rejected)
    return
  end

  local timeout_ms = req.timeout_ms or 60000
  local url = host(req) .. "/ask"
  local prepare_err = transport.post_json(url, {
    method = "POST",
    headers = control_secret.with_auth(url, { ["Content-Type"] = "application/json" }),
    body = build_body(req),
    timeout_ms = timeout_ms,
  }, function(ok, data, obj)
    if not ok then
      cb(false, util.fetch_error("ai_desktop", data, obj, timeout_ms))
      return
    end
    -- curl exits 0 regardless of HTTP status (see fetch_json's own doc), so
    -- an ai-desktop 4xx/5xx with a valid `{"error":{"message":...}}` body still
    -- decodes fine here and must be checked explicitly.
    if type(data) ~= "table" then
      cb(false, lib_error.new("invalid_response", "ai_desktop: invalid response", data))
      return
    end
    data = util.denil(data)
    if data.error ~= nil then
      cb(
        false,
        model_rule.from_server(data, error_message(data.error), req.model)
          or lib_error.new(
            "api_error",
            "ai_desktop error: " .. with_ollama_hint(error_message(data.error)),
            data.error
          )
      )
      return
    end
    cb(true, {
      text = data.text or "",
      usage = data.usage,
      stop_reason = data.stop_reason,
      provider = "ai_desktop",
    })
  end)
  if prepare_err then
    cb(false, lib_error.new("network_error", "ai_desktop: " .. prepare_err))
  end
end

---@param req Ai.Request
---@param handlers Ai.StreamHandlers
---@return vim.SystemObj|nil
function M.stream(req, handlers)
  local rejected = reject(req)
  if rejected then
    if handlers.on_error then
      handlers.on_error(rejected)
    end
    return nil
  end

  local timeout_ms = req.timeout_ms or 60000
  local text_parts = {}
  local non_data_lines = {}
  -- Set once an error is reported mid-stream so `on_done` below doesn't
  -- also fire with an empty-but-"successful" response afterwards.
  local failed = false

  local url = host(req) .. "/ask/stream"
  local process, prepare_err = transport.stream_json(url, {
    method = "POST",
    headers = control_secret.with_auth(url, { ["Content-Type"] = "application/json" }),
    body = build_body(req),
    timeout_ms = timeout_ms,
  }, {
    on_chunk = function(line)
      local payload = sse.data_payload(line)
      if not payload then
        if line ~= "" then
          non_data_lines[#non_data_lines + 1] = line
        end
        return
      end
      if payload == "" or payload == "[DONE]" then
        return
      end
      local ok, decoded = pcall(vim.json.decode, payload)
      if not ok or type(decoded) ~= "table" then
        return
      end
      decoded = util.denil(decoded)
      if decoded.error ~= nil then
        failed = true
        if handlers.on_error then
          handlers.on_error(
            model_rule.from_server(decoded, error_message(decoded.error), req.model)
              or lib_error.new(
                "api_error",
                "ai_desktop error: " .. with_ollama_hint(error_message(decoded.error)),
                decoded.error
              )
          )
        end
        return
      end
      local delta = decoded.delta
      if type(delta) == "string" and delta ~= "" then
        text_parts[#text_parts + 1] = delta
        if handlers.on_chunk then
          handlers.on_chunk(delta)
        end
      end
    end,
    on_done = function(obj)
      if failed then
        return
      end
      if util.process_failed(obj) then
        if handlers.on_error then
          handlers.on_error(util.curl_exit_error("ai_desktop", obj, timeout_ms))
        end
        return
      end
      local refused = #text_parts == 0 and sse.recover_error_body(non_data_lines)
      if refused and refused.error ~= nil then
        if handlers.on_error then
          handlers.on_error(
            model_rule.from_server(refused, error_message(refused.error), req.model)
              or lib_error.new(
                "api_error",
                "ai_desktop error: " .. error_message(refused.error),
                refused.error
              )
          )
        end
        return
      end
      if handlers.on_done then
        handlers.on_done({
          text = table.concat(text_parts, ""),
          provider = "ai_desktop",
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
    handlers.on_error(lib_error.new("network_error", "ai_desktop: " .. prepare_err))
  end
  return process
end

return M

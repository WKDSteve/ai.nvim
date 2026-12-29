---@module 'ai.headless'
--- One request without an editor: a JSON line in, JSON lines out (`scripts/headless.lua`, docs/headless.md).
---
--- Who is trusted: the process that starts it. That process names the policy (environment variable
--- `AI_HEADLESS_POLICY`), and nothing on stdin can widen it: no user config is loaded, no vault is read, and the
--- request has only the fields of `FIELDS`. A request without a data class, or with one the policy does not name, is
--- refused. There is no `provider = "auto"` and no fallback to another provider.

local M = {}

M.VERSION = 1

---Exit codes of a finished run.
M.EXIT = { ok = 0, failed = 1, refused = 2, cancelled = 130 }

M.MAX_LINE_BYTES = 4 * 1024 * 1024

---Fields a request may carry. Anything else refuses it: `host`, `api_key`, `allow_unlisted`, `confirm_rule`,
---`attachments` and `context` would each move text somewhere the policy did not look.
local FIELDS = {
  v = "number",
  id = "string",
  data_class = "string",
  provider = "string",
  model = "string",
  system = "string",
  prompt = "string",
  max_tokens = "number",
  timeout_ms = "number",
  dry_run = "boolean",
}

local MAX_TIMEOUT_MS = 600000

---@param list any
---@return boolean
local function is_string_list(list)
  if type(list) ~= "table" or not vim.islist(list) or #list == 0 then
    return false
  end
  for _, v in ipairs(list) do
    if type(v) ~= "string" or v == "" then
      return false
    end
  end
  return true
end

---@class Ai.Headless.Class
---@field providers string[]
---@field models? string[] when given, the request must name one of these

---@class Ai.Headless.Policy
---@field classes table<string, Ai.Headless.Class>
---@field keys? table passed to `setup({ keys = ... })`

---@param json string|nil
---@return Ai.Headless.Policy|nil policy
---@return string|nil message
function M.parse_policy(json)
  if json == nil or json == "" then
    return nil, "no policy: AI_HEADLESS_POLICY is not set"
  end
  local ok, policy = pcall(vim.json.decode, json, { luanil = { object = true, array = true } })
  if not ok or type(policy) ~= "table" or type(policy.classes) ~= "table" then
    return nil, "the policy is not a JSON object with `classes`"
  end
  for key in pairs(policy) do
    if key ~= "classes" and key ~= "keys" then
      return nil, ("the policy has an unknown field `%s`"):format(tostring(key))
    end
  end
  if policy.keys ~= nil and type(policy.keys) ~= "table" then
    return nil, "policy.keys is not an object"
  end
  for name, class in pairs(policy.classes) do
    if type(name) ~= "string" or type(class) ~= "table" or not is_string_list(class.providers) then
      return nil, "every class needs a non-empty list `providers`"
    end
    for key in pairs(class) do
      if key ~= "providers" and key ~= "models" then
        return nil, ("class %s has an unknown field `%s`"):format(name, tostring(key))
      end
    end
    if class.models ~= nil and not is_string_list(class.models) then
      return nil, ("class %s: `models` is not a non-empty list"):format(name)
    end
  end
  return policy, nil
end

---@param line string
---@return table|nil request
---@return string|nil message
function M.parse_request(line)
  if #line > M.MAX_LINE_BYTES then
    return nil, "the request is too long"
  end
  local ok, req = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
  if not ok or type(req) ~= "table" or vim.islist(req) then
    return nil, "the request is not one JSON object on one line"
  end
  for key, value in pairs(req) do
    local want = FIELDS[key]
    if not want then
      return nil, ("unknown field `%s`"):format(tostring(key))
    end
    if type(value) ~= want then
      return nil, ("`%s` must be a %s"):format(key, want)
    end
  end
  if req.v ~= M.VERSION then
    return nil, ("`v` must be %d"):format(M.VERSION)
  end
  if not req.provider or req.provider == "" or req.provider == "auto" then
    return nil, "`provider` must name one provider"
  end
  if not req.dry_run and (not req.prompt or req.prompt == "") then
    return nil, "`prompt` is missing"
  end
  for _, key in ipairs({ "max_tokens", "timeout_ms" }) do
    local n = req[key]
    if n ~= nil and (n < 1 or n % 1 ~= 0) then
      return nil, ("`%s` must be a positive whole number"):format(key)
    end
  end
  if req.timeout_ms and req.timeout_ms > MAX_TIMEOUT_MS then
    return nil, ("`timeout_ms` is at most %d"):format(MAX_TIMEOUT_MS)
  end
  return req, nil
end

---A model of `ollama` that runs in Ollama's cloud.
---@param model string
---@return boolean
local function is_ollama_cloud(model)
  return model:find(":cloud$") ~= nil or model:find("[%-:][%w%.]*%-cloud$") ~= nil
end

---Why the class does not take this provider and model, or nil. `ai_desktop` routes to any model, a cloud one
---included, so a class that lists it must also say which models it takes.
---@param class Ai.Headless.Class
---@param provider string canonical id
---@param model string|nil
---@param model_pending? boolean no model named yet: the check of the model comes once one is chosen
---@return string|nil
local function refusal(class, provider, model, model_pending)
  local canonical = require("ai.providers.aliases").canonical
  local listed = false
  for _, id in ipairs(class.providers) do
    listed = listed or canonical(id) == provider
  end
  if not listed then
    return ("provider %s is not allowed for this data class"):format(provider)
  end
  if model_pending then
    return nil
  end
  if class.models then
    if not model or not vim.tbl_contains(class.models, model) then
      return ("model %s is not allowed for this data class"):format(model or "(none named)")
    end
  elseif provider == "ai_desktop" then
    return "ai_desktop needs a `models` list in the policy, it can route to any model"
  elseif provider == "ollama" and model and is_ollama_cloud(model) then
    return ("%s runs in Ollama's cloud; list it under `models` to allow it"):format(model)
  end
  return nil
end

---@class Ai.Headless.Opts
---@field line string the request, one JSON line
---@field policy string|nil the policy as JSON
---@field emit fun(event: table) one output line; `v` and `id` are filled in
---@field done fun(code: integer) called once, after the last event

---Run one request.
---@param opts Ai.Headless.Opts
---@return fun() cancel
function M.start(opts)
  local finished = false
  local handle = nil
  local id = nil

  local function emit(event)
    event.v = M.VERSION
    event.id = id
    opts.emit(event)
  end

  local function finish(code, event)
    if finished then
      return
    end
    finished = true
    if event then
      emit(event)
    end
    opts.done(code)
  end

  local function fail(code, kind, message)
    finish(code, { type = "error", kind = kind, message = message })
  end

  local function cancel()
    if finished then
      return
    end
    local running = handle
    finish(M.EXIT.cancelled, { type = "cancelled" })
    if running and running.kill then
      pcall(running.kill, running, 15)
    end
  end

  local function run()
    local req, rerr = M.parse_request(opts.line)
    if not req then
      return fail(M.EXIT.refused, "invalid_request", rerr)
    end
    id = req.id
    local policy, perr = M.parse_policy(opts.policy)
    if not policy then
      return fail(M.EXIT.refused, "policy", perr)
    end
    local class = req.data_class and policy.classes[req.data_class]
    if not class then
      return fail(M.EXIT.refused, "unclassified", "the policy names no data class for this request")
    end
    local provider = require("ai.providers.aliases").canonical(req.provider)
    -- Before anything is set up or a key is looked at.
    local early = refusal(class, provider, req.model, req.model == nil and class.models ~= nil)
    if early then
      return fail(M.EXIT.refused, "policy", early)
    end

    local ai = require("ai")
    ai.setup({
      provider = provider,
      policy = { allowed = vim.deepcopy(class.providers) },
      keys = policy.keys,
      keymaps = { enable = false },
      usercmds = { enable = false },
      completion = { enable = false },
    })
    local issues = require("ai.config").issues()
    if #issues > 0 then
      return fail(M.EXIT.refused, "policy", "the policy was not accepted: " .. vim.inspect(issues))
    end

    local request = {
      provider = provider,
      model = req.model,
      system = req.system,
      prompt = req.prompt or "",
      max_tokens = req.max_tokens,
      timeout_ms = req.timeout_ms,
      project = false,
    }
    local target, terr = ai.target(request)
    if not target then
      return fail(
        M.EXIT.refused,
        terr and terr.kind or "provider_resolution",
        terr and terr.message
      )
    end
    -- Once more with the model that would really go out: a default or the model rule may have chosen it.
    local late = refusal(class, target.provider, target.model)
    if late then
      return fail(M.EXIT.refused, "policy", late)
    end
    emit({ type = "target", provider = target.provider, model = target.model })
    if req.dry_run then
      return finish(M.EXIT.ok, { type = "done" })
    end

    request.model = target.model
    handle = ai.stream(request, {
      on_chunk = function(delta)
        if not finished then
          emit({ type = "delta", text = delta })
        end
      end,
      on_done = function(res)
        finish(M.EXIT.ok, { type = "done", text = res.text, usage = res.usage })
      end,
      on_error = function(err)
        fail(M.EXIT.failed, err.kind, err.message)
      end,
    })
  end

  local ok, err = pcall(run)
  if not ok then
    fail(M.EXIT.failed, "internal", tostring(err))
  end
  return cancel
end

return M

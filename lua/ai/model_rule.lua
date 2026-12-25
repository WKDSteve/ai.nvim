---@module 'ai.model_rule'
--- The rule about AI models of this machine ("prefer Opus, no Fable"), applied to one request. The text, its file
--- and its meaning belong to lib.nvim (`lib.nvim.model_rule` reads the file, `lib.lua.model_rule` reads the text);
--- this module only says what that means for a provider of ai.nvim. It is looked at before every request and only
--- ever adds a refusal: the allow-list and every other barrier are checked before it and stay as they are.
---
---  * A model somebody named (the request or the active agent) is refused when the rule speaks against it. No other
---    model is taken in its place.
---  * A model nobody named (`config.model`, the provider's own default) is replaced by one of the SAME provider when
---    the rule prefers or leaves other families; when it leaves none, the request is refused.
---  * `req.confirm_rule = true` lets this one request through where it would be refused. Nothing is stored.
---
--- A model of the `ollama` provider counts as local unless its name says it runs in Ollama's cloud (`:cloud`,
--- `-cloud`; lib.nvim reads that). One of the cloud under another name is not seen: no request is made to find out.
---
--- With an older lib.nvim that has no such modules nothing is looked at (`:checkhealth ai` says so).

local lib_error = require("lib.lua.error")
local util = require("ai.providers.util")

local M = {}

local CLAUDE = { "fable", "opus", "sonnet", "haiku" }

---The two modules of lib.nvim, or nothing when this lib.nvim does not have them.
---@return Lib.ModelRule? core
---@return Lib.ModelRuleFile? file
function M.lib()
  local ok_core, core = pcall(require, "lib.lua.model_rule")
  local ok_file, file = pcall(require, "lib.nvim.model_rule")
  if ok_core and ok_file then
    return core, file
  end
  return nil, nil
end

---Whether the rule says anything about a Claude model: only then does ai.nvim choose one for the claude CLI,
---which otherwise starts the default of its own settings.
---@param rule Lib.ModelRule.Rule
---@return boolean
local function says_claude(rule)
  if rule.unreadable or rule.only then
    return true
  end
  for _, list in ipairs({ rule.off, rule.prefer, rule.ask }) do
    for _, family in ipairs(list) do
      if vim.tbl_contains(CLAUDE, family) then
        return true
      end
    end
  end
  return false
end

---The families `provider` can start when nobody named a model, with the model id for each. Ids come from
---`ai.providers.models` (the claude CLI takes the family name itself). A provider without a catalogue (copilot, a
---custom one, an OpenAI-compatible endpoint) has none: ai.nvim invents no id. ollama only ever moves to a local
---model, never to one of its cloud, and the one id it has for that is its built-in default.
---@param core Lib.ModelRule
---@param provider Ai.Provider
---@param req Ai.Request
---@return table<string, string> ids
---@return string[] can
local function startable(core, provider, req)
  local ids, can = {}, {}
  if provider.id == "ollama" then
    local model = provider.default_model
    if model and core.family(model, true) == "local" then
      ids["local"] = model
    end
    return ids, { "local" }
  end
  if provider.id == "claude-cli" then
    for _, family in ipairs(CLAUDE) do
      ids[family] = family
    end
    return ids, vim.list_extend({}, CLAUDE)
  end
  if
    provider.id == "openai"
    and type(provider.takes_registry_models) == "function"
    and not provider.takes_registry_models(req)
  then
    return ids, can
  end
  for _, model in ipairs(require("ai.providers.models").KNOWN[provider.id] or {}) do
    local family = core.family(model)
    if family and not ids[family] then
      ids[family] = model
      can[#can + 1] = family
    end
  end
  return ids, can
end

---@param state Lib.ModelRule.State
---@param subject string what is not started: a model id, or words for a model without one
---@param model string|nil
---@param family string|nil
---@param why string
---@param nothing_left string|nil the provider that has no other model the rule allows
---@return LibErrorValue
local function refusal(state, subject, model, family, why, nothing_left)
  local text = vim.trim((state.text or ""):gsub("%s+", " "))
  local message
  if why == "unreadable" then
    message = ("ai: %s is not started: the model rule (%s) cannot be read: %s"):format(
      subject,
      tostring(state.path),
      tostring(state.err)
    )
  elseif why == "unread" then
    message = ('ai: %s is not started without asking: the model rule "%s" is not fully understood'):format(
      subject,
      text
    )
  else
    message = ('ai: %s is off by the model rule "%s"'):format(subject, text)
  end
  if nothing_left then
    message = message .. (", and %s has no other model it allows"):format(nothing_left)
  end
  return lib_error.new(
    "model_rule",
    message,
    { model = model, family = family, why = why, text = state.text }
  )
end

---@param provider Ai.Provider
---@param req Ai.Request the request with its provider resolved and `model` as it was before the rule
---@param named boolean somebody named `req.model`
---@return LibErrorValue|nil err
---@return string|nil model what to ask for
local function check(provider, req, named)
  local model = req.model
  local core, file = M.lib()
  if not core or not file then
    return nil, model
  end
  local state = file.read()
  local rule = state.rule
  if not core.is_active(rule) then
    return nil, model
  end

  local id = provider.id
  local is_local = id == "ollama"
  local confirmed = req.confirm_rule == true

  ---Refuse unless `name` is fine or this request was confirmed.
  ---@param name string|nil
  ---@return LibErrorValue|nil err
  ---@return string|nil model
  local function verdict_on(name)
    local family = core.family(name, is_local)
    local verdict, why = core.decide(rule, family)
    if verdict == "ok" or confirmed then
      return nil, model
    end
    local subject = name or ("the default model of " .. id)
    return refusal(state, subject, name, family, why --[[@as string]]), model
  end

  if named then
    -- ai-desktop knows which of its model names are local and applies the rule itself: a name without a family
    -- here (a local model, a bare "claude-code") is its business.
    if id == "ai_desktop" and core.family(model) == nil then
      return nil, model
    end
    return verdict_on(model)
  end
  -- Without a model ai-desktop picks one, and applies the rule while doing so.
  if id == "ai_desktop" then
    return nil, model
  end

  local default = model or provider.default_model
  if id == "copilot" and default == nil then
    -- Passed on to the CLI, which then starts this model.
    default = util.env_value("COPILOT_MODEL")
  end
  if id == "claude-cli" and core.family(default) == nil then
    if not says_claude(rule) then
      return nil, model
    end
    -- "best", "default", "opusplan": the CLI decides which model that is, so it counts as none.
    default = nil
  end
  local ids, can = startable(core, provider, req)
  -- A program that picks its model itself and takes none from here: an unknown model.
  if default == nil and #can == 0 then
    return verdict_on(nil)
  end

  local chosen, source = core.choose(rule, {
    default = default,
    default_local = is_local,
    default_named = default ~= nil,
    can = can,
  })
  -- `can` is what may stand in, not what may start: the provider's own model stays when the rule prefers no other.
  if
    default
    and (source == "left" or source == "nothing_left")
    and core.decide(rule, core.family(default, is_local)) == "ok"
  then
    chosen, source = default, "default"
  end
  if source == "nothing_left" then
    if confirmed then
      return nil, model
    end
    local family = core.family(default, is_local)
    local verdict, why = core.decide(rule, family)
    if verdict == "ok" then
      -- No default to speak of (the claude CLI's own): say what is wrong with the models it could start.
      family = nil
      why = select(2, core.decide(rule, CLAUDE[2]))
    end
    local subject = default or ("the default model of " .. id)
    return refusal(state, subject, default, family, why or "off", id), model
  end
  if source == "default" or core.family(default, is_local) == chosen then
    return nil, model
  end
  return nil, ids[chosen]
end

---The check for one request, to be run right before it goes out. Each call reads the rule again (a request that
---waits in a queue is checked once more when its turn comes).
---@param provider Ai.Provider
---@param req Ai.Request the request with its provider resolved and `model` filled from agent and config
---@param named boolean whether the request or the active agent named that model
---@return fun(): LibErrorValue?, string? gate the refusal, else the model to ask for (nil = the provider's own)
function M.gate(provider, req, named)
  local asked = vim.tbl_extend("force", {}, req)
  return function()
    return check(provider, asked, named)
  end
end

---The refusal ai-desktop sends along with its error (`rule = { why, family, text }`, HTTP 409 or an error event of
---the stream) as the same kind of error as a refusal of this module, or nil for any other error.
---@param body table the decoded body or event
---@param message string what ai-desktop said
---@param model string|nil the model the request named
---@return LibErrorValue|nil
function M.from_server(body, message, model)
  local rule = body.rule
  if type(rule) ~= "table" then
    return nil
  end
  return lib_error.new(
    "model_rule",
    "ai_desktop: " .. message,
    { model = model, family = rule.family, why = rule.why, text = rule.text }
  )
end

---What `:checkhealth ai` says about the rule.
---@return nil
function M.health()
  local core, file = M.lib()
  if not core or not file then
    vim.health.info(
      "the model rule of this machine is not looked at: this lib.nvim has no `lib.nvim.model_rule` (update lib.nvim)"
    )
    return
  end
  local state = file.read()
  local where = tostring(state.path or "no home folder")
  if state.state == "unreadable" then
    vim.health.warn(
      ("the model rule cannot be read (%s): %s -- every cloud model is refused until it is repaired"):format(
        where,
        tostring(state.err)
      ),
      { "Repair or remove the file" }
    )
    return
  end
  if state.state == "none" then
    vim.health.ok("no model rule (" .. where .. ")")
    return
  end
  local summary = core.describe(state.rule)
  vim.health.ok(
    ("model rule (%s): %s"):format(where, summary ~= "" and summary or "says nothing about models")
  )
  for _, entry in ipairs(state.rule.unread) do
    vim.health.warn(('this part of the model rule is not understood: "%s"'):format(entry.text))
  end
end

return M

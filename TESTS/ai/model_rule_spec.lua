-- ai.model_rule: the rule about AI models of the machine, on every path that sends a request. The rule file is a
-- temp file (`AI_MODEL_RULE_FILE`), the providers are fakes that record what reaches them, and claude-cli and
-- ai_desktop are the real ones with `vim.system` / curl stubbed: nothing is spawned or sent.
---@diagnostic disable: missing-fields, need-check-nil, duplicate-set-field

local MODULES = {
  "ai",
  "ai.config",
  "ai.providers",
  "ai.policy",
  "ai.bulk",
  "ai.model_rule",
  "ai.completion",
  "ai.bindings.actions",
  "ai.providers.ai_desktop",
  "ai.providers.claude_cli",
  "ai.providers.transport",
}

describe("ai.model_rule", function()
  local ai, providers
  local rule_path, saved_env, real_system, real_health, saved_loaded
  ---@type { id: string, req: table, cb: function? }[]
  local sent
  local hold

  local function rule(text)
    local f = assert(io.open(rule_path, "wb"))
    f:write(vim.json.encode({ schema = 1, text = text }))
    f:close()
  end

  local function fake(id, default_model)
    providers.register({
      id = id,
      default_model = default_model,
      capabilities = {},
      available = function()
        return true
      end,
      ask = function(req, cb)
        sent[#sent + 1] = { id = id, req = req, cb = cb }
        if not hold then
          cb(true, { text = "ok", provider = id })
        end
      end,
      stream = function(req, handlers)
        sent[#sent + 1] = { id = id, req = req }
        handlers.on_done({ text = "ok", provider = id })
      end,
    })
  end

  local function setup(opts)
    require("ai.config").setup(opts or {})
    providers.load_builtin()
    fake("claude", "claude-opus-5-5")
    fake("openai", "gpt-4o")
    fake("ollama", "llama3.2")
    fake("copilot")
    fake("custom", "custom-1")
  end

  ---@return boolean ok, table res
  local function ask(req)
    req.prompt = req.prompt or "hi"
    req.provider = req.provider or "claude"
    local ok, res
    ai.ask(req, function(a, b)
      ok, res = a, b
    end)
    return ok, res
  end

  ---The model the fake provider was asked for, after a request that went out.
  local function model_of(req)
    local before = #sent
    local ok, res = ask(req)
    assert.is_true(ok, vim.inspect(res))
    assert.are.equal(before + 1, #sent)
    return sent[#sent].req.model
  end

  ---A request that must be refused by the rule without reaching any provider.
  local function refused(req)
    local before = #sent
    local ok, err = ask(req)
    assert.is_false(ok)
    assert.are.equal("model_rule", err.kind)
    assert.are.equal(before, #sent)
    return err
  end

  before_each(function()
    saved_loaded = {}
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
    for _, name in ipairs({ "ui.kit", "ai.ui.panel", "ai.ui.badge", "lib.nvim.progress" }) do
      saved_loaded[name] = { value = package.loaded[name] }
    end
    saved_env = {
      rule = vim.env.AI_MODEL_RULE_FILE or false,
      copilot = vim.env.COPILOT_MODEL or false,
      host = vim.env.AI_DESKTOP_HOST or false,
      openai = vim.env.AI_OPENAI_BASE_URL or false,
    }
    rule_path = vim.fn.tempname()
    vim.env.AI_MODEL_RULE_FILE = rule_path
    vim.env.COPILOT_MODEL = nil
    vim.env.AI_DESKTOP_HOST = nil
    vim.env.AI_OPENAI_BASE_URL = nil
    real_system, real_health = vim.system, vim.health
    sent, hold = {}, false
    ai = require("ai")
    providers = require("ai.providers")
    setup()
  end)

  after_each(function()
    vim.system, vim.health = real_system, real_health
    vim.env.AI_MODEL_RULE_FILE = saved_env.rule or nil
    vim.env.COPILOT_MODEL = saved_env.copilot or nil
    vim.env.AI_DESKTOP_HOST = saved_env.host or nil
    vim.env.AI_OPENAI_BASE_URL = saved_env.openai or nil
    vim.fn.delete(rule_path, "rf")
    for name, box in pairs(saved_loaded) do
      package.loaded[name] = box.value
    end
    package.loaded["lib.nvim.net.curl"] = nil
    package.preload["lib.lua.model_rule"] = nil
    package.loaded["lib.lua.model_rule"] = nil
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
  end)

  describe("without a rule", function()
    for label, write in pairs({
      ["no file"] = function() end,
      ["an empty text"] = function()
        rule("  ")
      end,
    }) do
      it("changes nothing (" .. label .. ")", function()
        write()
        assert.is_nil(model_of({}))
        assert.are.equal("claude-fable-5-2", model_of({ model = "claude-fable-5-2" }))
        assert.is_nil(model_of({ provider = "copilot" }))
      end)
    end

    it("is as before with a lib.nvim that lacks the module", function()
      rule("no Fable")
      package.loaded["lib.lua.model_rule"] = nil
      package.preload["lib.lua.model_rule"] = function()
        error("not there")
      end
      assert.are.equal("claude-fable-5-2", model_of({ model = "claude-fable-5-2" }))
    end)
  end)

  describe("a named model", function()
    it("is refused and not replaced, with the model and the rule in the message", function()
      rule("no Fable")
      local err = refused({ model = "claude-fable-5-2" })
      assert.are.equal('ai: claude-fable-5-2 is off by the model rule "no Fable"', err.message)
      assert.are.same(
        { model = "claude-fable-5-2", family = "fable", why = "off", text = "no Fable" },
        err.data
      )
      assert.are.equal("claude-opus-5-5", model_of({ model = "claude-opus-5-5" }))
    end)

    it("counts the active agent's model as named", function()
      setup({ agents = { a = { provider = "claude", model = "claude-fable-5-2" } }, agent = "a" })
      rule("no Fable")
      assert.are.equal("claude-fable-5-2", refused({}).data.model)
    end)

    it("takes an ollama model as local", function()
      rule("only Opus")
      assert.are.equal("gpt-oss:120b", model_of({ provider = "ollama", model = "gpt-oss:120b" }))
      rule("no local models")
      refused({ provider = "ollama", model = "gpt-oss:120b" })
    end)

    it("is looked at after the allow-list, which it never lifts", function()
      setup({ policy = { allowed = { "ollama" } } })
      rule("only Opus")
      local ok, err = ask({ model = "claude-opus-5-5", confirm_rule = true })
      assert.is_false(ok)
      assert.are.equal("policy", err.data.reason)
    end)

    it("reads the rule anew for every request", function()
      assert.are.equal("claude-fable-5-2", model_of({ model = "claude-fable-5-2" }))
      rule("no Fable")
      refused({ model = "claude-fable-5-2" })
      rule("")
      assert.are.equal("claude-fable-5-2", model_of({ model = "claude-fable-5-2" }))
    end)
  end)

  describe("ollama's own cloud", function()
    for _, name in ipairs({ "gpt-oss:120b-cloud", "glm-4.6:cloud" }) do
      it("does not count " .. name .. " as local, named or configured", function()
        rule("only Opus")
        assert.are.equal(name, refused({ provider = "ollama", model = name }).data.model)
        setup({ model = { ollama = name } })
        assert.are.equal(name, refused({ provider = "ollama" }).data.model)
        local f = assert(io.open(rule_path, "wb"))
        f:write("not json")
        f:close()
        assert.are.equal("unreadable", refused({ provider = "ollama" }).data.why)
      end)
    end

    it("may move to the built-in local model, by name", function()
      setup({ model = { ollama = "glm-4.6:cloud" } })
      rule("only local")
      assert.are.equal("llama3.2", model_of({ provider = "ollama" }))
    end)
  end)

  describe("a local model never moves to the cloud", function()
    for _, text in ipairs({ "no local models", "no local model until Monday" }) do
      it('refuses under "' .. text .. '" and tries no other provider', function()
        setup({ provider_order = { "ollama", "claude" } })
        rule(text)
        local err = refused({ provider = "auto" })
        assert.are.equal("llama3.2", err.data.model)
        refused({ provider = "ollama", model = "qwen3:8b" })
      end)
    end
  end)

  describe("a model nobody named", function()
    it("moves to what the rule prefers, or leaves, within the same provider", function()
      rule("prefer Sonnet")
      assert.are.equal("claude-sonnet-5-5", model_of({}))
      rule("no Opus")
      assert.are.equal("claude-sonnet-5-5", model_of({}))
    end)

    it(
      "stays when it is allowed and nothing is preferred, or it is the preferred family",
      function()
        rule("no Fable")
        assert.is_nil(model_of({}))
        rule("prefer Opus")
        assert.is_nil(model_of({}))
      end
    )

    it("replaces a configured model the same way", function()
      setup({ model = { claude = "claude-fable-5-2" } })
      rule("no Fable")
      assert.are.equal("claude-opus-5-5", model_of({}))
    end)

    it("is refused when the provider has no other", function()
      rule("no GPT")
      local err = refused({ provider = "openai" })
      assert.are.equal("gpt-4o", err.data.model)
      assert.is_truthy(err.message:find("openai has no other model it allows", 1, true))
    end)

    it("never moves a local model to the cloud", function()
      rule("prefer Opus")
      assert.is_nil(model_of({ provider = "ollama" }))
      rule("no local models, prefer Opus")
      refused({ provider = "ollama" })
    end)

    it("invents no id for a provider without a catalogue", function()
      rule("no custom, prefer Opus")
      assert.is_nil(model_of({ provider = "custom" }))
      rule("only Opus")
      refused({ provider = "custom" })
    end)

    it("picks no registry id for an OpenAI-compatible endpoint", function()
      local openai = require("ai.providers.openai")
      assert.is_true(openai.takes_registry_models({ provider = "openai" }))
      vim.env.AI_OPENAI_BASE_URL = "http://localhost:1234/v1"
      assert.is_false(openai.takes_registry_models({ provider = "openai" }))

      local compatible = true
      providers.register({
        id = "openai",
        default_model = "served-model",
        takes_registry_models = function()
          return not compatible
        end,
        available = function()
          return true
        end,
        ask = function(req, cb)
          sent[#sent + 1] = { req = req }
          cb(true, { text = "ok" })
        end,
      })
      rule("prefer GPT")
      assert.is_nil(model_of({ provider = "openai" }))
      compatible = false
      assert.are.equal("gpt-5", model_of({ provider = "openai" }))
    end)

    it("copilot: an unknown model is refused only where an unknown one is off", function()
      rule("no Fable")
      assert.is_nil(model_of({ provider = "copilot" }))
      rule("only Sonnet")
      local err = refused({ provider = "copilot" })
      assert.is_truthy(err.message:find("the default model of copilot", 1, true))
    end)

    it("copilot: looks at COPILOT_MODEL, which the CLI would take", function()
      vim.env.COPILOT_MODEL = "claude-fable-5-2"
      rule("no Fable")
      assert.are.equal("claude-fable-5-2", refused({ provider = "copilot" }).data.model)
    end)
  end)

  describe("an unreadable file", function()
    before_each(function()
      local f = assert(io.open(rule_path, "wb"))
      f:write("not json")
      f:close()
    end)

    it("refuses cloud requests and lets local ones through, saying why", function()
      local err = refused({ model = "claude-opus-5-5" })
      assert.are.equal("unreadable", err.data.why)
      assert.is_truthy(err.message:find("cannot be read", 1, true))
      assert.is_truthy(err.message:find("no JSON object", 1, true))
      refused({})
      assert.is_nil(model_of({ provider = "ollama" }))
    end)
  end)

  describe("confirm_rule", function()
    it("lets exactly this request through", function()
      rule("no Fable")
      assert.are.equal(
        "claude-fable-5-2",
        model_of({ model = "claude-fable-5-2", confirm_rule = true })
      )
      refused({ model = "claude-fable-5-2" })
    end)

    it("sends the default when nothing is left", function()
      rule("no GPT")
      assert.is_nil(model_of({ provider = "openai", confirm_rule = true }))
    end)

    it("changes nothing where nothing is refused", function()
      rule("no Fable")
      setup({ model = { claude = "claude-fable-5-2" } })
      assert.are.equal("claude-opus-5-5", model_of({ confirm_rule = true }))
    end)
  end)

  describe("every start path", function()
    it("stream", function()
      rule("no Fable")
      local err
      ai.stream({ prompt = "hi", provider = "claude", model = "claude-fable-5-2" }, {
        on_error = function(e)
          err = e
        end,
      })
      assert.are.equal("model_rule", err.kind)
      assert.are.equal(0, #sent)
    end)

    local function bulk_req(extra)
      return vim.tbl_extend("force", {
        prompt = "hello",
        provider = "claude",
        bulk = { label = "rule-spec", max_chars = 100 },
      }, extra or {})
    end

    it("bulk", function()
      rule("no Fable")
      local err
      ai.ask(bulk_req({ model = "claude-fable-5-2" }), function(_, e)
        err = e
      end)
      vim.wait(1000, function()
        return err ~= nil
      end, 5)
      assert.are.equal("model_rule", err.kind)
      assert.are.equal(0, #sent)
    end)

    it("bulk: a queued request is looked at again when its turn comes", function()
      hold = true
      local results = {}
      for i = 1, 2 do
        ai.ask(bulk_req({ model = "claude-fable-5-2" }), function(ok, res)
          results[i] = { ok = ok, res = res }
        end)
      end
      assert.are.equal(1, #sent)
      rule("no Fable")
      sent[1].cb(true, { text = "ok" })
      vim.wait(1000, function()
        return results[1] and results[2]
      end, 5)
      assert.is_true(results[1].ok)
      assert.are.equal("model_rule", results[2].res.kind)
      assert.are.equal(1, #sent)
    end)

    it("bulk: a queued default follows the rule of its turn", function()
      hold = true
      local second
      ai.ask(bulk_req(), function() end)
      ai.ask(bulk_req(), function(_, res)
        second = res
      end)
      rule("prefer Sonnet")
      sent[1].cb(true, { text = "ok" })
      assert.are.equal("claude-sonnet-5-5", sent[2].req.model)
      sent[2].cb(true, { text = "ok" })
      vim.wait(1000, function()
        return second ~= nil
      end, 5)
      assert.are.equal("claude-sonnet-5-5", second.bulk.model)
    end)

    it("inline completion", function()
      setup({ completion = { enable = true, provider = "claude", model = "claude-fable-5-2" } })
      require("ai.completion").trigger()
      assert.are.equal(1, #sent)
      rule("no Fable")
      require("ai.completion").trigger()
      assert.are.equal(1, #sent)
    end)
  end)

  describe("claude-cli argv", function()
    local argv

    local function run(req)
      argv = nil
      local cli = require("ai.providers.claude_cli")
      cli.command = { vim.v.progpath }
      vim.system = function(cmd)
        argv = cmd
        return { kill = function() end }
      end
      req = vim.tbl_extend("force", { prompt = "hi", provider = "claude-cli" }, req or {})
      local err
      ai.stream(req, {
        on_error = function(e)
          err = e
        end,
      })
      return argv, err
    end

    local function model_arg()
      for i, v in ipairs(argv) do
        if v == "--model" then
          return argv[i + 1]
        end
      end
    end

    it("names no model without a rule, or when the rule is not about Claude", function()
      run()
      assert.is_nil(model_arg())
      rule("no GPT")
      run()
      assert.is_nil(model_arg())
    end)

    it("always names one while the rule says something about Claude", function()
      for text, alias in pairs({
        ["no Fable"] = "opus",
        ["prefer Sonnet"] = "sonnet",
        ["only Haiku"] = "haiku",
        ["no Opus"] = "sonnet",
      }) do
        rule(text)
        run()
        assert.are.equal(alias, model_arg(), text)
      end
    end)

    it("takes a configured alias that may be any model for none", function()
      require("ai.config").setup({ model = { ["claude-cli"] = "best" } })
      rule("no Fable")
      run()
      assert.are.equal("opus", model_arg())
      rule("no GPT")
      run()
      assert.are.equal("best", model_arg())
    end)

    it("starts nothing when no Claude model is left, unless confirmed", function()
      rule("no Claude")
      local started, err = run()
      assert.is_nil(started)
      assert.are.equal("model_rule", err.kind)
      assert.is_truthy(err.message:find("the default model of claude-cli", 1, true))
      assert.is_truthy(run({ confirm_rule = true }))
      assert.is_nil(model_arg())
    end)

    it("refuses a named model", function()
      rule("no Fable")
      local started, err = run({ model = "fable" })
      assert.is_nil(started)
      assert.are.equal("model_rule", err.kind)
    end)
  end)

  describe("ai_desktop", function()
    local body, posts, response

    before_each(function()
      body, posts, response = nil, 0, { text = "ok" }
      package.loaded["lib.nvim.net.curl"] = {
        fetch_json = function(_, opts, cb)
          posts = posts + 1
          body = vim.json.decode(opts.body)
          cb(true, response, { code = 0 })
        end,
        fetch_stream = function(_, opts, handlers)
          posts = posts + 1
          body = vim.json.decode(opts.body)
          handlers.on_chunk(response.line)
          handlers.on_done({ code = 0, signal = 0, stdout = "", stderr = "" })
        end,
      }
    end)

    local function stream_error()
      local err
      ai.stream({ prompt = "hi", provider = "ai_desktop" }, {
        on_error = function(e)
          err = e
        end,
      })
      return err
    end

    it("checks a named model here", function()
      rule("no Fable")
      refused({ provider = "ai_desktop", model = "claude-fable-5-2" })
      assert.are.equal(0, posts)
    end)

    it("leaves a model it cannot place, and no model at all, to the server", function()
      rule("only Sonnet")
      assert.is_true(ask({ provider = "ai_desktop", model = "llama3.1:8b" }))
      assert.are.equal("llama3.1:8b", body.model)
      assert.is_true(ask({ provider = "ai_desktop" }))
      assert.is_nil(body.model)
      assert.is_nil(body.confirm_rule)
    end)

    it("passes confirm_rule on only for a confirmed request", function()
      rule("no Fable")
      assert.is_true(ask({ provider = "ai_desktop", model = "claude-opus-5-5" }))
      assert.is_nil(body.confirm_rule)
      assert.is_true(
        ask({ provider = "ai_desktop", model = "claude-fable-5-2", confirm_rule = true })
      )
      assert.is_true(body.confirm_rule)
    end)

    it("turns the server's refusal into the same error, asked and streamed", function()
      local refusal = {
        error = { message = 'x is off by the model rule "no Fable": nothing was sent' },
        rule = { why = "off", family = "fable", text = "no Fable" },
      }
      response = refusal
      local ok, err = ask({ provider = "ai_desktop" })
      assert.is_false(ok)
      assert.are.equal("model_rule", err.kind)
      assert.are.equal("fable", err.data.family)
      assert.are.equal("no Fable", err.data.text)

      for _, line in ipairs({
        vim.json.encode(refusal), -- a 409 body
        "data: " .. vim.json.encode(refusal), -- an error event
      }) do
        response = { line = line }
        local streamed = stream_error()
        assert.are.equal("model_rule", streamed.kind, line)
        assert.are.equal("off", streamed.data.why)
      end
    end)
  end)

  describe("the interactive commands", function()
    local asked, answer, shown

    before_each(function()
      asked, answer, shown = {}, "Yes", {}
      package.loaded["ui.kit"] = {
        confirm = function(opts)
          asked[#asked + 1] = opts
          opts.on_answer(answer)
        end,
        popup = function(opts)
          shown[#shown + 1] = opts
        end,
      }
      package.loaded["lib.nvim.progress"] = {
        create = function()
          return { finish = function() end }
        end,
      }
      package.loaded["ai.ui.badge"] = {
        show = function(opts)
          shown[#shown + 1] = opts
        end,
      }
      package.loaded["ai.ui.panel"] = {
        open = function()
          return {}
        end,
        append = function(_, text)
          shown[#shown + 1] = text
        end,
        finish = function() end,
        attach_process = function() end,
      }
      -- A named model (the agent's), so that it is refused and not replaced.
      setup({
        provider = "claude",
        agents = { a = { provider = "claude", model = "claude-fable-5-2" } },
        agent = "a",
      })
      rule("no Fable")
    end)

    local commands = {
      ask = function(actions)
        actions.ask_prompt("hi")
      end,
      stream = function(actions)
        actions.stream_prompt("hi")
      end,
      edit = function(actions)
        actions.rewrite_prompt("hi", { line1 = 1, line2 = 1 })
      end,
      explain = function(actions)
        vim.api.nvim_buf_set_lines(0, 0, -1, false, { "return 1" })
        actions.explain_badge({ buffer = true })
      end,
    }

    for name, start in pairs(commands) do
      it(name .. ": asks once, default No, and sends after a yes", function()
        start(require("ai.bindings.actions"))
        vim.wait(1000, function()
          return #sent > 0
        end, 5)
        assert.are.equal(1, #asked)
        assert.are.same({ "No", "Yes" }, asked[1].choices)
        assert.is_truthy(asked[1].question:find('off by the model rule "no Fable"', 1, true))
        assert.are.equal(1, #sent)
        assert.is_true(sent[1].req.confirm_rule)
      end)

      it(name .. ": sends nothing after a no", function()
        answer = "No"
        start(require("ai.bindings.actions"))
        vim.wait(1000, function()
          return #asked > 0
        end, 5)
        assert.are.equal(1, #asked)
        assert.are.equal(0, #sent)
      end)
    end

    it("a programmatic call is never asked", function()
      refused({})
      vim.wait(50)
      assert.are.equal(0, #asked)
    end)
  end)

  describe("checkhealth", function()
    local lines

    local function health()
      lines = {}
      local function say(level)
        return function(text)
          lines[#lines + 1] = level .. " " .. text
        end
      end
      vim.health = { ok = say("ok"), warn = say("warn"), info = say("info") }
      require("ai.model_rule").health()
      return table.concat(lines, "\n")
    end

    it("names the rule, the file and the unread parts", function()
      rule("no Fable, Opus for the weekend")
      local text = health()
      assert.is_truthy(text:find(rule_path:gsub("\\", "/"), 1, true))
      assert.is_truthy(text:find("off: fable", 1, true))
      assert.is_truthy(
        text:find(
          'warn this part of the model rule is not understood: "Opus for the weekend"',
          1,
          true
        )
      )
    end)

    it("warns about an unreadable file", function()
      vim.fn.mkdir(rule_path, "p")
      assert.is_truthy(health():find("warn the model rule cannot be read", 1, true))
    end)

    it("says that an older lib.nvim does not look at the rule", function()
      package.loaded["lib.lua.model_rule"] = nil
      package.preload["lib.lua.model_rule"] = function()
        error("not there")
      end
      assert.is_truthy(health():find("is not looked at", 1, true))
    end)
  end)
end)

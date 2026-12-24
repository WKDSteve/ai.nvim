-- `config.ai_desktop.project` and `req.project`: which requests name a project to ai-desktop, which folder, and what
-- happens to one that must not (another machine, another provider). The body is read off a stubbed curl.
---@diagnostic disable: missing-fields, need-check-nil

describe("ai_desktop project", function()
  local dir, body, sent, original_host, original_cwd, response
  local original_buf, created

  local function reset()
    for _, name in ipairs({
      "ai",
      "ai.config",
      "ai.providers",
      "ai.policy",
      "ai.providers.ai_desktop",
      "ai.providers.transport",
    }) do
      package.loaded[name] = nil
    end
  end

  local function write(path, text)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
  end

  ---@param opts? table
  local function setup(opts)
    require("ai.config").setup(opts or {})
    require("ai.providers").load_builtin()
  end

  local function ask(req)
    req.prompt = req.prompt or "hi"
    req.provider = req.provider or "ai_desktop"
    local ok, res
    require("ai").ask(req, function(a, b)
      ok, res = a, b
    end)
    return ok, res
  end

  before_each(function()
    reset()
    original_host = vim.env.AI_DESKTOP_HOST
    vim.env.AI_DESKTOP_HOST = nil
    original_cwd = vim.fn.getcwd()
    dir = vim.fs.normalize(assert(vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h"))))
      .. "/project-"
      .. vim.uv.hrtime()
    vim.fn.mkdir(dir .. "/.git", "p")
    write(dir .. "/src/a.lua", "return 1\n")
    body, sent, response = nil, 0, { text = "ok" }
    package.loaded["lib.nvim.net.curl"] = {
      fetch_json = function(_, opts, cb)
        sent = sent + 1
        body = vim.json.decode(opts.body)
        cb(true, response, { code = 0 })
      end,
      fetch_stream = function(_, opts, handlers)
        sent = sent + 1
        body = vim.json.decode(opts.body)
        handlers.on_chunk('data: {"profile":["AGENTS.md"]}')
        handlers.on_chunk('data: {"delta":"ok"}')
        handlers.on_done({ code = 0, signal = 0, stdout = "", stderr = "" })
      end,
    }
    original_buf = vim.api.nvim_get_current_buf()
    created = { vim.fn.bufadd(dir .. "/src/a.lua") }
    vim.api.nvim_set_current_buf(created[1])
  end)

  after_each(function()
    vim.api.nvim_set_current_buf(original_buf)
    for _, buf in ipairs(created) do
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    vim.cmd.cd(vim.fn.fnameescape(original_cwd))
    vim.env.AI_DESKTOP_HOST = original_host
    package.loaded["lib.nvim.net.curl"] = nil
    reset()
    vim.fn.delete(dir, "rf")
  end)

  it("is off by default", function()
    write(dir .. "/AGENTS.md", "Be terse.\n")
    setup()
    assert.is_true(ask({}))
    assert.is_nil(body.project)
  end)

  for _, name in ipairs({ "AGENTS.md", "CLAUDE.md", "USER.md" }) do
    it("names the root of the buffer's project when it has " .. name, function()
      write(dir .. "/" .. name, "Be terse.\n")
      setup({ ai_desktop = { project = true } })
      assert.is_true(ask({}))
      assert.are.equal(dir, body.project)
    end)
  end

  it("takes the working directory's project from a buffer that is no file", function()
    write(dir .. "/AGENTS.md", "Be terse.\n")
    setup({ ai_desktop = { project = true } })
    vim.cmd.cd(vim.fn.fnameescape(dir .. "/src"))
    created[2] = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(created[2])
    ask({})
    assert.are.equal(dir, body.project)
  end)

  it("names no project without a profile: ai-desktop would refuse the request", function()
    setup({ ai_desktop = { project = true } })
    assert.is_true(ask({}))
    assert.is_nil(body.project)
    write(dir .. "/AGENTS.md", "\239\187\191 \r\n\t\n")
    assert.is_true(ask({}))
    assert.is_nil(body.project)
  end)

  it("leaves a request with its own system prompt and one with project = false alone", function()
    write(dir .. "/AGENTS.md", "Be terse.\n")
    setup({ ai_desktop = { project = true } })
    ask({ system = "Only code." })
    assert.is_nil(body.project)
    ask({ project = false })
    assert.is_nil(body.project)
    assert.are.equal(2, sent)
  end)

  it("leaves a bulk request alone", function()
    write(dir .. "/AGENTS.md", "Be terse.\n")
    setup({ ai_desktop = { project = true }, policy = { allowed = { "ai_desktop" } } })
    ask({ bulk = { label = "project-spec", max_chars = 100 } })
    vim.wait(1000, function()
      return sent > 0
    end)
    assert.are.equal(1, sent)
    assert.is_nil(body.project)
  end)

  it("keeps the system prompt of the active agent and names the project", function()
    write(dir .. "/AGENTS.md", "Be terse.\n")
    setup({
      ai_desktop = { project = true },
      agents = { a = { system = "You review." } },
      agent = "a",
    })
    ask({})
    assert.are.equal("You review.", body.system)
    assert.are.equal(dir, body.project)
  end)

  it("sends the folder a request names itself, also with the option off", function()
    setup()
    ask({ project = dir, system = "Only code." })
    assert.are.equal(dir, body.project)
  end)

  it("names it in a stream too, and passes over the profile event", function()
    write(dir .. "/AGENTS.md", "Be terse.\n")
    setup({ ai_desktop = { project = true } })
    local chunks, done, failed = {}, nil, nil
    require("ai").stream({ prompt = "hi", provider = "ai_desktop" }, {
      on_chunk = function(delta)
        chunks[#chunks + 1] = delta
      end,
      on_done = function(res)
        done = res
      end,
      on_error = function(err)
        failed = err
      end,
    })
    assert.are.equal(dir, body.project)
    assert.are.same({ "ok" }, chunks)
    assert.are.equal("ok", done.text)
    assert.is_nil(failed)
  end)

  it("never tells another machine the folder", function()
    write(dir .. "/AGENTS.md", "Be terse.\n")
    setup({ ai_desktop = { project = true } })
    assert.is_true(ask({ host = "http://192.0.2.10:8080" }))
    assert.is_nil(body.project)
    vim.env.AI_DESKTOP_HOST = "http://192.0.2.10:8080"
    assert.is_true(ask({}))
    assert.is_nil(body.project)

    sent = 0
    local ok, err = ask({ project = dir })
    assert.is_false(ok)
    assert.are.equal("invalid_request", err.kind)
    local stream_err
    require("ai").stream({ prompt = "hi", provider = "ai_desktop", project = dir }, {
      on_error = function(e)
        stream_err = e
      end,
    })
    assert.are.equal("invalid_request", stream_err.kind)
    assert.are.equal(0, sent)
  end)

  it("hands on what ai-desktop says when it refuses the profile", function()
    write(dir .. "/AGENTS.md", "Be terse.\n")
    setup({ ai_desktop = { project = true } })
    response = {
      error = {
        message = "the project is in a private area: its profile goes to local models only",
      },
    }
    local ok, err = ask({})
    assert.is_false(ok)
    assert.are.equal("api_error", err.kind)
    assert.is_truthy(err.message:find("private area", 1, true))
  end)

  it("knows the config key and drops a value that is no boolean", function()
    local config = require("ai.config")
    assert.is_true(config.setup({ ai_desktop = { project = true } }).ai_desktop.project)
    assert.are.same({}, config.issues())
    assert.is_false(config.setup({ ai_desktop = { project = "true" } }).ai_desktop.project)
    assert.is_truthy(table.concat(config.issues(), "\n"):find("ai_desktop.project", 1, true))
  end)
end)

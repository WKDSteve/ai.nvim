-- TESTS/ai/headless_spec.lua -- one request without an editor: the policy comes from the starting process only, a
-- request without a known data class is refused, nothing in a request widens the policy, the answer comes as JSON
-- lines, and it can be cancelled. In the editor with a stand-in provider; `scripts/headless.lua` once as a process.
---@diagnostic disable: need-check-nil

local root = vim.fn.getcwd()

local POLICY = vim.json.encode({
  classes = {
    public = { providers = { "stub", "other" } },
    internal = { providers = { "stub" }, models = { "small" } },
    routed = { providers = { "ai_desktop" } },
    named = { providers = { "ai_desktop" }, models = { "qwen3" } },
    local_only = { providers = { "ollama" } },
  },
})

local function fresh()
  for _, name in ipairs({ "ai", "ai.config", "ai.headless", "ai.policy", "ai.providers" }) do
    package.loaded[name] = nil
  end
end

---A provider that answers from a script and records what it was asked.
---@param behaviour? "ok"|"error"|"hang"
local function stub(behaviour)
  local seen = { requests = {}, killed = false }
  require("ai.providers").register({
    id = "stub",
    name = "stub",
    capabilities = {
      streaming = true,
      vision = false,
      documents = false,
      web = false,
      temperature = false,
    },
    available = function()
      return true
    end,
    ask = function() end,
    stream = function(req, handlers)
      seen.requests[#seen.requests + 1] = req
      if behaviour == "error" then
        handlers.on_error(require("lib.lua.error").new("api_error", "stub is down"))
      elseif behaviour ~= "hang" then
        handlers.on_chunk("Hel")
        handlers.on_chunk("lo")
        handlers.on_done({ text = "Hello", provider = "stub" })
      end
      return {
        kill = function()
          seen.killed = true
        end,
      }
    end,
  })
  return seen
end

local function run(request, policy)
  local events, codes = {}, {}
  local cancel = require("ai.headless").start({
    line = type(request) == "string" and request or vim.json.encode(request),
    policy = policy == nil and POLICY or policy or nil,
    emit = function(event)
      events[#events + 1] = event
    end,
    done = function(code)
      codes[#codes + 1] = code
    end,
  })
  return events, codes, cancel
end

local function request(over)
  return vim.tbl_extend(
    "force",
    { v = 1, id = "r1", data_class = "public", provider = "stub", prompt = "say hello" },
    over or {}
  )
end

---Undo what `setup()` leaves behind in this editor.
local function cleanup()
  fresh()
  vim.g.loaded_ai = nil
  pcall(vim.api.nvim_del_augroup_by_name, "ai_nvim")
end

---`request()` without one field.
local function without(key)
  local r = request()
  r[key] = nil
  return r
end

describe("headless", function()
  before_each(fresh)
  after_each(cleanup)

  it("answers in lines: where it goes, the pieces, the whole answer", function()
    local seen = stub()
    local events, codes = run(request())
    assert.same(
      { "target", "delta", "delta", "done" },
      vim.tbl_map(function(e)
        return e.type
      end, events)
    )
    assert.equals("stub", events[1].provider)
    assert.equals("Hello", events[4].text)
    assert.equals("r1", events[4].id)
    assert.equals(1, events[4].v)
    assert.same({ 0 }, codes)
    assert.equals("say hello", seen.requests[1].prompt)
  end)

  it("says where it would go and sends nothing for dry_run", function()
    local seen = stub()
    local events, codes = run(request({ dry_run = true }))
    assert.same({ "target", "done" }, { events[1].type, events[2].type })
    assert.equals(0, #seen.requests)
    assert.same({ 0 }, codes)
  end)

  it("refuses without a policy, without a data class and with an unknown one", function()
    local seen = stub()
    for _, case in ipairs({
      { request(), false, "policy" },
      { request(), "not json", "policy" },
      { request(), vim.json.encode({ classes = { public = { providers = {} } } }), "policy" },
      { without("data_class"), nil, "unclassified" },
      { { v = 1, provider = "stub", prompt = "x" }, nil, "unclassified" },
      { request({ data_class = "secret" }), nil, "unclassified" },
    }) do
      fresh()
      local events, codes = run(case[1], case[2])
      assert.equals("error", events[1].type, vim.inspect(case))
      assert.equals(case[3], events[1].kind, vim.inspect(case))
      assert.same({ 2 }, codes)
    end
    assert.equals(0, #seen.requests)
  end)

  it("takes no field that would move the text elsewhere or lift a rule", function()
    local seen = stub()
    for _, field in ipairs({
      { host = "https://example.invalid" },
      { api_key = "k" },
      { allow_unlisted = true },
      { confirm_rule = true },
      { context = { buffer = true } },
      { provider = "auto" },
      { v = 2 },
    }) do
      local events, codes = run(request(field))
      assert.equals("invalid_request", events[1].kind, vim.inspect(field))
      assert.same({ 2 }, codes)
    end
    assert.equals(0, #seen.requests)
  end)

  it("keeps a class to its providers and models", function()
    local seen
    for _, over in ipairs({
      { provider = "other", data_class = "internal" },
      { data_class = "internal", model = "large" },
      { data_class = "internal" }, -- no model named, and none that the class takes
      { data_class = "routed", provider = "ai_desktop", model = "qwen3" },
      { data_class = "named", provider = "ai_desktop" },
      { data_class = "local_only", provider = "ollama", model = "gpt-oss:120b-cloud" },
      { data_class = "local_only", provider = "ollama", model = "glm-4.6:cloud" },
    }) do
      fresh()
      seen = stub()
      local events, codes = run(request(over))
      assert.equals("error", events[1].type, vim.inspect(over))
      assert.equals("policy", events[1].kind, vim.inspect(over))
      assert.same({ 2 }, codes)
      assert.equals(0, #seen.requests)
    end
    fresh()
    seen = stub()
    local _, codes = run(request({ data_class = "internal", model = "small" }))
    assert.same({ 0 }, codes)
    assert.equals("small", seen.requests[1].model)
  end)

  it("reports a failing provider as an error line and exit 1", function()
    stub("error")
    local events, codes = run(request())
    assert.equals("error", events[#events].type)
    assert.equals("api_error", events[#events].kind)
    assert.same({ 1 }, codes)
  end)

  it("cancels: the request is stopped and one cancelled line ends it", function()
    local seen = stub("hang")
    local events, codes, cancel = run(request())
    cancel()
    cancel()
    assert.equals("cancelled", events[#events].type)
    assert.is_true(seen.killed)
    assert.same({ 130 }, codes)
  end)
end)

describe("scripts/headless.lua @spawn", function()
  local function spawn(input, policy)
    -- the lib.nvim this run loaded, wherever its checkout is
    local source = vim.fs.normalize(debug.getinfo(require("lib.lua.error").new, "S").source:sub(2))
    local lib = assert(source:match("^(.-)/lua/lib/"), source)
    return vim
      .system({
        vim.v.progpath,
        "-n",
        "-i",
        "NONE",
        "--headless",
        "-u",
        "NONE",
        "-l",
        root .. "/scripts/headless.lua",
      }, {
        stdin = input,
        env = {
          AI_HEADLESS_POLICY = policy,
          AI_LIB_NVIM_DIR = lib,
        },
        text = true,
      })
      :wait(60000)
  end

  local function lines(out)
    return vim.tbl_map(function(line)
      return vim.json.decode(line)
    end, vim.split(vim.trim(out), "\n", { plain = true }))
  end

  it("reads one request from stdin and writes only JSON lines to stdout", function()
    local res = spawn(
      vim.json.encode(
        request({ data_class = "named", provider = "ai_desktop", model = "qwen3", dry_run = true })
      ) .. "\n",
      POLICY
    )
    assert.equals(0, res.code, res.stdout .. res.stderr)
    local events = lines(res.stdout)
    assert.same({ "target", "done" }, { events[1].type, events[2].type })
    assert.equals("qwen3", events[1].model)
  end)

  it("exits 2 for a refused request, with or without a line end", function()
    local res = spawn(vim.json.encode(request({ data_class = "secret" })), POLICY)
    assert.equals(2, res.code, res.stdout .. res.stderr)
    assert.equals("unclassified", lines(res.stdout)[1].kind)
  end)
end)

describe("scripts/headless.lua, a running request @spawn", function()
  ---An ai-desktop stand-in: announces the stream, sends one piece and, with `finish`, the end.
  local function serve(finish)
    local server = assert(vim.uv.new_tcp())
    assert(server:bind("127.0.0.1", 0))
    local open = {}
    assert(server:listen(8, function()
      local sock = assert(vim.uv.new_tcp())
      server:accept(sock)
      open[#open + 1] = sock
      local data = ""
      sock:read_start(function(_, chunk)
        data = data .. (chunk or "")
        if chunk and data:find("say hello", 1, true) then
          data = ""
          sock:write(
            "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"
          )
          sock:write('data: {"delta":"Hello"}\n\n', function()
            if finish then
              sock:close()
            end
          end)
        end
      end)
    end))
    return "http://127.0.0.1:" .. server:getsockname().port,
      function()
        for _, sock in ipairs(open) do
          if not sock:is_closing() then
            sock:close()
          end
        end
        server:close()
      end
  end

  local function start(url, events)
    local source = vim.fs.normalize(debug.getinfo(require("lib.lua.error").new, "S").source:sub(2))
    local buffer = ""
    local exit = {}
    local proc = vim.system({
      vim.v.progpath,
      "-n",
      "-i",
      "NONE",
      "--headless",
      "-u",
      "NONE",
      "-l",
      root .. "/scripts/headless.lua",
    }, {
      stdin = true,
      text = true,
      env = {
        AI_HEADLESS_POLICY = POLICY,
        AI_LIB_NVIM_DIR = source:match("^(.-)/lua/lib/"),
        AI_DESKTOP_HOST = url,
      },
      stdout = function(_, chunk)
        buffer = buffer .. (chunk or "")
        for line in buffer:gmatch("([^\n]*)\n") do
          events[#events + 1] = vim.json.decode(line)
        end
        buffer = buffer:match("[^\n]*$")
      end,
    }, function(res)
      exit.code = res.code
    end)
    proc:write(
      vim.json.encode(request({ data_class = "named", provider = "ai_desktop", model = "qwen3" }))
        .. "\n"
    )
    return proc, exit
  end

  local function has(events, kind)
    return vim.iter(events):any(function(e)
      return e.type == kind
    end)
  end

  it("streams the answer of a server and exits 0", function()
    local url, close = serve(true)
    local events = {}
    local _, exit = start(url, events)
    vim.wait(60000, function()
      return exit.code ~= nil
    end, 20)
    close()
    assert.equals(0, exit.code, vim.inspect(events))
    assert.is_true(has(events, "delta"))
    assert.equals("Hello", events[#events].text)
  end)

  it("stops at a cancel line while the answer is still coming", function()
    local url, close = serve(false)
    local events = {}
    local proc, exit = start(url, events)
    assert.is_true(vim.wait(60000, function()
      return has(events, "delta")
    end, 20))
    proc:write('{"type":"cancel"}\n')
    vim.wait(20000, function()
      return exit.code ~= nil
    end, 20)
    close()
    assert.equals(130, exit.code, vim.inspect(events))
    assert.equals("cancelled", events[#events].type)
  end)
end)

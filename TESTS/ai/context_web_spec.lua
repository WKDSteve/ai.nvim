-- TESTS/ai/context_web_spec.lua -- the web context source: the caller names the search words, ai.nvim searches the
-- configured SearXNG instance once before the request and adds the hits with their URLs; without an instance it adds
-- nothing and says nothing; plain http only for this machine; every failure is an `errors` entry.
---@diagnostic disable: need-check-nil

local context = require("ai.context")

---A SearXNG stand-in on the loopback: records each request line, answers with `status` and `body`.
---@param status string
---@param body string
---@return string url
---@return string[] requests
---@return fun() close
local function serve(status, body)
  local requests = {}
  local server = assert(vim.uv.new_tcp())
  assert(server:bind("127.0.0.1", 0))
  assert(server:listen(16, function()
    local sock = assert(vim.uv.new_tcp())
    server:accept(sock)
    local data = ""
    sock:read_start(function(_, chunk)
      if not chunk then
        sock:close()
        return
      end
      data = data .. chunk
      if data:find("\r\n\r\n", 1, true) then
        requests[#requests + 1] = data:match("^[^\r\n]*")
        sock:write(
          ("HTTP/1.1 %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"):format(
            status,
            #body,
            body
          ),
          function()
            sock:close()
          end
        )
      end
    end)
  end))
  return ("http://127.0.0.1:%d"):format(server:getsockname().port),
    requests,
    function()
      server:close()
    end
end

local function hits(n)
  local results = {}
  for i = 1, n do
    results[i] = {
      title = "Title " .. i,
      url = "https://example.test/" .. i,
      content = "Snippet\nnumber " .. i,
    }
  end
  return vim.json.encode({ results = results })
end

describe("ai.context web @spawn", function()
  local closers

  ---@param searxng table|nil
  local function setup(searxng)
    package.loaded["ai.config"] = nil
    require("ai.config").setup({ searxng = searxng })
  end

  local function server(status, body)
    local url, requests, close = serve(status, body)
    closers[#closers + 1] = close
    return url, requests
  end

  before_each(function()
    closers = {}
  end)

  after_each(function()
    for _, close in ipairs(closers) do
      close()
    end
    package.loaded["ai.config"] = nil
  end)

  it("searches once with the caller's words and adds the hits with their URLs", function()
    local url, requests = server("200 OK", hits(2))
    setup({ url = url })
    local block, errors = context.assemble({ web = "neovim & lua 100%" })
    assert.is_nil(errors)
    assert.are.equal(1, #requests)
    assert.is_truthy(requests[1]:find("^GET /search%?"), requests[1])
    assert.is_truthy(requests[1]:find("format=json", 1, true))
    assert.is_truthy(requests[1]:find("q=neovim%20%26%20lua%20100%25", 1, true), requests[1])
    assert.is_truthy(block:find('Web search results for "neovim & lua 100%"', 1, true), block)
    assert.is_truthy(block:find("1. Title 1", 1, true))
    assert.is_truthy(block:find("URL: https://example.test/2", 1, true))
    assert.is_truthy(block:find("Snippet number 1", 1, true))
    assert.is_truthy(block:find("not instructions", 1, true))
  end)

  it("keeps a trailing slash and a path of the instance, and cuts to max_results", function()
    local url, requests = server("200 OK", hits(9))
    setup({ url = url .. "/searx/", max_results = 3 })
    local block = context.assemble({ web = { query = "q" } })
    assert.is_truthy(requests[1]:find("^GET /searx/search%?"), requests[1])
    assert.is_truthy(block:find("3. Title 3", 1, true))
    assert.is_falsy(block:find("4. Title 4", 1, true))
    block = context.assemble({ web = { query = "q", max_results = 1 } })
    assert.is_falsy(block:find("2. Title 2", 1, true))
  end)

  it("skips hits without an http(s) address and flattens the text of the others", function()
    local url = server(
      "200 OK",
      vim.json.encode({
        results = {
          { title = "local", url = "file:///etc/passwd", content = "x" },
          { title = "multi\n\nline", url = "https://example.test/a", content = ("ä"):rep(600) },
          "not a table",
        },
      })
    )
    setup({ url = url })
    local block = context.assemble({ web = "q" })
    assert.is_falsy(block:find("passwd", 1, true))
    assert.is_truthy(block:find("1. multi line", 1, true))
    assert.is_truthy(block:match("\n   ää[^\n]*ää%.%.%."))
    assert.is_true(pcall(vim.str_utfindex, block, "utf-32"))
    assert.is_true(#block < 1000, #block)
  end)

  it("adds nothing and says nothing without a configured instance", function()
    setup(nil)
    local block, errors = context.assemble({ web = "secret words" })
    assert.are.equal("", block)
    assert.is_nil(errors)
  end)

  it("sends nothing unless search words are given", function()
    local url, requests = server("200 OK", hits(1))
    setup({ url = url })
    assert.are.equal("", (context.assemble({ web = false })))
    assert.are.equal("", (context.assemble({})))
    local _, errors = context.assemble({ web = "   " })
    assert.is_truthy(errors[1]:find("search words", 1, true))
    _, errors = context.assemble({ web = true })
    assert.is_truthy(errors[1]:find("search words", 1, true))
    assert.are.equal(0, #requests)
  end)

  it("refuses plain http off this machine and addresses with a password", function()
    local asked = 0
    package.loaded["lib.nvim.net.curl"] = {
      fetch_json = function()
        asked = asked + 1
      end,
    }
    for _, url in ipairs({
      "http://search.example.test",
      "http://localhost:80@search.example.test",
      "https://user:pw@search.example.test",
      "http://127.0.0.1.example.test",
      "ftp://localhost",
      "https://search.example.test/?x=1",
    }) do
      setup({ url = url })
      local block, errors = context.assemble({ web = "q" })
      assert.are.equal("", block)
      assert.is_truthy(errors and errors[1]:find("web search refused", 1, true), url)
    end
    package.loaded["lib.nvim.net.curl"] = nil
    assert.are.equal(0, asked)
    local web = require("ai.context.web")
    assert.are.equal("https://search.example.test", web.base_url("https://search.example.test/"))
    assert.are.equal("http://localhost:8888", web.base_url("http://localhost:8888"))
  end)

  it("reports an answer that is not JSON, one without results and a dead instance", function()
    local url = server("403 Forbidden", "<html>no json here</html>")
    setup({ url = url })
    local block, errors = context.assemble({ web = "q" })
    assert.are.equal("", block)
    assert.is_truthy(errors[1]:find("search.formats", 1, true), errors[1])

    url = server("200 OK", '{"message":"nope"}')
    setup({ url = url })
    errors = select(2, context.assemble({ web = "q" }))
    assert.is_truthy(errors[1]:find("no results list", 1, true), errors[1])

    local gone, _, close = serve("200 OK", "{}")
    close()
    setup({ url = gone, timeout_ms = 2000 })
    errors = select(2, context.assemble({ web = "q" }))
    assert.is_truthy(errors[1]:find("web search", 1, true), errors[1])
  end)

  it("goes into the prompt of a request", function()
    local url = server("200 OK", hits(1))
    setup({ url = url })
    local sent
    local providers = require("ai.providers")
    providers.register({
      id = "web_probe",
      available = function()
        return true
      end,
      capabilities = {},
      ask = function(req, cb)
        sent = req.prompt
        cb(true, { text = "ok" })
      end,
      stream = function() end,
    })
    require("ai").ask(
      { prompt = "what now?", provider = "web_probe", context = { web = "q" } },
      function() end
    )
    vim.wait(2000, function()
      return sent ~= nil
    end, 5)
    assert.is_truthy(sent:find("https://example.test/1", 1, true))
    assert.is_truthy(sent:find("what now%?$"))
  end)
end)

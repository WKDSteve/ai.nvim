-- ai.control_secret -- ai.nvim proves itself to ai-desktop with `Authorization: Bearer <control.secret>`.
--
-- The secret in these tests is a dummy (64 hex digits made up here), written to a temp config folder
-- named by AI_DESKTOP_CONFIG_DIR; curl is stubbed, so only the headers it would have received are read.
---@diagnostic disable: need-check-nil
describe("ai.control_secret", function()
  local SECRET = string.rep("ab12", 16)
  local dir, saved_dir

  ---@param text? string nil = no file
  local function write_secret(text)
    if text then
      local f = assert(io.open(dir .. "/control.secret", "wb"))
      f:write(text)
      f:close()
    end
  end

  before_each(function()
    saved_dir = vim.env.AI_DESKTOP_CONFIG_DIR
    dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    vim.env.AI_DESKTOP_CONFIG_DIR = dir
    vim.env.AI_DESKTOP_HOST = nil
    for _, m in ipairs({
      "ai.providers.ai_desktop",
      "ai.providers.transport",
      "ai.control_secret",
      "ai.usage",
    }) do
      package.loaded[m] = nil
    end
  end)

  after_each(function()
    vim.env.AI_DESKTOP_CONFIG_DIR = saved_dir
    vim.fn.delete(dir, "rf")
    package.loaded["lib.nvim.net.curl"] = nil
    for _, m in ipairs({
      "ai.providers.ai_desktop",
      "ai.providers.transport",
      "ai.control_secret",
      "ai.usage",
    }) do
      package.loaded[m] = nil
    end
  end)

  ---Stubs curl and returns the table that receives `{ url, headers }` of every request.
  local function stub_curl()
    local seen = {}
    package.loaded["lib.nvim.net.curl"] = {
      fetch_json = function(url, opts, cb)
        seen[#seen + 1] = { url = url, headers = opts.headers }
        cb(true, { text = "ok" })
      end,
      fetch_stream = function(url, opts, handlers)
        seen[#seen + 1] = { url = url, headers = opts.headers }
        handlers.on_done({ code = 0, stdout = "", stderr = "" })
        return {}
      end,
    }
    return seen
  end

  describe("read", function()
    it("returns the 64 hex digits, trimmed and lower-cased", function()
      write_secret(SECRET:upper() .. "\n")
      assert.are.equal(SECRET, require("ai.control_secret").read())
    end)

    it(
      "returns nil for a missing file, a short secret, a non-hex one and an oversized file",
      function()
        local cs = require("ai.control_secret")
        assert.is_nil(cs.read())
        write_secret("abcd\n")
        assert.is_nil(cs.read())
        write_secret(string.rep("zz", 32))
        assert.is_nil(cs.read())
        write_secret(string.rep("a", 4096))
        assert.is_nil(cs.read())
      end
    )
  end)

  describe("requests to ai-desktop", function()
    it("/ask carries Authorization: Bearer <secret>", function()
      write_secret(SECRET .. "\n")
      local seen = stub_curl()
      require("ai.providers.ai_desktop").ask({ prompt = "hi" }, function() end)
      assert.are.equal("Bearer " .. SECRET, seen[1].headers["Authorization"])
      assert.are.equal("application/json", seen[1].headers["Content-Type"])
    end)

    it("/ask/stream carries it too", function()
      write_secret(SECRET .. "\n")
      local seen = stub_curl()
      require("ai.providers.ai_desktop").stream(
        { prompt = "hi" },
        { on_chunk = function() end, on_done = function() end, on_error = function() end }
      )
      assert.are.equal("Bearer " .. SECRET, seen[1].headers["Authorization"])
    end)

    it("/usage/events carries it", function()
      write_secret(SECRET .. "\n")
      local seen = stub_curl()
      local usage = require("ai.usage")
      local url = usage.host() .. "/usage/events"
      usage._default_sender(url, "{}", function() end)
      assert.are.equal("Bearer " .. SECRET, seen[1].headers["Authorization"])
    end)

    it("without a secret the request goes out as before, with no Authorization header", function()
      local seen = stub_curl()
      require("ai.providers.ai_desktop").ask({ prompt = "hi" }, function() end)
      assert.is_nil(seen[1].headers["Authorization"])
      assert.are.equal("application/json", seen[1].headers["Content-Type"])
    end)

    it("never sends the secret to a host that is not this machine", function()
      write_secret(SECRET .. "\n")
      local seen = stub_curl()
      require("ai.providers.ai_desktop").ask(
        { prompt = "hi", host = "http://example.test:8080" },
        function() end
      )
      assert.is_nil(seen[1].headers["Authorization"])
      require("ai.providers.ai_desktop").ask(
        { prompt = "hi", host = "http://127.0.0.1.evil.test" },
        function() end
      )
      assert.is_nil(seen[2].headers["Authorization"])
      require("ai.providers.ai_desktop").ask(
        { prompt = "hi", host = "http://localhost:9999" },
        function() end
      )
      assert.is_not_nil(seen[3].headers["Authorization"])
    end)

    it("does not take what stands before an @ for the host", function()
      local secret = require("ai.control_secret")
      -- curl sends each of these to evil.test
      for _, url in ipairs({
        "http://localhost:80@evil.test",
        "http://127.0.0.1:8080@evil.test/ask",
        "http://[::1]:1@evil.test",
      }) do
        assert.is_false(secret.is_loopback(url), url)
      end
      assert.is_true(secret.is_loopback("http://localhost:8080/a@b"))
    end)
  end)
end)

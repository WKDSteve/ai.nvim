-- A curl that a signal ended (the OOM killer, a `kill`) is reported by libuv with exit code 0 and only `signal`
-- set. Every HTTP provider has to say that the answer was cut off, never hand the half of it on as a whole one.
-- `lib.nvim.net.curl` is stubbed as in providers_claude_spec.lua; see there for the order of the reloads.
describe("a stream whose curl was killed", function()
  local KEYS = { "ANTHROPIC_API_KEY", "GEMINI_API_KEY", "OPENAI_API_KEY" }
  local saved = {}

  local CHUNKS = {
    ai_desktop = 'data: {"delta":"half"}',
    claude = 'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"half"}}',
    gemini = 'data: {"candidates":[{"content":{"parts":[{"text":"half"}]}}]}',
    ollama = '{"message":{"content":"half"},"done":false}',
    openai = 'data: {"choices":[{"delta":{"content":"half"}}]}',
  }

  before_each(function()
    for _, name in ipairs(KEYS) do
      saved[name] = vim.env[name]
      vim.env[name] = "test-key"
    end
  end)

  after_each(function()
    for _, name in ipairs(KEYS) do
      vim.env[name] = saved[name]
    end
    package.loaded["lib.nvim.net.curl"] = nil
    package.loaded["ai.providers.transport"] = nil
    for id in pairs(CHUNKS) do
      package.loaded["ai.providers." .. id] = nil
    end
  end)

  ---@param id string
  ---@param exit { code: integer, signal: integer }
  local function stream(id, exit)
    package.loaded["lib.nvim.net.curl"] = {
      fetch_stream = function(_, _, handlers)
        handlers.on_chunk(CHUNKS[id])
        handlers.on_done({ code = exit.code, signal = exit.signal, stdout = "", stderr = "" })
      end,
    }
    package.loaded["ai.providers.transport"] = nil
    package.loaded["ai.providers." .. id] = nil
    local seen = { text = "", done = {}, errors = {} }
    require("ai.providers." .. id).stream({ prompt = "hi" }, {
      on_chunk = function(delta)
        seen.text = seen.text .. delta
      end,
      on_done = function(res)
        seen.done[#seen.done + 1] = res
      end,
      on_error = function(err)
        seen.errors[#seen.errors + 1] = err
      end,
    })
    return seen
  end

  for _, id in ipairs({ "ai_desktop", "claude", "gemini", "ollama", "openai" }) do
    it(id .. ": is an error that names the signal, once, and no finished answer", function()
      local seen = stream(id, { code = 0, signal = 9 })
      assert.are.equal("half", seen.text)
      assert.are.equal(0, #seen.done)
      assert.are.equal(1, #seen.errors)
      assert.are.equal("network_error", seen.errors[1].kind)
      assert.is_truthy(seen.errors[1].message:find("signal 9", 1, true))
    end)

    it(id .. ": the same stream that ends by itself is an answer", function()
      local seen = stream(id, { code = 0, signal = 0 })
      assert.are.equal(0, #seen.errors)
      assert.are.equal(1, #seen.done)
      assert.are.equal("half", seen.done[1].text)
    end)
  end
end)

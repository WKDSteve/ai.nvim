-- TESTS/sheets/ai-desktop-fallback-chain.sheet.lua -- ai.nvim streaming from an ai-desktop whose first model fails
-- (a fallback chain announces each attempt by an event without `delta`), against a stand-in server in the child
-- editor (TESTS/sheets/fixtures/ai_desktop_chain.lua). The real switch from a local model to a cloud one, with its
-- cooldown in `/health`, needs real keys and stays a check by hand.
return {
  id = "ai.ai-desktop-fallback-chain",
  title = "ai_desktop stream over a fallback chain whose first model fails, and one where all fail",
  task = "ai-desktop/fallback-kette-live-test-mit-ai-nvim-sse-event-ohne-delta",
  requires = { { lua = "vim.fn.executable('curl') == 1", reason = "curl is not installed" } },
  steps = {
    {
      lua = [[
        dofile("TESTS/sheets/fixtures/ai_desktop_chain.lua").start()
        require("ai").setup({ provider = "ai_desktop", keymaps = { enable = false }, completion = { enable = false } })
        _G.__stream = function()
          _G.__got = { chunks = {}, errors = {} }
          require("ai").stream({ prompt = "say hello" }, {
            on_chunk = function(d)
              table.insert(_G.__got.chunks, d or "called without text")
            end,
            on_done = function(res)
              _G.__got.done = res.text
            end,
            on_error = function(err)
              table.insert(_G.__got.errors, err.message)
              _G.__got.done = false
            end,
          })
        end
      ]],
      note = "a stand-in ai-desktop on a free loopback port and ai.nvim with ai_desktop as the provider",
    },
    { lua = "_G.__stream()" },
    { wait = "_G.__got.done ~= nil", timeout = 20000, note = "the stream ended" },
    {
      expect = [[_G.__got.done == "Hello from the chain" and #_G.__got.errors == 0
        or error(vim.inspect(_G.__got), 0)]],
      note = "the text arrived, no error although the first model failed",
    },
    {
      expect = [[#_G.__got.chunks == 2 or error(vim.inspect(_G.__got.chunks), 0)]],
      note = "the events without delta were passed over, not handed on as text",
    },
    {
      expect = [[_G.__chain.requests[1]:find("POST /ask/stream", 1, true) == 1]],
      note = "it was the streaming endpoint",
    },
    { lua = "_G.__chain.fail = true; _G.__stream()", note = "now every model of the chain fails" },
    { wait = "_G.__got.done ~= nil", timeout = 20000, note = "the stream ended" },
    {
      expect = [[_G.__got.done == false and #_G.__got.errors == 1
        and _G.__got.errors[1]:find("Ollama", 1, true) ~= nil
        or error(vim.inspect(_G.__got), 0)]],
      note = "one readable error that names Ollama, never an empty success",
    },
  },
}

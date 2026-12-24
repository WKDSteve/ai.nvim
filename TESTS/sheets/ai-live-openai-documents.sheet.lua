-- TESTS/sheets/ai-live-openai-documents.sheet.lua -- a live sheet (testing.nvim, docs/SHEETS.md "Live sheets"): does
-- the real Chat Completions API read a PDF in the `file` part the provider `openai` builds? The provider declares
-- `documents = false` until this has been seen (its header says so), so the sheet lifts that in its own child editor
-- only: what is sent is the provider's real request, nothing of the plugin changes.
--
-- Green: the capability may become true (with docs/attachments.md, doc/ai.txt and the capability table). Red: the
-- step "the PDF was read" shows the words of the API, which belong into the task.
--
-- Runs only with:  testing sheets run --live --sheet ai.live-openai-documents --root <ai.nvim>
-- (into its task instead: --task <the task below> --tasks <vault>; --sheet takes no --tasks)
-- (OPENAI_API_KEY set; never on CI, a skip without --live or without the key)
return {
  id = "ai.live-openai-documents",
  title = "Live: openai reads a PDF sent as a file part of Chat Completions",
  task = "ai.nvim/openai-documents-live-check",
  live = {
    env = { "OPENAI_API_KEY" },
    hosts = { "api.openai.com" },
    cost = "one short request on the default model with a one-page PDF, at most 64 output tokens: about a cent",
  },
  steps = {
    {
      lua = [[
        vim.g.live = vim.empty_dict()
        require("ai").setup({ provider = "openai", keymaps = { enable = false }, completion = { enable = false } })
      ]],
      note = "ai.nvim with openai as the provider, no keys bound",
    },
    {
      lua = [[
        require("ai.providers").get("openai").capabilities.documents = true
        local pdf = assert(require("ai.attachments").from_file("TESTS/sheets/fixtures/live/codeword.pdf"))
        require("ai").ask({
          prompt = "What is the code word in this document? Answer with the code word only.",
          attachments = { pdf },
          max_tokens = 64,
        }, function(ok, res)
          vim.g.live = {
            ok = ok,
            text = ok and res.text or tostring(type(res) == "table" and res.message or res),
            model = require("ai.providers").get("openai").default_model,
            input_tokens = ok and res.usage and res.usage.prompt_tokens or nil,
          }
        end)
      ]],
      note = "one question about a one-page PDF, the capability lifted in this child editor only",
    },
    { wait = "vim.g.live.text ~= nil", timeout = 90000, note = "the API answered" },
    {
      expect = [[vim.g.live.ok and vim.g.live.text:upper():find("ZEBRA", 1, true)
        and vim.g.live.text:find("4711", 1, true)
        or error("pdf: " .. vim.inspect(vim.g.live, { newline = " ", indent = "" }), 0)]],
      note = "the PDF was read: it names ZEBRA-4711",
    },
    {
      measure = "vim.g.live.input_tokens or -1",
      name = "openai one-page PDF input tokens",
      unit = "tokens",
      min = 1,
      note = "what a one-page PDF costs as input",
    },
  },
}

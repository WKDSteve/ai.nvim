-- TESTS/sheets/ai-live-plan-by-hand.sheet.lua -- a manual sheet (testing.nvim, docs/SHEETS.md "ask"): what is left of
-- the live-testing plan of ai.nvim once its live sheets are green. Each question needs an account a person is signed
-- in to, a password manager that asks, or a judgement. What a live sheet asks by hand already (the block reason of
-- Gemini, the Ollama error behind ai-desktop) stays there.
--   testing sheets step ai.live-plan-by-hand
return {
  id = "ai.live-plan-by-hand",
  title = "By hand: the signed-in CLIs, a password manager and the quality of the completion",
  task = "ai.nvim/abnahme-ai-live-plan-echte-keys-ollama-ai-desktop",
  engine = "manual",
  steps = {
    {
      ask = "Claude Code CLI, signed in: :Ai provider claude-cli, then :Ai ask Say hello shows the answer of the model in"
        .. " the viewer, no JSON (one short request; the sheet ai.claude-cli runs a stand-in)?",
    },
    {
      ask = "GitHub Copilot CLI, signed in: :Ai provider copilot, then :Ai ask Say hello shows the final answer only, no"
        .. " commentary (one short request; the sheet ai.copilot-cli runs a stand-in)?",
    },
    {
      ask = "A key profile with a real password manager (keys.<provider>.profiles.<name>.command): :Ai key <name>, then"
        .. " :Ai ask: the editor stays usable while the manager asks for its password, and the key is nowhere on the"
        .. " screen?",
    },
    {
      ask = "Completion against two real providers (such as ollama and claude) in a file of daily work: are quality and"
        .. " latency good enough to keep it on? Note both.",
    },
    {
      ask = "Section 10 of the live-testing plan (known quirks): does one of them get in the way in daily use? Note"
        .. " which.",
    },
  },
}

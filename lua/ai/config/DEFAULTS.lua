---@module 'ai.config.DEFAULTS'
--- Immutable default configuration for ai.nvim.
---
--- Single source of truth. `config/init.lua` deep-merges user options over a
--- copy of this table; it is never mutated at runtime.

---@type Ai.Config
local DEFAULTS = {
  provider = "auto",

  -- "auto" resolution order. "ai_desktop" is last: it needs a local server the
  -- user must run themselves (see lua/ai/providers/ai_desktop.lua), so it should
  -- not shadow a cloud/CLI provider that is already configured and working.
  provider_order = { "claude", "ollama", "openai", "gemini", "ai_desktop" },

  -- Which providers this machine may use at all (see lua/ai/policy.lua). An
  -- empty `allowed` list means no restriction -- the default, and the
  -- behaviour before this option existed. Non-empty: `provider = "auto"`
  -- walks only these, and a request or `:Ai provider` naming anything else
  -- is refused (or has to be confirmed, see docs/configuration.md). `allowed`
  -- is the only key: another one (a typo such as `alowed`) refuses every
  -- provider, like a malformed `allowed` does -- and so does a top-level key
  -- that is `policy` itself misspelt (`polcy`, `policies`, within two edits).
  policy = {
    allowed = {},
  },

  -- Named API-key profiles per provider and which one is active (see
  -- lua/ai/keys.lua). Empty means every provider reads its own environment
  -- variable, as before. Shape:
  --   keys = { claude = { active = "privat", profiles = {
  --     privat = { env = "ANTHROPIC_API_KEY_PRIVAT" },
  --     firma = { file = "~/.config/ai/firma.key" },
  --     extern = { command = { "pass", "show", "anthropic" } } } } }
  keys = {},

  -- Per-provider default model, e.g. { claude = "claude-opus-5-5" }. Empty
  -- means each provider module's own built-in default.
  model = {},

  -- Named presets of provider, model and system prompt that `:Ai agent <name>`
  -- switches between. Empty means no preset: every request resolves its
  -- provider, model and system prompt as before. Shape:
  --   agents = {
  --     review = { provider = "claude", model = "claude-opus-5-5", system = "You review code." },
  --     local_ = { provider = "ollama", model = "llama3" },
  --   }
  -- Every field is optional; a field a request sets itself always wins.
  -- `repo_prompt = true` adds the repository's own prompt file (`repo_prompt`
  -- below) after the agent's `system`, once its content is trusted
  -- (`:Ai trust`); no agent does by default.
  agents = {},

  -- Folders with more presets as Markdown files (Claude Code skill shape):
  -- `<dir>/<name>.md` or `<dir>/<name>/SKILL.md`, frontmatter `name`,
  -- `description`, `provider`, `model`, the body is the system prompt; other
  -- keys are ignored. A preset in `agents` wins over a file of the same name,
  -- an earlier folder over a later one; clashes and invalid files are warned
  -- about and listed by `:checkhealth ai`. `~` is expanded. Empty = none.
  agent_dirs = {},

  -- The agent that is active at startup, a name from `agents`; `false` is none.
  -- `:Ai agent <name>` changes it for the running session only (nothing is
  -- persisted, like `:Ai provider`).
  agent = false,

  -- The repository's own system-prompt file, read only for an agent with
  -- `repo_prompt = true` and only once its content is trusted (`:Ai trust`,
  -- see lua/ai/repo_prompt.lua). `file` is relative to the project root (the
  -- directory with `.git` above the current buffer's file) and may not leave
  -- it; a larger file than `max_bytes` is refused, not cut.
  repo_prompt = {
    file = ".ai.md",
    max_bytes = 16384,
  },

  timeout_ms = 60000,

  -- Guard rails for unattended bulk requests (`req.bulk`, see lua/ai/bulk.lua).
  -- `max_session_chars` caps the characters of ALL bulk requests of one
  -- Neovim session; `false` = no cap. `false`, not `nil`, so the key exists
  -- and is not reported as an unknown one.
  bulk = {
    max_session_chars = false,
  },

  -- Usage reporting (see lua/ai/usage.lua): after every request, one event with
  -- metadata only (provider, model, tokens, duration, outcome -- never any
  -- text) goes to a local ai-desktop server, which keeps the usage log and
  -- shows it on its dashboard. Opt-in: on, it is one extra network request per
  -- AI request, to a server the user runs themselves, so the default is off.
  -- `host` is the ai-desktop base URL; `false` (not `nil`, which would drop
  -- the key, see `completion.provider`) = the one the ai_desktop provider
  -- uses: AI_DESKTOP_HOST, else LOOMAI_HOST, else http://127.0.0.1:8080.
  usage = {
    report = false,
    host = false,
  },

  -- Ollama only (see lua/ai/providers/ollama.lua). `num_ctx` is the context
  -- window every request asks for: without it Ollama picks its own default
  -- (as low as 4096 tokens, depending on the GPU) and silently drops the
  -- beginning of a longer prompt -- buffer context, a PDF, a long note. One
  -- fixed value on purpose: a request with a different `num_ctx` makes Ollama
  -- reload the model. `false` sends none (Ollama's own default applies).
  ollama = {
    num_ctx = 32768,
  },

  -- ai-desktop only (see lua/ai/project.lua). `project = true` names the
  -- project of the current buffer in a request, and ai-desktop puts its
  -- AGENTS.md (else CLAUDE.md) and USER.md ahead of the system text. Off by
  -- default: those files instruct the model, may come from any clone, and go
  -- to a cloud model too when ai-desktop routes there.
  ai_desktop = {
    project = false,
  },

  ui = {
    progress_style = "auto",
    panel_theme = "rounded",
    badge_timeout_ms = 6000,
  },

  keymaps = {
    enable = true,
    prefix = "<leader>a",
  },

  which_key = {
    enable = true,
  },

  usercmds = {
    enable = true,
  },

  -- Default context assembly for the quick-action keymaps (:Ai ask/stream
  -- build no context of their own -- only what the caller passes).
  context = {
    buffer = false,
    selection = true,
    diagnostics = false,
    cwd = false,
    -- Requires data.nvim (optional soft dep); silent no-op without it or
    -- outside a json/yaml/xml block. Off by default like buffer/diagnostics/
    -- cwd -- only selection is on out of the box.
    structured_data = false,
    -- Requires gitsuite.nvim (optional soft dep); silent no-op without it or
    -- outside an unresolved merge conflict. Off by default like the above.
    conflict = false,
    -- One read-only MCP tool call made by the caller before the request (never by the model): a table
    -- `{ server = "<lib.nvim.mcp client id>", tool = "...", args = { ... } }`, see docs/scope.md. Off by default.
    mcp = false,
    -- `"<server>/<tool>"` entries a `context.mcp` call may name. Empty = no restriction (it narrows, it never
    -- widens); a malformed value refuses every call.
    mcp_allowed = {},
    -- Search words for one web search before the request (a string, or `{ query, max_results }`), see
    -- `searxng` below. Set it per request: the words leave this machine. Off by default.
    web = false,
  },

  -- A SearXNG instance for `context.web` (see docs/scope.md). `url = false` (the default) = no web search,
  -- and `context.web` adds nothing. The address must be `https`, or `http` for this machine. SearXNG hands
  -- the search words to outside search engines; its settings must allow `format=json`.
  searxng = {
    url = false,
    max_results = 5,
    timeout_ms = 10000,
  },

  -- Inline completion (ghost text). "manual" (default): only the trigger
  -- keymap fires a suggestion. "auto" is an explicit opt-in -- it means an
  -- API call (possibly a paid cloud one) on every typing pause, not just on
  -- deliberate action, so it is never the default.
  completion = {
    enable = true,
    trigger = "manual",
    idle_ms = 500,
    max_context_lines = 60,
    max_tokens = 512,
    effort = "low",
    -- `nil` here would store no key at all (Lua collapses `key = nil` in a
    -- table constructor), which would make `warn_unknown_keys` below treat
    -- both of these documented options as unknown-key typos. `false` is a
    -- real, present key that every reader already treats as "unset" via
    -- `or` (see `completion/init.lua`, `health.lua`), the same way `nil`
    -- would have been.
    provider = false,
    model = false,
    keymap = {
      trigger = "<C-\\><C-a>",
      accept = "<Tab>",
      dismiss = "<C-]>",
    },
  },

  log_level = vim.log.levels.WARN,
}

return DEFAULTS

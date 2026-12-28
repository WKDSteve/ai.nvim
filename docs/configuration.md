# Configuration

Every option and its default (`lua/ai/config/DEFAULTS.lua` is the source of
truth; this table mirrors it):

```lua
require("ai").setup({
  provider = "auto",                         -- "auto" | "claude" | "ollama" | "openai" | "gemini" | "ai_desktop" | "claude-cli" | "copilot" | a custom id
  provider_order = { "claude", "ollama", "openai", "gemini", "ai_desktop" }, -- "auto" resolution order; "ai_desktop" last, see docs/scope.md
  policy = {
    allowed = {},                             -- provider ids this machine may use; empty = no restriction, see "Provider policy"
  },
  keys = {},                                  -- named API-key profiles per provider; empty = each provider's own variable, see "Key profiles"
  model = {},                                 -- e.g. { claude = "claude-opus-5-5" } -- not validated here, see "Model ids" below
  agents = {},                                -- named presets { name = { provider, model, system } }, see "Agents" below
  agent_dirs = {},                            -- folders with preset files (<name>.md, <name>/SKILL.md), see "Agents from files" below
  agent = false,                              -- the agent active at startup, a name from agents; false = none
  repo_prompt = {
    file = ".ai.md",                          -- the repository's prompt file, relative to the project root, see "Repository prompt file" below
    max_bytes = 16384,                        -- a larger file is refused, not cut
  },
  timeout_ms = 60000,

  bulk = {
    max_session_chars = false,                -- cap on the characters of all bulk requests of a session; false = none, see bulk.md
  },

  usage = {
    report = false,                           -- report request metadata (never text) to a local ai-desktop server; opt-in, see `:help ai-usage`
    host = false,                             -- ai-desktop base URL; false = the one the ai_desktop provider uses (AI_DESKTOP_HOST, LOOMAI_HOST, http://127.0.0.1:8080)
  },

  ollama = {
    num_ctx = 32768,                          -- context window every Ollama request asks for; false = Ollama's own default, see "Ollama context window"
  },

  ai_desktop = {
    project = false,                          -- true = ai-desktop puts the project's AGENTS.md (else CLAUDE.md) and USER.md ahead of the system prompt, see "Project profile (ai-desktop)"
  },

  ui = {
    progress_style = "auto",                  -- "auto" | "notify" | "statusline" | "echo" | "fidget" | "float" | "kit"
    panel_theme = "rounded",                   -- ui.kit theme/preset for the streaming panel
    badge_timeout_ms = 6000,
  },

  keymaps = {
    enable = true,
    prefix = "<leader>a",
    -- Per-action overrides, keyed by action id (see BINDINGS.md), e.g.:
    --   keymaps = { quick = "<leader>xs" }     -- move just one
    --   keymaps = { explain = false }          -- disable just one
    -- `keymaps = false` (or `enable = false`) binds nothing: neither the
    -- <leader>a* keys nor the insert-mode completion keys below.
  },

  which_key = { enable = true },
  usercmds = { enable = true },

  -- Default context for the quick-action keymaps (<leader>as/<leader>ae).
  -- :Ai ask/stream build no context of their own -- only what a caller
  -- passes to require("ai").ask()/stream() directly.
  context = {
    buffer = false,
    selection = true,
    diagnostics = false,
    cwd = false,                 -- expensive (a full cwd sweep); off by default
    structured_data = false,     -- flattened json/yaml/xml block under the cursor, via data.nvim (optional soft dep); off by default
    conflict = false,            -- both sides of every unresolved merge conflict, labeled "ours"/"theirs", via gitsuite.nvim (optional soft dep); off by default
    mcp = false,                 -- one read-only MCP tool call the caller names, { server = "<lib.nvim.mcp client id>", tool = "...", args = {...} }; off by default (see scope.md)
    mcp_allowed = {},            -- "<server>/<tool>" entries a context.mcp call may name; empty = no restriction (narrows only); malformed = every call refused
    web = false,                 -- search words for one web search before the request, see "Web search as context"; off by default
  },

  -- A SearXNG instance for context.web; url = false = no web search (see "Web search as context")
  searxng = {
    url = false,                 -- https, or http for this machine
    max_results = 5,             -- hits put into the prompt, at most 20
    timeout_ms = 10000,
  },

  -- Inline completion (ghost text at the cursor). "manual" (default): only
  -- the trigger keymap fires a suggestion. "auto" additionally fires one
  -- after an idle pause while typing -- an explicit opt-in, since that
  -- means an API call (possibly a paid cloud one) on every typing pause,
  -- not just on deliberate action.
  completion = {
    enable = true,
    trigger = "manual",          -- "manual" | "auto"
    idle_ms = 500,                -- auto-mode idle debounce; unused in "manual"
    max_context_lines = 60,       -- buffer lines included before/after the cursor
    max_tokens = 512,             -- response cap (claude, ollama as num_predict); an answer cut off at the cap is discarded, never shown
    effort = "low",               -- "low"|"medium"|"high"|"xhigh"|"max"|false (none); claude (lowered to what the model takes); ollama: "low" switches thinking off
    provider = false,               -- overrides `provider` for completion requests only; `false` = unset
    model = false,
    keymap = {
      trigger = "<C-\\><C-a>",    -- insert mode; manual mode only
      accept = "<Tab>",            -- insert mode; does what the key did before when nothing is shown
      dismiss = "<C-]>",           -- insert mode
    },
  },

  log_level = vim.log.levels.WARN,
})
```

A feature group (`keymaps`, `which_key`, `usercmds`, `completion`) can also
be written as a boolean: `keymaps = false` is `{ enable = false }`, `true` means
the defaults. Any other value that is not a table (`keymaps = "off"`,
`keymaps = 1`) is ignored -- the group keeps its defaults, `setup()` warns right
away, and `:checkhealth ai` reports it under *configuration*.

`ui` has no on/off switch. An `ui.enable` or `ui = false` left in an older
configuration is accepted and ignored.

## Model ids

`model`/`completion.model` are never validated at request time -- whatever
string is configured goes straight onto the wire (see `lua/ai/init.lua`'s
`resolve()`), so a typo'd or discontinued model id still fails as a normal
API error rather than being caught early.

`:checkhealth ai` catches the common case instead: it checks every
configured model against `lua/ai/providers/models.lua`'s per-provider
registry (Claude, Gemini, OpenAI) and warns about one it doesn't recognize.
`ollama`/`ai_desktop` are deliberately exempt -- both run whatever local model
the user has pulled or loaded, so there is no fixed catalogue to check
against; any model id is accepted for them, as for `claude-cli` and `copilot`,
whose CLI takes the id itself. ai-desktop decides by the model
name where a request goes (cloud backend or Ollama); when it reports that Ollama
cannot be reached ("ollama: Could not establish connection ..."), the error
adds "is Ollama running?". An unreachable ai-desktop itself is a plain network
error. See
[health.md](health.md#configuration).

## Inline completion

A suggestion is a single `ask()` call framed as a fill-in-the-middle prompt
(prefix/suffix around the cursor) -- not a true FIM API, so quality varies
by provider/model. `completion.provider`/`completion.model` override the
regular `provider`/`model` resolution for completion requests only, e.g. to
always use a local Ollama model for completion regardless of what `:Ai ask`
uses:

```lua
completion = { provider = "ollama", model = "qwen2.5-coder:7b-q5_K_M" }
```

The `accept` keymap (`<Tab>` by default) is an `expr` mapping: it steps
aside while a completion-menu plugin's own popup is open (`pumvisible()`),
and falls through to what that key did before when no suggestion is
shown: Neovim's own insert `<Tab>` (the snippet jump) or another plugin's
global insert-mode mapping that was already there when `setup()` ran
(a recursive one, `imap` or `remap = true`, is mapped again as it would
have been; a buffer-local one of the buffer current at that moment is not
taken for every buffer). A
mapping another plugin sets *after* `setup()` replaces this one outright
(buffer-local ones, such as a completion plugin's, always win) -- change
`completion.keymap.accept` if that conflicts with an existing binding.

An accepted suggestion is written into the buffer through the API, in one
undo step with what you typed, and is therefore **not part of dot-repeat**:
type `foo`, accept `bar`, type `baz`, press `<Esc>`, and `.` repeats `foobaz`
(only what was typed). Typing the text instead would let autopairs and
abbreviations rewrite it and would mangle the indentation of multi-line
suggestions, so this is a known limit and not a bug.

Set `completion.keymap.<name> = false` to drop just that one key, or
`completion.enable = false` to disable the feature entirely.

**A note on `trigger = "auto"`:** this fires a request on every idle pause
while typing, not just on deliberate action. Against a paid cloud provider
(Claude/OpenAI/Gemini) that is a real, ongoing cost, not a one-time one --
consider setting `completion.provider = "ollama"` (or similar) alongside
`trigger = "auto"` if that matters to you. `:checkhealth ai` warns whenever
`trigger = "auto"` is set.

## Provider selection

`provider = "auto"` (the default) walks `provider_order` and uses the first
provider whose `available()` is true -- a cheap, synchronous check (an
executable on `PATH` and/or an env var set), never a network round trip.
Set `provider` to an explicit id to always use one provider; `:Ai provider
<name>` switches it at runtime, and `:Ai provider auto` returns to the walk.

## Agents

An agent is a named preset of provider, model and system prompt, so one
keystroke swaps "the careful reviewer on Claude" for "the quick local
model" without three separate settings:

```lua
-- two more keys of the setup() block above
agents = {
  review = { provider = "claude", model = "claude-opus-5-5", system = "You review code. Be strict." },
  quick = { provider = "ollama", model = "llama3" },
  terse = { system = "Answer in one sentence." }, -- keeps the configured provider and model
},
agent = "review", -- active at startup; false = none
```

Every field is optional. `:Ai agent <name>` (Tab-completes the names, plus
`none`) or `<leader>an` (the next agent, in name order) switches the agent
**for this Neovim session only**: nothing is written anywhere, the next
start begins with `config.agent` again, exactly like `:Ai provider` and
`:Ai key`. `:Ai info` shows the active agent.

What a request resolves, per field: the request's own value wins, then the
agent's, then the configuration's. So a request that names `provider`,
`model` or `system` itself keeps it -- the in-place edits (`rewrite`,
`append`, `prepend`) bring their own system prompt and so keep it. The
agent's `model` belongs to the agent's `provider`: a request that moves to
another provider does not inherit it. An agent without a `provider` uses the
configured one, and its `model` applies to whichever provider that resolves
to. The agent's provider goes through the provider policy like any other
request for it (see "Provider policy"): one outside `policy.allowed` is
refused, and `:Ai agent` warns when it switches to such an agent.

A misconfigured agent is a config error, not a silent default: an agent with
an unknown field (`modell`), a field of the wrong type or a name with
whitespace is dropped, and `agent = "x"` for an `x` that does not exist
leaves no agent active -- each is warned about at `setup()` and listed by
`:checkhealth ai`.

### Agents from files

`agent_dirs` lists folders whose Markdown files become presets, in the shape of
Claude Code skills, so a local model and Claude Code can share one recipe:

```lua
agent_dirs = { ".ai/agents", "~/.agents" }, -- earlier folder wins
```

A preset is `<dir>/<name>.md` or `<dir>/<name>/SKILL.md`. The frontmatter
reads `name` (default: file or folder name), `description`, `provider` and
`model`; the body is the system prompt. Other keys (`allowed-tools`, ...) are
Claude Code's and ignored: a preset stays single-turn and carries no tools
(`docs/scope.md`).

```markdown
---
name: review
description: Strict code review
provider: claude
---
You review code. Be strict.
```

A preset in `agents` wins over a file of the same name, an earlier folder over
a later one; each clash and each invalid file (no frontmatter, unusable name)
is skipped with a warning at `setup()` and listed by `:checkhealth ai`.

## Repository prompt file

A project can bring its own system prompt in a file of its repository, like
gp.nvim's `.gp.md`: `.ai.md` at the project root by default (the directory
with `.git` above the current buffer's file; `repo_prompt.file` names another
path, relative to that root and not leaving it -- also not through a link: a
`.ai.md`, or a directory on its way, that links out of the root is refused).
Only the system-prompt part:
no hooks, no commands registered from the file, no placeholders (the text goes
out as it stands, `{{filetype}}` included).

It is never read on its own. An agent asks for it:

```lua
-- one more agent for the setup() block above
agents = {
  project = { provider = "claude", system = "You review code.", repo_prompt = true },
},
```

and its content must be trusted first. A file in a repository that instructs a
model is prompt injection from every clone that carries one, so:

1. `:Ai trust` shows the file for review: path, size, whether this content is
   trusted, the text. Nothing is sent.
2. `:Ai trust allow` trusts exactly the content step 1 showed (a file changed in
   between is refused). The record is the SHA-256 of the content in
   `stdpath("state")/ai.nvim/repo_prompt_trust.json`, so it lasts across
   sessions -- and a changed file is untrusted again until it is reviewed. The
   store is written atomically; one that cannot be read trusts nothing and is
   kept as `repo_prompt_trust.json.corrupt` when the next record is written
   (`.corrupt.2`, `.corrupt.3`, ... when there already is one).
3. `:Ai trust forget` drops the record.

A request of that agent then carries the agent's `system`, an empty line and
the file. With the file missing, larger than `repo_prompt.max_bytes` (default
16 KiB; refused, not cut) or untrusted, the request is refused with a message
that names what to do -- it is not sent without the prompt the agent asks for.
A request with its own system prompt (the in-place edits, the completion) keeps
it and reads no file.

## Ollama context window

Ollama decides the context window per request (`options.num_ctx`). Left to itself it uses a default that
depends on the GPU -- 4096 tokens on a 12 GB card -- and a longer prompt does not fail: Ollama drops its
beginning and answers from the rest, which looks like a model that ignored the buffer or the PDF you sent.

- `ollama.num_ctx` (default `32768`) is sent with every Ollama request; a request's own `num_ctx` wins.
- Keep it fixed. A request with a different value makes Ollama reload the model (seconds to a minute for a
  large one).
- More context costs VRAM (the KV cache grows with it). If the model no longer fits on the GPU, Ollama moves
  part of it to the CPU and gets slower; lower the value then.
- Before sending, ai.nvim estimates the prompt's length (3.5 characters per token) and warns when it is
  larger than `num_ctx`. It still sends the request.
- `false` sends no `num_ctx`: Ollama's own default (or `OLLAMA_CONTEXT_LENGTH` on the server) applies, and
  nothing is checked.

## Web search as context

With a [SearXNG](https://docs.searxng.org/) instance of your own, one request can carry the hits of a web search:

```lua
-- in your setup() options:  searxng = { url = "http://127.0.0.1:8888" },
require("ai").ask({
  prompt = "What changed in the latest Neovim release?",
  context = { web = "neovim release notes" },   -- or { query = "...", max_results = 3 }
}, on_answer)
```

ai.nvim searches once before the request and puts title, address and snippet of each hit into the prompt, marked as
text from web pages rather than instructions. The model cannot search by itself (see [scope.md](scope.md)).

- **The search words leave your machine.** SearXNG hands them to outside search engines, so they are only ever the
  words you give -- never the prompt, a selection or a buffer.
- The instance must answer `format=json`: add `json` to `search.formats` in its `settings.yml`.
- `searxng.url` is the base URL. `https` is always fine; plain `http` only for this machine (`localhost`,
  `127.0.0.1`, `[::1]`). An address with a user name or password is refused.
- Without `searxng.url` the `web` section is empty and nothing is said. With one, a search that fails is reported like
  any other context section that could not be gathered, and the request goes out without it.

## Project profile (ai-desktop)

ai-desktop can put the profile of a project ahead of the system prompt: its `AGENTS.md` (else `CLAUDE.md`) and
`USER.md`. With `ai_desktop = { project = true }` ai.nvim names the project of the current buffer (the folder with
`.git` above its file, or above the working directory when the buffer is no file) in each request to the
`ai_desktop` provider.

- Off by default. These files instruct the model and may come from any repository you cloned; unlike the prompt file
  of `:Ai trust` nobody asks you about their content first. And they go to the model of the request, a cloud model
  included, unless ai-desktop lists the folder as private.
- A project without these files is not named, and the request goes out as before.
- A request with its own system prompt (the in-place edits, the completion) and a bulk request name no project.
- `req.project` names a folder for one request (an absolute path), and `req.project = false` leaves it out.
- It needs an ai-desktop on this machine that knows the field, and its `control.secret` (see
  [requirements.md](requirements.md)). When ai-desktop refuses the profile (no proof, more than 32 KiB, a link that
  leads out of the project, a private folder and a cloud model), the request fails with its message.

## OpenAI-compatible endpoints

The `openai` provider talks to any OpenAI-compatible Chat Completions server (LM Studio, vLLM, llama.cpp,
a gateway) when `AI_OPENAI_BASE_URL` is set, or per request with `host`:

```sh
export AI_OPENAI_BASE_URL=http://localhost:1234/v1   # "/v1" optional, "/chat/completions" is appended
```

- `https` is required; plain `http` only for `localhost`, `127.0.0.1` and `::1`. A URL with credentials
  (`user@host`), a query or a fragment is refused too, before a request goes out.
- A request's `host` points openai elsewhere only when openai was chosen explicitly (`provider = "openai"`);
  a `host` meant for ollama does not redirect it.
- `OPENAI_API_KEY` is never sent to such an endpoint: a key meant for api.openai.com must not reach another
  host. The endpoint gets `AI_OPENAI_COMPAT_API_KEY` (or the request's `api_key`) if set, otherwise no
  key, which is what a local server usually wants.
- Without a key, `provider = "auto"` does not pick the endpoint (nobody vouched for it being up); set
  `provider = "openai"` or use `:Ai provider openai`.

## Provider policy

Some machines may only use some providers -- an employer's allow-list, say.
`policy.allowed` says which, once, for everything that goes through ai.nvim:

```lua
-- the options passed to setup():
{
  provider = "claude",
  policy = { allowed = { "copilot", "claude" } },
}
```

Empty or absent (the default) means no restriction, and nothing changes. With a
list:

- `provider = "auto"` walks only the entries of `provider_order` that are listed.
  A provider that happens to have a key set is never picked when the machine does
  not list it -- and a session grant (see below) does not change that: it is for
  the one provider you named, not for `auto`.
- A request that names another provider (`provider = "gemini"`) fails before
  anything is sent, with `err.kind == "provider_resolution"` and
  `err.data.reason == "policy"`. This applies to every caller, including
  `pdfport.nvim` and the inline completion (`completion.provider`).
- `:Ai provider <name>` for an unlisted provider asks first (the dialog opens on
  "No"). A yes allows it for **this Neovim session only**, and it is not asked
  again for that provider in the same session; nothing is written, the next start
  is back inside the list. `:Ai info` marks such a provider, and `:checkhealth ai`
  reports it. `:Ai provider auto` is never asked about: `auto` is the walk above,
  already limited to the list, and it is not a provider that could be outside it.
- A caller that has asked the user itself (a plugin with its own test mode) can set
  `allow_unlisted = true` on that one request. It is an explicit step, never a
  default.

A malformed `policy.allowed` -- a string, a list with a non-string entry, a map such
as `{ claude = true }`, or a `policy` that is not a table -- is **not** treated as
empty: a typo must not switch the rule off. Every provider is refused until it is
fixed, `setup()` warns right away, and `:checkhealth ai` reports it.

The same goes for a key under `policy` that does not exist -- `policy = { alowed =
{ "claude" } }`, or a list written straight into `policy`. `allowed` is the only
key; any other one is a rule that was meant and is not in force, and ignoring it
would leave the default, no restriction, in place. So nothing is allowed until
the key is fixed, even when a valid `allowed` stands next to it. `setup()` warns
once, naming the key, and `:checkhealth ai` reports it as an error under
*provider policy* and as a warning under *configuration*.

The same goes for `policy` itself spelt wrong: a top-level key that is not an
option of ai.nvim but is within two edits of `policy` or of its plural
(`polcy`, `plicy`, `Policy`, `policies`) is a rule that was meant, and the real
`policy` stays at its default. Nothing is allowed until the key is fixed, even
when a valid `policy` stands next to it; `setup()` warns once, naming the key
(the misspelt key is not kept in the config), and `:checkhealth ai` reports it
as an error under *provider policy* and a warning under *configuration*. This is
only for that one option: any other unknown top-level key, near some other option
or near none, is a warning and changes nothing, so a typo in `ui` does not refuse
every provider.

The list is not checked against the registry: an id may be listed before its
provider exists (an id no provider has yet). A plugin on top of ai.nvim reads the policy
with `require("ai").policy()` and may restrict further, never widen it.

## Model rule

You can write one line about AI models, in English or German, into a file of
your machine: "prefer Opus, no Fable", "only Sonnet", "no local models". The
file is `~/.local/share/ai-family/model-rule.json`, or the one
`AI_MODEL_RULE_FILE` names. lib.nvim reads it and says which wording is
understood (its `lib.nvim.model_rule` and `lib.lua.model_rule` modules). There
is no option for it in `setup()`.

ai.nvim reads the file before every request. No file or an empty one changes
nothing. The rule only refuses: the allow-list and every other barrier are
checked first and stay as they are.

- **A model you named** (`req.model`, the active agent's model,
  `completion.model`) is refused when the rule excludes it. No other model is
  taken in its place.
- **A model nobody named** (`model` in the config, or the provider's own
  default) is replaced by another model of the same provider when the rule
  prefers or leaves other families. When none is left, the request is refused.
  A request never moves to another provider, and never from a local model to a
  cloud one.
- **claude-cli** would start the default of its own settings. While the rule
  says anything about a Claude model, ai.nvim names one (`--model opus`,
  `sonnet`, `haiku` or `fable`), also in place of a configured `best`,
  `default` or `opusplan`. One of these three named by a request goes through:
  which model it starts is not known here.
- **copilot, a custom provider, an OpenAI-compatible endpoint** have no list of
  models here, so ai.nvim picks none. For copilot the model in `COPILOT_MODEL`
  is checked, since the CLI would take it. A model it cannot know is refused only
  where the rule excludes unknown models ("only Sonnet", "no cloud").
- **ai_desktop** applies the rule itself. ai.nvim also checks a named model
  whose family it can tell; its refusal arrives as the same error.
- **A file that cannot be read** is not "no rule": every cloud request is
  refused until it is repaired. Local ones go through.

A refusal is an error of kind `model_rule` (`err.data = { model, family, why,
text }`), for example `ai: claude-fable-5-2 is off by the model rule "no
Fable"`. The `:Ai` commands and keymaps then ask once whether to send this one
request anyway (the default is No). Code calls get the error only; they can set
`confirm_rule = true` on a request after asking their user. Nothing is stored.

Limits:

- An Ollama model counts as local unless its name says it runs in Ollama's
  cloud (`gpt-oss:120b-cloud`, `glm-4.6:cloud`). A cloud model you gave another
  name is taken as local: ai.nvim makes no extra request to find out.
- Only requests that go through `require("ai")` are checked. A provider object
  called directly (`require("ai.providers").get(id).ask(...)`) is not.
- With a lib.nvim that lacks the two modules the rule is not looked at;
  `:checkhealth ai` says so.

## Bulk requests

`bulk.max_session_chars` caps the characters of all `req.bulk` requests of one
Neovim session (see [bulk.md](bulk.md)). `false`, the default, means no cap; `0`
refuses every bulk request. It is a cost guard and so it fails closed, like
`policy.allowed`: a value that is not `false` or a number of at least 0 (`"500000"`,
`-1`, `true`), or a misspelt key under `bulk` (`max_sesion_chars`), is reported
at once and under *configuration* in `:checkhealth ai`, and every bulk request is
refused until it is fixed -- it never becomes "no cap". A
bulk request has its own, stricter policy rule: a provider outside
`policy.allowed` needs a confirmation for document text, `allow_unlisted` and
`:Ai provider` do not count.

## Key profiles

A person can have more than one credential for the same provider -- a private
key now, a company account later. `keys` names them and says where each comes
from; `:Ai key <profile>` picks one for the session:

```lua
-- the options passed to setup():
{
  keys = {
    claude = {
      active = "privat",                      -- in force at startup (optional)
      profiles = {
        privat = { env = "ANTHROPIC_API_KEY_PRIVAT" },   -- a variable name
        firma = { file = "~/.config/ai/firma.key" },     -- first non-empty line
      },
    },
  },
}
```

- Without `keys` nothing changes: every provider reads its own variable
  (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `GEMINI_API_KEY`). A per-request
  `api_key` still wins over everything.
- A profile has exactly one source: `env` (the name of an environment variable)
  or `file` (a path; `~` is expanded, the file is re-read when it changes; UTF-8
  with or without a BOM, or UTF-16 with a BOM as Windows PowerShell 5.1 writes it).
  Or `command` (see "Key from a command" below). `:checkhealth ai` warns about a
  key file that does not exist, cannot be read or (on POSIX) can be read by group
  or others; on Windows only existence and readability count.
- **A chosen profile never falls back to the default variable.** If its source
  is empty, the request fails with `missing_api_key` naming the profile; it does
  not quietly send with the other account's key. `provider = "auto"` does not move
  on to another provider either. This holds for `active` too: one that names no
  defined profile (a typo, a profile that is not a table) gives no key, and
  `:checkhealth ai` says why. `active = false` means no profile.
- `:Ai key firma` switches every provider that defines a `firma` profile for
  this session (`:Ai key firma claude` only that one), `:Ai key reset` goes back
  to `active` / the default variable, `:Ai key` shows the setup. Nothing is
  written; the next start is back at `active`.
- A key is never printed: `:Ai info`, `:Ai key` and `:checkhealth ai` show the
  profile, the kind of source and "key present"/"KEY MISSING", nothing else. An
  `env` that is a vendor's key and not a variable name (a key pasted there by
  mistake) is not echoed either. That is anything that is not an identifier
  (every `sk-...` key has hyphens), and the keys that have none by their shape: a
  Gemini `AIza...` key (39 characters or more), a Groq `gsk_` key (40 or more letters and
  digits after the prefix), a Hugging Face `hf_` key (34 or more), and a bare
  token of 32 or more letters and digits, mixed-case, without an underscore. A
  long name with words in it, such as `Company_Anthropic_Key_Production_2`, is a
  name and is shown; the same shape written without underscores
  (`CompanyAnthropicKeyProductionAccount2`) is taken for a key, which is the price
  of the bare-token rule.
- `claude-cli`, `copilot` and the local providers have no key and are not affected.

Keys switch the *account*; whether customer data may go to that account at all
is a policy question (see "Provider policy" and your employer's rules).

### Key from a command

A profile can take its key from a command, for a password manager or a secret
store, instead of a variable or a file:

```lua
-- the options passed to setup():
{
  keys = {
    claude = {
      active = "firma",
      profiles = {
        firma = {
          command = { "pass", "show", "anthropic/firma" },  -- an argument list, never a string
          timeout_ms = 10000,                               -- optional, default 10000
          cache_ms = 3600000,                               -- optional, default: the whole session
        },
      },
    },
  },
}
```

- **No shell.** `command` is an argument vector that is started directly, so
  nothing in it is interpreted by `sh` or `cmd`. A string, an empty list or a
  list with a non-string is refused (`:checkhealth ai` says so, a request fails).
- **No batch files on Windows.** libuv cannot run a `.cmd`/`.bat` directly, and
  the way around it (`cmd.exe /c`) would re-parse the arguments, which may be a
  secret. Such a command (also a bare name that resolves to one on `PATH`, like
  `npm`) is refused with a clear reason, and `:checkhealth ai` warns about it.
  Use an `.exe`, or run a script through PowerShell:
  `{ "pwsh", "-NoProfile", "-File", "C:/tools/get-key.ps1" }` (Windows
  PowerShell: `"powershell"`).
- **Never blocks.** The command runs asynchronously with a timeout; a command
  that waits for input is killed after `timeout_ms` (a whole number of
  milliseconds from 1 to 3600000; a fraction is floored, a larger value is
  clamped, 0, a negative or a non-number means the default). `ai.ask` and `ai.stream` run
  it before the first request and go on when it has finished (`:Ai` shows nothing
  different; a stream returns a handle at once and `kill()` also cancels the wait).
- **Available without running.** A configured command counts as available, so
  `provider = "auto"` and `:Ai info` never start it; it runs when a request is
  made. `:checkhealth ai` only checks that the executable exists.
- **Cached in memory, never written.** The key lives in memory for `cache_ms`
  (at least one second; default the whole session). A failed run caches no key, but
  it is not started again for 4 seconds: requests in that time get the same error ("not run
  again") instead of another password prompt. `:Ai key <profile>` and `:Ai key reset` end the wait.
  Requests that arrive while it runs share one run. A per-request `api_key` skips
  the command.
- **First non-empty line of stdout is the key.** stderr is discarded. An error
  (`missing_api_key`) names the profile and a reason (`exited with code 3`,
  `timed out after 10000 ms`, `printed no key`, `executable not found`), never
  output and never an argument. `:Ai info`, `:Ai key` and `:checkhealth ai` show
  `command <executable name>` and "key present", "key not fetched yet" or
  "KEY MISSING: reason" -- not the arguments, since one may be a secret.

## Registering a custom provider

```lua
require("ai.providers").register({
  id = "myproxy",
  available = function() return true end,
  ask = function(req, cb) ... end,
  stream = function(req, handlers) return process_handle_or_nil end,
})
```

Add the id to `provider_order` to make it reachable through `"auto"`.

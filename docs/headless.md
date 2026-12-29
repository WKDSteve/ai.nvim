# Headless: one request without an editor

For a program that wants an AI answer and has no Neovim open: it starts this script, writes one JSON line and reads
JSON lines.

```sh
nvim -n -i NONE --headless -u NONE -l <ai.nvim>/scripts/headless.lua
```

lib.nvim is taken from `AI_LIB_NVIM_DIR`, else from the folder next to ai.nvim. No user config is loaded: keys and
hosts come from the same environment variables as in the editor (see [requirements.md](requirements.md)), and the
[model rule](configuration.md#model-rule) of the machine applies.

## The policy

`AI_HEADLESS_POLICY` (required) says which data may go where. **The program that starts the script sets it**; nothing
on stdin can change it. Your `setup()` policy is not read here, so this is the only allow-list.

```json
{
  "classes": {
    "public":   { "providers": ["claude", "openai"] },
    "internal": { "providers": ["ollama"] },
    "work":     { "providers": ["ai_desktop"], "models": ["qwen3"] }
  },
  "keys": { "claude": { "active": "work", "profiles": { "work": { "env": "WORK_ANTHROPIC_KEY" } } } }
}
```

- `providers` is required. With `models`, a request must name one of them.
- `ai_desktop` needs `models`: it can route a request to any model, a cloud one included.
- An Ollama cloud model (`…:cloud`, `…-cloud`) passes only when `models` lists it.
- `keys` is optional and has the shape of `setup({ keys = … })`.

What the policy cannot see: where a provider's environment points it (`AI_OLLAMA_HOST`, `AI_OPENAI_BASE_URL`,
`AI_DESKTOP_HOST`), and what a CLI provider (`claude_cli`, `copilot_cli`) does with its own settings. Whoever starts
the script sets those too.

## The request

One line on stdin:

| Field | |
| ----- | - |
| `v` | required, `1` |
| `data_class` | required, a name from the policy |
| `provider` | required, one provider id; there is no `auto` and no fallback |
| `prompt` | required unless `dry_run` |
| `system`, `model`, `max_tokens`, `timeout_ms` | optional; `timeout_ms` at most 600000 |
| `id` | optional, repeated in every answer line |
| `dry_run` | `true`: only say where it would go; nothing is sent |

Any other field refuses the request. There is no editor context and no attachment.

To cancel, write `{"type":"cancel"}` as a further line, or end the process.

## The answer

One JSON object per line on stdout, each with `v` and, if the request had one, `id`. Messages for people go to stderr.

| `type` | | |
| ------ | - | - |
| `target` | `provider`, `model` (absent: the provider's default) | first, before anything is sent |
| `delta` | `text` | a piece of the answer |
| `done` | `text`, `usage` | the whole answer (no fields for `dry_run`) |
| `error` | `kind`, `message` | nothing more follows |
| `cancelled` | | after a cancel line |

Exit code: `0` done, `1` the provider failed, `2` refused (request or policy), `130` cancelled.

`kind` is `invalid_request`, `policy`, `unclassified`, `setup`, `internal`, or one of the request error kinds of the
Lua API (`:help ai-api`).

To show someone what would be sent before it is sent, make one call with `dry_run`, then the real one.

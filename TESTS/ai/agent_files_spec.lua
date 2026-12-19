-- Agent presets from files (`config.agent_dirs`, lua/ai/agent_files.lua).
---@diagnostic disable: missing-fields, need-check-nil

describe("ai agent files", function()
  local root, original_notify, messages

  local function write(rel, text)
    local path = root .. "/" .. rel
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    local fd = assert(io.open(path, "wb"))
    fd:write(text)
    fd:close()
  end

  local function setup(opts)
    package.loaded["ai.config"] = nil
    package.loaded["ai.agent_files"] = nil
    return require("ai.config").setup(opts)
  end

  before_each(function()
    root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    messages = {}
    original_notify = vim.notify
    vim.notify = function(msg)
      messages[#messages + 1] = msg
    end
  end)

  after_each(function()
    vim.notify = original_notify
    vim.fn.delete(root, "rf")
  end)

  it("reads <name>.md and <name>/SKILL.md, taking prompt and model from the file", function()
    write(
      "a/review.md",
      "---\ndescription: strict\nprovider: claude\nmodel: m1\nallowed-tools: Read\n---\nYou review.\n"
    )
    write("a/terse/SKILL.md", '---\nname: "short"\n---\nOne sentence.')
    local cfg = setup({ agent_dirs = { root .. "/a" } })
    assert.same(
      { provider = "claude", model = "m1", description = "strict", system = "You review." },
      cfg.agents.review
    )
    assert.same({ system = "One sentence." }, cfg.agents.short)
    assert.is_nil(cfg.agents.terse)
    assert.same({}, require("ai.config").issues())
  end)

  it("lets a configured preset win over a file and reports the clash", function()
    write("a/review.md", "---\nprovider: ollama\n---\nfrom file")
    local cfg = setup({ agent_dirs = { root .. "/a" }, agents = { review = { system = "mine" } } })
    assert.equals("mine", cfg.agents.review.system)
    assert.equals(1, #require("ai.config").issues())
    assert.truthy(require("ai.config").issues()[1]:find("configured preset wins", 1, true))
  end)

  it("lets an earlier folder win, reports an invalid file and skips it", function()
    write("a/x.md", "---\n---\nfirst")
    write("b/x.md", "---\n---\nsecond")
    write("b/broken.md", "no frontmatter here")
    local cfg = setup({ agent_dirs = { root .. "/a", root .. "/b" }, agent = "x" })
    assert.equals("first", cfg.agents.x.system)
    assert.is_nil(cfg.agents.broken)
    assert.equals("x", cfg.agent)
    assert.equals(2, #require("ai.config").issues())
  end)

  it("parses CRLF files and rejects an unclosed frontmatter block", function()
    local files = require("ai.agent_files")
    local front, body = files.parse("---\r\nmodel: m\r\n---\r\nbody\r\n")
    assert.equals("m", front.model)
    assert.equals("body", body)
    assert.is_nil((files.parse("---\nmodel: m\nbody")))
  end)

  it("changes nothing without agent_dirs", function()
    local cfg = setup({})
    assert.same({}, cfg.agents)
  end)
end)

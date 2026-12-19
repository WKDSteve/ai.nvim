---@module 'ai.agent_files'
--- Agent presets from files (`config.agent_dirs`): Markdown files with a
--- frontmatter block, the shape Claude Code skills use, so a local model and
--- Claude Code can share one recipe.
---
---   * a file is `<dir>/<name>.md` or `<dir>/<name>/SKILL.md`;
---   * frontmatter keys read: `name` (default: the file or folder name),
---     `description`, `provider`, `model`; every other key (`allowed-tools`, ...)
---     is Claude Code's and ignored here -- a preset stays single-turn and
---     carries no tools (docs/scope.md);
---   * the body, trimmed, is the preset's `system` prompt.
---
--- Pure reading: nothing is merged into the config here (see `ai.config`).

local M = {}

---The keys of a preset taken from the frontmatter.
local FRONT_KEYS = { name = true, description = true, provider = true, model = true }

---@param s string
---@return string
local function unquote(s)
  s = vim.trim(s)
  local q = s:sub(1, 1)
  if (q == '"' or q == "'") and #s >= 2 and s:sub(-1) == q then
    return s:sub(2, -2)
  end
  return s
end

---Split a file's text into its frontmatter keys and its body.
---@param text string
---@return table<string,string>|nil front `nil` when there is no closed frontmatter block
---@return string body
function M.parse(text)
  text = text:gsub("\r\n", "\n")
  local lines = vim.split(text, "\n", { plain = true })
  if lines[1] == nil or vim.trim(lines[1]) ~= "---" then
    return nil, text
  end
  local front, close = {}, nil
  for i = 2, #lines do
    if vim.trim(lines[i]) == "---" then
      close = i
      break
    end
    local key, value = lines[i]:match("^([%w_%-]+)%s*:%s*(.-)%s*$")
    if key then
      front[key] = unquote(value)
    end
  end
  if not close then
    return nil, text
  end
  return front, vim.trim(table.concat(lines, "\n", close + 1))
end

---@param path string
---@return string|nil
local function read(path)
  local fd = io.open(path, "rb")
  if not fd then
    return nil
  end
  local data = fd:read("*a")
  fd:close()
  return data
end

---Read the presets of `dirs`, earlier directories first. A name found twice
---keeps its first definition; the other is reported as a conflict.
---@param dirs string[]
---@return table<string, Ai.Agent> agents
---@return string[] problems one line each: an invalid file, a conflict
function M.load(dirs)
  local agents, from, problems = {}, {}, {}
  for _, dir in ipairs(dirs) do
    local root = vim.fn.expand(dir)
    local entries = {}
    for _, f in ipairs(vim.fn.glob(root .. "/*.md", false, true)) do
      entries[#entries + 1] = { path = f, stem = vim.fn.fnamemodify(f, ":t:r") }
    end
    for _, f in ipairs(vim.fn.glob(root .. "/*/SKILL.md", false, true)) do
      entries[#entries + 1] = { path = f, stem = vim.fn.fnamemodify(f, ":h:t") }
    end
    table.sort(entries, function(a, b)
      return a.path < b.path
    end)
    for _, e in ipairs(entries) do
      local text = read(e.path)
      local front, body
      if text then
        front, body = M.parse(text)
      end
      local name = front and front.name or e.stem
      local problem
      if not text then
        problem = "cannot be read"
      elseif not front then
        problem = "has no frontmatter block (--- ... ---)"
      elseif name == "" or name:find("%s") or name == "none" then
        problem = ('the name %q is not usable (non-empty, no whitespace, not "none")'):format(name)
      elseif from[name] then
        problem = ("name %q is already defined by %s"):format(name, from[name])
      else
        local def = { system = body ~= "" and body or nil }
        for key in pairs(FRONT_KEYS) do
          if key ~= "name" and front[key] and front[key] ~= "" then
            def[key] = front[key]
          end
        end
        agents[name] = def
        from[name] = e.path
      end
      if problem then
        problems[#problems + 1] = ("agent file %s: %s -- skipped"):format(e.path, problem)
      end
    end
  end
  return agents, problems
end

return M

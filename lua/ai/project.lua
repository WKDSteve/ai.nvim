---@module 'ai.project'
--- The project a request belongs to: its root folder, and whether it has a profile ai-desktop would read.
---
--- ai-desktop takes the root in the field `project` of `/ask` and `/ask/stream`, reads `AGENTS.md` (else `CLAUDE.md`)
--- and `USER.md` there and puts them ahead of the system text. Those files instruct a model and may come from any
--- clone, and they go to the model of the request, a cloud model included. So nothing is sent unless the person
--- switches it on (`config.ai_desktop.project`) or the request names the folder itself.

local M = {}

local PROFILE_FILES = { "AGENTS.md", "CLAUDE.md", "USER.md" }
-- What ai-desktop takes at most; there is no need to read further to know that a file has text.
local READ_BYTES = 32 * 1024
local BOM = "\239\187\191"

---The root (`.git`) of the project `bufnr` belongs to: from its file, or from the working directory when the buffer is
---no file (a panel, a terminal, an empty buffer).
---@param bufnr? integer default: the current buffer
---@return string|nil root nil when there is no repository above
---@return string start where the search began
function M.root(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local start = vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_get_name(bufnr) or ""
  if start == "" or vim.bo[bufnr].buftype ~= "" then
    start = vim.fn.getcwd()
  end
  return require("lib.nvim.fs.find_root")({ markers = { ".git" } }).find(start) or nil, start
end

---@internal
---@param path string
---@return boolean
local function has_text(path)
  local stat = vim.uv.fs_stat(path)
  local file = stat and stat.type == "file" and io.open(path, "rb")
  if not file then
    return false
  end
  local text = file:read(READ_BYTES) or ""
  file:close()
  if text:sub(1, #BOM) == BOM then
    text = text:sub(#BOM + 1)
  end
  return text:find("%S") ~= nil
end

---True when `root` has text in one of the files ai-desktop reads. Without one it refuses the request, so a project
---that has no profile is not named.
---@param root string
---@return boolean
function M.has_profile(root)
  for _, name in ipairs(PROFILE_FILES) do
    if has_text(vim.fs.joinpath(root, name)) then
      return true
    end
  end
  return false
end

---The folder to name for a request that names none: the project of the current buffer, when it has a profile.
---A network path is left out, ai-desktop refuses it.
---@return string|nil
function M.default()
  local root = M.root()
  if not root then
    return nil
  end
  root = vim.fs.normalize(root)
  if root:sub(1, 2) == "//" or not M.has_profile(root) then
    return nil
  end
  return root
end

return M

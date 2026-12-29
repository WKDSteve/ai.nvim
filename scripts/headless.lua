-- scripts/headless.lua -- one AI request without an editor (lua/ai/headless.lua, docs/headless.md):
--
--   nvim -n -i NONE --headless -u NONE -l <ai.nvim>/scripts/headless.lua
--
-- stdin: the request as one JSON line, then optionally {"type":"cancel"}. stdout: JSON lines and nothing else.
-- Environment: AI_HEADLESS_POLICY (required), AI_LIB_NVIM_DIR (default: lib.nvim next to ai.nvim).

local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
local lib = vim.env.AI_LIB_NVIM_DIR
if not lib or lib == "" then
  lib = vim.fs.joinpath(vim.fs.dirname(root), "lib.nvim")
end
vim.opt.rtp:prepend(lib)
vim.opt.rtp:prepend(root)

-- stdout carries the protocol; everything said to a person goes to stderr.
---@diagnostic disable-next-line: duplicate-set-field
vim.notify = function(message)
  io.stderr:write(tostring(message), "\n")
end

local function emit(event)
  io.stdout:write(vim.json.encode(event), "\n")
  io.stdout:flush()
end

local ok, headless = pcall(require, "ai.headless")
if not ok or not pcall(require, "lib.lua.error") then
  emit({ v = 1, type = "error", kind = "setup", message = "ai.nvim or lib.nvim is not to be found" })
  os.exit(2)
end

local code, cancel
local started = false
local cancel_asked = false
local buffer = ""
local stdin = assert(vim.uv.new_pipe(false))
if not stdin:open(0) then
  emit({ v = 1, type = "error", kind = "setup", message = "stdin is not a pipe" })
  os.exit(2)
end

local function on_line(line)
  line = line:gsub("\r$", "")
  if not started then
    -- set first: `start` may wait for something and let another line in
    started = true
    cancel = headless.start({
      line = line,
      policy = vim.env.AI_HEADLESS_POLICY,
      emit = emit,
      done = function(c)
        code = c
      end,
    })
    if cancel_asked then
      cancel()
    end
  elseif code == nil then
    local parsed, msg = pcall(vim.json.decode, line)
    if parsed and type(msg) == "table" and msg.type == "cancel" then
      if cancel then
        cancel()
      else
        cancel_asked = true
      end
    end
  end
end

stdin:read_start(function(_, chunk)
  vim.schedule(function()
    if not chunk then
      -- end of input: a request without a newline is still a request
      if not started then
        on_line(buffer)
      end
      stdin:read_stop()
      return
    end
    buffer = buffer .. chunk
    while true do
      local line, rest = buffer:match("^(.-)\n(.*)$")
      if not line then
        break
      end
      buffer = rest
      on_line(line)
    end
    if not started and #buffer > headless.MAX_LINE_BYTES then
      on_line(buffer)
    end
  end)
end)

-- A provider always ends (its own timeout), so this only waits; a caller that gives up kills the process.
while code == nil do
  vim.wait(1000, function()
    return code ~= nil
  end, 20)
end
os.exit(code)

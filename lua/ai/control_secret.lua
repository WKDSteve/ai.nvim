---@module 'ai.control_secret'
--- The proof ai.nvim gives ai-desktop: `Authorization: Bearer <control.secret>`.
---
--- ai-desktop writes 32 random bytes as 64 hex digits (plus a line feed) to `control.secret` in its
--- config folder at every start, readable by the person only. Reading it shows that ai.nvim runs as
--- that person. The server ignores the header for the `/ask` contract for now; with no secret the
--- request goes out exactly as before.
---
--- The secret goes only to a loopback address: `req.host` or `usage.host` may name another machine,
--- and the secret must never leave this one.

local M = {}

local SECRET_BYTES = 128
local LOOPBACK = { ["127.0.0.1"] = true, ["localhost"] = true, ["[::1]"] = true }

---@param name string
---@return string|nil
local function env(name)
  local value = vim.env[name]
  if type(value) == "string" and vim.trim(value) ~= "" then
    return vim.trim(value)
  end
  return nil
end

---The config folder of ai-desktop (where `control.secret` lives): `AI_DESKTOP_CONFIG_DIR`, else the
---per-system default; nil when nothing names one.
---@return string|nil
function M.config_dir()
  local dir = env("AI_DESKTOP_CONFIG_DIR")
  if dir then
    return dir
  end
  local home = env("HOME") or env("USERPROFILE")
  local base
  if vim.fn.has("win32") == 1 then
    base = env("APPDATA")
  elseif vim.fn.has("mac") == 1 then
    base = home and vim.fs.joinpath(home, "Library", "Application Support")
  else
    base = env("XDG_CONFIG_HOME") or (home and vim.fs.joinpath(home, ".config"))
  end
  return base and vim.fs.joinpath(base, "ai-desktop") or nil
end

---The secret, or nil when there is none or the file is not a secret of ai-desktop (not 64 hex digits).
---It is read at every call: ai-desktop makes a new one at every start.
---@param dir? string defaults to `config_dir()`
---@return string|nil
function M.read(dir)
  dir = dir or M.config_dir()
  if not dir then
    return nil
  end
  local path = vim.fs.joinpath(dir, "control.secret")
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type ~= "file" or stat.size > SECRET_BYTES then
    return nil
  end
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local text = vim.trim(file:read(SECRET_BYTES) or "")
  file:close()
  if #text ~= 64 or not text:match("^%x+$") then
    return nil
  end
  return text:lower()
end

---True when `url` points at this machine.
---@param url string
---@return boolean
function M.is_loopback(url)
  -- With a user name or password in the address, the host is what follows the `@`: `http://localhost:80@evil.test`
  -- goes to evil.test. No such address counts as this machine, so it never gets the secret.
  local authority = url:match("^https?://([^/?#]*)")
  if not authority or authority:find("@", 1, true) then
    return false
  end
  local host = url:match("^https?://([^/:%[]+)") or url:match("^https?://(%[[^%]]+%])")
  return host ~= nil and LOOPBACK[host:lower()] == true
end

---`headers` with `Authorization: Bearer <secret>` added when `url` is loopback and a secret exists;
---otherwise a plain copy.
---@param url string the request URL
---@param headers? table<string, string>
---@return table<string, string>
function M.with_auth(url, headers)
  local out = vim.tbl_extend("force", {}, headers or {})
  if M.is_loopback(url) then
    local secret = M.read()
    if secret then
      out["Authorization"] = "Bearer " .. secret
    end
  end
  return out
end

return M

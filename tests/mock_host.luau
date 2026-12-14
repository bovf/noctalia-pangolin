--!nonstrict
-- Shared Noctalia host API mock for Luau VM unit tests.

local _state = {}
local _watchers = {}
local _config = {}
local _shellSettings = {
  ["shell.show_close_buttons"] = true,
}
local _commands = {
  pangolin = true,
  ["pangolin-client"] = true,
  pkexec = true,
  sudo = true,
  env = true,
  ["xdg-open"] = true,
}
local _env = {
  USER = "dev",
  HOME = "/home/dev",
  PATH = "/home/dev/.nix-profile/bin:/run/current-system/sw/bin",
}
local _files = {
  ["/usr/bin/pangolin"] = true,
  ["/usr/bin/pkexec"] = true,
  ["/usr/bin/sudo"] = true,
  ["/usr/bin/env"] = true,
  ["/usr/bin/stat"] = true,
  ["/usr/bin/readlink"] = true,
}
local _nowMs = 1700000000000
local _updateInterval = 0
local _vertical = false

local _runAsyncHandler = nil
local _runInTerminalOk = true

Mock = {
  logs = {},
  notifications = {},
  errors = {},
  clipboard = {},
  toggledPanels = {},
  settingsOpened = 0,
  runAsyncCalls = {},
  runInTerminalCalls = {},
  barRenderTree = nil,
  barVisible = true,
  darkMode = true,
  barTooltip = nil,
  panelRenderTree = nil,
  panelClosed = 0,
  launcherResults = nil,
  launcherLastQuery = nil,
  launcherSetQueryCalls = {},
}

function Mock.resetCalls()
  Mock.logs = {}
  Mock.notifications = {}
  Mock.errors = {}
  Mock.clipboard = {}
  Mock.toggledPanels = {}
  Mock.settingsOpened = 0
  Mock.runAsyncCalls = {}
  Mock.runInTerminalCalls = {}
  Mock.panelClosed = 0
  Mock.launcherSetQueryCalls = {}
end

function Mock.setConfig(key, value)
  _config[key] = value
end

function Mock.setShellSetting(path, value)
  _shellSettings[path] = value
end

function Mock.setCommandExists(name, exists)
  _commands[name] = exists
end

function Mock.setFileExists(path, exists)
  _files[path] = exists
end

function Mock.setEnv(name, value)
  _env[name] = value
end

function Mock.setNowMs(ms)
  _nowMs = ms
end

function Mock.setVertical(isVert)
  _vertical = isVert
end

function Mock.setRunAsyncHandler(fn)
  _runAsyncHandler = fn
end

function Mock.setRunInTerminalOk(ok)
  _runInTerminalOk = ok
end

function Mock.getUpdateInterval()
  return _updateInterval
end

function Mock.assertEq(actual, expected, msg)
  if actual ~= expected then
    error(`assertion failed ({msg or "eq"}): expected {tostring(expected)}, got {tostring(actual)}`, 2)
  end
end

function Mock.assertTrue(cond, msg)
  if not cond then
    error(`assertion failed ({msg or "true"}): condition was false`, 2)
  end
end

-- Minimal strict JSON decoder for real CLI output tests.
local function decodeJson(str)
  if type(str) ~= "string" then
    return nil, "not a string"
  end
  local idx = 1
  local len = #str

  local function skipWs()
    while idx <= len do
      local c = str:sub(idx, idx)
      if c == " " or c == "\t" or c == "\n" or c == "\r" then
        idx += 1
      else
        break
      end
    end
  end

  local parseValue

  local function parseString()
    idx += 1 -- skip opening quote
    local out = {}
    while idx <= len do
      local c = str:sub(idx, idx)
      if c == '"' then
        idx += 1
        return table.concat(out)
      elseif c == "\\" then
        idx += 1
        local esc = str:sub(idx, idx)
        if esc == '"' or esc == "\\" or esc == "/" then
          table.insert(out, esc)
        elseif esc == "n" then
          table.insert(out, "\n")
        elseif esc == "r" then
          table.insert(out, "\r")
        elseif esc == "t" then
          table.insert(out, "\t")
        elseif esc == "u" then
          local hex = str:sub(idx + 1, idx + 4)
          idx += 4
          local cp = tonumber(hex, 16)
          if cp and cp < 128 then
            table.insert(out, string.char(cp))
          else
            table.insert(out, "?")
          end
        else
          error("invalid escape: " .. esc)
        end
        idx += 1
      else
        table.insert(out, c)
        idx += 1
      end
    end
    error("unterminated string")
  end

  local function parseNumber()
    local start = idx
    if str:sub(idx, idx) == "-" then
      idx += 1
    end
    while idx <= len and str:sub(idx, idx):match("[0-9.eE+-]") do
      idx += 1
    end
    local num = tonumber(str:sub(start, idx - 1))
    if num == nil then
      error("invalid number at " .. tostring(start))
    end
    return num
  end

  local function parseArray()
    idx += 1
    skipWs()
    local arr = {}
    if str:sub(idx, idx) == "]" then
      idx += 1
      return arr
    end
    while idx <= len do
      table.insert(arr, parseValue())
      skipWs()
      local c = str:sub(idx, idx)
      if c == "]" then
        idx += 1
        return arr
      elseif c == "," then
        idx += 1
        skipWs()
      else
        error("expected ',' or ']' at " .. tostring(idx))
      end
    end
    error("unterminated array")
  end

  local function parseObject()
    idx += 1
    skipWs()
    local obj = {}
    if str:sub(idx, idx) == "}" then
      idx += 1
      return obj
    end
    while idx <= len do
      skipWs()
      if str:sub(idx, idx) ~= '"' then
        error("expected object key at " .. tostring(idx))
      end
      local key = parseString()
      skipWs()
      if str:sub(idx, idx) ~= ":" then
        error("expected ':' at " .. tostring(idx))
      end
      idx += 1
      skipWs()
      obj[key] = parseValue()
      skipWs()
      local c = str:sub(idx, idx)
      if c == "}" then
        idx += 1
        return obj
      elseif c == "," then
        idx += 1
        skipWs()
      else
        error("expected ',' or '}' at " .. tostring(idx))
      end
    end
    error("unterminated object")
  end

  parseValue = function()
    skipWs()
    local c = str:sub(idx, idx)
    if c == '"' then
      return parseString()
    elseif c == "{" then
      return parseObject()
    elseif c == "[" then
      return parseArray()
    elseif str:sub(idx, idx + 3) == "true" then
      idx += 4
      return true
    elseif str:sub(idx, idx + 4) == "false" then
      idx += 5
      return false
    elseif str:sub(idx, idx + 3) == "null" then
      idx += 4
      return nil
    elseif c == "-" or c:match("[0-9]") then
      return parseNumber()
    else
      error("unexpected char '" .. c .. "' at " .. tostring(idx))
    end
  end

  local ok, result = pcall(function()
    local val = parseValue()
    skipWs()
    if idx <= len then
      error("trailing characters at " .. tostring(idx))
    end
    return val
  end)
  if not ok then
    return nil, tostring(result)
  end
  return result, nil
end

local function makeUiNode(nodeType)
  return function(props, children)
    return {
      type = nodeType,
      props = props or {},
      children = children or {},
    }
  end
end

ui = {
  column = makeUiNode("column"),
  row = makeUiNode("row"),
  scroll = makeUiNode("scroll"),
  box = makeUiNode("box"),
  label = makeUiNode("label"),
  glyph = makeUiNode("glyph"),
  image = makeUiNode("image"),
  button = makeUiNode("button"),
  input = makeUiNode("input"),
  toggle = makeUiNode("toggle"),
  spacer = makeUiNode("spacer"),
  separator = makeUiNode("separator"),
}

function Mock.walkTree(node, fn)
  if type(node) ~= "table" then
    return
  end
  fn(node)
  if type(node.children) == "table" then
    for _, child in ipairs(node.children) do
      Mock.walkTree(child, fn)
    end
  end
end

function Mock.findNodes(root, predicate)
  local matches = {}
  Mock.walkTree(root, function(node)
    if predicate(node) then
      table.insert(matches, node)
    end
  end)
  return matches
end

barWidget = {
  isVertical = function()
    return _vertical
  end,
  setVisible = function(v)
    Mock.barVisible = v == true
  end,
  render = function(tree)
    Mock.barRenderTree = tree
  end,
  setTooltip = function(t)
    Mock.barTooltip = t
  end,
  clearTooltip = function()
    Mock.barTooltip = nil
  end,
}

panel = {
  render = function(tree)
    Mock.panelRenderTree = tree
  end,
  close = function()
    Mock.panelClosed += 1
  end,
  setWantsSecondTicks = function() end,
  setNeedsFrameTick = function() end,
}

launcher = {
  setResults = function(query, results)
    Mock.launcherLastQuery = query
    Mock.launcherResults = results
  end,
  setQuery = function(text)
    table.insert(Mock.launcherSetQueryCalls, text)
  end,
}

noctalia = {
  isDarkMode = function()
    return Mock.darkMode
  end,
  log = function(msg)
    table.insert(Mock.logs, tostring(msg))
  end,
  runAsync = function(cmdOrArgv, callback, timeoutMs)
    table.insert(Mock.runAsyncCalls, {
      cmd = cmdOrArgv,
      callback = callback,
      timeoutMs = timeoutMs,
    })
    if _runAsyncHandler then
      return _runAsyncHandler(cmdOrArgv, callback, timeoutMs)
    end
    return true
  end,
  runInTerminal = function(cmd)
    table.insert(Mock.runInTerminalCalls, cmd)
    return _runInTerminalOk
  end,
  commandExists = function(name)
    return _commands[name] == true
  end,
  fileExists = function(path)
    return _files[path] == true
  end,
  getenv = function(name)
    return _env[name]
  end,
  getConfig = function(key)
    return _config[key]
  end,
  getSetting = function(path)
    return _shellSettings[path]
  end,
  togglePanel = function(id)
    table.insert(Mock.toggledPanels, id)
  end,
  openSettings = function()
    Mock.settingsOpened += 1
  end,
  notify = function(title, body)
    table.insert(Mock.notifications, { title = title, body = body })
  end,
  notifyError = function(title, body)
    table.insert(Mock.errors, { title = title, body = body })
  end,
  copyToClipboard = function(text, mime)
    table.insert(Mock.clipboard, { text = text, mime = mime })
    return true
  end,
  nowMs = function()
    return _nowMs
  end,
  formatTime = function(_pattern, sec)
    return tostring(sec or 0)
  end,
  setUpdateInterval = function(ms)
    _updateInterval = ms
  end,
  tr = function(key, subst)
    local out = key
    if type(subst) == "table" then
      local keys = {}
      for k in pairs(subst) do
        table.insert(keys, k)
      end
      table.sort(keys)
      local parts = {}
      for _, k in ipairs(keys) do
        table.insert(parts, `{k}={tostring(subst[k])}`)
      end
      if #parts > 0 then
        out = `{key}[{table.concat(parts, ",")}]`
      end
    end
    return out
  end,
  fuzzyScore = function(pattern, text)
    local p = string.lower(tostring(pattern or ""))
    local t = string.lower(tostring(text or ""))
    if p == "" then
      return 1.0
    end
    local pos = t:find(p, 1, true)
    if pos then
      -- Higher score for earlier matches and closer lengths.
      return 1.0 - (pos - 1) * 0.01 - (#t - #p) * 0.002
    end
    -- Simple subsequence check.
    local pi = 1
    for ti = 1, #t do
      if t:sub(ti, ti) == p:sub(pi, pi) then
        pi += 1
        if pi > #p then
          return 0.4 - (#t - #p) * 0.002
        end
      end
    end
    return nil
  end,
  state = {
    get = function(key)
      return _state[key]
    end,
    set = function(key, value)
      _state[key] = value
      local list = _watchers[key]
      if type(list) == "table" then
        for _, cb in ipairs(list) do
          cb(value)
        end
      end
    end,
    watch = function(key, callback)
      if _watchers[key] == nil then
        _watchers[key] = {}
      end
      table.insert(_watchers[key], callback)
    end,
  },
  json = {
    decode = decodeJson,
  },
  string = {
    trim = function(s)
      return tostring(s or ""):match("^%s*(.-)%s*$")
    end,
  },
}

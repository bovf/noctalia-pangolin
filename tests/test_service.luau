--!nonstrict
-- Unit tests for pangolin/service.luau.

local LIVE_STATUS_JSON = [[{
  "connected": true,
  "registered": true,
  "terminated": false,
  "version": "0.4.2",
  "agent": "Pangolin Linux",
  "orgId": "example-team",
  "peers": {
    "5": {
      "siteId": 5,
      "name": "example-relay",
      "connected": true,
      "rtt": 14,
      "lastSeen": "2026-01-02T03:04:05+00:00",
      "endpoint": "203.0.113.15:51820",
      "isRelay": true,
      "isLocal": false
    },
    "2": {
      "siteId": 2,
      "name": "alpha-direct",
      "connected": true,
      "rtt": 6,
      "lastSeen": "2026-01-02T03:04:05+00:00",
      "endpoint": "10.0.0.5:51820",
      "isRelay": false,
      "isLocal": false
    },
    "9": {
      "siteId": 9,
      "name": "branch-offline",
      "connected": false,
      "rtt": 0,
      "lastSeen": "",
      "endpoint": "",
      "isRelay": false,
      "isLocal": false
    }
  },
  "networkSettings": {
    "dns_servers": ["100.96.128.1"],
    "ipv4_addresses": ["100.90.128.4"],
    "ipv4_included_routes": [
      {
        "destination_address": "100.96.128.0",
        "subnet_mask": "255.255.255.0"
      },
      {
        "destination_address": "100.90.128.0",
        "gateway_address": "100.90.128.4",
        "subnet_mask": "255.255.255.0"
      }
    ],
    "ipv4_subnet_masks": ["255.255.255.0"],
    "mtu": 1280
  }
}]]

local CLI_STATUS_JSON = [[{
  "connected": true,
  "registered": true,
  "terminated": false,
  "version": "0.23.0",
  "agent": "Pangolin CLI",
  "orgId": "example-team",
  "peers": {},
  "networkSettings": {
    "dns_servers": ["100.96.128.1"],
    "ipv4_addresses": ["100.90.128.4"],
    "ipv4_included_routes": [],
    "mtu": 1280
  }
}]]

local LIVE_AUTH_OK = [[Status: logged in
@ https://pangolin.example.com

User: user@example.com
User ID: fixture-user-01
Org ID: example-team
]]

local LIVE_ALIASES = "demo-relay.example.com\t\ngit.example.com\tinfra, ssh, infra\napp.example.com\tweb\n"

local LIVE_CONFIG_JSON = [[{
  "orgId": "example-team",
  "serverSettings": "fetched",
  "settings": [
    {"key": "up.tunnel_dns", "effective": "false", "source": "default"},
    {"key": "up.upstream_dns", "effective": "1.1.1.1", "org": "1.1.1.1", "source": "org"},
    {"key": "up.override_dns", "effective": "true", "source": "default"},
    {"key": "up.match_domains_dns", "effective": "", "source": "default"},
    {"key": "up.prefer_local_routes", "effective": "true", "server": "true", "source": "server"},
    {"key": "up.exit_node_takes_precedence", "effective": "false", "source": "default"},
    {"key": "up.mtu", "effective": "1380", "global": "1380", "source": "global"},
    {"key": "up.exit_node_resource_id", "effective": "", "source": "default"}
  ]
}]]

local LIVE_HOSTS_COMPLETE = "https://pangolin.example.com/\nhttps://pangolin.other.example\tOther\n:4\n"
local LIVE_EMAILS_COMPLETE = "user@example.com\nother@other.example\n:4\n"

local mockHostsComplete = LIVE_HOSTS_COMPLETE
local mockEmailsComplete = LIVE_EMAILS_COMPLETE

local function handleComplete(argv, cb)
  if argv[2] ~= "__complete" then
    return false
  end
  if argv[5] == "--host" then
    cb({ exitCode = 0, stdout = mockHostsComplete, stderr = "" })
  elseif argv[5] == "--account" then
    cb({ exitCode = 0, stdout = mockEmailsComplete, stderr = "" })
  else
    cb({ exitCode = 0, stdout = ":4\n", stderr = "" })
  end
  return true
end

local function argvKey(argv)
  Mock.assertEq(type(argv), "table", "runAsync must always receive an argv table")
  return table.concat(argv, " ")
end

local function flushInitialCalls(responder)
  local queue = Mock.runAsyncCalls
  Mock.runAsyncCalls = {}
  for _, call in ipairs(queue) do
    local key = argvKey(call.cmd)
    if call.callback then
      call.callback(responder(key, call.cmd))
    end
  end
end

-- 1. Startup probes ran on script load; verify all 6 used argv tables and respond with live data.
Mock.assertEq(#Mock.runAsyncCalls, 6, "initial poll launches 6 concurrent probes")
flushInitialCalls(function(key, argv)
  if key == "pangolin status --json" then
    return { exitCode = 0, stdout = LIVE_STATUS_JSON, stderr = "" }
  elseif key == "pangolin auth status" then
    return { exitCode = 0, stdout = LIVE_AUTH_OK, stderr = "" }
  elseif key == "pangolin list aliases -L" then
    return { exitCode = 0, stdout = LIVE_ALIASES, stderr = "" }
  elseif key == "pangolin config effective --json" then
    return { exitCode = 0, stdout = LIVE_CONFIG_JSON, stderr = "" }
  elseif argv[2] == "__complete" and argv[5] == "--host" then
    return { exitCode = 0, stdout = LIVE_HOSTS_COMPLETE, stderr = "" }
  elseif argv[2] == "__complete" and argv[5] == "--account" then
    return { exitCode = 0, stdout = LIVE_EMAILS_COMPLETE, stderr = "" }
  end
  error("unexpected command: " .. key)
end)

local snap = noctalia.state.get("pangolin.snapshot")
Mock.assertEq(snap.activeHost, "https://pangolin.example.com", "activeHost normalized")
Mock.assertEq(snap.activeHostLabel, "pangolin.example.com", "activeHostLabel extracted")
Mock.assertEq(#snap.accountHosts, 2, "two logged-in hosts parsed from __complete")
Mock.assertEq(snap.accountHosts[1].url, "https://pangolin.example.com", "trailing slash trimmed and sorted 1")
Mock.assertEq(snap.accountHosts[2].url, "https://pangolin.other.example", "tab description stripped and sorted 2")
Mock.assertEq(snap.accountCount, 2, "accountCount reflects logged-in accounts")
Mock.assertEq(snap.installed, true, "installed")
Mock.assertEq(snap.desktopClientInstalled, true, "desktopClientInstalled")
Mock.assertEq(snap.available, true, "available")
Mock.assertEq(snap.loading, false, "loading cleared")
Mock.assertEq(snap.connected, true, "connected")
Mock.assertEq(snap.loggedIn, true, "loggedIn")
Mock.assertEq(snap.agent, "Pangolin Linux", "agent")
Mock.assertEq(snap.isDesktopAgent, true, "desktop agent detected")
Mock.assertEq(snap.orgId, "example-team", "orgId")
Mock.assertEq(snap.userEmail, "user@example.com", "userEmail")
Mock.assertEq(snap.dashboardUrl, "https://pangolin.example.com", "dashboardUrl")
Mock.assertEq(snap.ipv4, "100.90.128.4", "ipv4")
Mock.assertEq(snap.mtu, 1280, "mtu")
Mock.assertEq(snap.onlineCount, 2, "online peer count")
Mock.assertEq(snap.peerCount, 3, "total peer count")
Mock.assertEq(snap.peers[1].name, "alpha-direct", "peers sorted connected+alpha 1")
Mock.assertEq(snap.peers[2].name, "example-relay", "peers sorted connected+alpha 2")
Mock.assertEq(snap.peers[3].name, "branch-offline", "offline peer last")
Mock.assertEq(snap.aliasCount, 3, "alias count")
Mock.assertEq(snap.clientConfig.loaded, true, "clientConfig loaded")
Mock.assertEq(snap.clientConfig.hasOrgOverrides, true, "hasOrgOverrides detected")
Mock.assertEq(snap.clientConfig.items["up.mtu"].effective, "1380", "effective mtu")
Mock.assertEq(snap.clientConfig.items["up.prefer_local_routes"].serverManaged, true, "serverManaged detected")
Mock.assertEq(#Mock.notifications, 0, "no notification on initial sample")

-- 2. Desktop client coexistence: `up` and `down` while connected via Desktop Client do NOT spawn CLI tunnel commands.
Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "up", requestId = "panel-1" })
Mock.assertEq(#Mock.runAsyncCalls, 0, "up skipped when already connected via desktop agent")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.desktop_managed", "desktop_managed message")

Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "down", requestId = "panel-2" })
Mock.assertEq(#Mock.runAsyncCalls, 0, "down skipped when owned by desktop agent")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, false, "desktop down informs user")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.desktop_managed_down", "desktop_managed_down message")

-- Open desktop client action.
Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "open_desktop_client", requestId = "panel-dc" })
Mock.assertEq(table.concat(Mock.runAsyncCalls[1].cmd, " "), "pangolin-client", "launches pangolin-client")

-- 3. Disconnected state (exit 0 with plain text "No client is currently running") transitions cleanly.
Mock.resetCalls()
Mock.setRunAsyncHandler(function(argv, cb)
  local key = argvKey(argv)
  if key == "pangolin status --json" then
    cb({ exitCode = 0, stdout = "No client is currently running\n", stderr = "" })
  elseif key == "pangolin auth status" then
    cb({ exitCode = 0, stdout = LIVE_AUTH_OK, stderr = "" })
  elseif key == "pangolin list aliases -L" then
    cb({ exitCode = 0, stdout = LIVE_ALIASES, stderr = "" })
  elseif key == "pangolin config effective --json" then
    cb({ exitCode = 0, stdout = LIVE_CONFIG_JSON, stderr = "" })
  else
    handleComplete(argv, cb)
  end
  return true
end)
update()
snap = noctalia.state.get("pangolin.snapshot")
Mock.assertEq(snap.connected, false, "disconnected")
Mock.assertEq(snap.available, true, "still available when cleanly disconnected")
Mock.assertEq(snap.error, "", "no error banner on exit-0 plain-text disconnect")
Mock.assertEq(#Mock.notifications, 1, "disconnect notification sent")

-- 4. Logged-out state clears aliases & config, and subsequent poll skips both authenticated probes.
Mock.resetCalls()
Mock.setRunAsyncHandler(function(argv, cb)
  local key = argvKey(argv)
  if key == "pangolin status --json" then
    cb({ exitCode = 1, stdout = "", stderr = "client not connected" })
  elseif key == "pangolin auth status" then
    cb({ exitCode = 0, stdout = "Status: not logged in\n", stderr = "" })
  elseif key == "pangolin list aliases -L" then
    cb({ exitCode = 1, stdout = "", stderr = "unauthorized" })
  elseif key == "pangolin config effective --json" then
    cb({ exitCode = 1, stdout = "", stderr = "no organization selected" })
  else
    handleComplete(argv, cb)
  end
  return true
end)
update()
snap = noctalia.state.get("pangolin.snapshot")
Mock.assertEq(snap.loggedIn, false, "logged out")
Mock.assertEq(snap.aliasCount, 0, "aliases cleared on logout")
Mock.assertEq(snap.clientConfig.loaded, false, "clientConfig cleared on logout")

Mock.resetCalls()
update()
Mock.assertEq(#Mock.runAsyncCalls, 4, "logged-out poll skips aliases and config probes while keeping account discovery")

-- Login transition fetches both aliases and effective config immediately.
Mock.resetCalls()
Mock.setRunAsyncHandler(function(argv, cb)
  local key = argvKey(argv)
  if key == "pangolin status --json" then
    cb({ exitCode = 1, stdout = "", stderr = "client not connected" })
  elseif key == "pangolin auth status" then
    cb({ exitCode = 0, stdout = LIVE_AUTH_OK, stderr = "" })
  elseif key == "pangolin list aliases -L" then
    cb({ exitCode = 0, stdout = LIVE_ALIASES, stderr = "" })
  elseif key == "pangolin config effective --json" then
    cb({ exitCode = 0, stdout = LIVE_CONFIG_JSON, stderr = "" })
  else
    handleComplete(argv, cb)
  end
  return true
end)
update()
snap = noctalia.state.get("pangolin.snapshot")
Mock.assertEq(snap.loggedIn, true, "logged back in")
Mock.assertEq(snap.aliasCount, 3, "aliases fetched immediately on login")
Mock.assertEq(snap.clientConfig.loaded, true, "effective config fetched immediately on login")

-- 5. Standalone CLI elevation: pkexec uses fixed system PATH + full-chain canonical root-owned binary;
--    custom pangolin_bin is restricted to unprivileged actions and elevation = none.
local lastActionArgv = nil
local cliRunning = true
local fsModes = {
  ["/"] = "0:41ed",
  ["/usr"] = "0:41ed",
  ["/usr/bin"] = "0:41ed",
  ["/usr/bin/pangolin"] = "0:81ed",
  ["/usr/local"] = "0:41ed",
  ["/usr/local/bin"] = "0:41ed",
  ["/run"] = "0:41ed",
  ["/run/current-system"] = "0:a1ff",
  ["/nix"] = "0:41ed",
  ["/nix/store"] = "0:43fd",
  ["/nix/store/sys-1"] = "0:416d",
  ["/nix/store/sys-1/sw"] = "0:a1ff",
  ["/nix/store/sw-1"] = "0:416d",
  ["/nix/store/sw-1/bin"] = "0:416d",
  ["/nix/store/sw-1/bin/pangolin"] = "0:a1ff",
  ["/nix/store/pkg-pangolin"] = "0:416d",
  ["/nix/store/pkg-pangolin/bin"] = "0:416d",
  ["/nix/store/pkg-pangolin/bin/pangolin"] = "0:816d",
}
local fsSymlinks = {
  ["/run/current-system"] = "/nix/store/sys-1",
  ["/nix/store/sys-1/sw"] = "/nix/store/sw-1",
  ["/nix/store/sw-1/bin/pangolin"] = "/nix/store/pkg-pangolin/bin/pangolin",
}

local function mockLstatLookup(path)
  if path == "/" then
    return fsModes["/"]
  end
  -- Emulate POSIX lstat(2): follow symlinks in parent components, not the final component.
  local parts = {}
  for seg in path:gmatch("[^/]+") do
    table.insert(parts, seg)
  end
  local cur = ""
  for idx, seg in ipairs(parts) do
    cur = cur .. "/" .. seg
    if idx < #parts then
      local hops = 0
      while fsSymlinks[cur] and hops < 16 do
        cur = fsSymlinks[cur]
        hops += 1
      end
    end
  end
  return fsModes[cur]
end

local function handleStat(argv, cb)
  -- Verify stat always uses numeric %u:%f (never localized %F).
  Mock.assertEq(argv[2], "-c", "stat uses -c")
  Mock.assertEq(argv[3], "%u:%f", "stat uses locale-independent numeric %u:%f")
  Mock.assertEq(argv[4], "--", "stat passes -- before paths")
  local out = {}
  for i = 5, #argv do
    local entry = mockLstatLookup(argv[i])
    if not entry then
      cb({ exitCode = 1, stdout = "", stderr = "stat: cannot statx '" .. argv[i] .. "'" })
      return true
    end
    table.insert(out, entry)
  end
  cb({ exitCode = 0, stdout = table.concat(out, "\n") .. "\n", stderr = "" })
  return true
end

local function handleReadlink(argv, cb)
  Mock.assertEq(argv[2], "--", "readlink passes -- before path")
  local target = fsSymlinks[argv[3]]
  if not target then
    cb({ exitCode = 1, stdout = "", stderr = "not a symlink" })
    return true
  end
  cb({ exitCode = 0, stdout = target .. "\n", stderr = "" })
  return true
end

Mock.setRunAsyncHandler(function(argv, cb)
  local key = argvKey(argv)
  if argv[1] == "/usr/bin/stat" or argv[1] == "/run/current-system/sw/bin/stat" then
    return handleStat(argv, cb)
  end
  if argv[1] == "/usr/bin/readlink" or argv[1] == "/run/current-system/sw/bin/readlink" then
    return handleReadlink(argv, cb)
  end
  if argv[1] == "/usr/bin/pkexec" or argv[1] == "/usr/bin/sudo" or argv[2] == "down" or argv[2] == "up" or argv[2] == "reset-dns" then
    lastActionArgv = argv
    if key:find(" down", 1, true) ~= nil then
      cliRunning = false
      -- Simulate Bubble Tea /dev/tty failure AFTER client.Exit() stopped the tunnel.
      cb({ exitCode = 1, stdout = "", stderr = "could not open a new TTY: open /dev/tty: no such device or address" })
      return true
    end
    cb({ exitCode = 0, stdout = "", stderr = "" })
  elseif argv[2] == "status" and argv[3] == "--json" then
    if cliRunning then
      cb({ exitCode = 0, stdout = CLI_STATUS_JSON, stderr = "" })
    else
      cb({ exitCode = 0, stdout = "No client is currently running\n", stderr = "" })
    end
  elseif argv[2] == "auth" and argv[3] == "status" then
    cb({ exitCode = 0, stdout = LIVE_AUTH_OK, stderr = "" })
  elseif argv[2] == "list" and argv[3] == "aliases" then
    cb({ exitCode = 0, stdout = LIVE_ALIASES, stderr = "" })
  elseif argv[2] == "config" and argv[3] == "effective" then
    cb({ exitCode = 0, stdout = LIVE_CONFIG_JSON, stderr = "" })
  else
    handleComplete(argv, cb)
  end
  return true
end)

update()
Mock.assertEq(noctalia.state.get("pangolin.snapshot").isDesktopAgent, false, "CLI tunnel active")

-- Even with a custom user pangolin_bin and user-writable desktop PATH, pkexec/sudo MUST use
-- a root-owned system binary and fixed system PATH.
Mock.setEnv("PATH", "/home/dev/.local/bin:/home/dev/.nix-profile/bin:/run/current-system/sw/bin")
Mock.setFileExists("/home/dev/.local/bin/pangolin", true)
Mock.setConfig("pangolin_bin", "/home/dev/.local/bin/pangolin")
Mock.setConfig("elevation", "pkexec")
noctalia.state.set("pangolin.cmd", { action = "down", requestId = "panel-down-tty" })
Mock.assertEq(
  table.concat(lastActionArgv, " "),
  "/usr/bin/pkexec /usr/bin/env SUDO_USER=dev HOME=/home/dev PATH=/run/current-system/sw/bin:/usr/sbin:/usr/bin:/sbin:/bin /usr/bin/pangolin down",
  "pkexec uses fixed system PATH and trusted root-owned canonical pangolin binary"
)
Mock.assertEq(noctalia.state.get("pangolin.result").ok, true, "down succeeds despite Bubble Tea /dev/tty error when tunnel stopped")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.down", "down ok message")

Mock.setConfig("elevation", "sudo")
onIpc("up")
Mock.assertEq(table.concat(lastActionArgv, " "), "/usr/bin/sudo -n /usr/bin/pangolin up --silent", "sudo uses trusted canonical pangolin binary")

-- NixOS multi-hop /run/current-system/sw/bin/pangolin symlink chain (including sticky 1775 /nix/store)
-- resolves to and executes the canonical /nix/store/.../bin/pangolin path.
Mock.setFileExists("/run/current-system/sw/bin/pangolin", true)
Mock.setConfig("elevation", "pkexec")
onIpc("up")
Mock.assertEq(
  table.concat(lastActionArgv, " "),
  "/usr/bin/pkexec /usr/bin/env SUDO_USER=dev HOME=/home/dev PATH=/run/current-system/sw/bin:/usr/sbin:/usr/bin:/sbin:/bin /nix/store/pkg-pangolin/bin/pangolin up --silent",
  "NixOS multi-hop symlink chain resolves to canonical immutable store binary"
)
Mock.setFileExists("/run/current-system/sw/bin/pangolin", false)

-- Root-owned symlink pointing through a user-owned or world/group-writable directory to a root-owned
-- executable MUST be rejected (even though both the symlink and final file are root-owned).
Mock.setFileExists("/usr/bin/pangolin", false)
Mock.setFileExists("/usr/local/bin/pangolin", true)
fsModes["/usr/local/bin/pangolin"] = "0:a1ff"
fsModes["/opt"] = "0:41ed"
fsModes["/opt/userdir"] = "1000:41ed"
fsModes["/opt/userdir/pangolin"] = "0:81ed"
fsSymlinks["/usr/local/bin/pangolin"] = "/opt/userdir/pangolin"
lastActionArgv = nil
onIpc("up")
Mock.assertEq(lastActionArgv, nil, "root symlink through user-owned dir rejected before pkexec")
Mock.assertTrue(
  noctalia.state.get("pangolin.result").message:find("result.privileged_bin_untrusted", 1, true) ~= nil,
  "untrusted symlink chain error message"
)

-- Root-owned symlink through a group-writable sticky dir outside /nix/store MUST also be rejected.
fsModes["/opt/shared"] = "0:43fd"
fsModes["/opt/shared/pangolin"] = "0:81ed"
fsSymlinks["/usr/local/bin/pangolin"] = "/opt/shared/pangolin"
onIpc("up")
Mock.assertEq(lastActionArgv, nil, "group-writable non-/nix/store dir rejected before pkexec")

-- Multi-hop symlink passing through a user-writable dir on its way to /usr/bin/pangolin MUST be rejected.
fsModes["/opt/userdir/hop"] = "0:a1ff"
fsSymlinks["/usr/local/bin/pangolin"] = "/opt/userdir/hop"
fsSymlinks["/opt/userdir/hop"] = "/usr/bin/pangolin"
onIpc("up")
Mock.assertEq(lastActionArgv, nil, "multi-hop symlink via user-writable dir rejected before pkexec")

-- Symlink loop MUST terminate cleanly and reject.
fsSymlinks["/usr/local/bin/pangolin"] = "/usr/local/bin/pangolin"
onIpc("up")
Mock.assertEq(lastActionArgv, nil, "symlink loop rejected before pkexec")

-- Non-root or non-executable binary MUST be rejected.
Mock.setFileExists("/usr/local/bin/pangolin", false)
Mock.setFileExists("/usr/bin/pangolin", true)
fsModes["/usr/bin/pangolin"] = "1000:81ed"
onIpc("up")
Mock.assertEq(lastActionArgv, nil, "non-root binary rejected before pkexec")

fsModes["/usr/bin/pangolin"] = "0:81a4" -- 0644 (not owner-executable)
onIpc("up")
Mock.assertEq(lastActionArgv, nil, "non-executable regular file rejected before pkexec")

fsModes["/usr/bin/pangolin"] = "0:81ed"
fsModes["/usr/bin"] = "0:41fd" -- 0775 group-writable parent dir
onIpc("up")
Mock.assertEq(lastActionArgv, nil, "group-writable parent dir rejected before pkexec")
fsModes["/usr/bin"] = "0:41ed"

-- Missing system binary is rejected even when custom user pangolin_bin exists.
Mock.setFileExists("/usr/bin/pangolin", false)
onIpc("up")
Mock.assertEq(lastActionArgv, nil, "custom user pangolin_bin never elevated via pkexec")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.privileged_bin_missing", "missing trusted binary message")

-- Custom pangolin_bin still works for unprivileged elevation = none.
Mock.setConfig("elevation", "none")
onIpc("reset-dns")
Mock.assertEq(table.concat(lastActionArgv, " "), "/home/dev/.local/bin/pangolin reset-dns", "none elevation honors custom pangolin_bin")

-- Restore defaults for subsequent tests.
Mock.setFileExists("/usr/bin/pangolin", true)
Mock.setConfig("pangolin_bin", "")
Mock.setConfig("elevation", "pkexec")

-- 6. Client config_set, config_reset, select_org, select_exit_node, and validation.
local lastConfigArgv = nil
local authStdout = LIVE_AUTH_OK
Mock.setRunAsyncHandler(function(argv, cb)
  local key = argvKey(argv)
  if argv[2] == "config" and (argv[3] == "set" or argv[3] == "reset") then
    lastConfigArgv = argv
    cb({ exitCode = 0, stdout = "ok", stderr = "" })
  elseif key == "pangolin status --json" then
    cb({ exitCode = 1, stdout = "", stderr = "not running" })
  elseif key == "pangolin auth status" then
    cb({ exitCode = 0, stdout = authStdout, stderr = "" })
  elseif key == "pangolin list aliases -L" then
    cb({ exitCode = 0, stdout = LIVE_ALIASES, stderr = "" })
  elseif key == "pangolin config effective --json" then
    cb({ exitCode = 0, stdout = LIVE_CONFIG_JSON, stderr = "" })
  else
    handleComplete(argv, cb)
  end
  return true
end)

noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.override_dns", value = false, scope = "global", requestId = "panel-c1" })
Mock.assertEq(table.concat(lastConfigArgv, " "), "pangolin config set up.override_dns false --global", "config_set bool global")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, true, "config_set ok")

noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.mtu", value = "1420", scope = "org", orgId = "example-team", requestId = "panel-c2" })
Mock.assertEq(table.concat(lastConfigArgv, " "), "pangolin config set up.mtu 1420 --org example-team", "config_set mtu org with matching orgId")

noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.upstream_dns", value = "1.1.1.1, 9.9.9.9", scope = "global", requestId = "panel-c3" })
Mock.assertEq(table.concat(lastConfigArgv, " "), "pangolin config set up.upstream_dns 1.1.1.1,9.9.9.9 --global", "config_set upstream_dns normalized")

noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.match_domains_dns", value = "*.internal.lan", scope = "global", requestId = "panel-c4" })
Mock.assertEq(table.concat(lastConfigArgv, " "), "pangolin config set up.match_domains_dns *.internal.lan --global", "config_set match_domains")

noctalia.state.set("pangolin.cmd", { action = "config_reset", orgId = "example-team", requestId = "panel-c5" })
Mock.assertEq(table.concat(lastConfigArgv, " "), "pangolin config reset --org example-team", "config_reset org with matching orgId")

-- Org-scoped writes MUST fail closed (never silently fall back to --global).
lastConfigArgv = nil
noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.mtu", value = "1400", scope = "org", requestId = "panel-org-missing" })
Mock.assertEq(lastConfigArgv, nil, "org config_set without orgId rejected")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.invalid_config_org", "missing orgId error")

noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.mtu", value = "1400", scope = "org", orgId = "-bad", requestId = "panel-org-invalid" })
Mock.assertEq(lastConfigArgv, nil, "org config_set with invalid orgId rejected")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.invalid_config_org", "invalid orgId error")

noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.mtu", value = "1400", scope = "org", orgId = "other-team", requestId = "panel-org-stale" })
Mock.assertEq(lastConfigArgv, nil, "org config_set with stale orgId rejected")
Mock.assertTrue(
  noctalia.state.get("pangolin.result").message:find("result.stale_config_org", 1, true) ~= nil,
  "stale orgId error"
)

noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.mtu", value = "1400", scope = "", requestId = "panel-scope-empty" })
Mock.assertEq(lastConfigArgv, nil, "empty scope rejected instead of defaulting to global")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.invalid_config_scope", "invalid scope error")

noctalia.state.set("pangolin.cmd", { action = "config_reset", orgId = "other-team", requestId = "panel-reset-stale" })
Mock.assertEq(lastConfigArgv, nil, "stale config_reset rejected")

-- If the service loses its active orgId, an org-scoped save MUST still be rejected (not written globally).
authStdout = "Status: logged in\n@ https://pangolin.example.com\n\nUser: user@example.com\n"
update()
Mock.assertEq(noctalia.state.get("pangolin.snapshot").orgId, "", "service orgId cleared")
lastConfigArgv = nil
noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.override_dns", value = false, scope = "org", orgId = "example-team", requestId = "panel-org-gone" })
Mock.assertEq(lastConfigArgv, nil, "org config_set rejected when service has no active orgId")
Mock.assertTrue(
  noctalia.state.get("pangolin.result").message:find("result.stale_config_org", 1, true) ~= nil,
  "cleared orgId returns stale_config_org"
)
authStdout = LIVE_AUTH_OK
update()

-- Invalid config keys & values rejected without spawning subprocesses.
lastConfigArgv = nil
noctalia.state.set("pangolin.cmd", { action = "config_set", key = "session_cookie_name", value = "evil", scope = "global", requestId = "panel-bad1" })
Mock.assertEq(lastConfigArgv, nil, "disallowed config key blocked")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.invalid_config_key", "invalid key message")

noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.mtu", value = "100", scope = "global", requestId = "panel-bad2" })
Mock.assertEq(lastConfigArgv, nil, "out-of-range mtu blocked")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, false, "out-of-range mtu rejected")

noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.upstream_dns", value = "1.1.1.1;rm -rf /", scope = "global", requestId = "panel-bad3" })
Mock.assertEq(lastConfigArgv, nil, "unsafe upstream_dns blocked")

-- Terminal pickers for org and exit node (including hold-on-error suffix).
local HOLD_SUFFIX =
  '; rc=$?; if [ "$rc" -ne 0 ]; then printf \'\\nCommand exited with status %d. Press Enter to close...\' "$rc"; read -r _; fi'
Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "select_org", requestId = "panel-sel1" })
Mock.assertEq(Mock.runInTerminalCalls[1], "'pangolin' 'select' 'org'" .. HOLD_SUFFIX, "select_org terminal cmd")

noctalia.state.set("pangolin.cmd", { action = "select_exit_node", requestId = "panel-sel2" })
Mock.assertEq(Mock.runInTerminalCalls[2], "'pangolin' 'select' 'exit-node'" .. HOLD_SUFFIX, "select_exit_node terminal cmd")

-- 7. Security validation on hostnames, SSH users, and URLs.
Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "open_https", host = "bad;rm -rf /", requestId = "panel-sec1" })
Mock.assertEq(#Mock.runAsyncCalls, 0, "unsafe host blocked for open_https")

noctalia.state.set("pangolin.cmd", { action = "ssh", host = "demo-relay.example.com", user = "-oProxyCommand=x", requestId = "panel-sec4" })
Mock.assertEq(#Mock.runInTerminalCalls, 0, "unsafe ssh user blocked")

Mock.setConfig("dashboard_url", "file:///etc/passwd")
noctalia.state.set("pangolin.cmd", { action = "open_dashboard", requestId = "panel-sec5" })
Mock.assertEq(#Mock.runAsyncCalls, 0, "non-http dashboard URL blocked")
Mock.setConfig("dashboard_url", "")

-- 8. Org switch while connected keeps CLI auth orgId, clears stale aliases/config on failed probe,
--    and malformed status JSON after TTY down error never wedges actionBusy.
local secondAuth = "Status: logged in\n@ https://pangolin.example.com\n\nUser: user@example.com\nOrg ID: second-team\n"
local secondConfig = LIVE_CONFIG_JSON:gsub("example%-team", "second-team")
local failAuthedProbes = false
authStdout = secondAuth
Mock.setRunAsyncHandler(function(argv, cb)
  local key = argvKey(argv)
  if argv[1] == "/usr/bin/stat" or argv[1] == "/run/current-system/sw/bin/stat" then
    return handleStat(argv, cb)
  elseif argv[1] == "/usr/bin/readlink" or argv[1] == "/run/current-system/sw/bin/readlink" then
    return handleReadlink(argv, cb)
  elseif argv[1] == "/usr/bin/pkexec" then
    cb({ exitCode = 1, stdout = "", stderr = "open /dev/tty: no such device or address" })
    return true
  elseif argv[2] == "config" and argv[3] == "set" then
    lastConfigArgv = argv
    cb({ exitCode = 0, stdout = "ok", stderr = "" })
  elseif argv[2] == "status" and argv[3] == "--json" then
    if failAuthedProbes then
      cb({ exitCode = 0, stdout = "not-json", stderr = "" })
    else
      -- Running tunnel still reports old orgId ("example-team") while CLI auth switched to "second-team".
      cb({ exitCode = 0, stdout = CLI_STATUS_JSON, stderr = "" })
    end
  elseif argv[2] == "auth" and argv[3] == "status" then
    cb({ exitCode = 0, stdout = authStdout, stderr = "" })
  elseif argv[2] == "list" and argv[3] == "aliases" then
    if failAuthedProbes then
      cb({ exitCode = 1, stdout = "", stderr = "timeout" })
    else
      cb({ exitCode = 0, stdout = LIVE_ALIASES, stderr = "" })
    end
  elseif argv[2] == "config" and argv[3] == "effective" then
    if failAuthedProbes then
      cb({ exitCode = 1, stdout = "", stderr = "timeout" })
    else
      cb({ exitCode = 0, stdout = secondConfig, stderr = "" })
    end
  else
    handleComplete(argv, cb)
  end
  return true
end)
update()
snap = noctalia.state.get("pangolin.snapshot")
Mock.assertEq(snap.orgId, "second-team", "CLI auth orgId wins over stale connected tunnel orgId")
lastConfigArgv = nil
noctalia.state.set("pangolin.cmd", { action = "config_set", key = "up.mtu", value = "1410", scope = "org", orgId = "second-team", requestId = "panel-org-switch-connected" })
Mock.assertEq(table.concat(lastConfigArgv, " "), "pangolin config set up.mtu 1410 --org second-team", "org config_set works after switching org while connected")

-- Switching to third-team with failing aliases/config probes clears old org data (no leak).
authStdout = "Status: logged in\n@ https://pangolin.example.com\n\nUser: user@example.com\nOrg ID: third-team\n"
failAuthedProbes = true
update()
snap = noctalia.state.get("pangolin.snapshot")
Mock.assertEq(snap.orgId, "third-team", "switched to third-team")
Mock.assertEq(snap.aliasCount, 0, "stale aliases cleared on org switch when probe fails")
Mock.assertEq(snap.clientConfig.loaded, false, "stale clientConfig cleared on org switch when probe fails")

-- Delayed olm shutdown after Bubble Tea /dev/tty error retries status via update() and succeeds cleanly.
local downChecksRemaining = 2
local downStatusMode = "delayed"
Mock.setRunAsyncHandler(function(argv, cb)
  if argv[1] == "/usr/bin/stat" or argv[1] == "/run/current-system/sw/bin/stat" then
    return handleStat(argv, cb)
  elseif argv[1] == "/usr/bin/readlink" or argv[1] == "/run/current-system/sw/bin/readlink" then
    return handleReadlink(argv, cb)
  elseif argv[1] == "/usr/bin/pkexec" then
    cb({ exitCode = 1, stdout = "", stderr = "Error: could not open a new TTY: open /dev/tty: no such device or address" })
    return true
  elseif argv[2] == "status" and argv[3] == "--json" then
    if downStatusMode == "delayed" then
      if downChecksRemaining > 0 then
        downChecksRemaining -= 1
        cb({ exitCode = 0, stdout = CLI_STATUS_JSON, stderr = "" })
      else
        cb({ exitCode = 0, stdout = "No client is currently running\n", stderr = "" })
      end
    else
      cb({ exitCode = 0, stdout = "not-json", stderr = "" })
    end
  elseif argv[2] == "auth" and argv[3] == "status" then
    cb({ exitCode = 0, stdout = authStdout, stderr = "" })
  elseif argv[2] == "list" and argv[3] == "aliases" then
    cb({ exitCode = 0, stdout = LIVE_ALIASES, stderr = "" })
  elseif argv[2] == "config" and argv[3] == "effective" then
    cb({ exitCode = 0, stdout = secondConfig, stderr = "" })
  else
    handleComplete(argv, cb)
  end
  return true
end)
noctalia.state.set("pangolin.cmd", { action = "down", requestId = "panel-tty-delayed" })
Mock.assertEq(noctalia.state.get("pangolin.snapshot").busy, true, "waits while olm is still shutting down")
Mock.assertEq(Mock.getUpdateInterval(), 300, "polls status at 300ms while verifying shutdown")
update()
Mock.assertEq(noctalia.state.get("pangolin.snapshot").busy, true, "still waiting on second check")
update()
Mock.assertEq(noctalia.state.get("pangolin.snapshot").busy, false, "clears busy once olm stops")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, true, "delayed shutdown succeeds with no false TTY error")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.down", "delayed shutdown shows disconnected message")
Mock.assertEq(Mock.getUpdateInterval(), 10000, "restores normal refresh interval after shutdown verification")

-- An in-flight refresh completing mid-downVerify does not overwrite the 300ms poll interval.
local deferredAuthCb = nil
downChecksRemaining = 2
downStatusMode = "delayed"
Mock.setRunAsyncHandler(function(argv, cb)
  if argv[1] == "/usr/bin/stat" or argv[1] == "/run/current-system/sw/bin/stat" then
    return handleStat(argv, cb)
  elseif argv[1] == "/usr/bin/readlink" or argv[1] == "/run/current-system/sw/bin/readlink" then
    return handleReadlink(argv, cb)
  elseif argv[1] == "/usr/bin/pkexec" then
    cb({ exitCode = 1, stdout = "", stderr = "Error: could not open a new TTY: open /dev/tty: no such device or address" })
    return true
  elseif argv[2] == "status" and argv[3] == "--json" then
    if downChecksRemaining > 0 then
      downChecksRemaining -= 1
      cb({ exitCode = 0, stdout = CLI_STATUS_JSON, stderr = "" })
    else
      cb({ exitCode = 0, stdout = "No client is currently running\n", stderr = "" })
    end
  elseif argv[2] == "auth" and argv[3] == "status" then
    if deferredAuthCb == nil then
      deferredAuthCb = cb
    else
      cb({ exitCode = 0, stdout = authStdout, stderr = "" })
    end
  elseif argv[2] == "list" and argv[3] == "aliases" then
    cb({ exitCode = 0, stdout = LIVE_ALIASES, stderr = "" })
  elseif argv[2] == "config" and argv[3] == "effective" then
    cb({ exitCode = 0, stdout = secondConfig, stderr = "" })
  else
    handleComplete(argv, cb)
  end
  return true
end)
update() -- starts a background refreshAll() paused on auth status
Mock.assertEq(deferredAuthCb ~= nil, true, "background refresh paused mid-flight")
noctalia.state.set("pangolin.cmd", { action = "down", requestId = "panel-tty-inflight" })
Mock.assertEq(Mock.getUpdateInterval(), 300, "downVerify sets 300ms poll interval")
deferredAuthCb({ exitCode = 0, stdout = authStdout, stderr = "" })
Mock.assertEq(Mock.getUpdateInterval(), 300, "in-flight refresh completing mid-downVerify keeps 300ms interval")
update()
Mock.assertEq(noctalia.state.get("pangolin.snapshot").busy, false, "downVerify completes cleanly after in-flight refresh")
Mock.assertEq(Mock.getUpdateInterval(), 10000, "restores normal refresh interval once downVerify finishes")

-- Throwing json.decode inside verifyDownOnTtyErr exhausts retries cleanly and does not wedge actionBusy.
downStatusMode = "bad"
Mock.setRunAsyncHandler(function(argv, cb)
  if argv[1] == "/usr/bin/stat" or argv[1] == "/run/current-system/sw/bin/stat" then
    return handleStat(argv, cb)
  elseif argv[1] == "/usr/bin/readlink" or argv[1] == "/run/current-system/sw/bin/readlink" then
    return handleReadlink(argv, cb)
  elseif argv[1] == "/usr/bin/pkexec" then
    cb({ exitCode = 1, stdout = "", stderr = "Error: could not open a new TTY: open /dev/tty: no such device or address" })
    return true
  elseif argv[2] == "status" and argv[3] == "--json" then
    cb({ exitCode = 0, stdout = "not-json", stderr = "" })
  elseif argv[2] == "auth" and argv[3] == "status" then
    cb({ exitCode = 0, stdout = authStdout, stderr = "" })
  elseif argv[2] == "list" and argv[3] == "aliases" then
    cb({ exitCode = 0, stdout = LIVE_ALIASES, stderr = "" })
  elseif argv[2] == "config" and argv[3] == "effective" then
    cb({ exitCode = 0, stdout = secondConfig, stderr = "" })
  else
    handleComplete(argv, cb)
  end
  return true
end)
local realDecode = noctalia.json.decode
noctalia.json.decode = function() error("boom") end
noctalia.state.set("pangolin.cmd", { action = "down", requestId = "panel-tty-throw" })
for _ = 1, 11 do
  update()
end
noctalia.json.decode = realDecode
Mock.assertEq(noctalia.state.get("pangolin.snapshot").busy, false, "actionBusy cleared even if json.decode throws")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, false, "failed down reports error cleanly")

-- 8b. Pangolin Linux companion mode while signed out sets companionMode without false errors,
-- launches pangolin-client on login when installed, and reports companion notice when absent.
Mock.setCommandExists("pangolin-client", true)
Mock.setRunAsyncHandler(function(argv, cb)
  if argv[2] == "status" and argv[3] == "--json" then
    cb({
      exitCode = 1,
      stdout = "",
      stderr = "Error: Companion mode is enabled but the Pangolin Linux is not ready to use\nOpen Pangolin Linux and log in.\n",
    })
  elseif argv[2] == "auth" and argv[3] == "status" then
    cb({
      exitCode = 1,
      stdout = "Status: not logged in\nOpen Pangolin Linux to log in\nOr run 'pangolin companion disable' to use standalone CLI auth\n",
      stderr = "",
    })
  elseif argv[2] == "list" or argv[2] == "config" then
    cb({ exitCode = 1, stdout = "", stderr = "Status: not logged in\n" })
  else
    handleComplete(argv, cb)
  end
  return true
end)
Mock.resetCalls()
update()
snap = noctalia.state.get("pangolin.snapshot")
Mock.assertEq(snap.available, true, "companion mode logged out stays available")
Mock.assertEq(snap.loggedIn, false, "companion mode logged out sets loggedIn=false")
Mock.assertEq(snap.companionMode, true, "companion mode detected from CLI output")
Mock.assertEq(snap.error, "", "companion mode logged out does not surface false status error")

Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "login", requestId = "panel-comp-login" })
Mock.assertEq(#Mock.runInTerminalCalls, 0, "companion login does not open failing CLI terminal")
Mock.assertEq(Mock.runAsyncCalls[1].cmd[1], "pangolin-client", "companion login launches pangolin-client when installed")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, true, "companion login reports success")

Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "select_org", requestId = "panel-comp-org" })
Mock.assertEq(#Mock.runInTerminalCalls, 0, "companion mode blocks CLI select_org terminal")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, false, "companion select_org reports managed error")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.companion_auth_managed", "companion select_org message")

Mock.setCommandExists("pangolin-client", false)
update()
Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "login", requestId = "panel-comp-login-noclient" })
Mock.assertEq(#Mock.runInTerminalCalls, 0, "companion login without desktop client does not open failing CLI terminal")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, false, "companion login without client reports managed error")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.companion_auth_managed", "companion login message")
Mock.setCommandExists("pangolin-client", true)

-- 8c. Multi-account switching: headless switch when disconnected, disconnect-first when connected,
--     cancelled disconnect aborts switch, ambiguous same-host falls back to terminal, and URL validation.
local switchedAuth = "Status: logged in\n@ https://pangolin.other.example\n\nUser: other@other.example\nOrg ID: other-team\n"
local activeAuthForSwitch = LIVE_AUTH_OK
local switchConnected = false
local switchDownChecks = 0
local failPkexecDown = false
local switchReturnTtyErr = false
local selectAccountCalls = {}

Mock.setRunAsyncHandler(function(argv, cb)
  if argv[1] == "/usr/bin/stat" or argv[1] == "/run/current-system/sw/bin/stat" then
    return handleStat(argv, cb)
  elseif argv[1] == "/usr/bin/readlink" or argv[1] == "/run/current-system/sw/bin/readlink" then
    return handleReadlink(argv, cb)
  elseif argv[1] == "/usr/bin/pkexec" then
    if failPkexecDown then
      cb({ exitCode = 126, stdout = "", stderr = "Error executing command as another user: Request dismissed" })
    else
      switchConnected = false
      cb({ exitCode = 1, stdout = "", stderr = "open /dev/tty: no such device or address" })
    end
    return true
  elseif argv[2] == "select" and argv[3] == "account" then
    table.insert(selectAccountCalls, table.concat(argv, " "))
    if switchReturnTtyErr then
      cb({ exitCode = 1, stdout = "", stderr = "open /dev/tty: no such device or address" })
    else
      activeAuthForSwitch = switchedAuth
      cb({ exitCode = 0, stdout = "Switched\n", stderr = "" })
    end
    return true
  elseif argv[2] == "status" and argv[3] == "--json" then
    if switchDownChecks > 0 then
      switchDownChecks -= 1
      cb({ exitCode = 0, stdout = CLI_STATUS_JSON, stderr = "" })
    elseif switchConnected then
      cb({ exitCode = 0, stdout = CLI_STATUS_JSON, stderr = "" })
    else
      cb({ exitCode = 0, stdout = "No client is currently running\n", stderr = "" })
    end
  elseif argv[2] == "auth" and argv[3] == "status" then
    cb({ exitCode = 0, stdout = activeAuthForSwitch, stderr = "" })
  elseif argv[2] == "list" and argv[3] == "aliases" then
    cb({ exitCode = 0, stdout = LIVE_ALIASES, stderr = "" })
  elseif argv[2] == "config" and argv[3] == "effective" then
    cb({ exitCode = 0, stdout = LIVE_CONFIG_JSON, stderr = "" })
  else
    handleComplete(argv, cb)
  end
  return true
end)

update()
Mock.assertEq(noctalia.state.get("pangolin.snapshot").activeHost, "https://pangolin.example.com", "starts on first instance")

-- Invalid host URL / account name rejected cleanly.
Mock.resetCalls()
selectAccountCalls = {}
noctalia.state.set("pangolin.cmd", { action = "switch_account", host = "file:///etc/passwd", requestId = "panel-sw-bad1" })
Mock.assertEq(#selectAccountCalls, 0, "invalid account host blocked")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.invalid_account_host", "invalid host message")

noctalia.state.set("pangolin.cmd", { action = "switch_account", host = "https://pangolin.other.example", account = "-bad", requestId = "panel-sw-bad2" })
Mock.assertEq(#selectAccountCalls, 0, "invalid account name blocked")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.invalid_account", "invalid account message")

-- Disconnected headless switch runs unprivileged `pangolin select account --host ...` with no pkexec/terminal.
Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "switch_account", host = "https://pangolin.other.example/", requestId = "panel-sw-ok" })
Mock.assertEq(#selectAccountCalls, 1, "disconnected switch invokes select account once")
Mock.assertEq(selectAccountCalls[1], "pangolin select account --host https://pangolin.other.example", "exact normalized host argv")
Mock.assertEq(#Mock.runInTerminalCalls, 0, "headless switch opens no terminal")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, true, "disconnected switch ok")
Mock.assertEq(noctalia.state.get("pangolin.snapshot").activeHost, "https://pangolin.other.example", "snapshot updated to second instance")

-- Connected switch disconnects via pkexec + pollDownVerify FIRST, then switches account.
activeAuthForSwitch = LIVE_AUTH_OK
switchConnected = true
update()
Mock.assertEq(noctalia.state.get("pangolin.snapshot").connected, true, "connected on first instance")

selectAccountCalls = {}
switchDownChecks = 1
Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "switch_account", host = "https://pangolin.other.example", requestId = "panel-sw-conn" })
Mock.assertEq(#selectAccountCalls, 0, "waits for olm shutdown before switching account")
Mock.assertEq(noctalia.state.get("pangolin.snapshot").busy, true, "busy while waiting for disconnect before switch")
update() -- finishes pollDownVerify -> runs performSwitch -> refreshes
Mock.assertEq(#selectAccountCalls, 1, "runs select account once disconnect is verified")
Mock.assertEq(noctalia.state.get("pangolin.snapshot").busy, false, "busy cleared after disconnect+switch")
Mock.assertEq(noctalia.state.get("pangolin.snapshot").activeHost, "https://pangolin.other.example", "switched after disconnect")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, true, "connected switch succeeded")
Mock.assertEq(#Mock.notifications, 1, "single notification without duplicate disconnect toast")

-- Cancelled pkexec disconnect aborts account switch cleanly.
activeAuthForSwitch = LIVE_AUTH_OK
switchConnected = true
failPkexecDown = true
update()
selectAccountCalls = {}
noctalia.state.set("pangolin.cmd", { action = "switch_account", host = "https://pangolin.other.example", requestId = "panel-sw-cancel" })
Mock.assertEq(#selectAccountCalls, 0, "cancelled disconnect does not switch account")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, false, "cancelled disconnect reports error")
Mock.assertEq(noctalia.state.get("pangolin.snapshot").busy, false, "busy cleared on cancelled disconnect")
failPkexecDown = false
switchConnected = false
update()

-- Ambiguous same-host TTY error falls back to opening interactive `pangolin select account --host ...` in terminal.
switchReturnTtyErr = true
Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "switch_account", host = "https://pangolin.other.example", requestId = "panel-sw-tty" })
Mock.assertEq(#Mock.runInTerminalCalls, 1, "ambiguous host falls back to terminal picker")
Mock.assertEq(
  Mock.runInTerminalCalls[1],
  "'pangolin' 'select' 'account' '--host' 'https://pangolin.other.example'" .. HOLD_SUFFIX,
  "terminal fallback passes host filter"
)
switchReturnTtyErr = false

-- Interactive select_account opens terminal picker.
Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "select_account", requestId = "panel-sel-acct" })
Mock.assertEq(Mock.runInTerminalCalls[1], "'pangolin' 'select' 'account'" .. HOLD_SUFFIX, "select_account terminal cmd")

-- 9. Missing CLI path clears stale orgId/userEmail/version too.
Mock.setCommandExists("pangolin", false)
Mock.resetCalls()
onConfigChanged()
snap = noctalia.state.get("pangolin.snapshot")
Mock.assertEq(snap.installed, false, "missing CLI sets installed=false")
Mock.assertEq(snap.companionMode, false, "missing CLI clears companionMode")
Mock.assertEq(snap.activeHost, "", "missing CLI clears activeHost")
Mock.assertEq(#snap.accountHosts, 0, "missing CLI clears accountHosts")
Mock.assertEq(snap.orgId, "", "missing CLI clears stale orgId")
Mock.assertEq(snap.userEmail, "", "missing CLI clears stale userEmail")
Mock.assertEq(#Mock.runAsyncCalls, 0, "no subprocess spawned when CLI missing")

print("PASS: test_service")

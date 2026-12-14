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

-- 1. Startup probes ran on script load; verify all 4 used argv tables and respond with live data.
Mock.assertEq(#Mock.runAsyncCalls, 4, "initial poll launches 4 concurrent probes")
flushInitialCalls(function(key)
  if key == "pangolin status --json" then
    return { exitCode = 0, stdout = LIVE_STATUS_JSON, stderr = "" }
  elseif key == "pangolin auth status" then
    return { exitCode = 0, stdout = LIVE_AUTH_OK, stderr = "" }
  elseif key == "pangolin list aliases -L" then
    return { exitCode = 0, stdout = LIVE_ALIASES, stderr = "" }
  elseif key == "pangolin config effective --json" then
    return { exitCode = 0, stdout = LIVE_CONFIG_JSON, stderr = "" }
  end
  error("unexpected command: " .. key)
end)

local snap = noctalia.state.get("pangolin.snapshot")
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
Mock.assertEq(#Mock.runAsyncCalls, 2, "logged-out poll skips aliases and config probes")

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
  end
  return true
end)
update()
snap = noctalia.state.get("pangolin.snapshot")
Mock.assertEq(snap.loggedIn, true, "logged back in")
Mock.assertEq(snap.aliasCount, 3, "aliases fetched immediately on login")
Mock.assertEq(snap.clientConfig.loaded, true, "effective config fetched immediately on login")

-- 5. Standalone CLI elevation: pkexec uses fixed system PATH + trusted root-owned binary;
--    custom pangolin_bin is restricted to unprivileged actions and elevation = none.
local lastActionArgv = nil
local cliRunning = true
local statBehavior = "root_ok" -- "root_ok" | "nix_symlink" | "user_owned" | "group_writable"

local function handleStat(argv, cb)
  if statBehavior == "nix_symlink" then
    if argv[2] == "-L" then
      cb({ exitCode = 0, stdout = "0:555:directory\n0:555:regular file\n", stderr = "" })
    else
      cb({ exitCode = 0, stdout = "0:555:directory\n0:777:symbolic link\n", stderr = "" })
    end
  elseif statBehavior == "user_owned" then
    cb({ exitCode = 0, stdout = "0:755:directory\n1000:755:regular file\n", stderr = "" })
  elseif statBehavior == "group_writable" then
    cb({ exitCode = 0, stdout = "0:775:directory\n0:755:regular file\n", stderr = "" })
  else
    cb({ exitCode = 0, stdout = "0:755:directory\n0:755:regular file\n", stderr = "" })
  end
  return true
end

Mock.setRunAsyncHandler(function(argv, cb)
  local key = argvKey(argv)
  if argv[1] == "/usr/bin/stat" or argv[1] == "/run/current-system/sw/bin/stat" then
    return handleStat(argv, cb)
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
  "/usr/bin/pkexec /usr/bin/env SUDO_USER=dev HOME=/home/dev PATH=/run/current-system/sw/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /usr/bin/pangolin down",
  "pkexec uses fixed system PATH and trusted root-owned pangolin binary"
)
Mock.assertEq(noctalia.state.get("pangolin.result").ok, true, "down succeeds despite Bubble Tea /dev/tty error when tunnel stopped")
Mock.assertEq(noctalia.state.get("pangolin.result").message, "result.down", "down ok message")

Mock.setConfig("elevation", "sudo")
onIpc("up")
Mock.assertEq(table.concat(lastActionArgv, " "), "/usr/bin/sudo -n /usr/bin/pangolin up --silent", "sudo uses trusted absolute pangolin binary")

-- NixOS /run/current-system/sw/bin/pangolin root-owned symlink to root-owned store target is accepted.
Mock.setFileExists("/run/current-system/sw/bin/pangolin", true)
statBehavior = "nix_symlink"
Mock.setConfig("elevation", "pkexec")
onIpc("up")
Mock.assertEq(
  table.concat(lastActionArgv, " "),
  "/usr/bin/pkexec /usr/bin/env SUDO_USER=dev HOME=/home/dev PATH=/run/current-system/sw/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /run/current-system/sw/bin/pangolin up --silent",
  "NixOS system profile symlink accepted when root-owned"
)
Mock.setFileExists("/run/current-system/sw/bin/pangolin", false)

-- Non-root or group/world-writable candidate is rejected without invoking pkexec.
lastActionArgv = nil
statBehavior = "user_owned"
onIpc("up")
Mock.assertEq(lastActionArgv, nil, "non-root binary rejected before pkexec")
Mock.assertEq(noctalia.state.get("pangolin.result").ok, false, "untrusted binary returns error")
Mock.assertTrue(
  noctalia.state.get("pangolin.result").message:find("result.privileged_bin_untrusted", 1, true) ~= nil,
  "untrusted binary error message"
)

statBehavior = "group_writable"
onIpc("up")
Mock.assertEq(lastActionArgv, nil, "group-writable parent rejected before pkexec")

-- Missing system binary is rejected even when custom user pangolin_bin exists.
statBehavior = "root_ok"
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

-- Terminal pickers for org and exit node.
Mock.resetCalls()
noctalia.state.set("pangolin.cmd", { action = "select_org", requestId = "panel-sel1" })
Mock.assertEq(Mock.runInTerminalCalls[1], "'pangolin' 'select' 'org'", "select_org terminal cmd")

noctalia.state.set("pangolin.cmd", { action = "select_exit_node", requestId = "panel-sel2" })
Mock.assertEq(Mock.runInTerminalCalls[2], "'pangolin' 'select' 'exit-node'", "select_exit_node terminal cmd")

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

-- 8. Missing CLI path.
Mock.setCommandExists("pangolin", false)
Mock.resetCalls()
onConfigChanged()
snap = noctalia.state.get("pangolin.snapshot")
Mock.assertEq(snap.installed, false, "missing CLI sets installed=false")
Mock.assertEq(#Mock.runAsyncCalls, 0, "no subprocess spawned when CLI missing")

print("PASS: test_service")

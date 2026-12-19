--!nonstrict
-- Unit tests for pangolin/launcher.luau (/pg).

local function publish(overrides)
  local base = {
    installed = true,
    desktopClientInstalled = true,
    available = true,
    loading = false,
    connected = true,
    loggedIn = true,
    isDesktopAgent = true,
    orgId = "example-team",
    ipv4 = "100.90.128.4",
    dashboardUrl = "https://pangolin.example.com",
    onlineCount = 1,
    peerCount = 1,
    aliasCount = 3,
    peers = {
      {
        id = "5",
        name = "example-relay",
        connected = true,
        endpoint = "203.0.113.15:51820",
        isRelay = true,
        isLocal = false,
      },
    },
    aliases = {
      { host = "app.example.com", labels = { "web" } },
      { host = "git.example.com", labels = { "infra", "ssh" } },
      { host = "demo-relay.example.com", labels = {} },
    },
    error = "",
  }
  if type(overrides) == "table" then
    for k, v in pairs(overrides) do
      base[k] = v
    end
  end
  noctalia.state.set("pangolin.snapshot", base)
end

local function findById(rows, id)
  for _, row in ipairs(rows or {}) do
    if row.id == id then
      return row
    end
  end
  return nil
end

-- 1. Missing CLI state.
publish({ installed = false, available = false, connected = false })
onQuery("")
Mock.assertEq(#Mock.launcherResults, 1, "single missing row")
Mock.assertEq(Mock.launcherResults[1].title, "launcher.missing", "missing title")

-- 2. Empty query `/pg` shows live status summary, Disconnect action, quick actions, and aliases.
publish()
onQuery("")
Mock.assertEq(Mock.launcherResults[1].title, "launcher.status_connected", "status summary first")
Mock.assertTrue(findById(Mock.launcherResults, "act:down") ~= nil, "disconnect shown while connected")
Mock.assertTrue(findById(Mock.launcherResults, "act:up") == nil, "connect hidden while connected")
Mock.assertTrue(findById(Mock.launcherResults, "act:panel") ~= nil, "panel action present")
Mock.assertTrue(findById(Mock.launcherResults, "act:dashboard") ~= nil, "dashboard action present")
Mock.assertTrue(findById(Mock.launcherResults, "act:select-org") ~= nil, "select-org action present")
Mock.assertTrue(findById(Mock.launcherResults, "act:select-exit") ~= nil, "select-exit action present")
Mock.assertTrue(findById(Mock.launcherResults, "act:desktop-client") ~= nil, "desktop-client action present when desktop agent active")
Mock.assertTrue(findById(Mock.launcherResults, "act:reset-dns") ~= nil, "reset-dns action present")
Mock.assertTrue(findById(Mock.launcherResults, "copy:demo-relay.example.com") ~= nil, "alias present")

-- Disconnected shows Connect instead of Disconnect.
publish({ connected = false })
onQuery("")
Mock.assertTrue(findById(Mock.launcherResults, "act:up") ~= nil, "connect shown while disconnected")
Mock.assertTrue(findById(Mock.launcherResults, "act:down") == nil, "disconnect hidden while disconnected")

-- 3. Free-text fuzzy query `/pg demo-relay` ranks alias first and copies on activate.
publish()
onQuery("demo-relay")
Mock.assertTrue(#Mock.launcherResults >= 1, "fuzzy match returned rows")
Mock.assertEq(Mock.launcherResults[1].id, "copy:demo-relay.example.com", "alias ranked #1")
onActivate("copy:demo-relay.example.com")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "copy", "alias activation copies")
Mock.assertEq(noctalia.state.get("pangolin.cmd").text, "demo-relay.example.com", "copied host")

-- Peer match works too.
onQuery("example-relay")
Mock.assertEq(Mock.launcherResults[1].title, "example-relay", "peer matched")

-- 4. `/pg ssh <query>` filters aliases and launches SSH on activate.
onQuery("ssh git")
Mock.assertEq(#Mock.launcherResults, 1, "ssh filtered to 1 alias")
Mock.assertEq(Mock.launcherResults[1].id, "ssh:git.example.com", "ssh result id")
onActivate("ssh:git.example.com")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "ssh", "ssh activation")
Mock.assertEq(noctalia.state.get("pangolin.cmd").host, "git.example.com", "ssh host")

-- 5. `/pg open <query>` filters aliases and launches HTTPS on activate.
onQuery("open app")
Mock.assertEq(#Mock.launcherResults, 1, "open filtered to 1 alias")
Mock.assertEq(Mock.launcherResults[1].id, "open:app.example.com", "open result id")
onActivate("open:app.example.com")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "open_https", "open_https activation")
Mock.assertEq(noctalia.state.get("pangolin.cmd").host, "app.example.com", "open_https host")

-- 6. Navigation rows call launcher.setQuery cleanly.
Mock.resetCalls()
onActivate("nav:ssh")
Mock.assertEq(Mock.launcherSetQueryCalls[1], "ssh ", "nav:ssh sets query")
onActivate("nav:open")
Mock.assertEq(Mock.launcherSetQueryCalls[2], "open ", "nav:open sets query")

-- 7. Panel, reset-dns, dashboard, refresh activations.
onActivate("act:panel")
Mock.assertEq(Mock.toggledPanels[1], "bovf/pangolin:panel", "act:panel toggles panel")
onActivate("act:reset-dns")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "reset_dns", "act:reset-dns")
onActivate("act:dashboard")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "open_dashboard", "act:dashboard")
onActivate("act:select-org")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "select_org", "act:select-org")
onActivate("act:select-exit")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "select_exit_node", "act:select-exit")
onActivate("act:desktop-client")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "open_desktop_client", "act:desktop-client")

-- 8. Companion mode logged-out offers Open Pangolin Desktop Client instead of CLI login (no duplicate).
publish({ connected = false, loggedIn = false, companionMode = true, desktopClientInstalled = true })
onQuery("")
Mock.assertTrue(findById(Mock.launcherResults, "act:login") == nil, "CLI login hidden in companion mode when client installed")
local desktopCount = 0
for _, row in ipairs(Mock.launcherResults) do
  if row.id == "act:desktop-client" then
    desktopCount += 1
  end
end
Mock.assertEq(desktopCount, 1, "companion mode shows exactly one Open Desktop Client row")

-- 9. Multi-instance quick switch rows in launcher.
publish({
  connected = true,
  loggedIn = true,
  companionMode = false,
  isDesktopAgent = false,
  activeHost = "https://pangolin.owner-a.example",
  activeHostLabel = "pangolin.owner-a.example",
  accountHosts = {
    { url = "https://pangolin.owner-a.example", label = "pangolin.owner-a.example" },
    { url = "https://pangolin.owner-b.example", label = "pangolin.owner-b.example" },
  },
})
onQuery("")
Mock.assertTrue(findById(Mock.launcherResults, "acct:https://pangolin.owner-b.example") ~= nil, "inactive instance switch shown in launcher")
Mock.assertTrue(findById(Mock.launcherResults, "acct:https://pangolin.owner-a.example") == nil, "active instance omitted from switch rows")
Mock.assertTrue(findById(Mock.launcherResults, "act:select-account") ~= nil, "select-account action shown in launcher")

onActivate("acct:https://pangolin.owner-b.example")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "switch_account", "acct activation dispatches switch_account")
Mock.assertEq(noctalia.state.get("pangolin.cmd").host, "https://pangolin.owner-b.example", "acct activation passes host URL")

onActivate("act:select-account")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "select_account", "act:select-account dispatches select_account")

print("PASS: test_launcher")

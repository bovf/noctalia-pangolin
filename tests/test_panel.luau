--!nonstrict
-- Unit tests for pangolin/panel.luau.

local function publish(overrides)
  local base = {
    installed = true,
    desktopClientInstalled = true,
    available = true,
    loading = false,
    busy = false,
    connected = true,
    registered = true,
    terminated = false,
    loggedIn = true,
    version = "0.4.2",
    agent = "Pangolin Linux",
    isDesktopAgent = true,
    orgId = "example-team",
    userEmail = "user@example.com",
    dashboardUrl = "https://pangolin.example.com",
    ipv4 = "100.90.128.4",
    ipv4Addresses = { "100.90.128.4" },
    dnsServers = { "100.96.128.1" },
    routes = { "100.96.128.0/24", "100.90.128.0/24" },
    mtu = 1280,
    peers = {
      {
        id = "5",
        siteId = 5,
        name = "example-relay",
        connected = true,
        rtt = 12,
        endpoint = "203.0.113.15:51820",
        isRelay = true,
        isLocal = false,
      },
      {
        id = "6",
        siteId = 6,
        name = "office-direct",
        connected = true,
        rtt = 4,
        endpoint = "198.51.100.10:51820",
        isRelay = false,
        isLocal = false,
      },
    },
    onlineCount = 2,
    peerCount = 2,
    aliases = {
      { host = "app.example.com", labels = { "prod", "web" } },
      { host = "git.example.com", labels = { "infra", "ssh" } },
      { host = "demo-relay.example.com", labels = {} },
    },
    aliasCount = 3,
    clientConfig = {
      loaded = true,
      orgId = "example-team",
      serverSettings = "fetched",
      hasOrgOverrides = true,
      items = {
        ["up.override_dns"] = { key = "up.override_dns", effective = "true", source = "default", serverManaged = false },
        ["up.tunnel_dns"] = { key = "up.tunnel_dns", effective = "false", source = "global", serverManaged = false },
        ["up.prefer_local_routes"] = { key = "up.prefer_local_routes", effective = "true", source = "server", serverManaged = true },
        ["up.exit_node_takes_precedence"] = { key = "up.exit_node_takes_precedence", effective = "false", source = "default", serverManaged = false },
        ["up.mtu"] = { key = "up.mtu", effective = "1380", source = "org", serverManaged = false },
        ["up.upstream_dns"] = { key = "up.upstream_dns", effective = "1.1.1.1", source = "org", serverManaged = false },
        ["up.match_domains_dns"] = { key = "up.match_domains_dns", effective = "", source = "default", serverManaged = false },
        ["up.exit_node_resource_id"] = { key = "up.exit_node_resource_id", effective = "42", source = "selected", serverManaged = false },
      },
    },
    error = "",
    updatedAt = 1700000000,
    revision = 1,
  }
  if type(overrides) == "table" then
    for k, v in pairs(overrides) do
      base[k] = v
    end
  end
  noctalia.state.set("pangolin.snapshot", base)
end

local function hasLabelText(root, needle)
  local found = Mock.findNodes(root, function(n)
    return n.type == "label" and type(n.props.text) == "string" and n.props.text:find(needle, 1, true) ~= nil
  end)
  return #found > 0
end

-- 1. Open panel with live-shaped Desktop Client snapshot + Open Client button.
publish()
onOpen(nil)
Mock.assertTrue(Mock.panelRenderTree ~= nil, "panel rendered on open")
local icon = Mock.panelRenderTree.children[1].children[1]
Mock.assertEq(icon.type, "image", "panel header uses the Pangolin icon")
Mock.assertEq(icon.props.path, "icons/pangolin-dark.svg", "dark panel icon")
Mock.assertEq(icon.props.opacity, 1, "connected icon at full opacity")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "refresh", "onOpen triggers refresh")
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "example-team"), "org rendered")
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "panel.agent_desktop"), "Desktop Client badge rendered")

local openClientBtns = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.key == "open-desktop-client"
end)
Mock.assertEq(#openClientBtns, 1, "Open Client button shown for desktop agent")
onOpenDesktopClient()
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "open_desktop_client", "open_desktop_client dispatched")

-- 2. Search filtering with multi-term AND + !negation across host and labels.
onFilterChange("example !web")
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "git.example.com"), "non-excluded alias kept")
Mock.assertEq(hasLabelText(Mock.panelRenderTree, "app.example.com"), false, "!web excluded app.example.com")
onClearFilter()
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "app.example.com"), "clear filter restores all")

-- 3. Alias inline action closures (Copy, Open HTTPS, SSH).
local copyBtns = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.key == "copy-demo-relay.example.com"
end)
copyBtns[1].props.onClick()
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "copy", "copy action dispatched")

-- 4. Sites tab renders peers (Relay/Direct) + routes + DNS + version.
onTabSites()
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "example-relay"), "relay peer shown")
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "100.96.128.0/24"), "routes shown")

-- 5. Config tab: toggles, server-managed lock, scope switch, MTU/DNS save, org/exit pickers, reset org.
onTabConfig()
local overrideToggle = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "toggle" and n.props.key == "toggle-up.override_dns"
end)
Mock.assertEq(#overrideToggle, 1, "override_dns toggle rendered")
Mock.assertEq(overrideToggle[1].props.checked, true, "override_dns checked")
Mock.assertEq(overrideToggle[1].props.enabled, true, "override_dns editable")

local lockedToggle = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "toggle" and n.props.key == "toggle-up.prefer_local_routes"
end)
Mock.assertEq(#lockedToggle, 1, "prefer_local_routes toggle rendered")
Mock.assertEq(lockedToggle[1].props.enabled, false, "server-managed setting disabled")

onScopeOrg()
overrideToggle[1].props.onChange("false")
local cmd = noctalia.state.get("pangolin.cmd")
Mock.assertEq(cmd.action, "config_set", "toggle dispatches config_set")
Mock.assertEq(cmd.key, "up.override_dns", "config key")
Mock.assertEq(cmd.value, false, "config bool value")
Mock.assertEq(cmd.scope, "org", "uses selected org scope")
Mock.assertEq(cmd.orgId, "example-team", "passes intended orgId with org-scoped toggle")

onMtuChange("1400")
onSaveMtu()
cmd = noctalia.state.get("pangolin.cmd")
Mock.assertEq(cmd.key, "up.mtu", "mtu key")
Mock.assertEq(cmd.value, "1400", "mtu draft saved")
Mock.assertEq(cmd.scope, "org", "mtu keeps org scope")
Mock.assertEq(cmd.orgId, "example-team", "mtu passes intended orgId")

onUpstreamDnsChange("9.9.9.9")
onSaveUpstreamDns()
cmd = noctalia.state.get("pangolin.cmd")
Mock.assertEq(cmd.key, "up.upstream_dns", "upstream_dns key")
Mock.assertEq(cmd.value, "9.9.9.9", "upstream_dns saved")
Mock.assertEq(cmd.orgId, "example-team", "upstream_dns passes intended orgId")

onMatchDomainsChange("*.lab.local")
onSaveMatchDomains()
cmd = noctalia.state.get("pangolin.cmd")
Mock.assertEq(cmd.key, "up.match_domains_dns", "match_domains key")
Mock.assertEq(cmd.value, "*.lab.local", "match_domains saved")
Mock.assertEq(cmd.orgId, "example-team", "match_domains passes intended orgId")

onResetOrgConfig()
cmd = noctalia.state.get("pangolin.cmd")
Mock.assertEq(cmd.action, "config_reset", "config_reset dispatched")
Mock.assertEq(cmd.orgId, "example-team", "config_reset passes intended orgId")

-- Switching to a different org while clientConfig still carries the old orgId MUST hide the
-- config form behind loading, invalidate drafts, and block saves (never render blank inputs).
onMtuChange("1499")
onUpstreamDnsChange("8.8.8.8")
noctalia.state.set("pangolin.cmd", { action = "sentinel" })
publish({ orgId = "second-team" }) -- clientConfig.orgId is still "example-team"
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "panel.loading"), "mismatched clientConfig.orgId shows loading state")
onSaveMtu("1499")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "sentinel", "stale org mismatch blocks save")

-- Once second-team config arrives (even with identical effective values), write scope MUST stay
-- cleared (neither Global nor This org selected), drafts wiped, and saves blocked until explicit selection.
local secondCfg = {
  loaded = true,
  orgId = "second-team",
  serverSettings = "fetched",
  hasOrgOverrides = true,
  items = {
    ["up.override_dns"] = { key = "up.override_dns", effective = "true", source = "default", serverManaged = false },
    ["up.tunnel_dns"] = { key = "up.tunnel_dns", effective = "false", source = "global", serverManaged = false },
    ["up.prefer_local_routes"] = { key = "up.prefer_local_routes", effective = "true", source = "server", serverManaged = true },
    ["up.exit_node_takes_precedence"] = { key = "up.exit_node_takes_precedence", effective = "false", source = "default", serverManaged = false },
    ["up.mtu"] = { key = "up.mtu", effective = "1380", source = "org", serverManaged = false },
    ["up.upstream_dns"] = { key = "up.upstream_dns", effective = "1.1.1.1", source = "org", serverManaged = false },
    ["up.match_domains_dns"] = { key = "up.match_domains_dns", effective = "", source = "default", serverManaged = false },
    ["up.exit_node_resource_id"] = { key = "up.exit_node_resource_id", effective = "42", source = "selected", serverManaged = false },
  },
}
publish({ orgId = "second-team", clientConfig = secondCfg })

local globalScopeBtns = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.key == "scope-global"
end)
local orgScopeBtns = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.key == "scope-org"
end)
Mock.assertEq(globalScopeBtns[1].props.variant, "ghost", "org switch does NOT auto-select global scope")
Mock.assertEq(orgScopeBtns[1].props.variant, "ghost", "org switch clears org scope selection")
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "panel.config.scope_reselect"), "reselect scope notice shown")

local mtuSaveBtns = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.key == "save-up.mtu"
end)
Mock.assertEq(mtuSaveBtns[1].props.enabled, false, "save button disabled until scope explicitly selected")
local mtuInputs = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "input" and type(n.props.key) == "string" and n.props.key:find("cfg-up.mtu-", 1, true) == 1
end)
Mock.assertEq(mtuInputs[1].props.enabled, false, "input disabled until scope explicitly selected")
Mock.assertTrue(mtuInputs[1].props.value ~= "1499", "stale org draft invalidated immediately")

-- Even if a save or toggle callback fires before scope re-selection, NO config_set may be emitted.
onSaveMtu("1499")
onSaveUpstreamDns()
overrideToggle[1].props.onChange("true")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "sentinel", "invalidated scope blocks all config_set writes")

-- Explicitly choosing Global re-enables saving and does NOT retain the invalidated 1499 org draft.
onScopeGlobal()
globalScopeBtns = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.key == "scope-global"
end)
Mock.assertEq(globalScopeBtns[1].props.variant, "primary", "explicit Global click activates global scope")
onSaveMtu()
cmd = noctalia.state.get("pangolin.cmd")
Mock.assertEq(cmd.action, "config_set", "explicit global save dispatches config_set")
Mock.assertEq(cmd.scope, "global", "explicit global scope used")
Mock.assertTrue(cmd.value ~= "1499", "invalidated org draft is never saved globally")
Mock.assertEq(cmd.orgId, nil, "global save omits orgId")

-- Explicitly choosing This org pins the new active orgId, and switching directly to another org
-- with identical effective values ALSO clears scope and drafts.
onScopeOrg()
onSaveMtu("1440")
cmd = noctalia.state.get("pangolin.cmd")
Mock.assertEq(cmd.scope, "org", "explicit re-select enables org scope for new org")
Mock.assertEq(cmd.orgId, "second-team", "new orgId attached")
Mock.assertEq(cmd.value, "1440", "fresh draft saved")

-- Clearing orgId while in org scope hides the org button, invalidates drafts, and blocks saves until explicit Global selection.
onMtuChange("1488")
noctalia.state.set("pangolin.cmd", { action = "sentinel-cleared" })
publish({ orgId = "", clientConfig = { loaded = true, orgId = "", serverSettings = "none", hasOrgOverrides = false, items = secondCfg.items } })
orgScopeBtns = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.key == "scope-org"
end)
Mock.assertEq(#orgScopeBtns, 0, "org scope button hidden when orgId is empty")
onScopeOrg()
onSaveMtu("1488")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "sentinel-cleared", "cleared org blocks save until Global explicitly selected")

onScopeGlobal()
onSaveMtu("1450")
cmd = noctalia.state.get("pangolin.cmd")
Mock.assertEq(cmd.action, "config_set", "explicit Global click after org clear re-enables save")
Mock.assertEq(cmd.scope, "global", "explicit global save after org clear")
Mock.assertEq(cmd.orgId, nil, "global save after org clear omits orgId")
publish({ orgId = "example-team" })

onSelectOrg()
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "select_org", "select_org dispatched")

onSelectExitNode()
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "select_exit_node", "select_exit_node dispatched")

onSelectAccount()
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "select_account", "select_account dispatched")

-- 5b. Multi-account host pills + same-org account switch invalidates configScope and drafts.
local sharedCfg = {
  loaded = true,
  orgId = "shared-org",
  serverSettings = "fetched",
  hasOrgOverrides = false,
  items = secondCfg.items,
}
publish({
  isDesktopAgent = false,
  companionMode = false,
  activeHost = "https://pangolin.owner-a.example",
  activeHostLabel = "pangolin.owner-a.example",
  userEmail = "alex@owner-a.example",
  orgId = "shared-org",
  clientConfig = sharedCfg,
  accountHosts = {
    { url = "https://pangolin.owner-a.example", label = "pangolin.owner-a.example" },
  },
})
local switcherRows = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.props.key == "account-switcher-row"
end)
Mock.assertEq(#switcherRows, 0, "single logged-in instance hides host switcher pills")

publish({
  isDesktopAgent = false,
  companionMode = false,
  activeHost = "https://pangolin.owner-a.example",
  activeHostLabel = "pangolin.owner-a.example",
  userEmail = "alex@owner-a.example",
  orgId = "shared-org",
  clientConfig = sharedCfg,
  accountHosts = {
    { url = "https://pangolin.owner-a.example", label = "pangolin.owner-a.example" },
    { url = "https://pangolin.owner-b.example", label = "pangolin.owner-b.example" },
  },
})
local pillA = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.key == "acct-host-https://pangolin.owner-a.example"
end)
local pillB = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.key == "acct-host-https://pangolin.owner-b.example"
end)
Mock.assertEq(#pillA, 1, "active host pill rendered")
Mock.assertEq(pillA[1].props.enabled, false, "active host pill disabled")
Mock.assertEq(#pillB, 1, "inactive host pill rendered")
Mock.assertEq(pillB[1].props.enabled, true, "inactive host pill clickable")
pillB[1].props.onClick()
cmd = noctalia.state.get("pangolin.cmd")
Mock.assertEq(cmd.action, "switch_account", "clicking inactive host pill dispatches switch_account")
Mock.assertEq(cmd.host, "https://pangolin.owner-b.example", "switch_account passes target host URL")

-- Switching to owner-b with the SAME orgId ("shared-org") invalidates configScope and wipes drafts.
onScopeOrg()
onMtuChange("1466")
noctalia.state.set("pangolin.cmd", { action = "sentinel-acct" })
publish({
  isDesktopAgent = false,
  companionMode = false,
  activeHost = "https://pangolin.owner-b.example",
  activeHostLabel = "pangolin.owner-b.example",
  userEmail = "alex@owner-b.example",
  orgId = "shared-org",
  clientConfig = sharedCfg,
  accountHosts = {
    { url = "https://pangolin.owner-a.example", label = "pangolin.owner-a.example" },
    { url = "https://pangolin.owner-b.example", label = "pangolin.owner-b.example" },
  },
})
onSaveMtu("1466")
Mock.assertEq(noctalia.state.get("pangolin.cmd").action, "sentinel-acct", "account switch with same orgId blocks save until scope re-selected")
local acctReselectNotice = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "label" and n.props.key == "scope-reselect-notice"
end)
Mock.assertEq(#acctReselectNotice, 1, "same-org account switch shows scope reselect notice")
local mtuInputsAfterAcctSwitch = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "input" and type(n.props.key) == "string" and n.props.key:sub(1, 11) == "cfg-up.mtu-"
end)
Mock.assertEq(#mtuInputsAfterAcctSwitch, 1, "MTU input rendered after same-org account switch")
Mock.assertEq(mtuInputsAfterAcctSwitch[1].props.value, "1380", "same-org account switch wipes unsaved MTU draft")

-- Config tab includes Switch Account and Add Account buttons.
local switchAcctBtn = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.key == "btn-select-account"
end)
local addAcctBtn = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.key == "btn-add-account"
end)
Mock.assertEq(#switchAcctBtn, 1, "Config tab shows Switch Account button")
Mock.assertEq(switchAcctBtn[1].props.enabled, true, "Switch Account button enabled in standalone mode")
Mock.assertEq(#addAcctBtn, 1, "Config tab shows Add Account button")
Mock.assertEq(addAcctBtn[1].props.enabled, true, "Add Account button enabled in standalone mode")

-- 6. Feedback bar, Settings, Close, Logged-out & Missing CLI states.
noctalia.state.set("pangolin.result", { requestId = "panel-99", ok = true, message = "Saved up.mtu" })
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "Saved up.mtu"), "feedback bar displays result")

onSettings()
Mock.assertEq(Mock.settingsOpened, 1, "settings button opens plugin settings")
onCloseClicked()
Mock.assertEq(Mock.panelClosed, 1, "close button closes panel")

onOpen(nil)
Mock.darkMode = false
publish({ loggedIn = false, connected = false, aliases = {}, aliasCount = 0 })
icon = Mock.panelRenderTree.children[1].children[1]
Mock.assertEq(icon.props.path, "icons/pangolin-light.svg", "light panel icon")
Mock.assertEq(icon.props.opacity, 0.7, "disconnected icon is dimmed")
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "panel.logged_out_title"), "logged out card shown")
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "panel.logged_out_body"), "standalone logged out body shown")

publish({ loggedIn = false, connected = false, companionMode = true, desktopClientInstalled = true, aliases = {}, aliasCount = 0 })
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "panel.companion_logged_out_body"), "companion logged out body shown")
local openClientBtns = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.onClick == "onOpenDesktopClient"
end)
local cliLoginBtns = Mock.findNodes(Mock.panelRenderTree, function(n)
  return n.type == "button" and n.props.onClick == "onLogin"
end)
Mock.assertEq(#openClientBtns, 1, "companion logged out shows Open Client button")
Mock.assertEq(#cliLoginBtns, 0, "companion logged out hides CLI Log In button")

publish({ installed = false, available = false, connected = false, loggedIn = false })
Mock.assertTrue(hasLabelText(Mock.panelRenderTree, "panel.missing_title"), "missing CLI card shown")

onClose()
print("PASS: test_panel")

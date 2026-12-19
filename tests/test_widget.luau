--!nonstrict
-- Unit tests for pangolin/widget.luau.

local function publish(overrides)
  local base = {
    installed = true,
    available = true,
    loading = false,
    connected = true,
    loggedIn = true,
    isDesktopAgent = true,
    orgId = "example-team",
    ipv4 = "100.90.128.4",
    onlineCount = 1,
    peerCount = 2,
    aliasCount = 4,
    error = "",
  }
  if type(overrides) == "table" then
    for k, v in pairs(overrides) do
      base[k] = v
    end
  end
  noctalia.state.set("pangolin.snapshot", base)
end

-- 1. Connected horizontal bar with counts and primary dot.
Mock.setVertical(false)
Mock.setConfig("show_counts", true)
Mock.setConfig("hide_when_healthy", false)
Mock.setConfig("flag_problem", false)
publish()

Mock.assertEq(Mock.barVisible, true, "visible by default")
Mock.assertEq(Mock.barRenderTree.type, "row", "horizontal uses ui.row")
local icon = Mock.barRenderTree.children[1]
Mock.assertEq(icon.type, "image", "bar starts with the Pangolin icon")
Mock.assertEq(icon.props.path, "icons/pangolin-dark.svg", "dark bar icon")
Mock.assertEq(icon.props.opacity, 1, "connected icon at full opacity")
local labels = Mock.findNodes(Mock.barRenderTree, function(n) return n.type == "label" end)
Mock.assertEq(#labels, 1, "peer count label rendered")
Mock.assertEq(labels[1].props.text, "1/2", "peer count text")
local boxes = Mock.findNodes(Mock.barRenderTree, function(n) return n.type == "box" end)
Mock.assertEq(#boxes, 1, "status dot rendered")
Mock.assertEq(boxes[1].props.fill, "primary", "connected dot uses primary")

-- Multi-row tooltip check.
Mock.assertEq(type(Mock.barTooltip), "table", "tooltip is table of rows")
Mock.assertEq(#Mock.barTooltip, 5, "5 tooltip rows when connected with all fields")
Mock.assertTrue(Mock.barTooltip[1].value:find("agent_desktop", 1, true) ~= nil, "desktop badge in tooltip")
Mock.assertEq(Mock.barTooltip[2].value, "example-team", "org tooltip")
Mock.assertEq(Mock.barTooltip[3].value, "100.90.128.4", "ip tooltip")
Mock.assertEq(Mock.barTooltip[4].value, "1/2", "peers tooltip")
Mock.assertEq(Mock.barTooltip[5].value, "4", "resources tooltip")

-- 2. Vertical bar + show_counts=false (via onConfigChanged for instant update).
Mock.setVertical(true)
Mock.darkMode = false
Mock.setConfig("show_counts", false)
onConfigChanged()
Mock.assertEq(Mock.barRenderTree.type, "column", "vertical uses ui.column")
Mock.assertEq(Mock.barRenderTree.children[1].props.path, "icons/pangolin-light.svg", "light bar icon")
labels = Mock.findNodes(Mock.barRenderTree, function(n) return n.type == "label" end)
Mock.assertEq(#labels, 0, "counts hidden when show_counts=false")

-- 3. hide_when_healthy hides while connected, shows while disconnected, restores when turned off.
Mock.setConfig("hide_when_healthy", true)
update()
Mock.assertEq(Mock.barVisible, false, "hidden when healthy")

publish({ connected = false, ipv4 = "", onlineCount = 0 })
Mock.assertEq(Mock.barVisible, true, "visible when disconnected")
Mock.assertTrue(Mock.barRenderTree.children[1].props.opacity < 1, "disconnected icon is dimmed")
boxes = Mock.findNodes(Mock.barRenderTree, function(n) return n.type == "box" end)
Mock.assertEq(boxes[1].props.fill, "on_surface_variant", "neutral dot when flag_problem=false")

-- 4. flag_problem=true tints status dot error when disconnected.
Mock.setConfig("flag_problem", true)
update()
boxes = Mock.findNodes(Mock.barRenderTree, function(n) return n.type == "box" end)
Mock.assertEq(boxes[1].props.fill, "error", "error dot when flag_problem=true and disconnected")

-- Reconnecting restores primary dot and re-hides under hide_when_healthy, then setting off shows again.
publish({ connected = true })
Mock.assertEq(Mock.barVisible, false, "re-hidden when healthy again")
Mock.setConfig("hide_when_healthy", false)
update()
Mock.assertEq(Mock.barVisible, true, "visible restored when hide_when_healthy disabled")

-- 5. Missing CLI tooltip & error dot when flag_problem=true.
publish({ installed = false, available = false, connected = false, error = "missing" })
Mock.assertEq(#Mock.barTooltip, 1, "missing CLI single tooltip row")
Mock.assertEq(Mock.barTooltip[1].value, "tooltip.missing", "missing tooltip text")

-- 6. Click handlers.
Mock.resetCalls()
onClick()
Mock.assertEq(Mock.toggledPanels[1], "bovf/pangolin:panel", "left click toggles panel")

onRightClick()
local cmd = noctalia.state.get("pangolin.cmd")
Mock.assertEq(cmd.action, "refresh", "right click dispatches refresh")
Mock.assertEq(#Mock.notifications, 1, "right click notifies refresh")

-- 7. Multi-instance tooltip shows active instance row when >1 host is logged in.
publish({
  activeHostLabel = "pangolin.owner-a.example",
  accountHosts = {
    { url = "https://pangolin.owner-a.example", label = "pangolin.owner-a.example" },
    { url = "https://pangolin.owner-b.example", label = "pangolin.owner-b.example" },
  },
})
Mock.assertEq(#Mock.barTooltip, 6, "6 tooltip rows when >1 instance is logged in")
Mock.assertEq(Mock.barTooltip[2].key, "tooltip.instance", "instance row key in tooltip")
Mock.assertEq(Mock.barTooltip[2].value, "pangolin.owner-a.example", "instance row value in tooltip")

print("PASS: test_widget")

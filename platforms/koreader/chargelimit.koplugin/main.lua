local ButtonDialog = require("ui/widget/buttondialog")
local Dispatcher = require("dispatcher")
local Heatmap = require("heatmap")
local InfoMessage = require("ui/widget/infomessage")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local T = require("ffi/util").template

local ACTIONS_CANDIDATES = {
    "/usr/local/chargelimit/actions.sh",
    "/var/local/chargelimit/actions.sh",
    "/mnt/us/extensions/chargelimit/runtime/actions.sh",
}

local VALID_ACTIONS = {
    status = true,
    toggle = true,
    limit = true,
    ["limit-off"] = true,
    ["limit-70"] = true,
    ["limit-80"] = true,
    ["limit-90"] = true,
    start = true,
    ["start-on"] = true,
    ["start-off"] = true,
    full = true,
    activity = true,
    history = true,
    diagnose = true,
    labels = true,
}

local ChargeLimit = WidgetContainer:extend{
    name = "chargelimit",
}

local function findActionsScript()
    local env_path = os.getenv("CHARGELIMIT_ACTIONS")
    if env_path and env_path ~= "" and lfs.attributes(env_path, "mode") == "file" then
        return env_path
    end
    for _i, path in ipairs(ACTIONS_CANDIDATES) do
        if lfs.attributes(path, "mode") == "file" then
            return path
        end
    end
    return nil
end

local function trim(s)
    return (s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function runAction(action)
    if not VALID_ACTIONS[action] then
        return nil, _("Unknown Charge Limit action.")
    end
    local script = findActionsScript()
    if not script then
        return nil, _("Charge Limit is not installed on this device.")
    end
    local quoted = "'" .. script:gsub("'", "'\\''") .. "'"
    local handle = io.popen("sh " .. quoted .. " " .. action .. " 2>&1")
    if not handle then
        return nil, _("Failed to run Charge Limit.")
    end
    local out = handle:read("*a") or ""
    handle:close()
    return trim(out)
end

local function readLabels()
    local out, err = runAction("labels")
    if not out then
        return nil, err
    end
    local state = {}
    for line in out:gmatch("[^\r\n]+") do
        local k, v = line:match("^([^=]+)=(.*)$")
        if k then
            state[k] = v
        end
    end
    state.enabled = state.enabled_value == "1"
    state.start = state.start_value == "1"
    state.limit = state.limit_value or "80"
    state.full = type(state.full) == "string" and state.full:find("cancel", 1, true) ~= nil
    return state
end

function ChargeLimit:init()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function ChargeLimit:onDispatcherRegisterActions()
    Dispatcher:registerAction("charge_limit_panel", {
        category = "none",
        event = "ShowChargeLimitPanel",
        title = _("Charge Limit: control panel"),
        general = true,
    })
    Dispatcher:registerAction("charge_limit_status", {
        category = "none",
        event = "ShowChargeLimitStatus",
        title = _("Charge Limit: show status"),
        general = true,
    })
    Dispatcher:registerAction("charge_limit_toggle", {
        category = "none",
        event = "ToggleChargeLimit",
        title = _("Charge Limit: toggle on/off"),
        general = true,
    })
    Dispatcher:registerAction("charge_limit_heatmap", {
        category = "none",
        event = "ShowChargeLimitHeatmap",
        title = _("Charge Limit: 7-day heatmap"),
        general = true,
    })
end

function ChargeLimit:onShowChargeLimitHeatmap()
    self:showHeatmap()
    return true
end

function ChargeLimit:onShowChargeLimitPanel()
    self:showControlPanel()
    return true
end

function ChargeLimit:onShowChargeLimitStatus()
    self:showTextResult(_("Charge Limit Status"), "status")
    return true
end

function ChargeLimit:onToggleChargeLimit()
    local out, err = runAction("toggle")
    UIManager:show(InfoMessage:new{
        text = out ~= "" and out or err,
        timeout = 3,
    })
    return true
end

function ChargeLimit:showHeatmap()
    local out, err = runAction("history")
    if out == nil then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    local dialog = Heatmap.buildDialog(out, function()
        self:showHeatmap()
    end)
    UIManager:show(dialog)
end

function ChargeLimit:showTextResult(title, action)
    local out, err = runAction(action)
    local text = (out and out ~= "") and out or err or _("No output.")
    UIManager:show(TextViewer:new{
        title = title,
        text = text,
    })
end

function ChargeLimit:closeControlPanel()
    if self._panel then
        UIManager:close(self._panel)
        self._panel = nil
    end
end

function ChargeLimit:showControlPanel()
    self:closeControlPanel()

    local state, err = readLabels()
    if not state then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    local status_text = runAction("status") or ""

    local function runAndRefresh(action)
        runAction(action)
        self:showControlPanel()
    end

    local function limitLabel(pct)
        local active = state.enabled and state.limit == pct
        return active and ("✓ " .. pct .. "%") or (pct .. "%")
    end

    local off_label = (not state.enabled) and _("✓ Off") or _("Off")
    local start_label = state.start and _("Startup: On") or _("Startup: Off")
    local full_label = state.full and _("Cancel full charge") or _("Full charge once")

    self._panel = ButtonDialog:new{
        title = _("Charge Limit") .. "\n\n" .. status_text,
        buttons = {
            {
                {
                    text = off_label,
                    callback = function() runAndRefresh("limit-off") end,
                },
                {
                    text = limitLabel("70"),
                    callback = function() runAndRefresh("limit-70") end,
                },
                {
                    text = limitLabel("80"),
                    callback = function() runAndRefresh("limit-80") end,
                },
                {
                    text = limitLabel("90"),
                    callback = function() runAndRefresh("limit-90") end,
                },
            },
            {
                {
                    text = start_label,
                    callback = function() runAndRefresh("start") end,
                },
                {
                    text = full_label,
                    enabled = state.enabled,
                    callback = function() runAndRefresh("full") end,
                },
            },
            {
                {
                    text = _("Activity"),
                    callback = function()
                        self:closeControlPanel()
                        self:showTextResult(_("Charge Activity"), "activity")
                    end,
                },
                {
                    text = _("Heatmap"),
                    callback = function()
                        self:closeControlPanel()
                        self:showHeatmap()
                    end,
                },
                {
                    text = _("Diagnostics"),
                    callback = function()
                        self:closeControlPanel()
                        self:showTextResult(_("Charge Diagnostics"), "diagnose")
                    end,
                },
                {
                    text = _("Refresh"),
                    callback = function() self:showControlPanel() end,
                },
                {
                    text = _("Close"),
                    callback = function() self:closeControlPanel() end,
                },
            },
        },
    }
    UIManager:show(self._panel)
end

function ChargeLimit:addToMainMenu(menu_items)
    local function buildLimitSubmenu()
        local function makeLimitItem(label, action, is_checked)
            return {
                text = label,
                radio = true,
                checked_func = is_checked,
                callback = function()
                    local out, err = runAction(action)
                    UIManager:show(InfoMessage:new{
                        text = out ~= "" and out or err,
                        timeout = 2,
                    })
                end,
            }
        end
        return {
            makeLimitItem(_("Off (charge to 100%)"), "limit-off", function()
                local s = readLabels()
                return s ~= nil and not s.enabled
            end),
            makeLimitItem("70%", "limit-70", function()
                local s = readLabels()
                return s ~= nil and s.enabled and s.limit == "70"
            end),
            makeLimitItem("80%", "limit-80", function()
                local s = readLabels()
                return s ~= nil and s.enabled and s.limit == "80"
            end),
            makeLimitItem("90%", "limit-90", function()
                local s = readLabels()
                return s ~= nil and s.enabled and s.limit == "90"
            end),
        }
    end

    menu_items.charge_limit = {
        text = _("Charge Limit"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("Control panel"),
                callback = function()
                    self:showControlPanel()
                end,
            },
            {
                text = _("Charge status"),
                callback = function()
                    self:showTextResult(_("Charge Limit Status"), "status")
                end,
            },
            {
                text_func = function()
                    local s = readLabels()
                    if not s then return _("Limit (not installed)") end
                    if not s.enabled then return _("Limit: Off") end
                    return T(_("Limit: %1%"), s.limit)
                end,
                sub_item_table_func = buildLimitSubmenu,
            },
            {
                text = _("On at restart"),
                checked_func = function()
                    local s = readLabels()
                    return s ~= nil and s.start
                end,
                callback = function()
                    local out, err = runAction("start")
                    UIManager:show(InfoMessage:new{
                        text = out ~= "" and out or err,
                        timeout = 2,
                    })
                end,
            },
            {
                text = _("Full charge once"),
                enabled_func = function()
                    local s = readLabels()
                    return s ~= nil and s.enabled
                end,
                checked_func = function()
                    local s = readLabels()
                    return s ~= nil and s.full
                end,
                callback = function()
                    local out, err = runAction("full")
                    UIManager:show(InfoMessage:new{
                        text = out ~= "" and out or err,
                        timeout = 3,
                    })
                end,
            },
            {
                text = _("Charge activity"),
                separator = true,
                callback = function()
                    self:showTextResult(_("Charge Activity"), "activity")
                end,
            },
            {
                text = _("7-day battery heatmap"),
                callback = function()
                    self:showHeatmap()
                end,
            },
            {
                text = _("Charge diagnostics"),
                callback = function()
                    self:showTextResult(_("Charge Diagnostics"), "diagnose")
                end,
            },
        },
    }
end

return ChargeLimit

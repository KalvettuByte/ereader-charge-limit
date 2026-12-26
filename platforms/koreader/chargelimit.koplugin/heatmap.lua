local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local _ = require("gettext")
local T = require("ffi/util").template

local Screen = Device.screen

local Heatmap = {}

-- Priority order when multiple samples occur in the same hour.
local STATE_PRIORITY = {
    idle = 1,
    holding = 2,
    charging = 3,
}

local function classifyState(plugged, charging_enabled)
    if plugged == 1 and charging_enabled == 1 then
        return "charging"
    elseif plugged == 1 and charging_enabled == 0 then
        return "holding"
    end
    return "idle"
end

function Heatmap.parseHistory(text, now_ts)
    local now = now_ts or os.time()
    local days = {}
    local by_date = {}

    local t_now = os.date("*t", now)
    local midnight = os.time({
        year = t_now.year,
        month = t_now.month,
        day = t_now.day,
        hour = 12,
        min = 0,
        sec = 0,
    })

    for offset = 6, 0, -1 do
        local ts = midnight - offset * 86400
        local date_str = os.date("%Y-%m-%d", ts)
        local label = offset == 0 and _("Today") or os.date("%a %d", ts)
        local row = {
            date = date_str,
            label = label,
            hours = {},
            min_cap = nil,
            max_cap = nil,
        }
        days[#days + 1] = row
        by_date[date_str] = row
    end

    local total_samples = 0
    local charging_hours = 0
    local holding_hours = 0

    for line in (text or ""):gmatch("[^\r\n]+") do
        local _ts, date_str, hh_s, cap_s, plug_s, chg_s =
            line:match("^(%d+)%s+(%d%d%d%d%-%d%d%-%d%d)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%d+)")
        if date_str and by_date[date_str] then
            local row = by_date[date_str]
            local hour = tonumber(hh_s)
            local cap = tonumber(cap_s)
            local plugged = tonumber(plug_s)
            local chg = tonumber(chg_s)
            if hour and hour >= 0 and hour <= 23 and cap and plugged and chg then
                total_samples = total_samples + 1
                local st = classifyState(plugged, chg)
                local prev = row.hours[hour]
                if not prev or STATE_PRIORITY[st] > STATE_PRIORITY[prev] then
                    row.hours[hour] = st
                end
                if not row.min_cap or cap < row.min_cap then row.min_cap = cap end
                if not row.max_cap or cap > row.max_cap then row.max_cap = cap end
            end
        end
    end

    for _i, row in ipairs(days) do
        for h = 0, 23 do
            if row.hours[h] == "charging" then
                charging_hours = charging_hours + 1
            elseif row.hours[h] == "holding" then
                holding_hours = holding_hours + 1
            end
        end
    end

    return {
        days = days,
        total_samples = total_samples,
        charging_hours = charging_hours,
        holding_hours = holding_hours,
    }
end

local STATE_COLORS = {
    charging = Blitbuffer.COLOR_BLACK,
    holding = Blitbuffer.COLOR_DARK_GRAY,
    idle = Blitbuffer.COLOR_GRAY_E,
}

local function makeLegendSwatch(state, label)
    local box_sz = Screen:scaleBySize(14)
    local swatch = Widget:new{
        dimen = Geom:new{ w = box_sz, h = box_sz },
    }
    function swatch:paintTo(bb, x, y)
        local bg = STATE_COLORS[state] or Blitbuffer.COLOR_WHITE
        bb:paintRect(x, y, box_sz, box_sz, bg)
        bb:paintBorder(x, y, box_sz, box_sz, Screen:scaleBySize(1), Blitbuffer.COLOR_DARK_GRAY, 0)
    end
    return HorizontalGroup:new{
        align = "center",
        swatch,
        HorizontalSpan:new{ width = Screen:scaleBySize(5) },
        TextWidget:new{
            text = label,
            face = Font:getFace("smallinfofont", 14),
        },
    }
end

function Heatmap.buildDialog(history_text, on_refresh)
    local data = Heatmap.parseHistory(history_text)
    local screen_w = Screen:getWidth()
    local dialog_w = math.min(Screen:scaleBySize(540), math.floor(screen_w * 0.92))
    local pad_h = Screen:scaleBySize(14)
    local inner_w = dialog_w - pad_h * 2
    local label_w = Screen:scaleBySize(78)
    local range_w = Screen:scaleBySize(74)
    local grid_w = inner_w - label_w - range_w
    local cell_gap = Screen:scaleBySize(2)
    local cell_w = math.max(Screen:scaleBySize(6), math.floor((grid_w - 23 * cell_gap) / 24))
    local cell_h = Screen:scaleBySize(20)
    local row_gap = Screen:scaleBySize(6)
    local row_face = Font:getFace("smallinfofont", 14)

    local rows_group = VerticalGroup:new{ align = "left" }

    -- Hour axis header
    local axis_w = 24 * cell_w + 23 * cell_gap
    local axis_widget = Widget:new{
        dimen = Geom:new{ w = axis_w, h = Screen:scaleBySize(18) },
    }
    local axis_labels = {
        { h = 0, text = "00" },
        { h = 6, text = "06" },
        { h = 12, text = "12" },
        { h = 18, text = "18" },
        { h = 23, text = "23" },
    }
    function axis_widget:paintTo(bb, x, y)
        for _i, mark in ipairs(axis_labels) do
            local tw = TextWidget:new{ text = mark.text, face = Font:getFace("smallinfofont", 12) }
            local sz = tw:getSize()
            local mx = x + mark.h * (cell_w + cell_gap)
            if mx + sz.w > x + axis_w then mx = x + axis_w - sz.w end
            tw:paintTo(bb, mx, y)
            tw:free()
        end
    end
    table.insert(rows_group, HorizontalGroup:new{
        HorizontalSpan:new{ width = label_w },
        axis_widget,
    })
    table.insert(rows_group, VerticalSpan:new{ width = Screen:scaleBySize(4) })

    for _idx, day in ipairs(data.days) do
        local day_label = TextWidget:new{
            text = day.label,
            face = row_face,
            max_width = label_w - Screen:scaleBySize(6),
        }
        local label_box = Widget:new{
            dimen = Geom:new{ w = label_w, h = cell_h },
        }
        function label_box:paintTo(bb, x, y)
            local sz = day_label:getSize()
            day_label:paintTo(bb, x, y + math.floor((cell_h - sz.h) / 2))
        end

        local cells_widget = Widget:new{
            dimen = Geom:new{ w = axis_w, h = cell_h },
        }
        function cells_widget:paintTo(bb, x, y)
            for h = 0, 23 do
                local cx = x + h * (cell_w + cell_gap)
                local st = day.hours[h]
                local bg = st and STATE_COLORS[st] or Blitbuffer.COLOR_WHITE
                bb:paintRect(cx, y, cell_w, cell_h, bg)
                if not st then
                    bb:paintBorder(cx, y, cell_w, cell_h, 1, Blitbuffer.COLOR_GRAY, 0)
                end
            end
        end

        local range_str = (day.min_cap and day.max_cap)
            and string.format("%d-%d%%", day.min_cap, day.max_cap) or "--"
        local range_text = TextWidget:new{
            text = range_str,
            face = row_face,
            max_width = range_w - Screen:scaleBySize(6),
        }
        local range_box = Widget:new{
            dimen = Geom:new{ w = range_w, h = cell_h },
        }
        function range_box:paintTo(bb, x, y)
            local sz = range_text:getSize()
            range_text:paintTo(bb, x + Screen:scaleBySize(8), y + math.floor((cell_h - sz.h) / 2))
        end

        table.insert(rows_group, HorizontalGroup:new{
            align = "center",
            label_box,
            cells_widget,
            range_box,
        })
        table.insert(rows_group, VerticalSpan:new{ width = row_gap })
    end

    local legend = HorizontalGroup:new{
        align = "center",
        makeLegendSwatch("charging", _("Charging")),
        HorizontalSpan:new{ width = Screen:scaleBySize(12) },
        makeLegendSwatch("holding", _("Holding")),
        HorizontalSpan:new{ width = Screen:scaleBySize(12) },
        makeLegendSwatch("idle", _("Idle")),
        HorizontalSpan:new{ width = Screen:scaleBySize(12) },
        makeLegendSwatch(nil, _("No data")),
    }

    local summary_str = data.total_samples > 0
        and T(_("7-day totals: %1h charging, %2h holding at limit"),
            data.charging_hours, data.holding_hours)
        or _("No 7-day history yet. Data records automatically while Charge Limit runs.")
    local summary = TextWidget:new{
        text = summary_str,
        face = row_face,
        max_width = inner_w,
    }

    local dialog
    local close_cb = function()
        if dialog then UIManager:close(dialog) end
    end

    local buttons = ButtonTable:new{
        width = inner_w,
        buttons = {
            {
                {
                    text = _("Refresh"),
                    callback = function()
                        close_cb()
                        if on_refresh then on_refresh() end
                    end,
                },
                {
                    text = _("Close"),
                    callback = close_cb,
                },
            },
        },
    }

    local title_bar = TitleBar:new{
        width = dialog_w,
        title = _("7-Day Battery & Charging"),
        with_bottom_line = true,
        close_callback = close_cb,
    }

    local body = VerticalGroup:new{
        align = "center",
        title_bar,
        VerticalSpan:new{ width = Screen:scaleBySize(10) },
        rows_group,
        VerticalSpan:new{ width = Screen:scaleBySize(8) },
        legend,
        VerticalSpan:new{ width = Screen:scaleBySize(8) },
        summary,
        VerticalSpan:new{ width = Screen:scaleBySize(10) },
        buttons,
    }

    local frame = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        padding = Screen:scaleBySize(6),
        padding_top = 0,
        radius = Size.radius.window,
        body,
    }

    dialog = InputContainer:new{
        dimen = Screen:getSize(),
        covers_fullscreen = true,
        CenterContainer:new{
            dimen = Screen:getSize(),
            frame,
        },
    }

    dialog.ges_events.TapClose = {
        GestureRange:new{
            ges = "tap",
            range = Screen:getSize(),
        },
    }
    function dialog:onTapClose(_arg, ges)
        if frame.dimen and not frame.dimen:contains(ges.pos) then
            close_cb()
            return true
        end
        return false
    end
    function dialog:onCloseWidget()
        UIManager:setDirty(nil, "ui")
    end

    return dialog
end

return Heatmap

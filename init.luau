--!strict
-- Rituel: a folder of prompts, each for one project, run by hand from the
-- sidebar page or on its schedule. The service (service.luau) reads the
-- folder and keeps the schedule, with no window open; this window shows it
-- and tells it the folder and the projects' ids.

local zeron = require("./zeron")("rituel")
local Settings = require("@ds/settings")
local EmptyState = require("@ds/empty_state")
local Button = require("@ds/button")
local Badge = require("@ds/badge")
local banner = require("@ds/banner")
local Markdown = require("@ds/markdown")
local IconButton = require("@ds/icon_button").IconButton

local service = zeron.service()
local data = ui.state("rituel.data", { state = "loading" } :: any)
local running = ui.state("rituel.running", {} :: { [string]: boolean })
local open = ui.state("rituel.open", {} :: { [string]: boolean })

local function toggle(file: string)
	local now = table.clone(open:peek())
	now[file] = if now[file] then nil else true
	open:set(now)
end

local function said(err: any): string
	return (string.gsub(tostring(err), "^[%a_]+:%s*", ""))
end

local function answered(listing: any)
	data:set({ state = "ok", listing = listing })
end

local function failed(err: any)
	data:set({ state = "failed", error = said(err) })
end

local function refresh()
	service:call("list"):after(answered, failed)
end

-- The service starts chats by project id; prompts name projects.
local function project_ids(): { [string]: string }
	local out: { [string]: string } = {}
	for id, p in zeron.projects() do
		if type(p.name) == "string" then
			out[string.lower(p.name)] = id
		end
	end
	return out
end

-- The service runs on UTC: schedules are read in this window's zone.
-- (Local fields less UTC fields, both read by os.time the same way, whichever way that is.)
local function zone_offset(): number
	return os.time(os.date("*t") :: any) - os.time(os.date("!*t") :: any)
end

local configured = ""
ui.effect(function()
	local folder = zeron.setting("folder"):get() or ""
	local ids = project_ids()
	local tz = zone_offset()
	local key = `{folder}|{tz}|{ui.json.encode(ids)}`
	if key == configured then
		return
	end
	configured = key
	service:call("configure", { folder = folder, projects = ids, tz = tz }):after(answered, failed)
end)

service:on("changed", function()
	refresh()
end)

local function when(t: number?): string
	if not t then
		return ""
	end
	local today = os.date("%Y-%m-%d") == os.date("%Y-%m-%d", t)
	return if today then os.date("today %H:%M", t) :: string else os.date("%a %d %b %H:%M", t) :: string
end

local function run(file: string)
	local now = table.clone(running:peek())
	now[file] = true
	running:set(now)
	local function done()
		local after = table.clone(running:peek())
		after[file] = nil
		running:set(after)
	end
	service:call("run", { file = file }, { timeout = 60 }):after(function(r: any)
		done()
		if r and r.chat then
			zeron.open({ session = r.chat })
		end
	end, function(err: any)
		done()
		zeron.toast(`Rituel: {said(err)}`)
		refresh()
	end)
end

local function Row(p: any): Node
	local parts: { string } = { p.project or "?", p.schedule or "By hand" }
	if p.last_run then
		table.insert(parts, `last run {when(p.last_run)}`)
	end
	if p.next_due then
		table.insert(parts, `next {when(p.next_due)}`)
	end

	local badge: Node? = nil
	if p.error then
		badge = Badge.Badge { "Error", tone = "danger" }
	elseif p.paused then
		badge = Badge.Badge { "Paused", tone = "neutral" }
	elseif p.skipped and (p.last_run or 0) < p.skipped then
		badge = Badge.Badge { `Missed {when(p.skipped)}`, tone = "warning" }
	end

	local controls: { Node } = {}
	if p.schedule then
		table.insert(controls, Button {
			if p.paused then "Resume" else "Pause",
			tone = "ghost",
			size = "sm",
			on_click = function()
				service:call("pause", { file = p.file, paused = not p.paused }):after(answered, function(err: any)
					zeron.toast(`Rituel: {said(err)}`)
				end)
			end,
		})
	end
	if p.chat then
		table.insert(controls, Button {
			"Open last",
			tone = "ghost",
			size = "sm",
			on_click = function()
				zeron.open({ session = p.chat })
			end,
		})
	end
	table.insert(controls, Button {
		"Run",
		tone = "secondary",
		size = "sm",
		disabled = p.error ~= nil,
		busy = function(): boolean
			return running:get()[p.file] == true
		end,
		on_click = function()
			if not running:peek()[p.file] then
				run(p.file)
			end
		end,
	})

	local has_body = p.body and p.body ~= ""
	local function shown(): boolean
		return open:get()[p.file] == true
	end
	-- Not the row's own on_click: Settings.Row swaps its controls for a chevron then.
	if has_body then
		table.insert(controls, IconButton {
			icon = function(): any
				return if shown() then "alt-arrow-up" else "alt-arrow-down"
			end,
			label = "Show prompt",
			size = "sm",
			tone = "quiet",
			on_click = function()
				toggle(p.file)
			end,
		})
	end

	local row = Settings.Row {
		label = p.name,
		badge = badge,
		description = if p.error then `{p.file}: {p.error}` else table.concat(parts, " · "),
		truncate = true,
		control = ui.row { gap = "$space.2", items = "center", table.unpack(controls) },
	}
	if not has_body then
		return row
	end

	local agent: { string } = {}
	for _, v in { p.harness, p.model, p.effort } do
		if type(v) == "string" and v ~= "" then
			table.insert(agent, v)
		end
	end
	local preview: { Node } = {}
	if #agent > 0 then
		table.insert(preview, ui.text { table.concat(agent, " · "), size = "$font.size.sm", color = "$text.tertiary" })
	end
	table.insert(preview, Markdown { text = p.body, small = true })

	return ui.column {
		w_full = true,
		row,
		ui.show(shown, ui.column { w_full = true, gap = "$space.2", px = "$space.4", pt = "$space.3", pb = "$space.4", table.unpack(preview) }),
	}
end

local function Body(): Node
	return ui.presence(function(): string
		return ui.json.encode(data:get())
	end, function(_key: string): Node
		local d = data:peek()
		if d.state == "loading" then
			return ui.div {}
		elseif d.state == "failed" then
			return banner.Callout { tone = "danger", title = "Rituel's service didn't answer", body = d.error or "" }
		end
		local l = d.listing
		if l.folder == "" then
			return EmptyState {
				icon = "folder",
				title = "Choose a prompts folder",
				body = "In Settings → Plugins → Rituel. Each Markdown file in it is a prompt: front matter with its project and an optional schedule, then the prompt.",
			}
		end
		if l.error then
			return banner.Callout { tone = "danger", title = "Can't read the prompts folder", body = l.error }
		end
		if #l.prompts == 0 then
			return EmptyState { icon = "folder", title = "No prompts yet", body = `Add a .md file to {l.folder}.` }
		end
		local rows: { Node } = {}
		for _, p in l.prompts do
			table.insert(rows, Row(p))
		end
		return Settings.Section({ Settings.Group(rows :: any) } :: any)
	end, { w_full = true })
end

zeron.page {
	id = "prompts",
	title = "Rituel",
	icon = "calendar",
	build = function(_page: any): Node
		refresh()
		return ui.scroll {
			w_full = true,
			h_full = true,
			fade = { 16, 16 },
			fade_overflow = true,
			ui.column {
				w_full = true,
				min_h = "100%",
				items = "center",
				px = "$space.6",
				pt = "$space.6",
				pb = "$space.8",
				Settings.Page {
					title = "Rituel",
					description = "Prompts run by hand or on their schedule. A run that was due while Zeron was closed is not caught up.",
					trail = Button {
						"Refresh",
						tone = "secondary",
						size = "sm",
						on_click = refresh,
					},
					Body(),
				},
			},
		}
	end,
}

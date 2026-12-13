--!strict
-- Rituel's service: reads the prompts folder and starts each scheduled prompt
-- when it's due, with no window open. A prompt whose time passed while Zeron
-- wasn't running is never caught up: it's marked skipped, and said once.

local zeron = require("./zeron")("rituel")
local prompt = require("./prompt")

local CHECK_EVERY = 60
-- Started this late or later, a due run counts as missed.
local GRACE = 30 * 60

type Entry = {
	-- The due time already handled (run or skipped), under `schedule`.
	handled: number?,
	schedule: string?,
	last_run: number?,
	chat: string?,
	skipped: number?,
	error: string?,
	-- Kept here, not in the file: the schedule stays as versioned, only this device pauses it.
	paused: boolean?,
}

local config = zeron.store("config", { folder = "", projects = {} } :: any)
local state = zeron.store("state", {} :: { [string]: Entry })

local prompts: { prompt.Prompt } = {}
local folder_error: string? = nil
local stop_watch: (() -> ())? = nil
local loaded_folder: string? = nil

local function entries(): { [string]: Entry }
	return table.clone(state:get() or {})
end

local function save(file: string, change: (Entry) -> ())
	local all = entries()
	local e = table.clone(all[file] or {}) :: Entry
	change(e)
	all[file] = e
	state:set(all)
end

local function project_id(name: string?): string?
	if not name then
		return nil
	end
	local projects = (config:get() or {}).projects or {}
	return projects[string.lower(name)]
end

local function tz(): number
	return (config:get() or {}).tz or 0
end

-- Loads can overlap (configure, list and the folder watch at start): the latest wins.
local generation = 0

local function load()
	generation += 1
	local mine = generation
	local folder = (config:get() or {}).folder or ""
	local found: { prompt.Prompt } = {}
	local err: string? = nil
	local function finish()
		if mine == generation then
			prompts = found
			folder_error = err
		end
	end
	if folder == "" then
		return finish()
	end
	local listed = zeron.run("ls", { "-1", folder }):await()
	if listed.status ~= 0 then
		err = `can't read {folder}: {listed.stderr}`
		return finish()
	end
	local files: { string } = {}
	for name in string.gmatch(listed.stdout, "[^\n]+") do
		-- README.md and _drafts.md are notes about the prompts, not prompts.
		if string.match(name, "%.md$") and string.lower(name) ~= "readme.md" and string.sub(name, 1, 1) ~= "_" then
			table.insert(files, name)
		end
	end
	table.sort(files)
	for _, file in files do
		local read = zeron.run("cat", { `{folder}/{file}` }):await()
		if read.status == 0 then
			table.insert(found, prompt.parse(file, read.stdout))
		else
			table.insert(found, { file = file, name = file, body = "", error = `can't read it: {read.stderr}` })
		end
	end
	finish()
end

local function watch()
	local folder = (config:get() or {}).folder or ""
	if folder == loaded_folder then
		return
	end
	if stop_watch then
		stop_watch()
		stop_watch = nil
	end
	loaded_folder = folder
	if folder ~= "" then
		stop_watch = zeron.watch({ folder }, function()
			load()
			zeron.emit("changed", {})
		end)
	end
end

local function find(file: string): prompt.Prompt?
	for _, p in prompts do
		if p.file == file then
			return p
		end
	end
	return nil
end

local function launch(p: prompt.Prompt, scheduled: boolean): (boolean, string?)
	local id = project_id(p.project)
	if not id then
		local err = `no Zeron project named "{p.project}"`
		save(p.file, function(e)
			e.error = err
		end)
		return false, err
	end
	local ok, res = pcall(function()
		return zeron.new_chat({ prompt = p.body, project = id, harness = p.harness, model = p.model, effort = p.effort }):await()
	end)
	if not ok then
		local err = string.gsub(tostring(res), "^[%a_]+:%s*", "")
		save(p.file, function(e)
			e.error = err
		end)
		zeron.notify({ title = "Rituel", body = `{p.name} could not start: {err}` })
		return false, err
	end
	local chat = res and res.chat
	save(p.file, function(e)
		e.last_run = os.time()
		e.chat = chat
		e.skipped = nil
		e.error = nil
	end)
	if scheduled then
		zeron.notify({ title = "Rituel", body = `{p.name} started`, session = chat })
	end
	return true, nil
end

local function tick()
	watch()
	local now = os.time()
	local changed = false
	for _, p in prompts do
		local s = p.schedule
		if s and not p.error then
			local due = prompt.last_due(s, now, tz())
			local e = entries()[p.file]
			if due and (not e or e.schedule ~= s.text) then
				-- A new prompt, or a new schedule, only starts counting from now.
				save(p.file, function(x)
					x.handled = due
					x.schedule = s.text
					x.skipped = nil
				end)
				changed = true
			elseif due and e.paused then
				-- What falls due while paused is passed over, so resuming never catches up.
				if (e.handled or 0) < due then
					save(p.file, function(x)
						x.handled = due
					end)
				end
			elseif due and (e.handled or 0) < due then
				save(p.file, function(x)
					x.handled = due
				end)
				if now - due <= GRACE then
					launch(p, true)
				else
					save(p.file, function(x)
						x.skipped = due
					end)
					zeron.notify({ title = "Rituel", body = `{p.name} was due {prompt.format(due, tz())} while Zeron was closed: not run` })
				end
				changed = true
			end
		end
	end
	if changed then
		zeron.emit("changed", {})
	end
end

local function listing(): any
	local now = os.time()
	local all = entries()
	local out = {}
	for _, p in prompts do
		local e = all[p.file] or {}
		table.insert(out, {
			file = p.file,
			name = p.name,
			project = p.project,
			schedule = if p.schedule then prompt.describe(p.schedule) else nil,
			next_due = if p.schedule and not e.paused then prompt.next_due(p.schedule, now, tz()) else nil,
			paused = e.paused == true,
			last_run = e.last_run,
			chat = e.chat,
			skipped = e.skipped,
			error = p.error or e.error,
			body = p.body,
			harness = p.harness,
			model = p.model,
			effort = p.effort,
		})
	end
	return { folder = (config:get() or {}).folder or "", error = folder_error, prompts = out }
end

zeron.every(CHECK_EVERY, tick)

zeron.serve("configure", function(args: any)
	local current = config:get() or {}
	local folder = if type(args.folder) == "string" then args.folder else current.folder or ""
	local projects = if type(args.projects) == "table" then args.projects else current.projects or {}
	local offset = if type(args.tz) == "number" then args.tz else current.tz or 0
	config:set({ folder = folder, projects = projects, tz = offset })
	-- A failure to start (an unknown project) is worth trying again with what changed.
	local all = entries()
	for file, e in all do
		all[file] = table.clone(e)
		all[file].error = nil
	end
	state:set(all)
	watch()
	load()
	return listing()
end)

zeron.serve("list", function()
	if loaded_folder == nil then
		watch()
		load()
	end
	return listing()
end, { safe = true })

zeron.serve("pause", function(args: any)
	if not find(args.file) then
		error(`no prompt {args.file}`, 0)
	end
	save(args.file, function(e)
		e.paused = if args.paused then true else nil
		e.skipped = nil
	end)
	zeron.emit("changed", {})
	return listing()
end)

zeron.serve("run", function(args: any)
	local p = find(args.file)
	if not p then
		error(`no prompt {args.file}`, 0)
	end
	if p.error then
		error(p.error, 0)
	end
	local ok, err = launch(p, false)
	zeron.emit("changed", {})
	if not ok then
		error(err, 0)
	end
	return { chat = entries()[p.file].chat }
end)

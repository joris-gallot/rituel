--!strict
-- A prompt file and its schedule: pure functions, no Zeron call.
--
--   ---
--   name: Customer follow-up        (optional: the file name)
--   project: kinora                 (a Zeron project's name)
--   schedule: weekly mon 09:00      (optional: run by hand only)
--   harness: claude-code            (optional, as model and effort)
--   ---
--   The prompt itself.

local M = {}

export type Schedule = { days: { [number]: boolean }, hour: number, min: number, text: string }

export type Prompt = {
	file: string,
	name: string,
	project: string?,
	schedule: Schedule?,
	harness: string?,
	model: string?,
	effort: string?,
	body: string,
	error: string?,
}

-- os.date's wday: Sunday is 1.
local DAYS: { [string]: number } = { sun = 1, mon = 2, tue = 3, wed = 4, thu = 5, fri = 6, sat = 7 }
local DAY_NAMES = { "Sundays", "Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays" }

local function trim(s: string): string
	return (string.gsub(s, "^%s+", ""):gsub("%s+$", ""))
end

local function time_of(h: string, m: string): (number?, number?)
	local hour, min = tonumber(h), tonumber(m)
	if not hour or not min or hour > 23 or min > 59 then
		return nil, nil
	end
	return hour, min
end

-- "daily 09:00", "weekdays 09:00", "weekly mon 09:00", "weekly mon,thu 18:30".
function M.parse_schedule(raw: string): (Schedule?, string?)
	local s = string.lower(trim(raw))
	local days: { [number]: boolean } = {}
	local h, m = string.match(s, "^daily%s+(%d%d?):(%d%d)$")
	if h then
		for d = 1, 7 do
			days[d] = true
		end
	else
		h, m = string.match(s, "^weekdays%s+(%d%d?):(%d%d)$")
		if h then
			for d = 2, 6 do
				days[d] = true
			end
		else
			local list
			list, h, m = string.match(s, "^weekly%s+([%a,]+)%s+(%d%d?):(%d%d)$")
			if not list then
				return nil, `schedule "{raw}": use "daily 09:00", "weekdays 09:00" or "weekly mon 09:00"`
			end
			for name in string.gmatch(list, "[^,]+") do
				local d = DAYS[string.sub(name, 1, 3)]
				if not d then
					return nil, `schedule "{raw}": unknown day "{name}"`
				end
				days[d] = true
			end
		end
	end
	local hour, min = time_of(h :: string, m :: string)
	if not hour or not min then
		return nil, `schedule "{raw}": no such time`
	end
	return { days = days, hour = hour, min = min, text = trim(raw) }, nil
end

-- "Every day at 09:00", "Weekdays at 09:00", "Mondays and Thursdays at 18:30".
function M.describe(s: Schedule): string
	local at = string.format("%02d:%02d", s.hour, s.min)
	local count = 0
	for _ in s.days do
		count += 1
	end
	if count == 7 then
		return `Every day at {at}`
	end
	if count == 5 and not s.days[1] and not s.days[7] then
		return `Weekdays at {at}`
	end
	local names: { string } = {}
	for d = 2, 8 do
		local wday = if d == 8 then 1 else d
		if s.days[wday] then
			table.insert(names, DAY_NAMES[wday])
		end
	end
	local list = if #names == 1 then names[1] else `{table.concat(names, ", ", 1, #names - 1)} and {names[#names]}`
	return `{list} at {at}`
end

-- Times are wall-clock times in the person's zone, `tz` seconds ahead of UTC:
-- the service's own clock is UTC, not theirs.
local function system_offset(): number
	return os.time() - os.time(os.date("!*t") :: any)
end

local function wall(at: number, tz: number): any
	return os.date("!*t", at + tz)
end

-- The instant of wall-clock time `t` in zone `tz`.
local function instant(t: any, tz: number): number
	return os.time(t) + system_offset() - tz
end

local function at_day(now: number, offset: number, s: Schedule, tz: number): number
	local t = wall(now, tz)
	return instant({ year = t.year, month = t.month, day = t.day + offset, hour = s.hour, min = s.min, sec = 0 }, tz)
end

-- The latest time it was due, at or before `now`.
function M.last_due(s: Schedule, now: number, tz: number): number?
	for offset = 0, -7, -1 do
		local t = at_day(now, offset, s, tz)
		if t <= now and s.days[wall(t, tz).wday] then
			return t
		end
	end
	return nil
end

-- The next time it is due, after `now`.
function M.next_due(s: Schedule, now: number, tz: number): number?
	for offset = 0, 7 do
		local t = at_day(now, offset, s, tz)
		if t > now and s.days[wall(t, tz).wday] then
			return t
		end
	end
	return nil
end

-- "Mon 09:00", in zone `tz`.
function M.format(at: number, tz: number): string
	return os.date("!%a %H:%M", at + tz) :: string
end

-- A prompt file's text, front matter and body.
function M.parse(file: string, text: string): Prompt
	local fields: { [string]: string } = {}
	local body = text
	local head, rest = string.match(text, "^%-%-%-\r?\n(.-)\r?\n%-%-%-\r?\n?(.*)$")
	if head then
		body = rest :: string
		for line in string.gmatch(head :: string, "[^\r\n]+") do
			local key, value = string.match(line, "^%s*([%w_]+)%s*:%s*(.-)%s*$")
			if key and value and value ~= "" then
				-- Quotes are optional, as in YAML.
				fields[string.lower(key)] = string.match(value, '^"(.*)"$') or string.match(value, "^'(.*)'$") or value
			end
		end
	end
	local prompt: Prompt = {
		file = file,
		name = fields.name or (string.gsub(file, "%.md$", "")),
		project = fields.project,
		harness = fields.harness,
		model = fields.model,
		effort = fields.effort,
		body = trim(body),
	}
	if fields.schedule then
		local schedule, err = M.parse_schedule(fields.schedule)
		prompt.schedule = schedule
		prompt.error = err
	end
	if not prompt.project then
		prompt.error = "no project: add `project: <Zeron project name>` to its front matter"
	elseif prompt.body == "" then
		prompt.error = "the prompt is empty"
	end
	return prompt
end

return M

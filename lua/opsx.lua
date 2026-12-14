-- opsx.lua — /opsx:* slash commands for OpenSpec-generated workflow files,
-- fully dynamic: ids + descriptions come from the files OpenSpec wrote.
--
-- Layouts honoured (per project dir, cwd -> git root; nearest wins per id):
--   priority 1: <root>/.claude/commands/opsx/<id>.md   (claude adapter, nested; flattened to <id>)
--   priority 2: <root>/.opencode/commands/opsx-<id>.md (opencode adapter, flat)
-- Only these two roots: OpenSpec ships adapters for claude and opencode, so
-- no other tool writes command files maki could read.
-- So the SAME /opsx:<id> is registered whichever adapter OpenSpec used, and
-- `openspec update` changes are picked up on the next /opsx:* call (body read
-- at invocation time). The COMMAND SET is fixed per maki load (/reload after
-- profile changes) — discovery itself runs on maki.defer_fn right after load
-- (maki.fs calls are not allowed on the plugin-load path).
--
-- No OpenSpec files in the project -> nothing is registered but a quiet note
-- in the log, and no extra either: /opsx:expand, the plan-form row below, and
-- the skill fallback all gate on discovery having found something.
--
-- Extras on top of the command set:
--   * a plan-mode form row (ui.plan_form.actions slot) that hands the
--     accepted plan straight into the OpenSpec new-change workflow;
--   * /opsx:expand <id> [args], which puts the expanded workflow prompt
--     into the chat input for review before sending (input_edit; falls
--     back to submitting directly when the input is not editable). The
--     <id> is resolved exactly, then fuzzily via maki.text.fuzzy_list.
--   * /opsx:update, /opsx:sync, /opsx:archive, ... in a project whose
--     OpenSpec ships only skills (no command files): the command set is
--     generated from SKILL_FOR_ID for every skill present on disk, so the
--     workflow still runs. Skill bodies are read at invocation time, so
--     `openspec init`/uninstall shows up on the next /opsx:* call.
--
-- BUG this file fixes: the plan-form row used to be added unconditionally
-- whenever a plan existed, so "OpenSpec: create change from this plan"
-- showed up in projects with no OpenSpec at all.

local M = {}

-- id -> entry of every discovered /opsx:<id> command (filled by discovery).
M.entries = {}

-- True once discovery has found at least one OpenSpec workflow, i.e. once the
-- project actually has OpenSpec. Every extra (the plan-form row, the skill
-- fallback) gates on this so nothing OpenSpec-shaped appears without it.
M.found = false

local OPENSPEC_DIRS = { ".claude", ".opencode" }
local SKILL_DIRS = { ".opencode/skills", ".claude/skills", ".agents/skills" }
-- id -> OpenSpec skill dir name, fallback only for skill-bodied setups.
local SKILL_FOR_ID = {
	explore = "openspec-explore",
	propose = "openspec-propose",
	apply = "openspec-apply-change",
	update = "openspec-update-change",
	sync = "openspec-sync-specs",
	archive = "openspec-archive-change",
	new = "openspec-new-change",
	continue = "openspec-continue-change",
	ff = "openspec-ff-change",
	verify = "openspec-verify-change",
	["bulk-archive"] = "openspec-bulk-archive-change",
	onboard = "openspec-onboard",
}

function M.gitroot()
	local cwd = maki.uv.cwd()
	return maki.fs.root(cwd, ".git") or cwd
end

function M.project_dirs()
	local root = M.gitroot()
	local cwd = maki.uv.cwd()
	local dirs = {}
	local p = cwd
	local guard = 0
	while p do
		dirs[#dirs + 1] = p
		if root and maki.fs.normalize(p) == maki.fs.normalize(root) then
			break
		end
		local up = maki.fs.dirname(p)
		if up == p then
			break
		end
		p = up
		guard = guard + 1
		if guard > 32 then
			break
		end
	end
	return dirs
end

-- "opsx/propose.md" (nested) -> "propose"; "opsx-propose.md" (flat) -> "propose"
local function id_of(file)
	if (file:match("%.md$") or "") == "" then
		return nil
	end
	local s = file:gsub("%.md$", "")
	if s:find("opsx/", 1, true) == 1 then
		return s:match("^opsx/(.+)$")
	end
	-- plain find must use the literal "opsx-"; "opsx%-" is pattern syntax
	if s:find("opsx%-") == 1 then
		return s:match("^opsx%-(.+)$")
	end
	return nil
end

-- description from a file's YAML frontmatter
local function fm_description(path)
	local text = maki.fs.read(path)
	if not text or text:sub(1, 4) ~= "---\n" then
		return nil
	end
	local head = text:match("^%-%-%-\n(.-)\n%-%-") or ""
	-- "\n" is the newline escape; "%n" is NOT a Lua class and degrades to the
	-- literal character "n", which cut every description at its first "n"
	-- ("Sync ..." -> "Sy", "Create a change ..." -> "Create a cha").
	local d = head:match('description:%s*"?([^"\n]+)"?')
	if d then
		return d:gsub("%s+$", "")
	end
	return nil
end

-- Find OpenSpec workflow command files. Returns [{id, path, description}, ...].
function M.discover()
	local dirs = M.project_dirs()
	local by_id = {}
	local order = {}
	for _, base in ipairs(dirs) do
		-- priority 1: nested claude layout <root>/.{claude,opencode,maki}/commands/opsx/<id>.md
		for _, root in ipairs(OPENSPEC_DIRS) do
			local nested = maki.fs.joinpath(base, root, "commands", "opsx")
			local entries, err = maki.fs.dir(nested)
			if entries and not err then
				for _, e in ipairs(entries) do
					if type(e[1]) == "string" and (e[1]:match("%.md$") or "") ~= "" then
						-- we are INSIDE the opsx dir: bare file names are the ids
						local id = e[1]:match("^(.+).md$")
						if id and id ~= "" and not by_id[id] then
							by_id[id] = { id = id, path = maki.fs.joinpath(nested, e[1]) }
							order[#order + 1] = id
						end
					end
				end
			end
		end
		-- priority 2: flat opencode layout <root>/.{opencode,claude,maki}/commands/opsx-<id>.md
		for _, root in ipairs(OPENSPEC_DIRS) do
			local flatdir = maki.fs.joinpath(base, root, "commands")
			local entries, err = maki.fs.dir(flatdir)
			if entries and not err then
				for _, e in ipairs(entries) do
					if type(e[1]) == "string" then
						local id = id_of(e[1])
						if id then
							local path = maki.fs.joinpath(flatdir, e[1])
							local meta = maki.fs.metadata(path)
							if meta and not meta.is_dir then
								if by_id[id] == nil then
									by_id[id] = { id = id, path = path }
									order[#order + 1] = id
								end
							end
						end
					end
				end
			end
		end
	end
	-- priority 3: skills only. A project whose OpenSpec wrote skills but no
	-- command files would otherwise look like "no OpenSpec at all" and get no
	-- commands (and no plan-form row). One entry per known id whose skill dir
	-- exists, with no path: the skill body is read at invocation time.
	for id, skill in pairs(SKILL_FOR_ID) do
		if by_id[id] == nil and M.find_skill_file(skill) then
			by_id[id] = { id = id, skill = skill }
			order[#order + 1] = id
		end
	end
	for _, id in ipairs(order) do
		local e = by_id[id]
		e.description = e.description or (e.path and fm_description(e.path))
	end
	local out = {}
	for _, id in ipairs(order) do
		out[#out + 1] = by_id[id]
	end
	return out
end

local function first_existing(path)
	local meta = maki.fs.metadata(path)
	if meta and not meta.is_dir then
		return true
	end
	return false
end

function M.find_skill_file(skill)
	local cands = {}
	for _, d in ipairs(SKILL_DIRS) do
		cands[#cands + 1] = maki.fs.joinpath(d, skill, "SKILL.md")
	end
	local seen = {}
	for _, dir in ipairs(M.project_dirs()) do
		-- an empty project dir would make the relative candidate resolve from
		-- cwd, i.e. look outside the project; skip and name it absolutely.
		if dir ~= "" then
			for _, sub in ipairs(cands) do
				local path = maki.fs.joinpath(dir, sub)
				if first_existing(path) then
					return path
				end
			end
		else
			local cwd = maki.uv.cwd()
			for _, sub in ipairs(cands) do
				local path = maki.fs.joinpath(cwd, sub)
				if not seen[path] then
					seen[path] = true
					if first_existing(path) then
						return path
					end
				end
			end
		end
	end
	return nil
end

-- body of a md file, frontmatter removed
function M.read_body(path)
	local text, err = maki.fs.read(path)
	if not text then
		return nil, err
	end
	local without = text
	if text:sub(1, 4) == "---\n" then
		local e = text:find("\n---", 5, true)
		if e then
			without = text:sub(e + 5)
			without = without:gsub("^%s*\n", "")
		end
	end
	return without
end

function M.build_prompt(entry, args)
	args = args or ""
	args = args:gsub("%s+", " ")
	local body, source
	-- Command files are written by `openspec update` and vanish on its
	-- uninstall, so only trust one that is still there; a stale path must fall
	-- through to the skill fallback, and to the "run openspec init" error.
	local t = entry.path and M.read_body(entry.path)
	if t then
		body, source = t, entry.path
	end
	if not body then
		local skill = entry.skill or SKILL_FOR_ID[entry.id]
		if skill then
			local sp = M.find_skill_file(skill)
			if sp then
				local sk = M.read_body(sp)
				if sk then
					body = "The "
						.. entry.id
						.. " workflow command file is not present; "
						.. "run the following openspec skill workflow.\n\n"
						.. sk
					source = sp
				end
			end
		end
	end
	if not body then
		return nil,
			"no OpenSpec command or skill found for /opsx:"
				.. entry.id
				.. ". Run `openspec init` in this project first."
	end
	local args_text = args ~= "" and args or "(no arguments provided; ask the user what they want if unclear)"
	-- NOTE: pattern match (no plain flag) so the %$ escape resolves
	if body:find("%$ARGUMENTS") then
		local safe = args_text:gsub("%%", "%%%%")
		body = body:gsub("%$ARGUMENTS", safe)
	elseif args ~= "" then
		-- Adapter layout without a $ARGUMENTS placeholder (e.g. the claude
		-- nested commands). Inject arguments explicitly so they are not
		-- silently dropped.
		body = body
			.. "\n\n**Provided arguments**: "
			.. args_text
			.. "\n\nTreat these arguments as the input to this workflow "
			.. "(e.g. the change name after /opsx:"
			.. entry.id
			.. "); "
			.. "if a name is given, use it exactly instead of picking a change yourself."
	end
	return body, nil, source
end

-- ids of every currently registered /opsx:<id> command
function M.ids()
	local ids = {}
	for id in pairs(M.entries) do
		ids[#ids + 1] = id
	end
	return ids
end

-- Run an entry: submit directly (default), or with where = "input" place
-- the expanded prompt into the chat input for review first. Falls back to
-- submitting directly when the chat input refuses the edit (covered,
-- version moved on, ...). The whole input is replaced: when a slash command
-- runs, what the user drafted is the command line itself.
function M.submit(entry, args, where)
	local body, err = M.build_prompt(entry, args or "")
	if not body then
		maki.ui.flash("opsx: " .. err)
		return
	end
	if where == "input" then
		local st, ierr = maki.ui.input()
		local placed = st
			and maki.ui.input_edit({
				start = 1,
				stop = #st.text,
				text = body,
				version = st.version,
				session_id = st.session_id,
			})
		if placed then
			maki.ui.flash("opsx: /opsx:" .. entry.id .. " prompt placed in the input; review and submit")
			return
		end
		maki.log.warn("opsx: input_edit refused, submitting directly: " .. tostring(ierr))
	end
	local ok, perr = maki.session.prompt(body)
	if not ok then
		maki.ui.flash("opsx: could not submit prompt: " .. tostring(perr))
	end
end

local function register_workflow(entry)
	M.entries[entry.id] = entry
	maki.api.register_command({
		name = "/opsx:" .. entry.id,
		description = entry.description or ("OpenSpec " .. entry.id .. " workflow (description not set in file)"),
		nargs = "*",
		handler = function(opts)
			M.submit(entry, opts.args)
		end,
	})
end

-- Deferred registration: dynamic discovery requires maki.fs, which is not
-- permitted on the plugin-load path (it parks and the loader is not a task).
-- defer_fn runs this once maki is idle, still far before the user types /.
maki.defer_fn(function()
	local ok, err = pcall(function()
		local found = M.discover()
		for _, entry in ipairs(found) do
			register_workflow(entry)
		end
		M.found = #found > 0
		local note = "opsx: registered " .. #found .. " dynamic /opsx:* commands"
		if #found == 0 then
			note = note .. " (no OpenSpec in this project)"
		end
		maki.log.warn(note)
		if #found == 0 then
			return
		end

		-- Register /opsx:expand only when OpenSpec workflows exist: with no
		-- entries the command would only ever report "no matches".
		-- Unknown ids are resolved fuzzily with maki.text.fuzzy_list, best hit wins.
		maki.api.register_command({
			name = "/opsx:expand",
			description = "Place an /opsx:<id> workflow prompt in the chat input for review (no send). Usage: /opsx:expand <id> [args]",
			nargs = "*",
			handler = function(opts)
				local id, rest = (opts.args or ""):match("^%s*(%S+)%s*(.-)%s*$")
				if not id then
					maki.ui.flash("usage: /opsx:expand <id> [args]  (ids: " .. table.concat(M.ids(), ", ") .. ")")
					return
				end
				local entry = M.entries[id]
				if not entry then
					local hits = maki.text.fuzzy_list(id, M.ids())
					if hits and hits[1] then
						entry = M.entries[hits[1].text]
					end
				end
				if not entry then
					maki.ui.flash("opsx: no /opsx:<id> matches '" .. id .. "'")
					return
				end
				M.submit(entry, rest, "input")
			end,
		})
	end)
	if not ok then
		maki.log.error("opsx: registration pass failed: " .. tostring(err))
	end
end, 0)

-- Plan-mode accept menu: offer handing the accepted plan to OpenSpec.
-- Handler gets { session, path }; returning false would keep the built-in
-- outcome from running, so only bubble false when we truly did nothing.
local function opsx_plan_error(msg)
	maki.ui.flash("opsx: " .. msg)
	return false
end

maki.api.set_slot("ui.plan_form.actions", function(prev, ev)
	-- The row hands a plan to the OpenSpec new-change workflow, so it has no
	-- business appearing when discovery found no OpenSpec in this project.
	if not M.found then
		return prev(ev)
	end

	-- Row only has a purpose once a plan file exists and is written.
	local st = maki.plan.read({ session = ev.session })
	if not st or not st.ready or not st.path then
		return prev(ev)
	end

	local rows = prev(ev)
	table.insert(rows, {
		id = "opsx_create_change_from_plan",
		label = "OpenSpec: create change from this plan",
		desc = "Send the accepted plan file into the OpenSpec new-change workflow",
		handler = function(hopts)
			local path = hopts.path or st.path or ""
			local args = "(derive the change name from the accepted plan at " .. path .. ")"
			local body
			local entry = M.entries.new
			if entry then
				body = M.build_prompt(entry, args)
			else
				-- No /opsx:new command file, so fall back to the skill it wraps the
				-- same way build_prompt does (args appended when there are none).
				local sp = M.find_skill_file(SKILL_FOR_ID.new)
				local sk = sp and M.read_body(sp)
				if sk then
					body = "The "
						.. SKILL_FOR_ID.new
						.. " workflow skill follows.\n\n"
						.. sk
						.. "\n\n**Provided arguments**: "
						.. args
						.. "\n\nTreat these arguments as the input to this workflow; "
						.. "if a name is given, use it exactly instead of picking a change yourself."
				end
			end
			if not body then
				return opsx_plan_error("no OpenSpec new-change workflow found; run 'openspec init' first")
			end
			body = body
				.. "\n\n**The accepted plan**: "
				.. path
				.. " — read this file first; its contents are the plan to turn into an OpenSpec change."

			local ok = pcall(maki.session.set_mode, "build", { session = hopts.session or ev.session })
			if not ok then
				maki.log.warn("opsx: could not switch the session to build mode")
			end
			ok = pcall(maki.session.prompt, body, { session = hopts.session or ev.session })
			if not ok then
				return opsx_plan_error("could not submit the new-change prompt")
			end
		end,
	})
	return rows
end)

return M

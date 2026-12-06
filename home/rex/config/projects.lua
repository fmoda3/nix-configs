-- Open Project: pick a git repo, then go to its session, creating it (with a
-- shell in the repo) if there isn't one.
local u = require("util")

local function find_session(label)
	local list = u.check(rex.call("session.list", {}))
	for _, s in ipairs(list.sessions or {}) do
		if s.label == label then
			return s.session_id
		end
	end
end

rex.action({
	name = "open_project",
	title = "Open Project…",
	description = "Go to a project's session, creating it if needed",
	category = "Projects",
	keywords = "project repo session switch open",
	args = { dir = "string?" },
	run = function(_, args)
		local dir = args.dir or u.pick_project("Open project")
		if not dir then
			return
		end
		local label = u.project_label(dir)
		local session_id = find_session(label)
		if not session_id then
			local created = u.check(rex.call("session.create", {
				label = label,
				initial_windows = {
					{ layout = rex.layout.block({ flavor = u.SHELL, options = { cwd = dir } }) },
				},
			}))
			session_id = created.session_id
		end
		-- Needs a client: from the CLI, only with Remote Control on.
		pcall(rex.client.queue, "session.select", { session_id = session_id })
		return { session_id = session_id }
	end,
})

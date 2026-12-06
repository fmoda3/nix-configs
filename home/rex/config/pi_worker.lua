-- Pi: Start Worker: give Pi a task in a new git worktree and branch, in a
-- background tab. The tab's status shows when Pi is done or needs you.
--
-- The worktree goes beside the repo, in <repo>.worktrees/<branch>.
--
-- Pi: Remove Worker closes the panes working in such a worktree and removes
-- it, keeping or deleting its branch.
local u = require("util")

-- Pure: where a branch's worktree goes.
local function worktree_path(repo, branch)
	return repo .. ".worktrees/" .. branch:gsub("/", "-")
end

rex.action({
	name = "pi_worker",
	title = "Pi: Start Worker…",
	description = "Start Pi on a task in a new git worktree and branch, in a background tab",
	category = "Pi",
	keywords = "pi agent worker worktree task branch",
	args = { repo = "string?", task = "string?", branch = "string?" },
	run = function(ctx, args)
		local repo = args.repo
		if not repo then
			local dir = u.focused_dir(ctx)
			repo = dir and u.repo_root(dir) or u.pick_project("Start Pi worker in")
		end
		if not repo then
			return
		end
		local name = u.project_label(repo)

		local task = args.task
			or u.ask(rex.ui.input, {
				title = "Task for Pi in " .. name,
				placeholder = "What should Pi do?",
				timeout = 1800,
			})
		if task == nil or u.trim(task) == "" then
			return
		end
		task = u.trim(task)

		local branch = args.branch
			or u.ask(rex.ui.input, {
				title = "Branch for the worker",
				value = "pi/" .. u.slug(task),
				confirm = "Create worktree and start Pi",
			})
		if branch == nil then
			return
		end
		branch = u.trim(branch)
		local valid = u.git(repo, { "check-ref-format", "--branch", branch })
		if branch == "" or not valid.ok then
			error('"' .. branch .. "\" isn't a valid branch name.", 0)
		end

		local worktree = worktree_path(repo, branch)
		if u.exec({ "test", "-e", worktree }).ok then
			error(u.tilde(worktree) .. " already exists.", 0)
		end
		local exists = u.git(repo, { "show-ref", "--verify", "--quiet", "refs/heads/" .. branch }).ok
		local added = u.git(
			repo,
			exists and { "worktree", "add", worktree, branch } or { "worktree", "add", "-b", branch, worktree }
		)
		if not added.ok then
			error(u.trim(added.stderr), 0)
		end

		u.check(rex.session.new_window({
			window_label = branch,
			focus = false,
			layout = rex.layout.block({
				flavor = u.SHELL,
				options = { cwd = worktree, command = { "pi", task } },
			}),
		}))
		return { worktree = worktree, branch = branch }
	end,
})

-- Pure: the worker worktrees of repo, from `git worktree list --porcelain`.
local function worker_worktrees(porcelain, repo)
	local prefix = repo .. ".worktrees/"
	local all, current = {}, nil
	for _, line in ipairs(u.lines(porcelain)) do
		local path = line:match("^worktree (.+)$")
		if path then
			current = { path = path }
			all[#all + 1] = current
		elseif current then
			current.branch = line:match("^branch refs/heads/(.+)$") or current.branch
		end
	end
	local workers = {}
	for _, wt in ipairs(all) do
		if wt.path:sub(1, #prefix) == prefix then
			workers[#workers + 1] = wt
		end
	end
	return workers
end

local function within(path, dir)
	return path == dir or path:sub(1, #dir + 1) == dir .. "/"
end

-- The panes, in any session, whose program is working in dir.
local function panes_in(dir)
	local found = {}
	local list = u.check(rex.call("session.list", {}))
	for _, s in ipairs(list.sessions or {}) do
		local view = rex.call("session.view", { session_id = s.session_id })
		for _, window in ipairs(view and view.windows or {}) do
			local blocks, inside = {}, 0
			for _, layer in ipairs(window.layers or {}) do
				for _, block in ipairs(layer.blocks or {}) do
					blocks[#blocks + 1] = block.block_id
					local p = rex.call(
						"block.method",
						{ session_id = s.session_id, block_id = block.block_id, method = "process" }
					)
					local cwd = p and p.foreground and p.foreground.cwd
					if cwd and within(cwd, dir) then
						inside = inside + 1
						found[#found + 1] = { session_id = s.session_id, block_id = block.block_id }
					end
				end
			end
			-- A tab of nothing but this worker's panes closes as a whole.
			if inside > 0 and inside == #blocks then
				for i = #found - inside + 1, #found do
					found[i].window_id = window.window_id
				end
			end
		end
	end
	return found
end

local function close_panes(panes)
	local closed = {}
	for _, pane in ipairs(panes) do
		if pane.window_id then
			if not closed[pane.window_id] then
				closed[pane.window_id] = true
				rex.call("session.close_window", { session_id = pane.session_id, window_id = pane.window_id })
			end
		else
			rex.call("block.close", { session_id = pane.session_id, block_id = pane.block_id })
		end
	end
end

local function plural(n, word)
	return n .. " " .. word .. (n == 1 and "" or "s")
end

rex.action({
	name = "pi_worker_remove",
	title = "Pi: Remove Worker…",
	description = "Close a Pi worker's panes and remove its worktree, keeping or deleting its branch",
	category = "Pi",
	keywords = "pi agent worker worktree remove delete clean close",
	run = function(ctx)
		local dir = u.focused_dir(ctx)
		local repo = dir and u.repo_root(dir) or u.pick_project("Remove a Pi worker from")
		if not repo then
			return
		end

		local listed = u.git(repo, { "worktree", "list", "--porcelain" })
		local workers = worker_worktrees(listed.stdout, repo)
		if #workers == 0 then
			error("No Pi workers in " .. u.project_label(repo) .. ".", 0)
		end
		local dirty = {}
		local items = {}
		for _, wt in ipairs(workers) do
			dirty[wt.path] = #u.lines(u.git(wt.path, { "status", "--porcelain" }).stdout)
			items[#items + 1] = {
				id = wt.path,
				title = wt.branch or u.basename(wt.path),
				subtitle = u.tilde(wt.path),
				icon = "branch",
				detail = dirty[wt.path] > 0 and plural(dirty[wt.path], "change") or "clean",
			}
		end
		local path = u.ask(rex.ui.pick, { title = "Remove Pi worker in " .. u.project_label(repo), items = items })
		if not path then
			return
		end
		local branch
		for _, wt in ipairs(workers) do
			if wt.path == path then
				branch = wt.branch
			end
		end

		local panes = panes_in(path)
		local what = {}
		if #panes > 0 then
			what[#what + 1] = "closes " .. plural(#panes, "pane")
		end
		if dirty[path] > 0 then
			what[#what + 1] = "discards " .. plural(dirty[path], "uncommitted change")
		end
		local note = #what > 0 and table.concat(what, ", ") or nil
		local choices = {
			{ id = "keep", title = "Remove worktree, keep branch", subtitle = note, icon = "branch" },
		}
		if branch then
			choices[#choices + 1] = {
				id = "delete",
				title = "Remove worktree and delete branch " .. branch,
				subtitle = "Only if it's merged; " .. (note or "nothing else is lost"),
				icon = "branch",
			}
		end
		choices[#choices + 1] = { id = "cancel", title = "Cancel" }
		local choice = u.ask(rex.ui.pick, { title = "Remove " .. u.tilde(path) .. "?", items = choices })
		if choice == nil or choice == "cancel" then
			return
		end

		close_panes(panes)
		local args = { "worktree", "remove", path }
		if dirty[path] > 0 then
			table.insert(args, 3, "--force")
		end
		local removed = u.git(repo, args)
		if not removed.ok then
			error(u.trim(removed.stderr), 0)
		end
		if choice == "delete" then
			local deleted = u.git(repo, { "branch", "-d", branch })
			if not deleted.ok then
				error("Worktree removed, but branch " .. branch .. " was kept: " .. u.trim(deleted.stderr), 0)
			end
		end
		return { removed = path, branch_deleted = choice == "delete" }
	end,
})

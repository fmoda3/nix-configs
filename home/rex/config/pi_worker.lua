-- Pi: Start Worker: give Pi a task in a new git worktree and branch, in a
-- background tab. The tab's status shows when Pi is done or needs you.
--
-- The worktree goes beside the repo, in <repo>.worktrees/<branch>. Remove it
-- with `git worktree remove` when you're done; the branch is kept.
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

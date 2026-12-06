-- Git: Switch Branch: pick a branch of the focused pane's repo and switch to
-- it in the background, or type a new name to create it.
local u = require("util")

-- Pure: palette items from `git for-each-ref` lines of
-- "<refname>\t<relative date>", newest first. Local branches come first;
-- a remote branch is listed once, and only if there's no local one.
local function branch_items(lines, current)
	local items, locals, remotes = {}, {}, {}
	for _, line in ipairs(lines) do
		local ref, date = line:match("^(%S+)\t(.*)$")
		local name = ref and ref:match("^refs/heads/(.+)$")
		if name then
			locals[name] = true
			items[#items + 1] = {
				id = name,
				icon = "branch",
				subtitle = name == current and "current" or nil,
				detail = date,
			}
		elseif ref then
			local remote, rname = ref:match("^refs/remotes/([^/]+)/(.+)$")
			if remote and rname ~= "HEAD" then
				remotes[#remotes + 1] = { id = rname, icon = "globe", subtitle = remote .. "/" .. rname, detail = date }
			end
		end
	end
	for _, item in ipairs(remotes) do
		if not locals[item.id] then
			locals[item.id] = true
			items[#items + 1] = item
		end
	end
	return items
end

rex.action({
	name = "git_switch_branch",
	title = "Git: Switch Branch…",
	description = "Switch the focused pane's repo to another branch, or create one",
	category = "Git",
	keywords = "git branch checkout switch create",
	run = function(ctx)
		local dir = u.focused_dir(ctx) or error("The focused pane has no directory.", 0)
		local top = u.git(dir, { "rev-parse", "--show-toplevel" })
		if not top.ok then
			error(u.tilde(dir) .. " isn't in a git repo.", 0)
		end
		top = u.trim(top.stdout)

		local current = u.trim(u.git(top, { "branch", "--show-current" }).stdout)
		local refs = u.git(top, {
			"for-each-ref",
			"--sort=-committerdate",
			"--format=%(refname)%09%(committerdate:relative)",
			"refs/heads",
			"refs/remotes",
		})
		local choice = u.ask(rex.ui.pick, {
			title = "Switch branch in " .. u.basename(top),
			placeholder = "Filter, or type a new branch name",
			items = branch_items(u.lines(refs.stdout), current),
			allow_other = true,
		})
		if choice == nil or choice == current then
			return
		end

		local args = type(choice) == "table" and { "switch", "-c", u.trim(choice.text) } or { "switch", choice }
		local r = u.git(top, args)
		if not r.ok then
			error(u.trim(r.stderr), 0)
		end
		return { repo = top, branch = args[#args] }
	end,
})

-- Helpers shared by the actions in this directory.
local M = {}

M.HOME = os.getenv("HOME")
M.USER = os.getenv("USER")
M.TERMINAL = "com.superlogical.terminal"
M.SHELL = "com.superlogical.terminal.shell"
M.PROJECTS_DIR = M.HOME .. "/Development"
M.EXTRA_PROJECTS = { M.HOME .. "/.nix-configs" }

-- rex.exec doesn't run a login shell, so give it the Nix profile's tools.
local PATH = table.concat({
	M.HOME .. "/.nix-profile/bin",
	"/etc/profiles/per-user/" .. (M.USER or "") .. "/bin",
	"/run/current-system/sw/bin",
	"/nix/var/nix/profiles/default/bin",
	"/usr/bin",
	"/bin",
}, ":")

-- Pure -----------------------------------------------------------------------

function M.trim(s)
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.lines(s)
	local out = {}
	for line in s:gmatch("[^\n]+") do
		out[#out + 1] = line
	end
	return out
end

function M.basename(path)
	return path:match("([^/]+)/*$")
end

function M.dirname(path)
	return path:match("^(.*)/[^/]+/*$")
end

-- ~ for paths in the home directory, for display.
function M.tilde(path)
	if path:sub(1, #M.HOME + 1) == M.HOME .. "/" then
		return "~" .. path:sub(#M.HOME + 1)
	end
	return path
end

-- The path of a file:// URL, such as a terminal's reported directory.
function M.path_from_url(url)
	local path = url:match("^file://[^/]*(/.*)$")
	return path and (path:gsub("%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end))
end

-- "Fix the login redirect!" -> "fix-the-login-redirect", at most `max` long,
-- cut at a word boundary.
function M.slug(text, max)
	max = max or 40
	local slug = text:lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
	if #slug > max then
		slug = slug:sub(1, max)
		slug = slug:match("^(.*)%-[^%-]*$") or slug
	end
	return slug
end

-- A project's session label: its folder name, without a leading dot.
function M.project_label(dir)
	return (M.basename(dir):gsub("^%.", ""))
end

-- Shell ----------------------------------------------------------------------

-- Runs argv; raises only when it couldn't run at all. Check r.ok.
function M.exec(argv, opts)
	opts = opts or {}
	opts.env = opts.env or {}
	opts.env.PATH = opts.env.PATH or PATH
	opts.timeout = opts.timeout or 20
	local r, err = rex.exec(argv, opts)
	if r == nil then
		error(err, 0)
	end
	return r
end

function M.git(dir, args)
	local argv = { "git", "-C", dir }
	for _, a in ipairs(args) do
		argv[#argv + 1] = a
	end
	return M.exec(argv)
end

-- The result of a Rex call, or an error with its message.
function M.check(result, err)
	if result == nil then
		error(err, 0)
	end
	return result
end

-- Asks with rex.ui.input or rex.ui.pick. nil when the person cancels.
function M.ask(fn, opts)
	local answer, why, detail = fn(opts)
	if answer == nil and why ~= "cancelled" then
		error("No answer (" .. tostring(why) .. (detail and (": " .. detail) or "") .. ")", 0)
	end
	return answer
end

-- The directory of the focused pane: its foreground program's, else the
-- one its shell last reported.
function M.focused_dir(ctx)
	if not ctx.block_id then
		return nil
	end
	local p = rex.block.call(M.TERMINAL, "process", { block_id = ctx.block_id })
	if p and p.foreground and p.foreground.cwd then
		return p.foreground.cwd
	end
	local w = rex.block.call(M.TERMINAL, "pwd", { block_id = ctx.block_id })
	return w and w.pwd and M.path_from_url(w.pwd)
end

-- The main checkout of the repo holding dir, also from a linked worktree.
function M.repo_root(dir)
	local r = M.git(dir, { "rev-parse", "--path-format=absolute", "--git-common-dir" })
	if not r.ok then
		return nil
	end
	local common = M.trim(r.stdout)
	return common:match("^(.*)/%.git$")
end

-- The git repos to offer as projects, sorted by name.
function M.projects()
	local dirs = {}
	local r = M.exec({ "find", M.PROJECTS_DIR, "-mindepth", "2", "-maxdepth", "2", "-name", ".git", "-type", "d" })
	for _, git_dir in ipairs(M.lines(r.stdout)) do
		dirs[#dirs + 1] = M.dirname(git_dir)
	end
	table.sort(dirs, function(a, b)
		return M.basename(a):lower() < M.basename(b):lower()
	end)
	for _, dir in ipairs(M.EXTRA_PROJECTS) do
		table.insert(dirs, 1, dir)
	end
	return dirs
end

function M.pick_project(title)
	local items = {}
	for _, dir in ipairs(M.projects()) do
		items[#items + 1] = { id = dir, title = M.project_label(dir), subtitle = M.tilde(dir), icon = "folder" }
	end
	return M.ask(rex.ui.pick, { title = title, placeholder = "Filter projects", items = items })
end

return M

-- Program Resume (OSC 7577): keep a session file per Neovim instance and tell
-- the terminal to bring it back with `nvim -S <file>` after a restart.
-- https://www.superlogical.com/rex/docs/build/program-resume
--
-- Rex only resumes what its rules trust; home/rex/config/init.lua trusts `nvim -S`
-- for files under the sessions directory below. A no-op in terminals that
-- don't set OSC7577_TOKEN.
do
	local token = vim.env.OSC7577_TOKEN
	-- Children (:terminal, :!cmd) must not be able to report as this pane.
	vim.env.OSC7577_TOKEN = nil

	local SESSION_DIR = vim.fn.stdpath("state") .. "/sessions"
	local MAX_AGE = 30 * 24 * 60 * 60 -- prune session files unused this long
	local DEBOUNCE_MS = 1000

	-- Pure: buffers whose session isn't worth bringing back.
	local function is_throwaway(name)
		return name:match("/%.git/") ~= nil
			or name:match("COMMIT_EDITMSG$") ~= nil
			or name:match("git%-rebase%-todo$") ~= nil
			or name:match("^/tmp/") ~= nil
			or name:match("^/private/tmp/") ~= nil
			or name:match("^/private/var/folders/") ~= nil
			or name:match("^/var/folders/") ~= nil
	end

	-- Pure: the OSC 7577 sequence reporting `argv` for `pid` at `time`.
	local function report_sequence(pid, time, argv, secret)
		local encoded = {}
		for i, arg in ipairs(argv) do
			encoded[i] = vim.base64.encode(arg)
		end
		local body = ("pid=%d:time=%d:argv=%s"):format(pid, time, table.concat(encoded, ","))
		local mac = vim.fn.sha256(body .. ":" .. secret)
		return "\27]7577;" .. body .. ":mac=" .. mac .. "\27\\"
	end

	-- Pure: the session file to keep, adopting the one a resume loaded.
	local function session_path(this_session, pid, now)
		if this_session ~= "" and vim.startswith(this_session, SESSION_DIR .. "/") then
			return this_session
		end
		return ("%s/%d-%d.vim"):format(SESSION_DIR, now, pid)
	end

	local function file_buffers()
		local names = {}
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			if vim.bo[buf].buflisted and vim.bo[buf].buftype == "" then
				local name = vim.api.nvim_buf_get_name(buf)
				if name ~= "" then
					table.insert(names, name)
				end
			end
		end
		return names
	end

	local function prune()
		local now = os.time()
		for name, kind in vim.fs.dir(SESSION_DIR) do
			local path = SESSION_DIR .. "/" .. name
			local stat = kind == "file" and name:match("%.vim$") and vim.uv.fs_stat(path)
			if stat and now - stat.mtime.sec > MAX_AGE then
				os.remove(path)
			end
		end
	end

	local function start()
		if not token or #vim.api.nvim_list_uis() == 0 or vim.o.diff then
			return
		end
		for _, name in ipairs(file_buffers()) do
			if is_throwaway(name) then
				return
			end
		end

		vim.fn.mkdir(SESSION_DIR, "p", tonumber("700", 8))
		pcall(prune)

		local path = session_path(vim.v.this_session, vim.fn.getpid(), os.time())
		-- With the TUI in its own process, the terminal runs our parent.
		local owner = vim.uv.os_getppid()

		local function save()
			-- Nothing to restore yet (dashboard, empty buffer): keep the last save.
			if #file_buffers() == 0 then
				return
			end
			-- Leave out tool windows (file tree, help, terminals).
			local saved = vim.o.sessionoptions
			vim.o.sessionoptions = "buffers,curdir,folds,tabpages,winsize"
			local ok = pcall(vim.cmd.mksession, { vim.fn.fnameescape(path), bang = true })
			vim.o.sessionoptions = saved
			-- mksession sets this; keep it pointing at our file across saves.
			vim.v.this_session = path
			if ok then
				-- Resume runs this file as a script: keep it private.
				vim.uv.fs_chmod(path, tonumber("600", 8))
				io.stderr:write(report_sequence(owner, os.time(), { "nvim", "-S", path }, token))
			end
		end

		local timer = assert(vim.uv.new_timer())
		local function schedule_save()
			timer:stop()
			timer:start(DEBOUNCE_MS, 0, vim.schedule_wrap(save))
		end

		local group = vim.api.nvim_create_augroup("RexResume", { clear = true })
		vim.api.nvim_create_autocmd({
			"BufEnter",
			"BufWritePost",
			"BufDelete",
			"WinNew",
			"WinClosed",
			"TabNew",
			"TabClosed",
			"VimResized",
			"DirChanged",
			"FocusLost",
		}, { group = group, callback = schedule_save })
		-- Report again when we get the terminal back after ctrl-z.
		vim.api.nvim_create_autocmd("VimResume", { group = group, callback = save })
		vim.api.nvim_create_autocmd("VimLeavePre", {
			group = group,
			callback = function()
				timer:stop()
			end,
		})

		save()
	end

	if vim.v.vim_did_enter == 1 then
		start()
	else
		vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = start })
	end
end

-- Rex config migrated from tmux (~/.config/tmux/tmux.conf).
-- Ghostty and iTerm2 had no key bindings to migrate.

-- The prefix ctrl+a starts sequences. tmux's extraConfig rebinds C-a C-a to
-- last-window, so send the prefix through on ctrl+a a instead.
rex.bind("ctrl+a>a", "pane.send_key", { key = "ctrl+a" })
rex.bind("ctrl+a>ctrl+a", "client.navigate.back")

-- Pane focus (tmux.conf:13-16)
rex.bind("ctrl+a>h", "pane.focus", { direction = "left" })
rex.bind("ctrl+a>j", "pane.focus", { direction = "down" })
rex.bind("ctrl+a>k", "pane.focus", { direction = "up" })
rex.bind("ctrl+a>l", "pane.focus", { direction = "right" })

-- Splits (tmux.conf:76-77)
rex.bind("ctrl+a>shift+\\", "pane.split", { direction = "right" })
rex.bind("ctrl+a>-", "pane.split", { direction = "down" })

-- Resize (tmux.conf:18-24, bind -r)
rex.bind("ctrl+a>shift+h", "pane.resize", { amount = 5, direction = "left" })
rex.bind("ctrl+a>shift+j", "pane.resize", { amount = 5, direction = "down" })
rex.bind("ctrl+a>shift+k", "pane.resize", { amount = 5, direction = "up" })
rex.bind("ctrl+a>shift+l", "pane.resize", { amount = 5, direction = "right" })

-- tmux defaults (tmux windows are Rex tabs; base-index is 1, as in Rex)
rex.bind("ctrl+a>c", "client.tab.new")
rex.bind("ctrl+a>n", "client.tab.next")
rex.bind("ctrl+a>p", "client.tab.previous")
for i = 1, 9 do
	rex.bind("ctrl+a>" .. i, "client.tab.goto", { index = i })
end
rex.bind("ctrl+a>shift+'", "pane.split", { direction = "down" })
rex.bind("ctrl+a>shift+5", "pane.split", { direction = "right" })
rex.bind("ctrl+a>x", "pane.close")
rex.bind("ctrl+a>shift+7", "client.tab.close")
rex.bind("ctrl+a>z", "pane.zoom")
rex.bind("ctrl+a>o", "pane.focus_next")
rex.bind("ctrl+a>left", "pane.focus", { direction = "left" })
rex.bind("ctrl+a>down", "pane.focus", { direction = "down" })
rex.bind("ctrl+a>up", "pane.focus", { direction = "up" })
rex.bind("ctrl+a>right", "pane.focus", { direction = "right" })
rex.bind("ctrl+a>,", "client.tab.rename")
rex.bind("ctrl+a>shift+4", "session.rename")
rex.bind("ctrl+a>s", "session.switch")
rex.bind("ctrl+a>shift+9", "session.previous")
rex.bind("ctrl+a>shift+0", "session.next")
rex.bind("ctrl+a>[", "pane.copy_mode.enter")
rex.bind("ctrl+a>]", "pane.paste")
rex.bind("ctrl+a>shift+1", "pane.move_to_new_tab")
rex.bind("ctrl+a>shift+;", "client.palette.toggle")

-- Approximations of tmux defaults
rex.bind("ctrl+a>;", "client.navigate.back") -- last-pane
rex.bind("ctrl+a>w", "pane.go_to") -- choose-tree
rex.bind("ctrl+a>f", "client.find.open") -- find-window
rex.bind("ctrl+a>shift+e", "pane.balance") -- select-layout -E
rex.bind("ctrl+a>shift+[", "pane.move", { direction = "up" }) -- swap-pane -U
rex.bind("ctrl+a>shift+]", "pane.move", { direction = "down" }) -- swap-pane -D

-- tmux-sensible
rex.bind("ctrl+a>shift+r", "client.config.reload")
rex.bind("ctrl+a>ctrl+p", "client.tab.previous")
rex.bind("ctrl+a>ctrl+n", "client.tab.next")

-- Custom tmux binds (home/tmux/default.nix extraConfig, bind -r)
rex.bind("ctrl+a>ctrl+h", "client.tab.previous")
rex.bind("ctrl+a>ctrl+l", "client.tab.next")

-- Repeat mode standing in for tmux's bind -r: ctrl+a r enters, enter/escape leaves.
rex.mode("repeat", { exclusive = true })
rex.bind("ctrl+a>r", "client.mode.enter", { name = "repeat" })
rex.bind("repeat/enter", "client.mode.exit")
rex.bind("repeat/escape", "client.mode.exit")
rex.bind("repeat/shift+h", "pane.resize", { amount = 5, direction = "left" })
rex.bind("repeat/shift+j", "pane.resize", { amount = 5, direction = "down" })
rex.bind("repeat/shift+k", "pane.resize", { amount = 5, direction = "up" })
rex.bind("repeat/shift+l", "pane.resize", { amount = 5, direction = "right" })
rex.bind("repeat/ctrl+h", "client.tab.previous")
rex.bind("repeat/ctrl+l", "client.tab.next")

-- Palette actions
require("nh")
require("projects")
require("git")
require("pi_worker")

rex.bind("ctrl+a>shift+o", "open_project")
rex.bind("ctrl+a>b", "git_switch_branch")
rex.bind("ctrl+a>shift+w", "pi_worker")
rex.bind("ctrl+a>shift+b", "nh_darwin_build")
rex.bind("ctrl+a>shift+s", "nh_darwin_switch")

-- Program resume: what comes back after the Rex server restarts.
-- Check with `rex config check`, or `rex block call -b "$REX_BLOCK"
-- program_resume_records` in a pane.

-- Neovim reports `nvim -S <session>` itself (home/nvim/config/lua/rex-resume.lua).
-- -S runs the file as a script, so trust only its own sessions directory.
rex.set("resume.trust.nvim", {
	command = { "nvim", "-S", rex.match.under("~/.local/state/nvim/sessions") },
})

-- ssh to a host, without a remote command, comes back connected.
rex.set("resume.trust.ssh", {
	command = { "ssh", rex.match.any },
	flags = { ["-A"] = "keep", ["-p"] = { "keep", values = 1 } },
	detect = true,
})

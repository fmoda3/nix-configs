-- nh: build or switch this machine's config in a new tab that stays open,
-- reporting working/done/error (OSC 7501) so the tab shows how it went.
local NIX_CONFIGS = os.getenv("HOME") .. "/.nix-configs"
local NH_SCRIPT = [[
status() {
	printf '\033]7501;state=%s:app=nh:msg=%s\033\\' "$1" "$(printf %s "$2" | base64 | tr -d '\n')"
}
status working "nh darwin $1"
nh darwin "$@"
rc=$?
if [ "$rc" -eq 0 ]; then
	status done "nh darwin $1 finished"
else
	status error "nh darwin $1 failed (exit $rc)"
fi
exit "$rc"
]]

for _, sub in ipairs({ "build", "switch" }) do
	rex.action({
		name = "nh_darwin_" .. sub,
		title = "nh darwin " .. sub,
		description = "Run `nh darwin " .. sub .. "` for ~/.nix-configs in a new tab",
		category = "Nix",
		keywords = "nix darwin rebuild nh " .. sub,
		run = function()
			local _, err = rex.session.new_window({
				window_label = "nh " .. sub,
				layout = rex.layout.block({
					flavor = "com.superlogical.terminal.shell",
					options = {
						command = { "sh", "-c", NH_SCRIPT, "nh", sub },
						cwd = NIX_CONFIGS,
						exit = { on_completion = false },
					},
				}),
			})
			if err ~= nil then
				error(err, 0)
			end
		end,
	})
end

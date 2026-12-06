# Program status (OSC 7501) for commands run at the fish prompt in Rex:
# https://www.superlogical.com/rex/docs/build/program-status
#
# A command shows as working while it runs, so an unfocused tab gets a
# spinner. One that ran at least rex_status_min_seconds is left as done or
# error for you to find; shorter ones and ctrl-c leave nothing behind.
# Interactive programs (editors, pagers, shells, agents) are skipped: they
# would spin for as long as they're open, and agents report for themselves.

status is-interactive; or return
set -q REX_BLOCK; or return

set -q rex_status_min_seconds; or set -g rex_status_min_seconds 10
set -q rex_status_ignore; or set -g rex_status_ignore \
    nvim vim vi view vimdiff nano emacs \
    less more man bat delta fzf \
    ssh mosh et \
    fish bash zsh sh nu \
    pi claude codex opencode \
    lazygit tig yazi y btop htop top watch \
    python python3 node irb iex ghci psql sqlite3 \
    'nix develop' 'nix shell' 'nix repl' nix-shell 'git log' 'git diff' 'git show' \
    'jj log' 'jj diff' 'jj show'

# Pure: the program a command line runs, past prefixes that wrap it.
function __rex_status_words
    set -l words (string split -n ' ' -- (string trim -- $argv[1]))
    while set -q words[1]
        switch $words[1]
            case sudo command builtin exec time nohup env '*=*'
                set -e words[1]
            case '*'
                break
        end
    end
    string join ' ' -- $words[1..2]
end

function __rex_status_skip -a line
    set -l words (string split ' ' -- (__rex_status_words $line))
    contains -- $words[1] $rex_status_ignore; or contains -- "$words[1] $words[2]" $rex_status_ignore
end

function __rex_status_b64 -a text
    # One line, no control characters, within the protocol's msg limit.
    set text (string replace -ra '[[:cntrl:]]+' ' ' -- $text | string trim | string sub -l 200)
    printf '%s' $text | base64 | string join ''
end

function __rex_status_send
    printf '\e]7501;%s\e\\' (string join ':' -- $argv)
end

function __rex_status_preexec --on-event fish_preexec
    set -e __rex_status_active
    set -l line (string join ' ' -- $argv)
    test -n (string trim -- $line); or return
    __rex_status_skip $line; and return

    set -g __rex_status_active $line
    set -l app (string split ' ' -- (__rex_status_words $line))[1]
    set app (string replace -ra '[^A-Za-z0-9_.+-]' '' -- $app | string sub -l 32)
    set -g __rex_status_app
    test -n "$app"; and set __rex_status_app app=$app
    __rex_status_send state=working $__rex_status_app msg=(__rex_status_b64 $line)
end

function __rex_status_postexec --on-event fish_postexec
    set -l code $status
    set -q __rex_status_active; or return
    set -l line $__rex_status_active
    set -e __rex_status_active

    # Interrupted (ctrl-c), or quick enough that you watched it finish.
    if test $code -eq 130; or test $CMD_DURATION -lt (math "$rex_status_min_seconds * 1000")
        __rex_status_send state=clear
        return
    end

    if test $code -eq 0
        __rex_status_send state=done $__rex_status_app msg=(__rex_status_b64 $line)
    else
        __rex_status_send state=error $__rex_status_app msg=(__rex_status_b64 "exit $code: $line")
    end
end

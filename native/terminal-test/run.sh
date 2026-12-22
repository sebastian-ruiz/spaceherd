#!/bin/bash
# run.sh PORT COMMAND: runs COMMAND in the test app, cut off from your real herdr.
# run.sh - COMMAND: runs COMMAND in the same clean environment, without the app.
here="$(cd "$(dirname "$0")" && pwd)"; b="$here/build"; port=$1; shift
mkdir -p "$b"/{config/herdr,state,zsh}
# copy_on_select is off because herdr copies with pbcopy, to your real clipboard.
printf 'onboarding = false\n[ui]\ncopy_on_select = false\n[ui.sound]\nenabled = false\n[terminal]\nkitty_graphics = true\n' > "$b/config/herdr/config.toml"
printf "PROMPT='%%1~ > '\nunset HISTFILE\n" > "$b/zsh/.zshrc"
printf 'font-size = 13\nterm = xterm-256color\nclipboard-read = allow\nclipboard-write = allow\n' > "$b/ghostty.conf"
clean=(env -i "HOME=$HOME" "USER=$USER" "LOGNAME=$USER" SHELL=/bin/zsh LANG=en_US.UTF-8 COLORTERM=truecolor TERM=xterm-256color
  "PATH=$HOME/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  "ZDOTDIR=$b/zsh" "XDG_CONFIG_HOME=$b/config" "XDG_STATE_HOME=$b/state")
if [ "$port" = - ]; then exec "${clean[@]}" "$@"; fi
exec "${clean[@]}" "GTPORT=$port" "GTCONF=$b/ghostty.conf" "GTCMD=$*" "$b/gterm"

# Project Sessions

**Close everything. Pick up where you left off.**

One click brings your work back: the page you were reading, the command running in your terminal
and the files open in Neovim, each in its workspace.

- **Save all** or just **This workspace**
- **Resume** without duplicating what is already open
- **Update** and **Edit** your saves any time
- Make it yours: opacity, blur, panel size, what gets restored and which apps to ignore

![Project Sessions](preview.png)

## Install
    serpantinum plugin link ./project-sessions
Then add the "Sessions" module to the bar.

## Use
Click "Save all" or "This workspace", then "Resume". "Update" overwrites a save and "Edit" changes its commands.
Options are in Settings → Plugins → Project Sessions.

## Limits
- Only the visible browser tab of each window is saved (read from local history).
- Unsaved file changes are not restored. Commands such as sudo, rm and git are not rerun.
- Blur needs a compositor that supports background blur, with blur turned on.

## Requirements
`python3` and `sh`. Optional: `nvim`, and the tool of your compositor (`hyprctl`, `niri` or `swaymsg`).

## Privacy and permissions
`exec` and `compositor` are used to list windows, read processes and start apps. To find the open page it reads
a temporary copy of your browser history; to resume terminals it reads their folder and running command.
Saves stay on your computer and may contain addresses and commands.

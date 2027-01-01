# Project Sessions

**Close everything. Pick up where you left off.**

One click brings your work back: the page you were reading, the command running in your terminal
and the files open in Neovim, each in its workspace.

- **Save all** or just **This workspace**
- **Resume** without duplicating what is already open
- **Update** and **Edit** your saves any time
- Make it yours: what gets restored and which apps to ignore

![Project Sessions](preview.png)

## Install
    serpantinum plugin install kleberzin245-GIT/serpantinum-project-sessions
For a local checkout, run `serpantinum plugin link .` inside it.

Then add the "Sessions" module to the bar.

## Use
Click "Save all" or "This workspace", then "Resume". "Update" overwrites a save and "Edit" changes its commands.
Options are in Settings → Plugins → Project Sessions.

## Settings
- **Appearance**: the popup uses the shell's native wallpaper blur and theme element opacity, following the shell theme. There is no plugin transparency/blur toggle; adjust blur and element opacity in the shell theme settings. When the shell theme is solid, the popup is solid.
- **Auto save** (off by default): periodically captures the current windows into an “Auto save” session, without interrupting you. The interval is in minutes (default 15, max 360) and the name is configurable.
- **Quick resume** (menu bar): resumes the most recent saved session, preferring manual saves over Auto save. It skips what is already open.
- **Save / Update / Edit / Delete**: normal session management; profiles assign sessions to a project or leave them unassigned.
- **Transfer**: export a JSON file (sessions, profiles and recent history) or import one. Exports are versioned and safe to open elsewhere; imports validate commands and skip anything that is not allowed.
- Other options control the restore timeout, whether already-open windows are skipped, whether the browser page/terminal command/nvim files are restored, which apps to exclude, and the default save name.

## Import / export
The export is a JSON document with `format: "project-sessions"` and `version: 2`. Import merges it with your current sessions and profiles, assigns new ids/names when needed, and reports how many sessions and items were skipped. Imported or saved commands are never passed to a shell as text: they are parsed into argument lists and must pass the same allowlist and argument validation as normal saves. Terminals only rerun an allowlisted inner command (editors, monitors, file managers or `npm`/`pnpm`/`yarn` dev), so a backup file cannot run arbitrary commands.

## Limits
- Up to 300 sessions, 100 commands per session and 50 profiles. Import/export files are capped at 5 MB; extra imported sessions are skipped.
- Terminal folders and commands are restored only in kitty, foot, Alacritty and Ghostty, on Hyprland, niri and Sway. Mango and Umbriel give no process id, so none are restored there.
- Only editors, system monitors, file managers and `npm run dev`, `npm start`, `pnpm dev`, `yarn dev` are rerun. Anything else reopens the folder only.
- When one terminal process has several windows, they all go to the workspace of the first.
- Only the visible browser tab of each window is saved. Unsaved file changes are not restored.
- A window that takes longer than the wait limit is not tracked by "Close".

## Requirements
`python3` and `sh`. Optional: `nvim`, and the tool of your compositor (`hyprctl`, `niri` or `swaymsg`).

## Privacy and permissions
`exec` and `compositor` are used to list windows, read processes and start apps. To find the open page it reads
a temporary copy of your browser history; to resume terminals it reads their folder and running command.
Saves stay on your computer and may contain addresses and commands.

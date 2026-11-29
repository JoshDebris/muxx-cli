![MUXX-CLI v1.0.8 environment check in Cmder](assets/muxx-cli-screenshot.png)

# MUXX-CLI

Fast developer environment diagnostics for Windows.

Check your machine. Find missing tools. Install what you need.

MUXX first. Fancy later.

```powershell
muxx
muxx check php node composer
muxx install php
muxx update
muxx doc
muxx doctor
muxx where php
muxx repair --path --dry-run
muxx help
```

## Install

```powershell
iex (irm https://raw.githubusercontent.com/JoshDebris/muxx-cli/main/install.ps1)
```

## Uninstall

```powershell
iex (irm https://raw.githubusercontent.com/JoshDebris/muxx-cli/main/uninstall.ps1)
```

## Repair PATH

Use `muxx repair --path --dry-run` to preview discovered directories,
`muxx repair --path --yes` to apply them to your User PATH, and
`muxx repair --path --undo` to restore the latest backup in
`~/.muxx/backups`. Undo checks for intervening User PATH changes before restoring.
MUXX keeps existing PATH entries and skips a directory if it would expose a
command name already supplied by another permanent PATH directory. The preview
names the conflicting command and its location. For conflicts limited to the
current session, MUXX can update User PATH while preserving the active session.
MSBuild and tools with multiple candidate directories require manual review.

To update the current PowerShell session as well, run
`& .\muxx.ps1 repair --path --yes` or
`& .\muxx.ps1 repair --path --undo` from the MUXX directory.
The `muxx.cmd` launcher runs in a child process. Open a new terminal to pick up
its User PATH changes.

## Analyze and clean PATH

- Run `muxx path` or `muxx path --check` to inspect Machine, User and Process PATH.
- Run `muxx path --clean --dry-run` to preview User PATH removals.
- Run `muxx path --clean --yes` to apply the cleanup and save a JSON backup
  under `~/.muxx/backups`. Run `muxx path --undo` to restore the latest User
  cleanup if its result still matches the current User PATH.
- Add `--machine` to a cleanup or undo command to target Machine PATH. Preview
  works without elevation. Applying or undoing Machine changes needs an
  administrator terminal.

Cleanup preserves the exact spelling and order of the entries it keeps. User
cleanup removes verified duplicates already in Machine PATH and confirmed
invalid local directories. Network paths, unavailable or removable drives,
unresolved variables and paths with unknown access stay for manual review.
Review the preview before applying. The running Process PATH is read-only
for this command. Open a new terminal after an apply or undo.

## Portable Cmder tools

MUXX looks for Cmder using CMDER_ROOT, ConEmu, the launcher, uninstall entries
and common portable or per-user installation locations. Check, where, doctor and
PATH repair share the same discovery rules. A tool already on PATH takes
precedence. A discovered tool outside PATH is reported as a warning.

For bundled Git, MUXX prefers Git for Windows' cmd directory. For tools such as
ripgrep, it proposes the directory containing the executable in Cmder's bin
tree. MUXX can add those individual directories to User PATH even when they are
already available in the current Cmder session. Git's MinGW directories require
manual review, and the rest of Cmder's shell environment is left to Cmder.

## Terminal output

The quick check and `muxx check --all` show the static `>_MUXX` banner
when the interactive terminal has room for its 63 columns. Use
`--no-banner` to keep the compact header. With colors disabled, the banner
is monochrome. Redirected and JSON output use the compact layout or plain JSON.
The artwork follows the [FIGlet Banner3-D font](https://www.figlet.org/cgi-bin/fontdb_example.cgi?font=banner3-D.flf).

`muxx.cmd` uses `pwsh.exe` from PATH or the standard PowerShell 7
installation location, then falls back to Windows PowerShell 5.1. The
wrapper loads no profiles. The System and Info views distinguish the running
engine from the versions discovered through executable or registry metadata.
Windows PowerShell may report its registered version when MUXX runs under
PowerShell 7.

If you are upgrading an installed copy to v1.0.8, run the installer once
to replace the existing launcher. Self-updates keep the running batch file
in place. The launcher in the extracted ZIP is ready to use.

MUXX uses native PowerShell console colors. Cyan accents the header and
coverage bar, green marks installed tools, yellow marks missing tools,
dark yellow marks warnings, and red marks errors.

The terminal UI automatically uses plain text for redirected output or a
non-interactive host. Use `--no-color` or set `NO_COLOR=1` to disable
MUXX colors. Use `--color` to override `NO_COLOR` in an interactive terminal.
`--no-color` takes precedence if both flags are supplied. Use `--ascii` to
force ASCII status markers and coverage bars.

For scripting, `muxx --json`, `muxx check --all --json`,
`muxx where git --json`, and `muxx path --check --json` each emit a single
JSON document on stdout. JSON mode skips visual output and interactive install
offers. Failed JSON commands emit a JSON error and keep their failure exit code.

## Design Principles

- Runs on every Windows machine.
- No external dependencies.
- No required fonts.
- No PowerShell modules.
- No Internet connection required for checks.
- Internet only required for optional installations.
- Fast default command.
- Expensive checks are opt-in.
- All CLI output is English.

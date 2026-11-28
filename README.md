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
MSBuild and tools with multiple candidate directories require manual review.

To update the current PowerShell session as well, run
`& .\muxx.ps1 repair --path --yes` or
`& .\muxx.ps1 repair --path --undo` from the MUXX directory.
The `muxx.cmd` launcher runs in a child process. Open a new terminal to pick up
its User PATH changes.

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

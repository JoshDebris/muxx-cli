# Changelog

## 1.0.8

- Show a static Banner3-D wordmark on interactive quick and full checks when it fits.
- Add `--no-banner` to keep the compact header.
- Prefer PowerShell 7 in the CMD launcher, including standard installations outside PATH.
- Show the active PowerShell runtime separately from discovered installed versions.
- Improve contrast and detect Unicode separately from color support.
- Re-run the installer once on existing installations to pick up the new launcher.

## 1.0.7

- Unify terminal headers, status tables, summaries, and the environment coverage bar.
- Use a single updating progress line in interactive terminals and plain text when redirected.
- Add ASCII and color controls, and standalone JSON output for check, where, and PATH analysis.

## 1.0.6

- Preserve the installed batch launcher during self-updates so cmd.exe can finish reading it.

- Analyze Machine, User and Process PATH separately, including duplicates and unavailable entries.
- Preview, back up, clean and undo User PATH changes. Machine cleanup requires an explicit scope and elevation.
- Keep entries that cannot be safely verified, including network and unavailable-volume paths.

## 1.0.5

- Use shared tool discovery in check, where, doctor, and PATH repair.
- Detect portable Cmder tools outside a Cmder session and prefer bundled Git's cmd directory.
- Report command-name conflicts before changing PATH and skip conflicting directories.
- Launch Windows PowerShell by its system path when running muxx.cmd.

## 1.0.4

- Add User PATH repair with preview, backups and undo.
- Stage all update downloads before replacing the installed files.

## 1.0.3 - 2026-11-04

- Detect MSBuild installed with Visual Studio or Build Tools via the bundled
  `vswhere.exe`, including Visual Studio 2026 and custom installation paths.
- Preserve PATH precedence and report discovered MSBuild installations outside
  PATH as installed with a warning instead of suggesting a new installation.
- Ignore missing executable paths and failed or timed-out discovery results.
- Add MSBuild discovery regression tests.

### Validation

- Windows PowerShell 5.1 smoke tests and MSBuild discovery tests.
- Live `muxx check msbuild` and `muxx where msbuild` against Build Tools 2026.

### Use the ZIP locally

Extract the archive and run `./muxx.cmd version` or `./muxx.cmd check msbuild`
from the extracted directory. `install.ps1` downloads from GitHub main and
does not install the extracted local files.

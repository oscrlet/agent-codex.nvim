# agent-codex.nvim · 0.2.0

The launch component resolves executable paths, arguments
and environment overrides for the App Server, native CLI and managed daemon.
The caller owns the process, project directory, requests and editor UI.

## Install and use

Place this checkout on Neovim's runtimepath or register it as a local plugin.
The resolver requires Neovim 0.10+ with Lua support. It has no other plugin
dependencies. Resolution is lazy and never starts a child process.

```lua
local resolve = require("agent_codex.launch").new({
  executable = "codex",
  model = "your-model", -- optional App Server override
  env = { HTTPS_PROXY = "http://localhost:8080" }, -- optional child overrides
})
local server, err = resolve("server")
if not server then return vim.notify(err, vim.log.levels.ERROR) end
-- Supply server.command and server.env to the stdio client.
local cli = assert(resolve("cli"))
local version = assert(resolve("daemon", "version"))
```

- Use an absolute executable path or a program name on the editor's PATH.
  Omitting the option selects `codex`. Each successful resolution pins that
  path for the lifetime of this resolver. A missing executable returns
  `nil, reason`. Create a new resolver after changing the profile or PATH.
- The result is a fresh `{ command = argv, env = overrides }` table. Use the
  argv array directly and set the working directory through the process API.
  Environment overrides must map string keys to string values. A child PATH
  override does not participate in resolving the executable.
  The resolver never reads a project file or modifies the editor environment.
  Pass only trusted settings. Keep credential values out of logs.
- Daemon actions are `version`, `start`, `restart` and `stop`. The caller
  remains responsible for confirming any operation with side effects.
- For a legacy stdio wrapper, supply `command = { program, ... }` instead
  of `executable`. Its arguments are preserved, including any model selection.
  Supply `cli_executable` for native operations on such profiles. The only
  inferred CLI is a direct `codex app-server` or `codex.exe app-server` command.

## Offline verification

Run on a POSIX host with Neovim and `/bin/sh` from this checkout, or pass the
absolute test path from any other working directory.

```sh
nvim --headless -u NONE -i NONE -l tests/launch.lua
```

The test creates two temporary programs named `codex`. It exercises both
programs, a legacy wrapper, a changed PATH, invalid inputs, model argument
boundaries, environment isolation and removal of the selected executable.
It requires no Codex installation, service, account or network access.

## Read-only inventory of a legacy backup

Run from this checkout against a trusted offline copy of the old
`codex-workbench` directory. Pass the exact original Workspace names.
The example prints counts only.

```sh
ARCHIVE="/absolute/path/to/copy/codex-workbench" \
  nvim --headless -u NONE -i NONE --cmd 'set runtimepath^=.' \
  +'lua local report = assert(require("agent_codex.legacy").inspect(vim.env.ARCHIVE, {"A", "B"})); print(report.complete, #report.sessions, #report.documents, #report.presets)' +q
```

`inspect(dir, names)` requires an absolute directory. It never discovers live
data, runs Codex or writes files. It reads only selected legacy session JSON
indexes, enumerates regular hashed snapshot and preset filenames, and ignores
backup and temporary files. The root strings in those indexes are used exactly
as saved, even after moving a project. It never opens the projects themselves.
Document and preset contents remain unread.

The returned `sessions`, `documents` and `presets` lists contain filenames,
status and known references. Treat the original roots, local keys and
Workspace names as private metadata. Shared documents appear once with all
matched Workspaces. A missing archive or unsafe subdirectory returns
`nil, reason`.

- `present` means a matching file exists. Snapshot bodies are not validated.
- `missing` means an index references a snapshot or project preset file
  that is absent. Presets and local snapshots can be optional.
- `invalid` marks an unreadable or malformed selected index, and `unsafe`
  marks an entry that is not a regular file.
- `complete` means the supplied names cover all available session indexes,
  each requested index parsed, and the sessions directory exists. Only then
  can a file without references be marked `orphan`. Otherwise unassociated
  files are `unmapped`. Orphan status only describes these indexes and never
  implies the file is safe to delete.

Run the synthetic inventory tests in a temporary tree with
`nvim --headless -u NONE -i NONE -l tests/legacy.lua`.

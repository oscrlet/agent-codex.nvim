# agent-codex.nvim · 0.3.0

Codex App Server transport for Neovim. The Workbench integration and the
minimal Agent API 1 adapter share a stdio client, launch resolver and turn
request encoder. Loading the plugin installs no UI, commands or keymaps.

## Minimal conversation

Install [agent.nvim](https://github.com/oscrlet/agent.nvim) 0.2.0 and this
plugin on the runtimepath. Use a trusted launch profile and an absolute
project directory. The host supplies stable project and conversation IDs.

```lua
local app = require("agent").setup({
  adapters = { codex = require("agent_codex") },
  profiles = { work = { adapter = "codex", domain = "my-account", executable = "codex" } },
})
local ref = assert(app:open({
  profile = "work", project = "project-1", cwd = vim.uv.cwd(), id = "conversation-1",
}))
local unsubscribe = app:subscribe(ref, function()
  local view = app:view(ref)
  -- Render from view.status, view.messages and app:pending() in the host.
end)
-- Only submit in response to explicit user intent.
local operation = assert(app:submit(ref, { revision = 1, parts = { { kind = "text", text = "Hello" } } }))
```

- A project and backend profile share a connection. The first submit creates
  a thread. Further submissions continue it. After disconnect, the same app
  can resume a finished thread after verifying its ID and working directory.
- Submission is confirmed by a start response or a matching user message
  client ID. An uncertain submission blocks further sends. No automatic retry.
  A stream snapshot conflicting with received text invalidates only its turn.
- For command and file approvals, render the complete prompt and offered
  choices. Pass a user-selected decision to `app:reply(item.id, choice)`.
  Other server requests receive an unsupported-method error. The full
  Workbench plugin owns questionnaires, history, tools and rich input.
- `app:interrupt(ref)` targets the active turn. Wait for its terminal event.
  `app:disconnect(ref)` closes the shared connection and expires its pending
  requests. Use the returned unsubscribe function to remove one view.
- The minimal path and the full Workbench use separate clients. Choose one
  owner for each conversation. No incoming message is forwarded between them.

## Transport and launch profiles

`agent_codex.rpc.new(opts)` owns a lazy stdio job and request timers.
`agent_codex.turn` encodes start, steer and interrupt calls and classifies
responses. Both are usable from the Workbench without loading agent.nvim.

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
nvim --headless -u NONE -i NONE -l tests/turn.lua
nvim --headless -u NONE -i NONE -l tests/adapter.lua
```

The adapter test uses an isolated Neovim subprocess as the stdio peer.
Set `NVIM_PLUGIN_DEV_AGENT` to the absolute path of agent.nvim if it is
neither on the runtimepath nor in a sibling checkout.

The launch test creates two temporary programs named `codex`. It exercises both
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

See [offline project relocation](docs/RELOCATE.md) for the preview, import and rollback workflow.

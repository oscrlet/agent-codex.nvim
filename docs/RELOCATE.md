# Restore Codex documents after a local project move

This offline tool imports selected Codex Workspace indexes into a fresh state
directory. It keeps thread IDs, drafts, review state, structured attachments
and project presets. It never starts Codex, submits messages or changes the
backend working directory. A thread whose server still reports the old
directory cannot be used for sending from the new project.

## Preview and confirm

Close writers first. Use a consistent **backup** of the old
`stdpath("state")/codex-workbench` directory. Keep the original Workspace
layout separately. Choose a private, empty profile and create its state parent
directory. Use canonical absolute paths without symlinks. The old project may
be gone. The new project must already exist. Check that you selected the
correct checkout, especially when using copies or Git worktrees.

Run from this plugin checkout. This example uses the default app name
`nvim`. Adjust the new state parent if using a different `NVIM_APPNAME`.

```bash
src="$HOME/backups/codex-workbench"
state="$HOME/recovery/state"
dst="$state/nvim/codex-workbench"
old="$HOME/old project"
new="$HOME/new project"
mkdir -p -m 700 "$state/nvim"
run=(nvim --headless -u NONE -i NONE -l lua/agent_codex/relocate.lua)
"${run[@]}" plan "$src" "$dst" "$old" "$new" Work Personal
```

Replace `Work Personal` with the exact Workspace names to restore. Preview
reads only the selected indexes and referenced snapshots and presets. It
writes nothing. Review the paths and counts, including missing thread
snapshots. A missing thread snapshot may represent an unopened conversation.
A missing referenced draft, a conflicting project, an unfinished context
transaction or an unsafe attachment fails the preview.

Copy the preview's checksum into the next command to authorize this specific
source, destination, set of Workspaces, project identity and file contents.

```bash
digest='paste the checksum from the preview here'
"${run[@]}" apply "$src" "$dst" "$old" "$new" "--confirm=$digest" Work Personal
```

Start the editor with `XDG_STATE_HOME="$state"` or use the integration
launcher's `NVIM_CODEX_TEST_STATE="$state"` override. Verify
`:echo stdpath("state")` before opening anything. Open the same named
Workspace with the new project root and locate the conversation in Documents
or Router. The tool only manages Codex data. Editor layouts, repository files,
account credentials and server history stay with their respective owners.

## Retry and withdraw

A new import is staged beside the destination. A single directory rename
publishes it. An interruption may leave a private `.stage-*` sibling.
The next run ignores unfinished stages. Existing destination contents are
never merged. Reapplying the same plan after restart reports `unchanged`
when every imported file still matches. Changes to source data or the project
directory identity invalidate the previous confirmation.

Close writers before withdrawing an unchanged import. The command moves it to
a `.withdrawn-*` sibling for inspection. To return to the original state,
use the previous profile.

```bash
"${run[@]}" rollback "$src" "$dst" "$old" "$new" "--confirm=$digest" Work Personal
```

If the new profile contains edits, changed indexes or extra files, withdrawal
is refused. Preserve it separately and switch profiles. No remote operation
can be reversed by changing local state. Unselected and unreferenced files,
including before-apply backups, remain in the original archive. Only structured
source paths in the moved project are remapped. User text, excerpts and
historical path mentions are preserved. Missing source files stay unresolved.

## Host API and tests

```lua
local move = require("agent_codex.relocate")
local plan, err = move.plan({
  source = archive, target = destination, from = previous_root, to = current_root,
  workspaces = { "Work", "Personal" },
})
if not plan then return vim.notify(err, vim.log.levels.ERROR) end
-- Keep this exact plan until the user explicitly confirms a preview.
-- move.apply(plan, true) or move.rollback(plan, true) returns a result or nil, reason.
```

Use the standalone synthetic test or include a Codex plugin checkout to
verify a fresh Neovim process can load the resulting documents and indexes.

```bash
nvim --headless -u NONE -i NONE -l tests/relocate.lua
CODEX_PLUGIN_DIR="$PWD/../codex.nvim" nvim --headless -u NONE -i NONE -l tests/relocate.lua
```

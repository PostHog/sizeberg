# Changelog

## 0.2.1

- Auto cleanup and the cleanup sheet no longer count files git ignores as lost when nothing would be lost: content git already has in the worktree's HEAD (like a `.env` copied from `.env.example`), compiled binaries (Mach-O, ELF), folders holding only build output or nothing, `next-env.d.ts` and watchman cookies. A folder now counts only when a file inside it would be lost. Before, almost every stale worktree kept a `.env` from setup and auto cleanup never took it: on the test machine it may now delete 83 of 93 stale worktrees, up from 5.
- Releases wait for an approval in Slack from the Stamphog release gate before they are signed or published to Homebrew.

## 0.2.0

- Correct numbers past 192 items. Shared data was tracked in a 256-bit set, so with more items, item 300 counted as item 236 and some items counted as "outside the scan". Items got each other's bytes, or none: on the test machine, with 518 items, "Uses" read 481 GB instead of 423 GB, and 24 worktrees claimed to get back more than Finder shows. There is no item limit now, and folders next to repositories are no longer lumped into "Other folders".
- Worktrees whose commits all stay on a branch or a remote now count as stale after 7 quiet days (was 21). Unpushed commits on a branch are no longer local work: `git worktree remove` keeps the branch, so `git worktree add <path> <branch>` brings the work back. Commits on a detached HEAD are on no branch and still hold a worktree back, and so do uncommitted changes. On the test machine this took the safe plan from 29 worktrees and 42 GB to 177 worktrees and 122 GB.
- Clean Up checks for commits on no branch right before removing a worktree, in place of commits on no remote.
- The whole disk in four parts, the same in the sidebar, the menu bar and the text report: your setup (macOS, apps and Homebrew, your checkouts and folders), leftovers (worktrees, caches, agent waste, container disks), not scanned, and free. On the test machine 164 GB of the volume is outside the scan.
- New "Folders in ~/.cache" section under Agent waste: folders there without a cache marker, one item each. Agents had moved run output and clones from /tmp to ~/.cache, where SizeBerg did not look: 113 folders and about 97 GB on the test machine. A folder can go after 7 days without changes and with no process using it; one that holds a git repository stays.
- Apps and Homebrew are listed for their size only, never offered for deletion.
- Auto cleanup, off by default: "Clean up safe leftovers every hour" in the menu bar deletes stale worktrees without local work, and agent scratch, temp leftovers and tool caches unchanged for 2 days, once an hour after a background scan. Each item is checked again right before it goes; a worktree with files git ignores that only it holds, like a `.env`, stays. From a row of idle sessions or temp folders it takes the folders that are ready and keeps the rest for a later run. Turning it off stops a run between items, and Clean Up waits while a run goes on. The menu shows what it freed in the last 24 hours, measured as free space, and why an item could not be deleted.
- One set of words for sizes everywhere, the app, the menu bar and the command line: **free** (empty space, as Finder shows it), **get back** (what deleting returns), **uses** (space really taken), **Finder shows** (every copy counted in full) and **shared**. They replace "du says", "Really on disk", "Frees alone", "Frees if deleted" and "Can free". The menu bar and the sidebar show the same free space and the same disk bar; before, they differed by the space macOS can purge.
- Settings window (⌘, or the gear in the menu bar) with the auto cleanup switch and its recent runs: when each ran, what it got back, which items went, and what failed and why, for 30 days.
- New Disk page at the top of the sidebar: each part of the disk with its pieces, what deleting the leftovers gets back, and a chart of the parts over the last 30 days with how each moved in the last week. A new warning says when the part SizeBerg does not scan grows 20 GB between scans, the way agents moving their output to ~/.cache would.
- Clear Cache (⌥⌘R, `--clear-cache`) forgets the last report and the scan cache only; the disk history and the auto cleanup log stay.

## 0.1.10

- The menu bar reads free space off the main thread. On a busy disk the reading can take a moment, and the menu and window froze for that long, at start and every 5 minutes.

## 0.1.9

- SizeBerg now lives in the menu bar. It keeps running after the window closes, with a Dock icon only while the window is open, and starts at login (remove it in System Settings if you do not want that). The menu shows free space, what can go, and when it last scanned.
- Two warnings, with fixed thresholds: free space under 10% or dropping 20 GB within an hour, and temp and agent folders growing 20 GB between scans. Each says how much SizeBerg can free.
- Scans without the window run about every 6 hours, or right after free space drops, as a separate low-priority process that gives its memory back when it exits.
- Rescans are incremental again. Since 0.1.8, thousands of temp folders made the change query fail, so every scan read everything.

## 0.1.8

- New "Agent waste" filter for what coding agents and their tools leave outside checkouts. Each kind of waste is one row, with its items below it, the way a main checkout holds its worktrees:
  - Claude Code scratchpads: a session that a process uses gets a row of its own, with that process named. Idle sessions that can go make one row per project. A session can go after a day without changes (was 3 days), when no process works in its folder or has a file open there.
  - Leftover temp folders: folders in `/tmp` and `$TMPDIR` with a generated name, like Python's `tmpk3x_9a1b` or mktemp's `tmp.Ab12Cd34`, grouped by name. Killed or crashed runs never remove them. They can go after 6 hours without changes and with no process using them.
  - Tool caches in temp folders: folders marked with `CACHEDIR.TAG` in `~/.cache` and the temp folders, such as a Cargo target folder per agent run.
  - The rest of `/tmp`, `$TMPDIR` and the Claude Code transcripts, for their size only.
- The check for a process in a folder now also finds processes with a file open there, not only ones whose current folder it is.
- The scan cache moved to `~/Library/Application Support/SizeBerg`, so cleaners that empty `~/Library/Caches`, like Mole, no longer force a full rescan. The old folder moves over on first start.
- "Group worktrees under main checkout" is now "Group worktrees and agent waste".
- The Cleanup column shows a verdict instead of five dots: Safe, Likely, Recent, In use or Risky, after what deleting would lose. Size stays in its own column, and the list still sorts by size weighted by how sure the scan is.
- The cleanup bar shows what the review sheet will delete, on the Delete button itself. Selected items the app does not delete itself show as "need you", with the reason and a way to deselect them.
- Deleting agent waste checks every folder of an item again, even when the first one is already gone, and looks at every file inside for recent changes and sockets. Folders go in batches, so an item with thousands of temp folders no longer fails on the shell's argument limit. A file that Docker or OrbStack holds open in a temp folder keeps it.

## 0.1.7

- A worktree whose only untracked files are symlinks, such as the `node_modules` links agent tools put into each worktree, no longer counts as having uncommitted changes. An ignore rule like `node_modules/` matches folders only, so git lists those links. Delete removes the links first, never what they point to, and then runs `git worktree remove` as before.
- Background helpers such as OrbStack and Docker Desktop no longer keep a worktree or folder from being deleted. They keep the current folder of the terminal they were first started from, for days, without working there.
- A test makes sure the check for uncommitted changes leaves the git index untouched, because its modification time is what tells when a worktree was last used.

## 0.1.6

- Folders next to your repositories are offered for deletion only where they look like leftovers: in a code folder with at least 5 repositories, where plain folders are at most a quarter of what it holds. Elsewhere, such as a few repositories with your own projects beside them, or anything in Documents, Desktop or Downloads, they are listed with their size but not offered. Build output and caches inside them can still go with Build Output.
- A plain folder that holds git repositories or worktrees, such as a folder you keep worktrees in, is never offered for deletion, and Delete checks for git data at any depth first. Before, `rm -rf` on such a folder would have deleted those worktrees without the checks for uncommitted and unpushed work.

## 0.1.5

- A squash-merge match must also merge into the squash commit without changing it. Patch ids leave out where a change sits, so an edit moved to another block could still count as merged.
- The GitHub check only counts pull requests merged into the default branch. A stacked pull request merged into a branch that never reached it no longer makes its worktree look merged.

## 0.1.4

- Runs on macOS 15 Sequoia. Liquid Glass buttons and the toolbar spacer sit behind availability checks, so Sequoia shows the classic look. CI now launches each build on a macOS 15 runner and scans a test repository there.
- Clean Up skips a worktree or folder that any running process works in, such as a dev server, an editor or a terminal tab, and names it. Before, only Claude Code and Codex agents kept a worktree.
- The cleanup sheet names files git ignores that deleting a worktree would lose, such as `.env.local` or notes, with secret-looking ones in orange. `git worktree remove` deletes those without asking. Rebuildable tool output and files identical to the main checkout's copy are left out.
- The shared Go caches that hogli moved to `~/.cache/posthog/go` and `go-build` show up as cache items.
- Claude Code scratchpads in `/private/tmp/claude-<uid>` show up as one item, for sessions idle for 3 days or more. A running session keeps its scratch folder, and so does a session that holds a git clone or worktree, which may hold the only copy of its commits. Delete checks each folder again first.
- Clean Up asks git for untracked files explicitly. With `status.showUntrackedFiles=no` set, a worktree with new, never-added files looked clean, and `git worktree remove` deleted them.
- Build output in a plain folder that holds a repository, or in a clone inside a checkout, is checked against that repository, so folders with files git tracks stay there too.
- Squash-merge matching keeps whitespace, so a re-indent committed after the merge counts as new work.

## 0.1.3

- Finds your code wherever it lives. Scans looked only in `~/workspace`; now SizeBerg walks your home folder for the first folders that hold git repositories, like `~/code` or `~/Documents/GitHub`, and repositories right in your home folder, like `~/dotfiles`. It skips `~/Library`, hidden folders, media and dependency trees, and the walk adds about a second to a scan. `sizeberg --root` still scans given folders instead.

## 0.1.2

- Squash-merged branches count as merged. The merge queue rewrites a pull request's commits into one, so git called them unmerged and unpushed, and those worktrees stayed "stale, local work". SizeBerg now finds the squash commit offline by comparing patch ids, and asks GitHub through `gh`, when it is installed and logged in, for a merged pull request that contains the worktree's HEAD. Clean Up checks the same again right before it deletes, so a commit made after the merge still keeps the worktree.
- Clean Up opens while a scan runs; only Delete waits for the scan to finish, and says so, instead of a disabled button.

## 0.1.1

- The list stays current: SizeBerg rescans when it opens and when you come back to it after a few minutes, instead of showing the last scan until you press ⌘R.
- Items a cleanup deleted leave the list at once. The rescan after a big delete can take a minute, because every shared file the deleted items held is counted again.
- A rescan keeps your selection, the item in the inspector and folded repositories, by path. Items that are gone drop out.

## 0.1.0

First release.

- Shows what deleting each worktree, folder and cache really frees on APFS, where `du` and Finder count every copy-on-write clone in full.
- Worktrees sit under their main checkout, with their git state in front of the branch: local work, merged, remote branch gone. Select Stale picks the stale ones without local work.
- An Agent column shows where a Claude Code or Codex agent is working, or worked in the last 3 days, including subagents in their own worktrees. A worktree with an agent at work keeps a cleanup value of zero, stays out of Select Stale, and Clean Up skips it.
- "Build output and caches" deletes build output and in-repo caches from items that stay, and leaves dependencies, folders git tracks and folders under 1 MB.
- Clean Up runs the plan after a confirmation that lists every item, and checks each worktree and folder again right before deleting it.
- Rescans read only the folders FSEvents reports as changed.
- Updates itself through Sparkle when signed with PostHog's Developer ID; `brew upgrade --cask sizeberg` otherwise.

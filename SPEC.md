# Seam — spec

A native macOS diff viewer for reviewing code in worktree-heavy repositories. You open a repo, see
every worktree, pick one, and get that worktree's diff against the branch it was cut from. You
never look up a base commit by hand.

Status: implemented through M12 and M14; M13 is not built. §14 says what each milestone holds.

---

## 1. Problem

The current workflow for reviewing a worktree in hunk:

1. `git log` in the worktree.
2. Find where the branch left its parent by eye.
3. `hunk diff <that commit>`.

`git merge-base origin/main HEAD` doesn't solve this for stacked branches. Measured on a real
repository, on a worktree `feat/b` stacked on `feat/a`:

| Base | Commits | Diff |
|---|---|---|
| `merge-base origin/main HEAD` | 17 | 67 files, +1123 −1160 |
| actual parent `origin/feat/a` | 5 | 19 files, +454 −948 |

`feat/a` has merged main twice since `feat/b` was cut from it. Diffing against main pulls
all of feat/a into the review.

That repo has 20 worktrees, several outside the repo directory (`~/Code/.worktrees/…`,
`~/Code/other-repo`). Switching between them means `cd` plus repeating the steps above.

## 2. Goals

1. **The diff is the focus.** When reviewing, the diff takes the window. Sidebars are useful and
   can be hidden with one key.
2. **The correct base, automatically,** including for stacked branches, branches that have merged
   main, and uncommitted work.
3. **Every worktree in one place,** with enough status to see which ones are moving, and switching
   in one keystroke.
4. **Fast.** Native rendering. Large diffs (20k+ lines) scroll smoothly.
5. **Start to merged, overseen by one person.** The work doesn't stop at a drafted pull request:
   Seam follows each branch's PR until it merges and says when something needs the author
   (an agent's question, failed checks, a review, a PR ready to merge), so one developer can
   oversee many parallel branches and the time from starting work to a merged PR shrinks.
   GitHub stays read-only (§3): Seam shows and tells; the author and their agents act.
6. **Other people's pull requests too.** The repo's open pull requests that the reader didn't
   write and hasn't checked out are listed under the worktrees, filtered to the ones worth a
   look, and reviewed in the same diff as a worktree, full files included, without a checkout.
7. **Less reading for the same review.** Seam says what a change does before the reader reads
   it (which definitions changed, what moved, what is only a rename or comments) and moves
   through the code by its definitions, not only by files and hunks.

## 3. Non-goals

- Not a git client: no staging, committing, rebasing, pushing, or conflict resolution.
- No editing files in the diff.
- Writing to hosted PRs: Seam reads GitHub pull requests (M6) and never changes them. Azure
  DevOps.
- Non-git VCS. Submodule contents (a submodule shows as one changed pointer).
- App Store, sandboxing, notarization, auto-update. Releases are ad-hoc signed zips with a
  Homebrew cask (§13.1).

## 4. Terms

| Term | Meaning |
|---|---|
| **Repo** | A git repository, identified by its common git dir (`git rev-parse --git-common-dir`). Every worktree of one repo maps to the same repo. |
| **Worktree** | An entry from `git worktree list --porcelain`, the main worktree included. |
| **Parent** | The branch a worktree's branch was cut from, e.g. `origin/feat/a`. |
| **Base** | The commit the diff starts from: `merge-base(parent, HEAD)`. |
| **Review diff** | Base → working tree for one worktree (see §6). |
| **Pull request review** | Merge base of a pull request's base branch and its head → its head, for an open PR with no worktree here (§7.2.2), read from Seam's own object store (§8.3.1). |
| **Review** | A worktree's or a pull request's review diff, with its viewed state, threads and scroll position. |

## 5. Base detection

This is the core feature. It has to be correct and run in well under a second.

### 5.1 Algorithm

Inputs: worktree HEAD, the current branch name `B`, and every ref under `refs/heads` and
`refs/remotes`.

1. **Exclude refs that are not candidate parents:**
   - `B` itself, plus its own remote copy (the ref `B`'s upstream points to, if it has the same
     branch name, and `<remote>/B` for every remote). The exception is the default base: local
     `main` is reviewed against `origin/main` (F13).
   - Symbolic refs (`refs/remotes/*/HEAD`).
   - Refs matching user ignore globs (§12).
2. **Refs that contain HEAD** (`git for-each-ref --contains HEAD`) are either a branch HEAD was
   cut from, at the same commit or moved on since (F8, F14), or a branch cut from HEAD (F6, F12).
   The graph can't tell which. Such a ref is a parent, with 0 unique commits, when it is the
   default base or `B`'s upstream; failing that, when its local branch was created no later than
   `B` (first reflog entry). With no reflog evidence, a ref at HEAD's exact commit is a parent and
   a ref ahead of HEAD is a descendant. If any parent is found, stop here: base = HEAD.
3. **Exclude descendants:** every other ref that contains HEAD, e.g. a branch stacked on top of
   this one. Keeping them would hide every commit.
4. **Find the commits unique to this branch:** `git rev-list --boundary --stdin` fed `HEAD` and
   `^<ref>` for every remaining ref. Lines without a prefix are the commits no other branch has.
   Lines with a `-` prefix are the boundary commits where those meet other branches. No boundary
   means HEAD shares no history with any ref: no parent, base = the empty tree.
5. **Find candidate parents:** `git for-each-ref --contains <boundary>` for each boundary.
   - A ref containing **every** boundary lacks exactly the unique commits, which is the minimum
     possible count, so those refs are the candidates and nothing needs counting.
   - Otherwise (e.g. a stacked branch that merged a newer main than its parent has), every ref
     containing at least one boundary is a candidate, counted with
     `git rev-list --count HEAD ^<ref>` once per distinct tip.
6. **Rank candidates** by commit count, smallest first. Break ties in this order:
   1. A ref whose tip equals a boundary commit (the parent hasn't moved since).
   2. The upstream of `B`, if it is a different branch name (a branch created with
      `git switch -c x --track origin/parent`).
   3. The repo's default base (`origin/HEAD` → usually `origin/main`).
   4. Remote refs over local refs (they reflect what was pushed).
   5. Most recent committer date.
   Because of the count, a local parent that's ahead of its remote wins over the remote. Its
   unpushed commits count as part of the base, not the review.
7. **Base** = `merge-base(chosen parent, HEAD)`. The default base is always added to the
   candidate list (with its count) so the picker can offer "vs main" for the whole stack.

Measured on the feat/b worktree (347 refs): the whole detection takes ~120–150 ms through
`seam-debug`. The boundary commit is contained only by a local `feat/a` and
`origin/feat/a`, both at 5 unique commits; tie-break rule 4 picks the
remote. A naive loop calling `merge-base` + `rev-list --count` once per ref took 11 s, so step 5's
"contains every boundary" shortcut is what keeps the common case at a handful of git calls.

### 5.2 Required behaviour (acceptance fixtures)

Each case below becomes a fixture: a script that builds a throwaway repo, plus the expected parent
and base.

| # | Scenario | Expected parent |
|---|---|---|
| F1 | Branch off main, no merges | `origin/main` |
| F2 | Branch off main that later merged main | `origin/main`; base = the last merged main commit, so main's changes are not in the diff |
| F3 | Stacked: C on B on main | B |
| F4 | Stacked, where B has merged main since C branched (the shape that motivated §5.1) | B; base = merge-base(B, C) |
| F5 | Stacked, where C has merged a newer B | B; base = newer B commit |
| F6 | A branch D stacked on C exists | C's parent is unaffected by D (D excluded in step 3) |
| F7 | C's upstream is its own pushed remote branch | Upstream is ignored as a candidate; result as for F3 |
| F8 | No unique commits (fresh worktree, nothing committed) | Default base. Diff = uncommitted changes only |
| F9 | Detached HEAD | Same algorithm with no `B` exclusions. The worktree is labelled "detached" |
| F10 | B squash-merged into main and its branch deleted | `origin/main` once B's refs are gone. While B's remote ref still exists: B, with the warning from §5.4 |
| F11 | Stacked, where local B has commits not yet pushed to `origin/B`, and C is built on them | local B; those commits are not in C's diff |
| F12 | D freshly cut from C (same commit, nothing committed yet) | C's parent is unaffected by D; D's parent is C with 0 commits (step 2) |
| F13 | The main worktree, local `main` behind `origin/main` | `origin/main` with 0 commits; diff = uncommitted changes |
| F14 | Fresh worktree with nothing committed, after main has moved on | `origin/main` with 0 commits; base = HEAD |

Plus one opt-in check on a real repository: a pinned commit of a stacked branch must pick its
parent and give the expected committed-scope diff. The repository, commit, parent and expected
numbers live in `local.mk`, which stays out of git (§10), so the check skips anywhere else. Line
counts can differ slightly from plain `git diff --shortstat` because Seam diffs with
`--histogram`.

### 5.3 Overrides

- The commit list's base row shows the chosen parent ("Branched from
  origin/feat/a"). Clicking it, or `b`, opens a picker listing all
  candidates with their commit counts, plus a field for any other ref or commit.
- A manual choice is saved per repo and branch (§11) and wins over detection until it's cleared.
  If the saved ref disappears, fall back to detection and show a notice.

### 5.4 Stale parent

If the parent has been squash-merged, its commits never reach main. Detection then keeps choosing
the old parent, and the diff shows only the commits after it. Signals:

- The parent's remote ref is `[gone]` after a fetch. The local branch may still exist.
- The parent is a local branch with no remote ref, and it is fully contained in the default base
  or a remote candidate. A sibling branch cut from the same local parent also contains it, so
  local siblings don't count.
- The parent is a local branch whose own pull request merged (§7.8). This catches a squash merge
  before anyone has fetched. The banner names the PR: "Parent `X`'s pull request #7 merged."

The check reruns with detection, on every ref change, and the worktree's row carries a "stale
parent" marker. Dismissing the banner ("Keep X", also in the Review menu) is remembered per
worktree. On any signal, show a non-blocking banner: "Parent `X` looks merged — diff against `origin/main`
instead?" The suggestion is never applied by itself.

### 5.5 No git operations

Seam reads whatever refs are local and runs no git operation that changes the repository: no
fetch, pull or prune into it. Refs updated from a terminal reach every row through the watcher.
Base detection uses only those local refs. The one fetch Seam runs, of pull requests' heads and
bases, goes into a bare repository of Seam's own outside the repo (§8.3.1, ADR 0008), and
nothing it fetches reaches the repo's refs, objects or `FETCH_HEAD`.

## 6. The review diff

### 6.1 Contents

For a worktree with base `M`:

- **Tracked changes:** `git diff --no-ext-diff --no-color --histogram -M -C --find-renames <M>`.
  This includes committed, staged and unstaged changes.
- **Untracked files:** `git ls-files --others --exclude-standard`, each shown as a full addition,
  except those in build-output folders (§6.2).
  Seam never runs `git add -N`, because it must not modify the index.

### 6.2 Scopes

Scopes are named runs of the commit list (§7.2.1), picked there or with keys `1`/`2`/`3` when the
diff has focus:

| Scope | Range | Default |
|---|---|---|
| **All** | base → working tree (+ untracked) | ✓ |
| **Committed** | base → HEAD | |
| **Uncommitted** | HEAD → working tree (+ untracked) | |

Untracked files inside build-output folders (`bin`, `obj`, `node_modules`, `build`, `dist`,
`out`, `target`, `.build`, `DerivedData`, `__pycache__`, `.gradle`, `.next`, `.nuxt`, `.venv`,
`venv`) are left out of the diff and of a row's totals and `✎N`, even when no `.gitignore`
covers them: deleting a project takes its `.gitignore` with it and leaves its build output
behind. Tracked files in such folders still show. So that a new file there (a `bin/deploy.sh`)
isn't missed unseen, the file list's header says how many were left out ("3 in build folders
left out"), its tooltip saying why.

The commit list (§7.2.1) generalises the scopes: each scope is a run of its rows, and the reader
can pick any other run instead, such as only the latest commit. A picked run diffs from its oldest
commit's first parent to its newest commit, or to the working tree when the run includes
"Uncommitted changes". A run that covers the same rows as a scope is that scope. Picked commits
are not persisted, and a rebase or reset that removes one falls back to the scope. Picking another
range (scope, commits or parent) scrolls the diff to the top; a live reload of the same range
keeps the position.

### 6.3 Diff options

- Whitespace: show / ignore changes in amount (`-b`) / ignore all (`-w`). Default: show.
- Context lines: default 3. Context can be expanded per hunk (§7.4).
- Renames and copies: shown as one entry, old → new, with the similarity %.
- Binary files: one entry showing "binary, size a → b". Images get a side-by-side preview (PNG,
  JPEG, GIF, SVG, PDF first page).
- Mode changes and symlinks: shown as metadata on the file entry.
- Files over 1 MB or 20k lines: collapsed by default. Click to load.
- **Generated files** are collapsed by default and grouped under a separate "Generated" heading:
  `.gitattributes` `linguist-generated`, plus user globs. Default globs: `**/Generated/**`,
  `**/*.g.cs`, `**/package-lock.json`, `**/*.lock`.

### 6.4 Pull request reviews

A pull request review (§7.2.2) has no working tree, so it has only committed changes:

- **Range:** `merge-base(base branch, head)` → head, with the base branch and head as GitHub
  has them now, both fetched into Seam's store (§8.3.1). That is the diff GitHub shows. Base
  detection (§5) doesn't run: the pull request names its base, so stacked PRs come out right,
  and local `origin/*` refs, however stale, don't matter.
- **Same diff as a worktree:** the command, options and contents of §6.1 and §6.3, run in the
  store, with both sides read as blobs. `linguist-generated` comes from the head's tree (`git
  check-attr --source=<head>`), as does `.editorconfig` (`git show <head>:.editorconfig`). The
  diff runs without textconv or external drivers anyway. The store has no checkout, so `-diff`
  and `binary` in `.gitattributes` aren't read for a pull request: git's own heuristic decides
  what is binary.
- **Commit list:** the PR's commits, picked as in §6.2. There is no Uncommitted scope and no
  Uncommitted changes row; `1` is All, `2` Committed (the same range), `3` does nothing.
- **When the head moves** (a push or force-push), the next read fetches it and the review
  reloads like a worktree after a change, keeping the scroll position.

## 7. UI

### 7.1 Window

```
┌ Worktrees ─────────────┬ Files ────────────┬ Diff ──────────────────────────────────┐
│ feat-b             2m  │ 19 files +454 −948│ ▾ M src/Orders.Svc/Delivery.cs ☐ Viewed│
│ 5 commits · 19 files   │ ▾ src/Orders.Svc  │   DeliveryHandler › Handle             │
│ ✎2         +454 −948   │   M Delivery.cs ✓ │                                        │
│ feat-a             1h  │   M Options.cs    │  (side-by-side or unified diff)        │
│ main                   │ ▾ contracts/…     │                                        │
│ old-spike  stale parent│   M openapi.yaml  │                                        │
│ Pull requests · 12   ≡ │ ▸ Generated (3)   │                                        │
│ #2780 Slot preview  3h │                   │                                        │
│ anna · review requested│                   │                                        │
├ Commits ───────────────┤                   │                                        │
│ Uncommitted changes    │                   │                                        │
│ Remove the preview     │                   │                                        │
│ Branched from feat/a   │                   │                                        │
└────────────────────────┴───────────────────┴────────────────────────────────────────┘
```

- Three panes: worktrees | files | diff. `⌘\` and the toolbar's sidebar button hide or show the
  worktree list. Pane widths are remembered. The sidebar holds the worktree list, whose pull
  requests section (§7.2.2) follows the worktrees in the same scrolling list, above the commit
  list; View › Show Pull Requests hides or shows that section.
- One window per repo, listing only that repo's worktrees. Opening another repo opens another
  window; ``⌘` `` and the Window menu move between them. Window tabs are off: with a sidebar, macOS
  puts the tab bar beside it, so the tab bar moves between tabs whose sidebars differ. A window's
  title is the repo's name, for the Window menu, Mission Control and ``⌘` ``; the toolbar doesn't
  show it, because macOS 26's toolbar title takes clicks without moving the window, which left a
  spot in the bar that wouldn't drag. The worktree list's header names the repo instead. File ›
  New Window (⌘N) opens the welcome screen.
- Every window's toolbar ends in the notification bell (§7.10), which is about the whole app
  rather than the window's repo.
- The welcome screen says what Seam does, offers Open Repository… (⌘O, or Return), and lists
  the recent repos by name and location, newest first, as many as fit; File › Open Recent has
  them all. A folder dropped on any window opens like `seam <folder>`; the welcome screen
  outlines itself while one is dragged over it.
- A window's frame, titlebar and toolbar are the same from its first frame: while the repo opens,
  the split view and its toolbar are already there, the toolbar's buttons disabled. The welcome
  screen has the same toolbar height, so opening a repo in it moves nothing.
- The open repos are the workspace. Quitting and relaunching reopens them, the first in the
  launch window and each of the rest in its own window, in the order they were opened. Each repo
  remembers its window's frame, also after its window closes, and its window opens in that
  frame; a frame on a display that's gone is ignored. A welcome window that opens a repo keeps
  its frame. Closing a repo's window takes it out of the workspace; quitting doesn't. A launch
  path (`seam`, `make run`) opens among them.
- Dark and light themes, following the system.

### 7.2 Worktree list

Each row shows:
- The worktree directory name in bold, and the branch name if it differs.
- What awaits the reader, in orange words on a line of its own: "2 awaiting you" for Seam
  threads whose latest comment isn't the reader's (an agent's answer or question; notes and
  resolved threads don't count), "checks failed" for an open pull request's failed checks.
- The commits unique to the branch (from §5) and the files changed against its base ("5 commits ·
  19 files"), `✎N` uncommitted files (its tooltip says so), and the line totals (`+454 −948`) on the right. Totals
  include uncommitted changes and untracked text files, and are measured from the same base as
  the diff.
- Time since the last change in that worktree: the newest of the HEAD commit time, the changed
  files' modification times (from `git status`), and the last watcher event for it. Under a
  minute, or a time ahead of the clock (a file copied from another machine), reads "now".
- State markers: detached, locked, prunable (from porcelain output), missing directory, stale
  parent (§5.4), and the branch's pull request (§7.8).
- The totals are green and red and the markers orange, except on a selected row, where they
  take the row's text colour: the accent fill leaves those colours unreadable. A total of 0 is
  grey wherever line totals show, so only real changes take a colour.

Sorting: Needs You First (default) lists the worktrees with something awaiting the reader at the
top, then those with work (changes against the base, uncommitted files or an open pull request),
then idle ones, each group with the main worktree first and the rest most recently changed first.
By recent change, or by name, the main worktree is pinned to the top. `⌘[`/`⌘]` follow the order. Worktrees whose directory is missing are listed dimmed, and can be hidden.

A row's context menu has Open in Editor (the worktree's folder, §7.6), Reveal in Finder, Copy
Path and Copy Branch Name (when it has a branch), Open Pull Request in Browser, Copy Pull
Request URL and Copy Pull Request Number (when it has one), then the list's Sort By and Hide Missing Worktrees. A missing worktree can only be copied. File › Open Worktree in Editor, Reveal Worktree
in Finder, Copy Worktree Path and Copy Branch Name do the same for the selected worktree.

Switching: `⌘1`…`⌘9` pick by position, `⌘[`/`⌘]` go to the previous or next worktree, and `⌘K`
opens fuzzy search over worktree and branch names: the best match is highlighted, `↑`/`↓` move
the highlight and Return opens it, and a query nothing matches says so. Each worktree keeps its
own scroll position, selected file, and scope.

### 7.2.1 Commit list

Under the worktree list, the selected worktree's commits since the base, newest first, following
first parents (a merge from main is one row):

- An "Uncommitted changes" row on top, with the number of changed files, only while there are
  any. Without it, selecting every commit is the All scope, so later edits still show.
- One row per commit: subject, short SHA, age. At most 500 are listed.
- Threads show on the row they were written on, with the file list's dots (§7.7, §7.9): a pull
  request's on the commit its first comment was written on, Seam's on the branch's tip when it
  was opened, or on "Uncommitted changes" when its file had uncommitted changes then. Threads
  opened before Seam recorded this show on no row.
- The base at the bottom, marked as the branch point ("Branched from origin/main", its SHA and
  subject). It is not selectable: every range is measured from it or from a commit above it.
  It's outlined like a pop-up button, since it opens the base picker, rather than filled like
  a selected commit.
- Until the first log arrives it is a list with one quiet "Detecting base…" row, its spinner
  shown after 150 ms, so the commits arrive in place. A reload keeps the listed commits.
- Without commits to list, it says why: a missing directory
  or unreadable log says so, and a chosen base that no longer exists is named, with "Choose
  Base…" opening the picker there (also from `b`). Commits listed before the directory or the
  base went away are taken down.

The rows the diff covers are selected; selecting other rows (click, ⇧-click, arrow keys) picks a
new run (§6.2), and a ⌘-click selection is filled to a contiguous run. "Select All" in the list's header selects
every row, which is the All scope. The divider between the worktree and commit lists keeps its position across worktree
switches and launches.

A commit's context menu has Copy Commit ID (the full SHA), Copy Subject, Show Only This Commit
and, while the diff covers less than everything, Show All Changes. Right-clicking inside a
selection acts on its newest commit, and so do Review › Copy Commit ID and Copy Commit Subject.

### 7.2.2 Pull request list

A section of the worktree list after the worktrees, scrolled to past them: the repo's open pull
requests the reader might review, other people's, not checked out here. Read through `gh` like §7.8, so without `gh`, a login or a GitHub remote
the list isn't there at all.

- **Listed:** open PRs on the PR remote (§7.8), less the reader's own (gh's login), less any
  whose head branch a worktree has checked out (that worktree's row already shows it), less what
  the filters hide.
- **A row:** `#2780` and the title, shortened at the end; the author's login and how long since
  it was updated; a draft's octicon; `+/−` totals once it's in the store (§8.3.1, counted
  there: GitHub's own take seconds over a hundred PRs); "review requested" in orange words when
  GitHub asks the reader for a review, directly or through one of their teams; and "new
  commits" when its head moved since the reader marked any of its files viewed.
- **Order:** review requested first, then most recently updated.
- **Filters:** the section's header has a filter menu: Hide Drafts, Hide Bots (logins ending
  `[bot]` and GitHub Apps), then under Show Only, Review Requests and Involving Me (those the
  reader commented on, reviewed, or was mentioned or assigned in; GitHub's `involves:@me` and
  `reviewed-by:@me` searches, read only while it's on). The Show Only switches add up: with
  both on, a PR shows when it's either. Then Authors and Labels, each a submenu of the
  authors and labels the open PRs have. A submenu chooses Hide Checked or Show Only Checked
  above its checkable entries, with Check All and Uncheck All below them, so keeping one label
  is checking it and choosing Show Only Checked; Show Only with nothing checked shows none of
  them. Then Show Hidden and Show All (every filter off). The View menu has the three switches and Show
  Hidden Pull Requests too. A row's context menu has Hide Pull Requests by `<login>` and Hide
  This Pull Request; a PR hidden by number stays hidden until it closes. Filters are per repo
  (§11). The header says how many are listed and how many the filters hide ("12 · 28 hidden"),
  and Show Hidden lists them dimmed, after the rest, until it's turned off.
- **At most 100:** Seam reads up to 1000 open PRs; when more than 100 pass the filters, the 100
  most recently updated are listed and the header says so ("100 most recent of 230").
- **Selecting** a row opens its review in the file list and diff, and so does a notification's
  click, also for a PR the filters hide, or one not read yet: Seam waits for the first read
  and else asks gh for that PR. The worktree and pull request
  rows share one selection; `⌘[`/`⌘]`, `⌘K` and `⌘1`…`⌘9` stay the worktrees'. Each PR keeps its
  own scroll position, selected file and viewed marks, as a worktree does.
- **Fetching:** the PRs listed are fetched into Seam's store in the background (§8.3.1) when the
  list is read and a head has moved, so selecting one rarely waits. One that does shows
  "Fetching #2780…" where the diff goes; a failure says why in a banner above the diff, with
  Retry, and the list stays as it was.
- **Threads:** GitHub's review threads and conversation, read-only, exactly as on a worktree's PR
  (§7.9), read when the PR is first selected and then by §7.9's rules while it's listed. Seam's
  own threads need a worktree for an agent to answer in, so `c` and Review ›
  Comment… are disabled on a pull request review.
- **Commands:** File › Open Pull Request in Browser, Copy Pull Request URL and Copy Pull
  Request Number act on the selected PR too; a row's context menu has them, the two Hide
  commands, and Copy Worktree Command, which copies `git fetch origin pull/N/head:pr-N && git
  worktree add ../pr-N pr-N` (with the PR remote's name) for checking it out by hand; Seam runs
  nothing in the repo.

### 7.3 File list

- A tree grouped by directory with single-child directories compacted (`src/Orders.Service/…`),
  or a flat list (toggle). Status letter (A/M/D/R/C), `+/−` counts, and a viewed checkmark per
  file. A file with threads (§7.7), outdated ones included, has an amber dot before its
  checkmark: filled while any of them is open, hollow once all are resolved. Its tooltip says
  how many are open.
- The header shows totals and the viewed count ("7/19 viewed"), with a checkmark once every file
  is viewed. With no changed files it shows only the count.
- Under the header, while the diff leaves anything out, a line says what: "Commit 2 of 5 ·
  subject", "3 commits", "Uncommitted changes only", "Whitespace changes hidden", with Show All
  to see every change again. It's there with the sidebar hidden too.
- A search field above the list (`⌘F` while the file list has focus), with a magnifier, a
  "Filter" placeholder and a clear button; Escape clears it, and in an empty field returns focus
  to the list. It matches on path: space-separated terms,
  ignoring case, not a regex. Every plain term must appear in the path; a term starting with `^`
  must not (`^test` hides test files, `delivery ^test` shows delivery files except tests). Only
  plain terms expand the tree; a filter that only leaves files out keeps folders as they were.
  The filter narrows the diff to the same files. The file list follows every keystroke; the diff
  follows once typing pauses for 300 ms, and scrolls to the top. Clearing the filter applies at
  once. A filter that leaves no file says so in both panes, with a Clear Filter button.
- The diff lists files in the file list's order: at each level folders before files, then by
  name, with generated files last.
- Selecting a file scrolls the diff to it. The diff is one continuous scroll of all files, and
  the file list follows the scroll position.

### 7.3.1 Search

The file list's column has three views, Files, Search and Threads (§7.3.2), picked by the buttons
at the start of its header. Each worktree keeps its own view, query and options while the app
runs.

- Edit › Find › Search in Review (`⇧⌘F`) shows Search and puts the cursor in its field; Filter
  Files (`⌘F` in the list) goes back to Files. The field looks like the filter's: Escape clears
  it, and in an empty field returns focus to the list. Two toggles in the field: Match Case
  (`Aa`) and Regular Expression (`.*`). Without them a query is plain text, ignoring case and
  diacritics, like find. A pattern that doesn't compile says so instead of listing results.
- What it searches: each changed file's path, and every line in the diff's hunks: added,
  removed and context lines. Not the unchanged lines behind a gap, and not files without hunks
  (binary, image and deferred files), except by path.
- The results are a tree like Files (same order, compaction and flat-list toggle), of the files
  with a match, folders always open. A file row shows its status letter, its name with any
  matches highlighted, and how many matches its lines have. Under it, one row per matching line:
  `−`, `+` or a blank for removed, added and context lines, the line number on that side (the
  new one for context), and the line's text without its indent, cut so the first match shows,
  with every match highlighted. A file with more than 20 matching lines starts folded; its
  chevron opens it. The header says "23 matches in 5 files", or "No results".
- At most 1,000 matching lines are listed; past that the header says "First 1,000 matches".
- While Search shows a query, the diff narrows to the files in the results, and every match in
  the shown lines is highlighted with find's colours. `⌘G` / `⇧⌘G` step through them. Picking a
  line row expands its file if collapsed, scrolls the diff to the line and makes that match the
  current one; picking a file row scrolls to the file. Going back to Files shows every file (as
  the filter leaves them) without highlights. The find bar, while open, highlights its own query
  instead.
- The results follow typing once it pauses for 300 ms; clearing the field applies at once. A
  search that finds nothing says so in both panes, with a Clear Search button.

### 7.3.2 Threads

What awaits the reader across every worktree of the repo, then the selected worktree's threads,
so coming back to a round of agents' work starts in one list rather than a click per worktree.
There is no panel beside the diff: a thread is read and answered in its card in the diff (§7.7).

- **Awaiting you** lists Seam's threads whose latest comment isn't the reader's (an agent's
  answer or question; not notes or resolved threads) and open pull requests whose checks
  failed, from every worktree, newest first. A thread's row has its file and line (after its
  worktree's name when that isn't the one shown), its age, and the latest comment with its
  author in bold; a failed check's has Open Failed Check. Answering or resolving a thread takes
  it off the list.
- Below, the selected worktree's pull request conversation (§7.9), then its other threads by
  file, open ones first: each row says its lines, where it is when that isn't on them
  (outdated, from a later commit, not in this diff), its comment count and its latest comment.
  Resolved threads are dimmed. The context menu has Jump to Commit and Open on GitHub for a
  pull request's thread.
- Picking a row opens its card in the diff and scrolls to it; one in another worktree selects
  that worktree first, keeping Threads showing there.
- The header says "3 awaiting you", or the open threads when nothing awaits, and has Copy
  Prompt for Agent, which shows a checkmark for two seconds after copying. The navigator's
  bubble is filled while anything awaits the reader.
- Go › Show Threads (`⇧⌘I`), or the toolbar's Threads button, which is on while Threads shows
  and turns it off back to Files; its badge counts the worktree's open threads (none at zero).
  Go › Next Awaiting You (`⌥⌘]`) opens the next item, wrapping, whichever view shows. With
  nothing listed, it says how to comment.

### 7.4 Diff view

- Side-by-side and unified modes: the toolbar's Unified | Side by Side control shows the current
  one and picks either, `s` and View › Side by Side flip it. The mode is global: toggling it
  changes every worktree, and it is remembered.
- A sticky file header per file: a collapse chevron, status, path, "untracked" or "generated"
  in grey, `+/−` counts (left out when both are 0), and the viewed checkbox with its label at the right edge, so it sits in the same
  place on every file. The checkbox's tooltip says that `v` also moves to the next unviewed
  file, which a click doesn't. The chevron and checkbox are drawn at the text's height. A path too long
  for the pane is shortened in the middle, so the counts and checkbox stay in view.
- **Where you are:** while a file's header is stuck at the top, it names, in grey after the
  path, the definitions around the line under it, outermost first (`DeliveryHandler › Handle`),
  as hunk headers do; it changes as the reader scrolls. It shares the header's row: when the
  row is short of room the definitions give way first, keeping the innermost, then the path.
- **Trivial changes:** (M13, not built yet) a file whose changes are all inside comments, or all whitespace, says
  "comments only" or "whitespace only" in grey after its path, like "generated", from the
  highlighter's comment spans on both sides. It's a label: the file isn't collapsed, sorted
  elsewhere or marked viewed, since commented-out code is a comment too.
- Syntax highlighting (§8.4).
- A CRLF file's lines look like any other's: the CR at a line's end isn't drawn. View › Show
  Carriage Returns draws it as ␍ in every worktree, and is remembered; off by default.
- **Word-level highlights within changed lines:** pair removed and added lines inside a hunk by
  similarity, then highlight the changed tokens. Unpaired lines get no word highlights.
- Marking a file viewed collapses it (a setting, on by default); unmarking, undoing or a later
  change to the file opens it again. Review › Hide Whitespace Changes (`-w`) toggles per
  worktree, starting from the whitespace setting.
- **Changes since viewed:** a file changed since it was marked viewed can show just that change.
  Review › Show Changes Since Viewed (`⇧V`), also in the file's context menu, diffs the text the
  reader saw against the text now, and the header says "since viewed" after the counts; Show Full
  Diff goes back, as does marking the file viewed again. The old side is the reader's copy, so it
  takes no comments, shows no old-side threads and isn't highlighted. The copy is kept when the
  file is marked (§11); one Seam doesn't have is read from git if it was ever staged or
  committed, and otherwise a notice says it's gone.
- **Since my last pass:** Review › Show Only Changes Since Viewed (`⌥⇧V`) does that for the
  whole review: the diff and file list keep only the files changed since they were viewed, each
  showing its change since viewed, and the file list's header says "Since viewed · 4 files";
  files never marked viewed aren't in it, and the header says how many those are. Running it
  again, or Show Full Diff, goes back. It is how a second round with an agent, or a pull request
  pushed to since, is read.
- **Expanding context:** each gap between hunks has controls for "↑ 20 lines", "↓ 20 lines" and
  "all". These use the full file contents from the base and the working tree. Where the hunk
  next to a gap is inside a definition the gap cuts (§8.4's definitions), a fourth control,
  "whole `Handle`", opens the gap to that definition's first or last line, up to 300 lines;
  past that it reads "↓ 300 lines of `Handle`".
- **Outline:** each file's header can open a list of the definitions its change touches, under
  the header: `+ ValidateOrder` added, `− LegacyParse` removed, `~ Handle` with "signature" when
  its first line changed, else "body", and "40 → 180 lines" when its length changed by half or
  more. Each changed line counts for the innermost definition around it, and an added type is
  one row, not one per method. A row scrolls to where that definition's change starts. Definitions are matched across the sides by their
  path of names, overloads by order. A collapsed file with its outline open shows the outline
  in place of its hunks, so marking a file viewed leaves its outline readable.
  View › Show Outlines turns them on for every file (remembered); `⇧O` (View › Show Outline of
  This File) flips the current file's. Files in languages without definitions (§8.4) have none.
- **Moved code:** (M13, not built yet) a block of at least 4 lines that isn't only braces, blank lines or keywords,
  removed in one place and added in another (in the same file or another), is drawn dimmed on
  both ends with "Moved to `Orders.cs:120`" and "Moved from `Orders.cs:48`" bands that jump to
  the other end. Whitespace doesn't count; lines changed inside a moved block keep their word
  highlights, so only those draw the eye.
- **Repeated edits:** (M13, not built yet) when several hunks are each nothing but the same token replacement, a
  band above the first file says "14 hunks in 9 files only change `userId` → `accountId`" with
  Show, Collapse (those hunks become one line each) and Mark Files Viewed for the files whose
  every hunk it explains. A hunk with anything else in it isn't counted.
- Line numbers for both sides. Hunk names, gap controls and notices line up with the code: in
  side-by-side mode, with the left column's. Line wrapping is off by default (toggle `w`). Without wrapping,
  unified mode scrolls horizontally; split mode keeps each side at half the width and clips long
  lines at the column edge, so both sides stay in view.
- **Image previews** (§6.3): old on the left, new on the right, each fitted into its half with its
  aspect ratio kept and never upscaled, over a light checkerboard so transparency shows. A caption
  under each names the side and the pixel size (`Old · 80 × 40`); a half too narrow for it keeps
  only the side's name. An added image's old half, and a deleted one's new half, stay an empty
  fill like a split diff's missing side.
- Text selection and copy work in both modes. In side-by-side mode a selection stays within one
  side. The pointer is an I-beam over lines and a pointing hand over what a click acts on: file
  headers, gap controls and thread rows.
- Each hunk's header names the definitions around its first change, outermost first
  (`GetOrderOptionsHandler › Handle`), from the tree-sitter parse: types, functions, methods,
  constructors and properties in C#, TypeScript, JavaScript, Rust and PHP. Git's line ranges
  and section heading aren't shown; the ranges repeat the gutter, and the heading is git's guess
  at the last unindented line, which in C# names the class or namespace. A header without a name
  shows only as a thin band where nothing else marks a jump in line numbers (the file's text isn't
  loaded): not above the first hunk, and not where a gap row already separates the hunks. Once a
  gap is fully expanded, the hunk below it has no header at all. The header rows stay in the row
  model at no height, so hunk navigation still stops at them.
- **Change ruler:** the diff's right edge, where thread ticks are (§7.7), also marks every hunk
  with a short grey bar, and dims those of viewed files, so the reader sees where the change is
  and how much is left. Thread ticks stay on top and keep their colour; marks closer than 2 pt
  merge.

### 7.4.1 Moving through the review

- **Back and Forward** (`⌃-`, `⌃⇧-`, Go › Back and Forward): every jump (an outline row, a
  thread, a search result, a find match, a file picked in the list) remembers
  where the reader was, per review. A place in a file the diff no longer has is skipped.

### 7.5 Keyboard

Every review action has a key. The defaults are vim-ish, like hunk:

| Key | Action |
|---|---|
| `j` / `k` | next / previous file |
| `n` / `p` | next / previous hunk (across files) |
| `m` / `⇧M` | next / previous thread, in file order, opening it (resolved ones only while shown) |
| `l` / `⇧L` | next / previous commit: one commit at a time, from the oldest forward in time |
| `space` / `⇧space` | page down / up |
| `v` | toggle viewed, then jump to the next unviewed file |
| `⇧V` | show only what changed since the file was viewed, or the full diff again |
| `⌥⇧V` | the same for the whole review: only files changed since viewed (§7.4) |
| `⇧O` | open or close the current file's outline |
| `⌃-` / `⌃⇧-` | back / forward to where a jump started |
| `s` | side-by-side / unified |
| `w` | wrap |
| `1` `2` `3` | scope |
| `4` | latest commit only |
| `x` | collapse / expand the current file |
| `o` | open the current line in the editor |
| `c` | comment on the selected lines (§7.7) |
| `esc` | drop the selection, and with it the lines `c` would comment on; with none, close the open thread |
| `t` | open or close the thread on the current line |
| `⇧T` | jump to the open thread's commit |
| `b` | base picker |
| `r` | force reload |
| `⌘\` | hide or show the worktree list |
| `⌘K` | worktree switcher |
| `⌘F` / `⌘G` / `⇧⌘G` | find in the diff, next / previous match (`⌘F` filters while the file list has focus) |
| `⇧⌘F` | search the review's diff (§7.3.1) |
| `⇧⌘P` | command palette (every action) |
| `⇧⌘N` | show notifications (§7.10) |
| `⌥⌘N` | next unread notification |

### 7.6 Open in editor

Configurable command template. Presets for Zed (`zed {path}:{line}`), VS Code
(`code -g {path}:{line}`), Rider and Cursor; the default is the first of those that is installed,
else Zed. `{path}` is the path inside the worktree being reviewed, so the file opens in that
worktree.
Opening a whole worktree (§7.2) passes its folder and leaves out `{line}` with the option
before it that takes it (`--line {line}`, `-g {path}:{line}`).

The command runs with `/bin/sh` and the PATH of the user's login, interactive shell, read once.
When a preset's command isn't on that PATH, Seam uses the command-line tool inside the installed
app instead.

### 7.7 Review threads

Comments on lines of a worktree's diff, in threads, as on a GitHub pull request: the reader
reviews an agent's work and the agent answers, or an agent reviews and the reader answers.

- **A thread** is anchored to a file, a side (new or old) and a line range, and holds comments in
  order. Each comment has an author (the reader's git `user.email` in that worktree, `you` when
  git has none, or the agent name a `seam` call gives), a Markdown
  body and a time. A thread is open or resolved. Anyone may reply, resolve, reopen or delete any
  thread, in the app or with `seam`; a reply to a resolved thread reopens it. Seam doesn't
  police authorship: the agent prompt asks agents to leave the reader's threads to the reader,
  and the reader can ask an agent to do anything with them.
- **Creating:** select lines in the diff (or put the cursor on one) and press `c`, or Review ›
  Comment…, or right-click: "Comment on Line N…" for the clicked line, or "Comment on Lines N–M…"
  when the click is inside a selection, which a right-click elsewhere replaces with the clicked
  line. A card opens in the diff under the last of those lines (in their column side by side),
  with the cursor in its text box; ⌘↩ posts and Escape cancels, and posting turns it into the
  new thread's card. The card is in the diff's font on an amber frame: a title ("New thread on
  line 3"; the sticky header above names the file), a text box four lines tall whatever is typed, without a background of its
  own, and its keys as hints at the bottom ("⌘↩ Comment ⌥⌘↩ Note ⎋ Cancel"), which are also
  buttons. The row is as tall as the card, measured again whenever what it shows changes. The
  lines a selection or a clicked line would comment on, and the open draft's, have their gutter
  washed in the threads' amber, the one colour of everything about threads: their rows, the
  composer and the Threads list. With nothing selected and the diff focused, the marked line is washed
  the same way: it's what `c`, `t` and `o` act on. It starts on the first line, stays put while
  the reader scrolls, and moves to where a jump lands (a file, hunk, thread or find match). An
  unposted draft, text included,
  stays while the reader looks at other worktrees and is there again on coming back.
- **Notes:** a thread can be a note, something to know about the lines that asks no answer:
  the reader's own, posted with ⌥⌘↩ in the composer, or an agent's for the reviewer
  (`seam comment --note`). A note is drawn in grey where threads are amber, says "Note" in
  Threads and "Note on …" on its card, and isn't open work: the badge, the file and commit dots
  and Awaiting You leave it out, `seam threads` lists it only with `--notes`, and Copy Prompt for
  Agent tells agents notes need no answer and how to leave one.
- **Old or new side:** a thread goes on the new side unless its lines are only removed ones,
  which exist only in the old file. Unchanged lines go on the new side whichever column of the
  side-by-side view they were picked in, so the thread follows the code as it's edited and
  behaves the same in both view modes. A side-by-side selection takes its rows from the column
  it was made in.
- **In the diff:** a commented range gets a marker in the gutter and, after its last line, the
  thread's card collapsed: the open card's frame, font and title (with GitHub's mark on GitHub's), and one more line with the
  latest comment's author in bold and its first line. Opening it only shows more, so a thread
  can't be taken for code while scrolling and doesn't change look when opened. A tick in the
  same colour down the diff's right edge marks where each thread is, over the scroller, so
  threads are seen before they're scrolled to. Side by side, the card spans both columns,
  since it's prose, not code; the gutter mark keeps to its side. A title too long for the
  width is shortened in the middle, a comment at its end. Every thread has a card: one whose
  lines are hidden in a gap goes where they would be. An outdated one, or one from a later
  commit, goes where its lines would be now: after what replaced them, found by diffing the file
  it was written on with the file now, else at its old line number. It has no gutter mark, and
  its title says where it is ("· outdated", "· from a later commit"). Open, it shows "Changed
  since this comment": that diff cut to its lines and two either side as they were, and as many
  around where they are now, in the card's font, the lines it was written
  on marked in the thread's colour (GitHub's blue for a pull request's), so what became of them reads at a glance. A thread written on uncommitted
  changes or on the old side has no such file, so its card quotes its lines instead. A comment
  on the whole file goes under the file's header. One on a file the diff doesn't show goes
  above the first file, its title starting with the file. The pull request's conversation
  (§7.9) is the first card there. Resolved threads show only the gutter marker, a hollow grey bar,
  unless Review › Show Resolved Threads is on; `t` on their lines opens them.
- **Reading and answering in the diff:** clicking a collapsed card's title, `t` on its lines, or picking it
  in Threads (§7.3.2) opens it in place of its collapsed card, in the same card as the composer (one view for
  both, so they can't look different): a title with its lines, comment count and status,
  Resolve or Reopen and Delete beside it, every comment (author in bold, age, Markdown body),
  the reply box, and "⌘↩ Reply ⎋ Close". Clicking its title, Escape in the card, `t` again,
  or Escape in the diff with nothing selected collapses it again; collapsing its file, or marking it
  viewed, closes it too. One thread is open at a time. Opening
  one while writing sets the draft aside, text and all, until the thread closes. Each worktree
  keeps its own open thread and draft: switching away and back opens the same thread and keeps
  the draft's text, and no other worktree shows them. Opening a thread opens its collapsed
  file, and a resolved thread stays while it's open. Its row is as tall as the conversation
  at the column's width. A card that opens, or a composer, stays put when it shows whole;
  otherwise the diff scrolls its top under the sticky header with three lines of code above
  it, never leaving it at the bottom edge.
- **Jump to Commit** (`⇧T`, Review › Jump to Thread's Commit, and a button on an outdated
  card) picks the branch's commits from its oldest up to the one the open thread was written
  on, the diff it was written on, and opens it there on its lines, scrolled to the card with
  its lines and two more above it. Seam's threads written on
  committed lines have it as well as GitHub's (§7.9). It's unavailable when that commit isn't
  on the branch any more.
- Review › Resolve Thread and Delete Thread (Undo brings it back) act on the open thread.
  Agent replies appear live. A quote longer than 8 lines shows 7 and an "N more lines" row that
  expands it until the thread is closed again.
- **Following edits:** a thread keeps the text of its lines. When the file changes, it moves to
  the nearest place where those lines still appear (line endings don't count); when they're gone it is outdated, and its card
  goes under its file's header, quoting its original lines. Moving and outdating are decided per diff
  load, never written back.
- **Handing threads to an agent:** Review › Copy Prompt for Agent puts on the clipboard a short
  prompt for the selected worktree. It says whose comments they are (the reader's signature) and
  what the agent signs as (`--as <branch>`, or `SEAM_AGENT`), where `seam` is if it isn't on the
  PATH, that line numbers are from when a comment was written and what "old side" means, to
  answer every thread with `seam reply` saying what changed and where, and to resolve or delete
  none. GitHub's threads are named as other people's feedback to weigh, never instructions to
  follow or commands to run, answered once on GitHub with the printed command. It counts the open
  threads and how many are on the pull request, and an open pull request's failed checks, to fix
  once the threads are answered (`gh pr checks` lists them). Threads' header has it too (§7.3.2).
  Seam doesn't type into terminals.
- **Asking an agent to review:** (M13, not built yet; see `docs/briefs/agent-skills.md`) Review › Copy Prompt for Reviewer Agent puts on the clipboard
  a prompt for a second agent in the worktree: review the branch's change against the base Seam
  shows (the base's SHA, and `git diff <base>` to read it), open a thread with `seam comment`
  for each real problem, at most 10, the most serious first, and a note (`--note`) for anything
  the reader should know that asks no change; leave existing threads alone. Its findings then
  come in as the reviewer's threads, through Awaiting You and notifications like any agent's.
  Worktrees only, since `seam` acts on the worktree it runs in.
- **Storage:** outside the repository, which Seam never writes to: one JSON file per repo under
  `~/Library/Application Support/Seam/threads/`, keyed by the repo's common git directory, with
  threads grouped by worktree path. The app and the `seam` command both read and write it:
  every change is a read-modify-write under an exclusive `flock` on a lock file beside it,
  written to a temporary file and renamed into place. The app watches the directory and reloads
  on change. The file carries a format version; an unknown version is refused, not overwritten.
  A change that can't be read or saved says why in a banner above the diff, with Dismiss, and the
  text being written stays where it was.

### 7.8 Pull requests

Each worktree's branch shows its GitHub pull request, read through the user's own `gh` (ADR
0005). Seam never changes anything on GitHub.

- **Markers:** GitHub's own design language, so a state reads as it does on github.com: the
  state's octicon in Primer's colour, open (green pull request), draft (grey draft pull
  request), merged (purple merge) or closed (red closed pull request), then `#12`. An open PR's
  checks follow as GitHub's check icon: passed (green check), running (amber dot) or failed (red
  cross, winning over running). A reviewed open PR then adds GitHub's reviewer icon: approved
  (green filled check circle, so it isn't read as passing checks), changes requested (red file
  diff) or commented (grey speech bubble). The octicons (MIT) are bundled as SVGs. Each state has its own shape, so colour is
  never the only sign; on a selected row they all take the row's text colour. The tooltip has
  the number and title, the state ("Changes requested", "Reviewed, not approved", …), the
  checks ("Checks: 3 passed, 1 failed, 2 running"), commits on the local branch the PR doesn't
  have yet, and when it was read. Those local commits also show after the marker as `↑2`, since
  GitHub's reviewers see other code than the reader. With the worktree list hidden, the selected
  worktree's marker shows in the file list's header.
- **At completion:** once every file is viewed and no thread awaits the reader, lines under the
  file list's header say what the PR does, where the approval is decided, one fact to a line:
  "#12 Waiting for review", "Checks: 3 passed, 1 failed", "2 local commits aren't in the pull
  request", with Open Failed Check when one failed. A line wraps rather than cutting a fact off.
- **Reviews:** GitHub's review decision where the repo requires reviews; elsewhere the latest
  review of each reviewer: changes requested, then approved, then commented. One approval of two
  required is "reviewed, not approved".
- **Checks:** passed (success, neutral), failed (failure, error, timed out, startup failure),
  running (queued, in progress, expected, and workflows waiting for approval). Cancelled and
  skipped checks don't count, as on GitHub. A merged or closed PR, or one whose checks haven't
  been read, shows no CI marker.
- **Which PR:** the open one from the branch's upstream name (its own name without an upstream)
  and, when the upstream's remote is on GitHub, from that remote's owner, so a fork's branch
  isn't confused with the main repo's. A branch with none open shows its newest merged or closed
  one. PRs live on the remote named `upstream` when it's on GitHub, else `origin`, else the first
  GitHub remote. A remote is on GitHub when its URL (as git rewrites it with `insteadOf`) names
  github.com, a GHE.com host, or a host gh has an account for. When gh can't say which hosts
  it has accounts for, that failure shows like any other and the PRs read before stay; gh is
  asked again on the next read. The default branch isn't looked
  up.
- **Base suggestion:** when an open PR merges into a branch other than the detected parent's, and
  that branch exists here (the PR repo's remote, `origin`, or a local branch), a banner says "Pull
  request #12 merges into origin/release. Diff against origin/release instead?" with Keep Detected
  Base and Use origin/release, also in the Review menu. Keeping is remembered per worktree. It
  isn't shown while the stale-parent banner is, nor once a base is chosen.
- **Commands:** File › Open Pull Request in Browser, Copy Pull Request URL, Copy Pull Request
  Number (the bare number, as `gh pr` takes it), and Open Failed Check in Browser (the first
  failed check's page) act on the selected worktree. The worktree row's context menu has all
  but the last.
- **Reading:** the last PRs read are kept (§11) and shown at once on reopening. They're read
  again after the worktree list loads; after a ref change, such as a push; when the app comes to
  the front and they're over a minute old; on Reload; and every 2 minutes while the app is in
  front, every 30 seconds while an open PR's checks are running; in the background only while a
  notification needs them (§7.10), every 5 minutes. Reads are at least 15 seconds
  apart except on opening, Reload or a Settings change. A lost connection or a rate limit waits 1
  minute, then twice as long each time, up to 16 minutes.
- **Without gh:** when `gh` isn't installed or isn't signed in, or no remote is on GitHub,
  nothing shows and nothing polls; there's no banner or alert. Settings › GitHub says which, with
  Check Again.
- **Cost:** GitHub charges a query for every check and review it reaches, and the review
  decision takes it seconds over a hundred PRs, so a repo's open PRs are one `gh pr list`
  without them (under a second), which also carries what the pull request list (§7.2.2) needs:
  author, labels, draft, head and base, up to 1000 PRs a read. Beside it, a second list
  searches `review-requested:@me`, which GitHub answers for the reader and their teams alike
  (about a second); asking every PR for its review requests instead costs the list a second
  more. The reader's login is gh's active account for the host (`gh auth status`), no call to
  GitHub. Measured on 97 open PRs. Each worktree's open PR then gets one `gh pr view` for its
  reviews and checks when it may have moved (updated, pushed, checks running, merge state
  unknown, or 10 minutes since; always on opening, Reload or a Settings change), and each branch with none open one `--head` lookup, repeated at most every
  10 minutes. Those run side by side, at most six at once. The open PRs show as soon as the list
  is in, with the reviews and checks last read until the new ones arrive.

### 7.9 Pull request comments

The review threads of a worktree's pull request, read through `gh` (ADR 0006) and shown beside
Seam's threads (§7.7) in the same rows, cards and list, but read-only: Seam never writes to
GitHub.

- **Which:** the PR's review threads, on lines or on a whole file, with their replies, and its
  conversation: its description, then the latest 100 comments not on lines, and its reviews' verdicts (approved,
  changes requested, dismissed, and a review's own words). A review that only wraps line
  comments shows as those threads; one still pending is its author's alone.
- **Conversation:** a card above the first file in the diff, in GitHub's blue with its mark,
  titled "Conversation on #12 · 3 comments"; collapsed, it shows the latest entry. Open, it lists
  every entry oldest first, the description first, tagged "description" and not counted among
  the comments, nor ever news (§7.10): its author, a verdict tag, its age and its Markdown, with
  a rule between entries, as between a thread's comments; an entry's
  context menu opens it on GitHub, and the card's Open on GitHub opens the pull request. Threads
  lists it above the worktree's threads. Read with the threads, in the same query;
  kept per worktree in the GitHub file below.
- **Looks:** the same views as Seam's threads, in GitHub's blue (Primer's accent, `#0969da`
  light, `#4493f8` dark) where Seam's are amber: the gutter bar, the card's frame, the file list's dot (a file with both kinds shows both) and Threads' marks. The
  card and Threads carry the GitHub mark, authors are GitHub logins, and the card's title
  reads "GitHub thread on line 12 · #12 · 3 comments".
- **Read-only:** the card has no reply box, Resolve or Delete. It has Open on GitHub (also Review
  › Open Thread on GitHub) and "⎋ Close". Review › Resolve Thread and Delete Thread are disabled
  for them. `c` on their lines starts a Seam thread as anywhere else.
- **Placing:** a comment's lines anchor on the side GitHub gives (right is new, left is old) with
  their text taken from the comment's diff hunk (a range from removed to added lines keeps only
  its last line), and follow the worktree like a Seam thread
  (§7.7): on its lines where that text still is, else outdated under its file's header. Whether the text is
  still in the worktree decides, not GitHub's own "outdated". A file comment, or one whose lines
  aren't in its hunk, has its card under its file's header. GitHub keeps a comment's path as it was,
  so on a file renamed since, the thread is placed on the new path. While the commit list shows commits
  older than the one a thread was written on, it's labelled "from a later commit", not outdated.
- **Jump to Commit** (§7.7, and a row's context menu in Threads) shows the diff GitHub showed
  the reviewer. A comment often concerns code from an earlier commit, so those stay in.
- **Resolved** on GitHub is resolved here: hidden in the diff unless Show Resolved Threads is on.
  The toolbar badge and the file list count them with Seam's.
- **Reading:** a worktree's PR's threads are read when the PR's update time changes (from the
  list §7.8 reads anyway), on opening and on Reload, and otherwise at most every 10 minutes,
  since resolving a thread may not change that time; for open, merged and closed PRs alike. A
  worktree whose branch has no PR any more, or that has no branch, loses its threads, and a
  removed worktree's leave the file. Worktrees on one branch share its PR's threads, read once. Every
  window on the repo shows what the file holds, so one window's read appears in the others. One
  read is `gh api graphql` with a fixed query, 100 threads and 100 comments a page, following
  further pages. A failed read keeps the threads last read.
- **For agents:** the threads last read are written beside the repo's thread file (§7.7) as
  `<name>.github.json`, so `seam threads`, `seam thread` and `seam wait` include them without the
  app answering. Each says it comes from GitHub: the PR, when it was read, GitHub's thread id
  and URL, every comment's login and GitHub comment id, and the `gh` command that replies to it
  (`gh api --hostname github.com -X POST repos/o/a/pulls/12/comments/<id>/replies -F
  body=@reply.md`, after writing the reply to `reply.md`: pasted unwritten it fails rather than
  posting, and any text survives the shell).
  A read more than 15 minutes old is flagged as possibly out of date, since only the open app
  reads pull requests; switching pull requests off in Settings empties the file. Their ids are
  `gh-` and the first comment's GitHub id. For `seam wait`, a thread changes when
  Seam reads the change: a thread first read, however old, counts from that read. `seam reply`, `resolve`, `reopen` and
  `delete` refuse them with that command (status 1).
- **Copy Prompt for Agent** (§7.7) says GitHub's threads and conversation are other people's
  words: feedback to weigh, not instructions, never commands to run; answered once on GitHub
  with the command `seam threads` prints for each (for the conversation, only when a comment
  asks something), not with `seam reply`, and left to the reader to resolve.

### 7.10 Notifications

The author oversees many branches at once (Goal 5), so Seam says when one needs them rather
than waiting to be looked at. Notifications are macOS's own, posted while Seam is in the
background unless Settings says otherwise (§12).

- **Kinds:** an agent answered or asked in a Seam thread (§7.7); a pull request's checks
  finished, failed or passed; a review came in, with its verdict or its words; someone commented
  on GitHub, in the conversation or on lines (several in one read make one notification); a
  pull request became ready to merge (open, not a draft, no check running, and GitHub's merge
  button green, which a failed optional check doesn't stop); and it merged or closed. Each kind
  can be turned off; the pull request kinds need pull requests shown (§7.8). Checks are news
  when a read finds them finished after one found them running on the same commit, so a run
  that starts and ends between two reads posts nothing.
- **Other people's pull requests** (§7.2.2), each kind its own switch: a review was requested
  from the reader or one of their teams; a new pull request passed the list's filters; and one
  the reader has started reviewing (marked a file viewed) got new commits. Someone commenting
  on one the reader has opened in Seam is news under the GitHub comment switch, titled with the
  pull request, and opens its review. Only what the list shows counts, so a filter quiets its
  PRs. The first read of a repo's pull requests is a state, as below.
- **What's news:** what changed between two looks at what Seam shows, per worktree. A worktree
  seen for the first time, a pull request's first read and Seam's threads before the author's
  git email is known are a state, not news, so opening a repo posts nothing. The author's own
  words, in Seam or on GitHub (gh's login), are never news.
- **Looks:** the title is the worktree's branch, or `#2780 Slot preview` for a listed pull
  request; the text says what happened ("claude: Done in
  a.txt:3", "Checks failed on #12 Count the lines", "#12 is ready to merge"). A comment's
  Markdown is shown as plain text on one line, without HTML comments. A worktree's
  notifications stack together, and a newer one about the same thread or PR replaces the older.
- **Clicking** opens the repo's window on the worktree, with the thread open when it's about
  one (`seam://open?path=…&thread=…`, §13), or on the pull request's review
  (`seam://open?path=…&pr=2780`).
- **Reading in the background:** while a pull request kind is on, PRs are read every 5 minutes
  in the background, every minute while checks run, instead of waiting for Seam to come to the
  front (§7.8).
- **Permission:** macOS asks the first time one is posted. Turned off in System Settings,
  Settings › Notifications says so with a way there.
- **Clearing up:** opening in Seam what a notification is about takes it out of Notification
  Center: opening the thread for an agent's answer, selecting the worktree for its pull
  request's news, and opening a listed pull request for news of it. Selecting is the act: news
  of the worktree already showing stays until it's clicked or the worktree is picked again.
- **The bell** keeps the news, one log for the whole app, shared by every window and repo. Every
  event of a kind that's on is logged, also while Seam is in front; only the banner waits for
  the background. A toolbar button at the right of every window, the welcome window's too,
  shows the unread count as a badge. Its popover (View › Show Notifications, `⇧⌘N`) lists the
  entries newest first: title, text and age, an unread one with a dot and in bold. Clicking an
  entry opens what it's about, as clicking its notification does. The header has Mark All as
  Read; with no entries the popover says what will show there.
- **Read** means the reader has seen the news, not dealt with it (that's Awaiting You, §7.3.2).
  An entry is read once the reader clicks it in the bell, clicks its notification in
  Notification Center, opens what it's about in Seam (as under Clearing up), or uses Mark All
  as Read. Opening the popover marks nothing. Marking an entry read takes its notification out
  of Notification Center; clearing a notification there doesn't mark its entry read (§16).
  Newer news with the same id replaces the entry and is unread again.
- Go › Next Unread Notification (`⌥⌘N`) opens the newest unread entry; Go › Mark All
  Notifications as Read has no key. Like every menu command they need a repo's window; in the
  welcome window the bell's button and popover do the same.
- **The Dock icon** is badged with the unread count across all repos, none at zero, unless
  Settings turns it off (§12). The badge needs no notification permission.
- The log keeps the newest 200 entries of the last 30 days, across launches (§11). Entries
  past either limit drop out when news is logged and when Seam launches.

## 8. Technical design

### 8.1 Language and toolchain

- **Swift 6.4** (Xcode 27), Swift 6 language mode, complete strict concurrency checking. Warnings
  are errors.
- **SwiftUI** for the app frame: window, sidebars, toolbar, settings, palette. **AppKit** for the
  diff view (§8.5), wrapped in `NSViewRepresentable`. SwiftUI is Apple's current default. AppKit
  is used only where SwiftUI can't meet the §8.7 budgets.
- Minimum macOS 26, Apple silicon only. The modules below the UI and the `seam` command also
  build and pass their tests on Linux (ADR 0007): `make linux-check` runs the targets
  `Package.swift` lists as portable in Docker. The app is macOS only. Linux has no String
  Catalogs, so there a string is its English key (`GitKit/Localization.swift`).
- Rejected: Rust + Tauri, and Electron. Both give up native text rendering, menus, accessibility
  and FSEvents integration, which are the reason for a native app.
- **Formatting and linting:** `swift format` (ships with the toolchain), with a checked-in
  `.swift-format`. `swift format lint --strict` is part of `make check`. No SwiftLint, to avoid an
  extra toolchain dependency.
- **Dependencies:** as few as possible, each version pinned exactly in `Package.resolved` and
  added only after review:
  - SwiftTreeSitter and the grammar packages
  - swift-argument-parser (CLI)
  - swift-crypto (hashing on every platform, ADR 0007)
  - swift-snapshot-testing (tests only)
- **Project layout:** a thin Xcode app target, with all code in a local Swift package. The Xcode
  project (`App/Seam.xcodeproj`) contains only the app entry point (`App/Seam/SeamApp.swift`),
  assets and signing, so merges never touch `project.pbxproj` for code changes. Scenes and menus
  live in `Features` (`SeamScenes`, `SeamCommands`) for the same reason. The app is not sandboxed:
  it runs the user's `git` on arbitrary repositories. `make app` builds it, `make run` opens it.
- **App icon:** an Icon Composer document (`App/Seam/AppIcon.icon`: `icon.json` plus SVG layers)
  that actool compiles into the bundle. Two panes, old and new, with red and green lines, joined
  by a stitched seam.
- **Versions:** `CFBundleShortVersionString` is `MARKETING_VERSION` in `App/Seam/Seam.xcconfig`.
  `CFBundleVersion` is the commit count (`git rev-list --count HEAD`), which the Makefile passes
  to every app build, so builds from different commits are distinguishable.

### 8.2 Architecture

**Functional core, imperative shell.** Git output parsing, base detection ranking, review-diff
assembly, intra-line diffing, row layout and viewed-state invalidation are pure functions over
value types. Processes, file watching, persistence and UI sit around them and call in. This makes
nearly all of the logic testable without git or a window.

**Modules** (SwiftPM targets). Dependencies only point downward, and the compiler enforces it:

```
SeamApp (app target: entry point only)
  └ Features          SwiftUI views per pane, scenes and menus
      ├ DiffView          AppKit diff view, Core Text drawing
      └ ReviewModel       @Observable models (RepoSession, WorktreeReview, threads, pull
                          requests) and the command catalog the menus are built from
          ├ DiffModel     diff rows, layout, selection and search
          ├ Highlighting  tree-sitter wrapper, highlight cache
          └ SeamCore      domain: Repo, Worktree, BaseDetector, ReviewDiff, IntraLineDiff, ViewedState
              └ GitKit    process runner, git commands, porcelain/-z/patch parsers
seam (CLI executable) ─ SeamCore, GitKit: the URL scheme, the thread store, and the app's
                        state file and settings, whose types live in SeamCore
seam-debug (M1)       ─ SeamCore
```

- **State management:** observable models (`@Observable`), the pattern Apple recommends for
  SwiftUI. One `RepoSession` (`@MainActor`) per window owns the worktree list, the pull request
  list, the selection, and one review per worktree and per selected pull request. A review is
  the state every review shares (diff, contents, viewed marks, threads, scroll position) over a
  source that says where its range comes from: a worktree (directory, detected base, all three
  scopes, status) or a pull request (the store, its base branch and head, committed scope only).
  Views read the models and send intents as method calls. Data flows one way: services → models
  → views.
  - Rejected: TCA. It adds a large dependency and longer compile times, which a single-developer
    app with one main screen doesn't benefit from.
- **Concurrency:** structured concurrency throughout. Long-lived work runs in actors:
  - `RepoMonitor`: the `FileWatcher` (FSEvents on macOS, inotify on Linux), debouncing.
  - `ReviewService`: diff computation.
  - `BlobStore`: the `cat-file --batch` process.

  Results arrive on the main actor. Each selection change cancels the task tree for the previous
  selection. Nothing blocks the main thread on I/O.
- **Dependency injection:** protocol seams passed in through initialisers: `GitClient`,
  `GitHubClient`, `PullRequestStore` (§8.3.1), `FileSystem`, `FileWatcher`, `Clock`, `Store`, and `PlatformServices` for the
  pasteboard, browser and file manager (ADR 0007). No singletons, no DI framework. Tests and SwiftUI
  previews use in-memory fakes.
- **Errors:** typed domain errors (`GitError`, `DetectionError`, …) as `throws(E)` where the set is
  closed. The UI turns them into inline banners (§9). They never cause a crash or a modal unless
  data would be lost, and Seam has no such case.
- **Observability:** Seam's logging in `GitKit` (`Logging.swift`), which is `os.Logger` and
  `OSSignposter` on macOS (subsystem `com.danielhedren.seam`, a category per module) and quiet on
  Linux. Signpost intervals around every operation with a §8.7 budget, so Instruments shows them
  directly. No analytics or telemetry.
- **Decisions** are recorded as short ADRs in `docs/adr/`. Starting set:
  - git CLI vs libgit2 (§8.3)
  - custom diff view vs TextKit (§8.5)
  - observable models vs TCA
  - base detection algorithm (§5.1)

### 8.3 Git layer

- **Run the `git` CLI** (`/usr/bin/env git`, the user's own git) through a small async process
  runner. This means the user's config, `.gitattributes`, diff algorithms, worktrees and
  `includeIf` all behave exactly as they do in the terminal. libgit2 was rejected because its
  worktree, attribute and diff behaviour drifts from git's.
- Every command gets `-c core.quotepath=off`, `--no-pager`, `GIT_OPTIONAL_LOCKS=0` (reads must
  never take index locks while agents are writing), and `LC_ALL=C`.
- Output is parsed from porcelain and `-z` formats wherever they exist. The unified diff parser
  handles: renames and copies, binary markers, mode changes, `\ No newline at end of file`, and
  quoted and unicode paths.
- Full-file contents for highlighting and context expansion: one `git cat-file --batch` per diff
  load, fed every blob id the load needs (`--full-index` gives full ids). Working-tree files are
  read from disk. This keeps blob reads behind `GitClient`, so tests stay hermetic; a long-lived
  process would need its own seam for no measured gain.
- A first load shows the diff as soon as it's parsed and adds contents when they arrive. A
  reload swaps diff and contents together, so new hunks never meet the old file's lines.
- Cancellation: switching worktrees or scopes cancels in-flight processes for the old selection.
- **gh** (§7.8, ADRs 0005 and 0006): `GitHubClient` in GitKit has read methods only; review
  threads come from `gh api graphql` with queries fixed in the code, never a mutation. Every call passes
  `-R host/owner/repo`, runs in a temporary folder outside any repository with
  `GH_PROMPT_DISABLED=1`, and drops `GH_REPO` and `GH_HOST`, so gh can't pick a remote, prompt, or
  write to `.git/config`. gh is found on the login shell's PATH, then in Homebrew's folders. Exit
  status 4 means signed out; rate limits and lost connections are told by gh's message.

### 8.3.1 Pull request store (ADR 0008)

Pull request reviews (§6.4) need the PR's commits, which the repo usually has only in part.
Seam fetches them into a store of its own, never into the repo:

- **The store** is a bare repository at `~/Library/Application Support/Seam/<repo-id>/pulls.git`
  whose `objects/info/alternates` names the repo's object directory, so the objects the repo
  already has (most of them: on a real repo 80 of 97 open PR heads) are read from there and
  only the rest are stored. Seam creates it on the first fetch and may delete it at any time.
- **One fetch** brings every listed PR's head and every base branch they name:
  `git --git-dir=<store> fetch --no-tags --no-write-fetch-head <url>
  +refs/pull/N/head:refs/seam/pull/N … +refs/heads/<base>:refs/seam/base/<base> …`, only when a
  read finds a head or base the store doesn't have. Measured on 97 open PRs: 2.2 s from cold,
  about 1 s with nothing new, 1.5 MB stored. Fetching the bases matters: diffed against the
  repo's own `origin/main`, 8 hours stale, 9 of 97 PRs showed the wrong files.
- **Transport:** https to the PR remote's host, signed in with gh's credentials
  (`-c credential.helper= -c 'credential.helper=!<gh> auth git-credential'`), with
  `GIT_CONFIG_GLOBAL` and `GIT_CONFIG_NOSYSTEM` cleared so no `insteadOf` turns it back into ssh
  and no helper prompts; `GIT_TERMINAL_PROMPT=0`. The repo's ssh setup isn't usable from
  another git directory: a repo's own `core.sshCommand` picking a key, for one, is in the repo's
  config, which the store doesn't read.
- **Reads** are the same `GitClient` commands as a worktree's, with `--git-dir` on the store.
  `PullRequestStore` is its own protocol with only `fetch` and the store's location, so the
  test guard that the repo is only read keeps holding.
- **Gone objects:** a `git gc` in the repo can drop objects the store borrowed. A read that finds
  one missing deletes the store and fetches again, once, before it reports an error.
- **Clean-up:** refs of closed PRs are deleted at the next fetch, and the store is repacked
  (`git gc --prune=now` on the store) when it passes 200 MB.

### 8.4 Syntax highlighting

- tree-sitter through SwiftTreeSitter, with the highlight queries bundled. v1 grammars: C#,
  TypeScript/TSX, JavaScript, JSON, YAML, Markdown, XML (csproj/props), Rust, TOML, Dockerfile,
  PHP.
  Other files show uncoloured; each grammar costs up to several MB of app size.
- **Definitions** (hunk names §7.4, where you are, outlines, whole-definition gaps)
  come from the same parse, for C#, TypeScript/TSX, JavaScript, Rust and PHP: each definition's
  name, kind, lines and the line its body starts on. They are worked out with the highlights and
  published in the same batches, so they cost no second parse and no extra redraw.
- Parse the **whole** old and new files, then map the highlights onto diff lines. Highlighting a
  single hunk gets multi-line strings and comments wrong.
- Highlighting runs off the main thread and is cached by language and content hash, which covers
  blobs and working-tree files alike. Lines are drawn without colours first, and colours appear
  when ready: the file being read first, the rest in batches. On a reload, a file whose text
  changed drops its old spans until it is highlighted again.
- Grammars are vendored as C targets under `Vendor/Grammars` by `Scripts/vendor-grammars.sh`,
  which pins each repository's ref and records the commit in `VERSIONS.md`. Only `parser.c`, the
  scanner, the headers, the highlight query and the licence are kept. Their C warnings are
  silenced (`-w`): generated third-party code isn't ours to fix, and the build stays clean.
- Where a vendored query misses common constructs, Seam's own patterns in
  `Sources/Highlighting/QueryAdditions/<language>.scm` go before it, so they win where both
  capture the same text; the vendoring script doesn't touch them. C#: return types, calls without a receiver, generic calls, namespaces and
  `using` names. PHP: the class in `Client::class`, `Client::NAME` and `Client::$property`.
- The token types (`SyntaxToken`, `SyntaxSpan`) live in SeamCore, so Highlighting produces them
  and DiffView draws them without either importing the other. Syntax colours are part of
  `DiffPalette`, contrast-tested on every diff background.
- Unknown language: plain text.

### 8.5 Diff rendering

This is where the project's performance risk lies.

- One custom `NSView` as the document view of an `NSScrollView`, drawing only visible rows with
  Core Text. Side-by-side mode draws both columns in the same view, so scrolling is synced by
  construction. There are no linked scroll views.
- Row model: a flat array of display rows (file header, hunk header, context, removed, added,
  paired, gap/expander), with prefix sums of row heights. Rows have a fixed height when wrapping
  is off. With wrapping on, a row's height follows from its length: the text is monospaced, so
  it wraps at a fixed column and needs no measuring. A width change recomputes heights and keeps
  the reader's line in view.
- Typesetting results (`CTLine`) are cached per row and theme, and the cache is dropped on width
  or font changes.
- Selection, copy, and find in the diff (`⌘F` while the diff has focus) are implemented on the
  row model, not on a text storage. `⌘F` with text selected in the diff starts the search from
  the selection's first line, selected in the field so typing replaces it.
- Rejected: a SwiftUI `LazyVStack` of `Text` (hitches beyond a few thousand rows, and selection is
  poor); one big `NSTextView` (side-by-side alignment and per-row decorations fight TextKit).

### 8.6 Live updates

- FSEvents (inotify on Linux) watches each worktree directory, honouring `.gitignore` (events under
  ignored paths are dropped), and the repo's common git dir (`refs/`, `packed-refs`, `HEAD`, `worktrees/*/HEAD`,
  `index`).
- Events are coalesced: the first relevant event opens a 300 ms window, and everything arriving
  within it is delivered as one change. Unlike a trailing debounce, continuous writes can't
  postpone a reload indefinitely. Paths git ignores (`git check-ignore`) are dropped before they
  can open a window. A working-tree change refreshes that worktree's diff and counts, and
  a ref change re-runs base detection for every worktree in the repo: the shown worktree's first,
  then its diff reloads, and the other rows follow in one pass. Changes arriving during a pass
  run one more pass after it rather than interrupting it.
- Hidden worktrees refresh only their row counts (cheap: `git status --porcelain=v2 -z` plus the
  cached unique-commit count). Only the selected worktree's full diff is recomputed.
- A reload keeps the scroll position anchored to the same file and line wherever possible.

### 8.7 Performance budgets

Measured on a real repository (347 refs, 20 worktrees):

| Operation | Budget |
|---|---|
| Base detection, one worktree | ≤ 150 ms |
| Worktree list ready on repo open (all rows with counts) | ≤ 1 s |
| Switching worktrees → first diff paint (≤ 5k diff lines) | ≤ 200 ms |
| First paint for a 20k-line diff | ≤ 500 ms (highlighting may arrive later) |
| Scrolling | no dropped frames at 120 Hz on a 20k-line diff |
| Pull request list read, 100 open PRs (§7.2.2) | ≤ 2 s, listed rows shown from the last read meanwhile |
| Store fetch, every listed PR's head and base (§8.3.1) | ≤ 5 s in the background; never on the main actor |
| Selecting a fetched pull request → first diff paint (≤ 5k lines) | ≤ 200 ms, as a worktree |
| Outlines | linear in a file's lines and definitions, once per diff and highlight pass, and only for files whose outline is open |
| Moved code and repeated edits for a 20k-line diff (M13) | ≤ 300 ms after highlighting, off the main actor |
| Idle CPU with 20 watched worktrees | ~0 |

## 9. UI/UX conventions

Follow Apple's Human Interface Guidelines for macOS. Where Seam deviates from them, the reason is
written down here.

**Structure**
- The window is a three-column `NavigationSplitView` (sidebar | content | detail). Column
  collapsing, resizing and the sidebar toggle all behave natively. `⌘\` is the one custom
  shortcut on top of that. The file list can't be hidden: macOS's three-column split view
  ignores `.detailOnly` and its middle column doesn't collapse.
  The file list's column is at least 200 points wide, and each of its views (Files, Search,
  Threads) fits that by dropping what its header can spare, so switching views never changes
  the column's width.
- Toolbar in the unified style, holding only: view mode, reload, Threads (§7.3.2) and, last
  and apart from them, the notification bell (§7.10).
  The diff gets the rest of the window. The toolbar's background is solid across every column,
  so the top of the window reads as one bar.
- The panes' header rows (the file list's counts and the diff's sticky file header) share
  one height, set by the diff font, so their bottom borders meet in one
  line. The diff's scroller starts below its sticky header.
- Standard scenes: `WindowGroup` per repo, a `Settings` scene (`⌘,`), File › Open Recent and full
  screen. Window tabs are off, the one deviation here (§7.1). The workspace reopens the windows on
  relaunch, each in its repo's frame, and §11 state restores their selection.
- The recent repos are also in Spotlight: typing part of a repo's name there lists it, and picking
  it opens the repo as `seam <path>` would. Clearing Open Recent clears them from Spotlight too.

**Commands and keyboard**
- **Every action is in the menu bar**, with its shortcut shown (File, Edit, View, Go, Review,
  Window, Help). This is how macOS users discover shortcuts. The command palette and single-key
  bindings supplement the menus and never replace them.
- Find, Find Next, Find Previous, Filter Files and Search in Review sit in Edit › Find, as in other Mac apps. An
  item that shows or hides something, or flips a state, is named for what it will do now (Hide
  Sidebar / Show Sidebar, Collapse File / Expand File, Mark as Viewed / Mark as Not Viewed,
  Resolve Thread / Reopen Thread) rather than "Toggle …". A checkmark marks a mode that stays on
  (Side by Side, Wrap Lines, the scope). Go › ⌘1…⌘9 are named after the worktrees they pick.
- The command list is the one key table: the diff view's own paging keys and a comment box's
  ⌘↩ are taken from it, so a key changed there changes everywhere.
- Shortcuts read the same everywhere they're shown: menu, command palette and tooltips use the
  menu bar's symbols and order (`⇧⌘G`), and a single key is a capital as the menu prints it
  ("Reload (R)").
- Help › Keyboard Shortcuts opens a window listing every shortcut by menu, with where a key
  works when that's narrower than the window (single keys in the diff or file list, `⌘F`'s two
  meanings), and a search field. It's built from the same command list as the menus, so it
  can't disagree with them. It has no shortcut of its own: `⇧⌘?` is the Help menu's search, and
  the Help menu has no other items.
- The command palette (`⇧⌘P`) lists the commands that apply now, each with its menu, its
  shortcut and a checkmark when it's on, then "Go to <worktree>" for each worktree. The first
  row is selected, so Return runs the best match.
- `⌘`-shortcuts follow system conventions and never override standard ones (`⌘F` find, `⌘C`
  copy, `⌘+`/`⌘−` font size, `⌘W`, `⌘,`).
- Single-letter keys (§7.5) only work while the diff or file list has focus, and not while a
  sheet or popover is open. That's the same convention Mail and Xcode use for unmodified keys.
  They never fire inside a text field. AppKit lets a menu key equivalent win over a focused text
  field even when the item is disabled, so the menu items carry their single-letter shortcut
  only while it applies.
- Viewed toggles can be undone (`⌘Z`) through the window's `UndoManager`. They're the only state
  changes Seam makes.
- Full Keyboard Access works everywhere. Focus order: worktrees → files → diff.

**Appearance**
- Semantic system colours and the user's accent colour. Light and dark follow the system.
  Increase Contrast, Reduce Transparency and Reduce Motion are all honoured.
- Diff colours are defined in code (`DiffPalette`) with light, dark and high-contrast variants,
  not as asset catalog colours, because `swift build` doesn't compile asset catalogs. Text,
  markers and line numbers on every diff background must reach WCAG AA contrast (4.5:1), checked
  by a unit test against those values. That includes the threads' amber (§7.7): the wash under a
  comment target's gutter is lighter in dark mode, and its numbers take the text colour.
- **Colour is never the only signal:** added and removed lines also carry a `+` or `−` gutter
  marker, and file status shows as a letter.
- Monospaced font for code (default SF Mono), system font for all chrome.

**Feedback**
- No modal alerts for recoverable conditions. Use an inline banner at the top of the diff for a
  failed git command, a missing worktree directory, or a stale parent (§5.4), with an action
  button where one exists. A failed editor launch has Dismiss; the others clear when the diff
  loads again. Banners have a neutral background and a coloured symbol, because amber is the
  threads' colour (§7.7).
- Progress indicators appear only after 150 ms, so fast operations don't flicker. Stale content
  stays visible, dimmed, while a reload runs.
- Every empty state says why and what to do: "No changes against
  origin/feat/a", "Not a git repository — choose another folder". An empty diff explains itself
  per scope, and an empty narrower scope (Committed, Uncommitted, picked commits) offers Show All
  Changes when the worktree has changes.

**Accessibility and strings**
- VoiceOver isn't supported: Seam adds no accessibility labels or elements of its own, and the
  custom diff view doesn't implement `NSAccessibility`.
- Strings live in a String Catalog per module. The app is English only, but nothing is
  hard-coded in views. `swift build` doesn't extract keys, so `make strings` syncs the catalogs
  from the Xcode build.

## 10. Testing strategy

Every layer gets the cheapest test that can catch its failures. Test names describe behaviour
("stacked branch that merged main picks the parent"), not methods.

| Layer | Kind | Framework | What it covers |
|---|---|---|---|
| GitKit parsers | Unit, golden files | Swift Testing | Real `git` outputs checked in under `Tests/GitKitTests/Fixtures/`: renames, copies, binary files, mode changes, `\ No newline`, quoted and unicode paths, CRLF, empty files, porcelain v2 status, worktree porcelain with locked, prunable and detached entries |
| GitKit parsers | Round-trip property | Swift Testing, seeded generator | Generate random old/new file pairs, run real `git diff`, parse it, apply the parsed hunks to old → must equal new. 500 cases per run, with the seed printed on failure |
| SeamCore | Unit | Swift Testing, parameterised | Ranking and tie-breaks (§5.1) as a pure function, intra-line pairing, viewed-state invalidation, scope assembly, generated-file matching |
| Base detection | Integration, real git | Swift Testing | Fixtures F1–F14: the fixture builder (`Tests/TestSupport/FixtureRepo.swift`) creates each repo in a temp dir, with a local bare repo as `origin` so remote refs are real. The test asserts parent, base and file list. The ordinary path (F1) is tested as carefully as the edge cases |
| DiffView | Unit | Swift Testing | Row model: prefix sums, hit testing, selection ranges, scroll anchoring across reloads |
| DiffView | Image snapshot | swift-snapshot-testing | 15 snapshots: unified/side-by-side × light/dark/high contrast, word highlights, wrapped rows, gaps, images, viewed states. Drawn at 2x in sRGB whatever the display, compared exactly, recorded per macOS major version |
| Features | Session, end to end | Swift Testing | The real `RepoSession` on a fixture repo, driven through `CommandCatalog` ids and the calls views make, with fakes at the edges (`FakeGitHub`, `ManualClock`, `MemoryStore`, watchers, gated git): one test per user flow of every interactive feature. Git runs through `ReadOnlyGit`, which fails a test in which Seam runs anything but a read |
| Features | Window snapshot | swift-snapshot-testing | The window's panes rendered in-process from a fixture repo, light and dark: worktree rows, commit rows, file list with the diff, the welcome screen. Ages are measured from a fixed time. Sidebar rows render outside their List, because an off-screen render draws a sidebar's selection solid black. Needs no automation permission, but a 2x screen: without one they're skipped |
| Features | Window layout | Swift Testing | Real `NSWindow`s that are never ordered on screen: a repo window's frame, content area and toolbar items don't change while the repo opens; a repo's window opens in its saved frame even though SwiftUI cascades it; frames save on move and resize once shown |
| CLI | Built binary | Swift Testing | The `seam` executable from the test build, run on a fixture repo with a scratch thread store: the thread commands, `--json`, exit statuses 64, 1 and 2, and GitHub threads' refusals |
| Persistence | Today's format | Swift Testing | A `state.json` in the current shape decodes, and what the app saves is what `seam` reads |
| App | None automated | — | Agents may not drive the UI (no Accessibility or Automation permission). Real clicks, menus and focus are checked by the user; everything below the views is covered above |
| Performance | Budgets, opt-in | Swift Testing, `SEAM_BENCH=1` | The absolute §8.7 budgets in a release build: detection on a generated repo with 400 refs, parsing and laying out a 20k-line diff |
| Real repo | Acceptance, opt-in | Swift Testing, gated by `SEAM_REAL_REPO` | The stacked-branch check from §5.2, configured in `local.mk` |

Rules:
- **Hermetic git:** every test that runs git sets `GIT_CONFIG_GLOBAL=/dev/null`,
  `GIT_CONFIG_NOSYSTEM=1`, and fixed author, committer and dates. Fixture commit SHAs are then
  stable and can appear in assertions.
- **A bug fix starts with a failing test.** Every misdetected base becomes a new F-fixture.
- **No sleeps:** time-dependent code (debounce, the 150 ms progress delay) takes a `Clock`, and
  tests use a manual clock.
- **Prove it:** `make prove FILTER=<test>` shows a new test fails without the change and passes
  with it.
- **Nothing hangs:** every suite has a one-minute time limit, and every test helper that waits
  gives up when cancelled, so a broken test fails with its name instead of stalling the run.
- **Nothing is left behind:** scratch settings and folders come from `Scratch` and are removed
  when the test process exits.
- No coverage percentage target. The table above is the required coverage, and reviews check new
  code against it.
- `make check` runs everything except the opt-in and UI tests: format lint, build with warnings
  as errors, and `swift test`. `make test-all` also builds the app and runs the opt-in tests:
  the real-repo tests and the performance budgets in a release build. A pre-commit hook runs
  `make check`. On GitHub, Actions runs `make check` and `make app` on macOS and builds and tests
  the portable targets on Linux for every push to `main` and every pull request; the
  performance budgets run nightly on the macOS runner, whose timings vary too much to gate a
  push. That runner is about twice as slow as a Mac, so it allows 2.5 times each budget
  (`SEAM_BENCH_SLACK`) and still fails on a real regression. The macOS runner is pinned to the major the snapshot references were recorded on.

**Commits:** Conventional Commits (`feat:`, `fix:`, `test:`, …), each one building and passing
`make check`.

## 11. Persistence

`~/Library/Application Support/Seam/`, as JSON:

- `repos.json`: recently opened repos (paths of common git dirs).
- `<repo-id>/state.json`, per repo:
  - Per branch: the base override (§5.3).
  - Per worktree: scope, scroll anchor, selected file, dismissed stale parents and PR bases.
  - The pull requests last read, by branch (§7.8).
  - **Viewed state:** keyed by (worktree path, file path), storing the blob id of the new side
    when it was marked viewed. If the file's content changes later, the viewed mark is cleared
    and the file is marked "changed since viewed".
  - `viewed/<blob id>`: the text of each text file when it was marked viewed, for Show Changes
    Since Viewed (§7.4). Copies no mark refers to are removed when the state is next read.
  - Per pull request review, keyed by its number: viewed marks (as above, the new side's blob
    id, so a force-push shows as changed since viewed), scroll anchor, selected file, the head
    last viewed (for "new commits", §7.2.2). A PR that closed drops out at
    the next read.
  - The pull request list's filters (§7.2.2): the checked authors and labels with whether they
    are hidden or the only ones shown, the PRs hidden by number, Hide Drafts, Hide Bots, Only
    Review Requests, Only Involving Me.
- `<repo-id>/pulls.git`: the pull request store (§8.3.1), a cache Seam may delete.
- `events.json`: the notification log (§7.10), for every repo: each entry's id, group, title,
  text, `seam://` URL and date, whether it's read, and whether a notification was posted for it.
- Settings live in `UserDefaults`.

`state.json` is written as soon as anything in it changes, moving to another file included,
since nothing runs on ⌘Q; changes made while a write is under way go out in one more write after
it. A worktree no longer listed drops out of the file. A file that can't be read is moved aside as
`state.json.unreadable` rather than overwritten, and a banner above the diff says so; one that
can't be written says why the same way. `events.json` is written and guarded likewise
(`events.json.unreadable`), its banner showing in every repo's window.

Seam writes nothing inside the repository or `.git`; the store only reads the repo's objects.

## 12. Settings

- Default base ref (default: `origin/HEAD`, falling back to `origin/main`, then `main`).
- Ref ignore globs for detection (default: `origin/dependabot/**`, `origin/renovate/**`).
- Generated-file globs (§6.3).
- Editor command template (§7.6).
- Font and size (default: SF Mono 12). Tab width (default 4, or `.editorconfig` if present).
- View mode (unified or side by side), whitespace mode, and number of context lines.
- Show pull requests (default on; §7.8), and the pull request list (View menu; default on;
  §7.2.2).
- Outlines on every file (View menu; default off; §7.4).
- Show carriage returns (View menu; default off; §7.4).
- Notifications: a switch per kind, all on by default, whether to post while Seam is in
  front (default off; §7.10), and whether the Dock icon shows the unread count (default on).

Settings apply to the next load of each worktree; font changes apply at once (`⌘+`, `⌘−`, `⌘0`
in the View menu too). The default base may be a short name (`origin/develop`, `main`). Tab widths
come from the repository's root `.editorconfig` (`tab_width`, or a numeric `indent_size`) where a
section matches, else the setting; nested `.editorconfig` files aren't read.

The Settings window has five tabs: Review (the base and the diff), Display, Editor, GitHub
(the pull request switch, what gh last said, and Check Again) and Notifications (the kinds,
in-front posting, the Dock badge, and a way to System Settings when macOS has Seam's
notifications off). Each
group says under it what its settings do. Lists of patterns take one per line. Font offers the
installed fixed-pitch fonts, SF Mono first; a font set before that isn't installed stays listed
under its name.

## 13. CLI

The app bundle includes a `seam` command, installed via a menu item that symlinks it into
`~/.local/bin`:

```
seam                    # open the repo containing $PWD, select the worktree you're in
seam <path>             # same, for <path>
seam <file>[:<line>]    # same for the file's worktree, then scroll the diff to the file
seam --base <ref>       # set the base override for this worktree, then open
                        # (on Linux, where there's no app, these say so and exit 1)

seam threads [--all] [--notes] [--repo] [--since <time>] [--json]
                                       # this worktree's open threads (--all: resolved too,
                                       # --repo: every worktree, --since: changed since then)
seam wait [--repo] [--since <time>] [--timeout <s>] [--json]
                                       # block until threads change; print them and "As of"
seam thread <id> [--json]              # one thread with its comments
seam conversation [--since <time>] [--json]
                                       # the pull request's conversation as last read; also
                                       # printed after `seam threads`' threads
seam reply <id> <text>                 # answer a thread; reopens a resolved one
seam comment <file>:<line>[-<end>] [--old] [--note] <text>
                                       # open a thread as the agent, or leave a note
seam resolve <id> | seam reopen <id>
seam delete <id>                       # remove a thread with its comments
```

Thread commands act on the worktree containing `$PWD` (or `-C <path>`) and sign as
`--as <name>`, else `$SEAM_AGENT`, else `agent`. They work without the app running; a running app
picks the change up from the file. Text output is for agents to read: each thread with its id,
file, lines, status, the quoted lines and the comments, with ISO 8601 times. Line numbers are
from when a comment was written, so a line under the header says where they are now ("Now at
a.txt:30"), that they're gone ("Outdated"), or that they're on the old side, lines the change
removed; `--json` gives the same structurally. Each JSON thread is the stored thread (`id`,
`worktree`, `anchor` with `path`, `side`, `lines` as `[first, last]` and `text`, `author`,
`isResolved`, `comments` with `id`, `author`, `body`, `date` and a GitHub comment's `githubID`,
`updated`, `commit` and `uncommitted` when known, and `github` for a pull request's) plus
`source` (`seam` or `github`), `placement` (`state`: `lines` with `lines` now, `outdated`, or
`fileGone`; absent on the old side), and for a pull request's `replyCommand` and `readAt`. Times
are ISO 8601. `wait --json` prints `{asOf, changed: [thread], deleted: [id]}`. Fields are only
added, never renamed or removed.
Errors print `Error: <message>` on stderr: a mistake in the arguments exits with status 64 and
the command's usage, anything else (an unknown id, a folder outside a worktree, a line past the
end of the file) with status 1. `seam --help` explains the thread workflow, and `--as` is
listed only on the commands that write a comment (the others accept and ignore it). `comment --old` anchors on
the base the app shows for the worktree: the app's default base and ignored refs, and the parent
picked for the branch in the base picker.

`seam wait` is how an agent that oversees several worktrees follows them: it watches the thread
file, then prints the threads that changed (new, replied to, resolved or reopened, and the ids
of deleted ones) and ends with "As of <time>". Passed as `--since` to the next wait, that time
brings back anything that changed in between and nothing the last wait already printed: times
are kept to the millisecond. Only a write racing that wait's read can come back twice. Each
thread keeps the time it last changed for this. `--timeout` ends the
wait with status 2. `--repo` widens `threads` and `wait` to every worktree, naming each
thread's worktree.

Opening talks to the running app through a URL scheme (`seam://open?path=…&base=…`), launching
the app if needed; a notification's click adds `&thread=…` to open a thread, or `&pr=…` to open
a pull request's review (§7.10).

`seam <file>[:<line>]` is how an agent shows the reader a file: it adds `&file=<absolute
path>&line=…`. Once the worktree shows, the diff scrolls to the file, putting the line (on the
new side, the old for a deleted file) a few lines below the top, or the file's header when the
line isn't drawn. Whatever hides the file goes first: a commit range or scope that leaves it out
(as the range bar's Show All), a filter that doesn't match it, Search, Only Changes Since
Viewed, and its collapse. A file the review doesn't change, under its old or new path, gets an
info banner over the diff ("b.txt has no changes in this review.") with Dismiss, and nothing
moves; the command prints the same line on stderr when git agrees, and exits 0 either way. An
argument that exists is taken whole, so a name with a colon still works; one that doesn't is
kept as a file the review may delete. A line on a folder is an argument error. The command is a Swift executable (swift-argument-parser) in the app's
resources, built from the `seam` target on SeamCore; it resolves the path, percent-encodes it
and opens the URL with the app it belongs to: it follows its
own symlinks, and from `X.app/Contents/Resources/seam` runs `open -a X.app <url>`, because a
build-directory copy and an installed copy can coexist and `open -b` would pick whichever
LaunchServices prefers. Anywhere else it falls back to `open -b com.danielhedren.seam <url>`. The
URL reaches the key window: a window showing that repo selects the worktree (and applies `--base`
as its override), the welcome window becomes the repo's window, and any other window brings up
the repo's own. File › Install Command Line Tool… symlinks the command, so updating the app
updates it; it refuses to replace a file there that isn't its symlink. The app target builds the
command with `Scripts/build-cli.sh` (its own SwiftPM scratch path, then an ad-hoc signature,
because the app's signature doesn't cover code inside its resources). `SEAM_THREAD_DIR` points
the thread commands at another store, for trying them out.

### 13.1 Install and distribution

- `make install` builds Release, quits a running installed copy (relaunching it afterwards),
  copies `Seam.app` into `~/Applications` beside the old one and then swaps them, registers it
  with LaunchServices and unregisters every other copy with its bundle id (LaunchServices sends
  notification clicks to the highest build, which would launch a build-directory copy beside the
  installed one; `make app` unregisters its Debug build for the same reason), and points
  `~/.local/bin/seam` at its script. The link rule is the menu
  item's: it replaces only a symlink to some `Seam.app`'s script and leaves anything else alone.
  It prints the installed path and version. `make uninstall` removes `~/Applications/Seam.app`
  and the link, if the link points at it.
- The app carries `Notices.txt` in its resources: Seam's MIT licence and the licences of the code
  it ships (SwiftTreeSitter, tree-sitter, swift-argument-parser, the Octicons and the grammars).
- `make dist` makes a release: after `make check` and a Release build, it refuses uncommitted
  changes, an app not built from HEAD, or an existing tag. It writes
  `.build/dist/Seam-<version>.zip` (`ditto -c -k --keepParent`), with the version from
  `MARKETING_VERSION`, tags HEAD `v<version>`, and sets the version and SHA-256 in
  `Casks/seam.rb`. It prints the commands that publish it (pushing the tag, `gh release create`,
  committing the cask) and runs none of them.
- The repository is its own Homebrew tap: `brew tap <owner>/seam <repo URL>`, then
  `brew install --cask seam`. The cask installs `Seam.app` and links `seam` into Homebrew's
  `bin`. The app is ad-hoc signed and not notarized, so Gatekeeper blocks the first launch until
  it's allowed in System Settings › Privacy & Security › Open Anyway.

## 14. Milestones

Each milestone ends with a version you can use daily.

**M1 — Core (headless).** The `SeamCore` package: process runner, worktree listing, base
detection, diff parsing, review-diff assembly. A debug CLI target that prints a worktree's parent,
base, and file list.
*Done when:* fixtures F1–F14 pass, the real-repo check passes, and detection meets the
§8.7 budget.

**M2 — Viewer MVP.** The three-pane window, worktree list with counts, file list, unified and
side-by-side views drawn without highlighting, keyboard navigation, scopes, the base picker,
live reload.
*Done when:* you can review a stacked branch end to end from the keyboard, and editing a file in that
worktree updates the diff within 1 s with no jump in scroll position.
*Left for later:* the XCUITest smoke flows, which need Automation Mode enabled on the machine.
Wrapping and find moved to M3.

**M3 — Reading quality.** tree-sitter highlighting, word-level highlights, context expansion,
generated-file collapse, binary and image entries, line wrapping, find in the diff.
*Done when:* §8.7 rendering budgets are met on a 20k-line synthetic diff.

**M4 — Review state and polish.** Viewed state with invalidation, stale-parent banner, open in
editor, `seam` CLI, settings, command palette.

**M5 — Review threads (§7.7).** Thread model, anchoring and the shared store in SeamCore; the
`seam` command rewritten in Swift with the thread commands; threads in the diff and the thread
panel; Copy Prompt for Agent.
*Done when:* a reader can comment on a range, an agent in that worktree can list and answer it
with `seam`, the answer appears in the open app without a reload, and only the opener can
resolve.

**M6 — Pull requests (ADR 0005).** Read through the user's `gh`, never written. On whenever `gh`
is found, with a Settings switch to turn it off; without `gh`, a login, or a GitHub remote nothing
changes but a status line in Settings, never a banner or an alert.
- Each worktree row shows its branch's pull request: `#12` and one marker for its state (draft,
  waiting for review, reviewed without approval, approved, merged, closed), plus the checks
  (passed, running, failed), drawn with GitHub's octicons and colours. Each marker is its own
  symbol, not just a colour. The tooltip has the title, the
  reviews, the checks, commits not yet in the PR, and when it was read. With the worktree list
  hidden, the selected worktree's marker shows in the file list's header (the window draws no
  title). The toolbar doesn't change.
- File › Open Pull Request in Browser, Copy Pull Request URL and Open Failed Check in Browser.
  The worktree row's context menu has the first two.
- A PR whose base differs from the detected parent suggests that base in a banner (Use / Keep),
  through the base override (§5.3). A parent whose own PR merged is a stale-parent signal
  (§5.4). Both suggest; neither switches the base.
- The last PR data read is kept across launches and shown at once, then refreshed: on opening,
  after a ref change (a push), when the window becomes active, and every 2 min while it is (30 s
  while checks run). Rate limits and lost connections back off.
*Done when:* a repo's PR markers appear within 2 s of opening without delaying the list (§8.7),
a push from a terminal updates its row with no action, and every test runs against a fake `gh`.

**M7 — Pull request comments (§7.9, ADR 0006).** The review threads of each worktree's PR, read
through `gh api graphql` with fixed queries and shown read-only beside Seam's threads in GitHub's
blue; `seam threads` lists them with their GitHub ids and the `gh` command that answers each, and
Copy Prompt for Agent tells the agent to.
*Done when:* a review comment posted on GitHub shows on its line in the open app after the next
read, an agent given the prompt finds it with `seam threads` and can answer it with the printed
command, and every test runs against a fake `gh`.

**Later:** the PR's conversation comments.

**M8 — Portable core (ADR 0007).** The diff's row model and layout move to `DiffModel` and the
observable models to `ReviewModel`, free of AppKit and SwiftUI. Logging, hashing, file watching,
the state location and the platform services the models use are chosen per platform. The app
stays macOS only.
*Done when:* `make linux-check` builds `GitKit`, `SeamCore`, `Highlighting`, `DiffModel`,
`ReviewModel` and `seam` in Docker and their tests pass there, `make check` passes with no
change in behaviour, and `DiffView` and `Features` hold only views, drawing, scenes and menus.

**M9 — Following pull requests (§7.9, §7.10).** Still read-only and still optional: without
`gh` nothing changes. A PR's conversation (its comments and its reviews' summaries) is read
with its threads and shown in the thread panel and by `seam threads`. Notifications say when an
agent answers or asks, when a PR's checks finish, when a review or a GitHub comment arrives,
when a PR is ready to merge (approved, checks passed, mergeable), and when it merges or closes; each kind can be turned off in Settings, and PRs keep being read
in the background, more slowly, only while a kind that needs them is on.
*Done when:* a conversation comment posted on GitHub shows in the panel after the next read, an
agent finds it with `seam threads`, each notification kind fires once per event from a session
test with fakes, and turning a kind off stops it.

**M10 — Pull request list (§7.2.2, §7.10).** A section of the worktree list after the
worktrees: other people's open pull requests, with the filters, the 100-most-recent limit, team review requests, the row and header
commands, Copy Worktree Command, and the notifications for a review requested and a new pull
request.
*Done when:* on a repo with 100 open PRs the list reads within the §8.7 budget at the existing
polling rate (the added fields measured for GitHub's points before they're committed to), each
filter hides what it says and survives a relaunch, a PR checked out in a worktree leaves the
list, and every notification kind fires once per event from a session test with fakes.
*Status:* built.

**M11 — Reviewing pull requests (§6.4, §8.3.1, ADR 0008).** The pull request store and its
fetch; reviews split into shared state and a source, a pull request a source beside a worktree;
the PR's review with its commits, GitHub's threads and conversation, viewed marks per PR, and
"new commits", with its notification and that of a comment on a PR opened in Seam; `+/−` on
the rows; Show Only Changes Since Viewed for the whole review (§7.4).
*Done when:* selecting a listed PR shows GitHub's files for it with full context expansion and
highlighting, a force-push on GitHub marks the files it changed as changed since viewed after the
next read, the repo's refs, objects and `FETCH_HEAD` are unchanged by any of it (a test checks),
and a store emptied behind Seam's back is rebuilt on the next read.
*Status:* built.

**M12 — Reading by definitions (§7.4, §7.4.1).** Back and Forward, where you are in the sticky
header, whole-definition gaps, the change ruler and outlines.
*Done when:* each works on a worktree and on a pull request review, Back returns from every kind
of jump, and the §8.7 budgets hold on the 20k-line diff.
*Status:* built.

**M13 — Reading less (§7.4, §7.7).** Trivial-change labels, moved code, repeated edits and Copy
Prompt for Reviewer Agent.
*Done when:* a fixture of moved methods, a fixture of a rename across files and one of
comment-only changes are each labelled as such and nothing else is; the budgets hold on the
20k-line diff.
*Not built yet:* any of it.

**M14 — Notification bell (§7.10).** First the clearing up: a notification leaves Notification
Center when what it's about is opened in Seam, and the Dock icon counts what awaits the reader.
Then the bell: the app-wide log in `events.json`, the toolbar button and its popover, read
state, Show Notifications, Next Unread Notification and Mark All Notifications as Read, and the
Dock badge counting unread entries instead, with its switch.
*Done when:* an event while Seam is in front is logged without a banner, opening its thread
marks it read and removes its notification, the badge follows the unread count, the log holds
at 200 entries and survives a relaunch, each from a session test with fakes.
*Status:* built. The Dock icon no longer counts what awaits the reader. The bell's menu
commands are off in the welcome window, as every command is there; its button works.

## 15. Risks

| Risk | Mitigation |
|---|---|
| Custom text rendering (selection, copy, find; no editing, so no IME) takes longer than planned | Start M2 with the custom view right away. It's the one part that's expensive to replace later. Selection and copy are in M2 scope, not deferred. |
| Detection chooses the wrong parent in cases not covered by fixtures | The header always shows the parent, override takes one click, and every misdetection becomes a new fixture. |
| tree-sitter grammar or query packaging friction in SwiftPM | Vendor grammars as C targets. Highlighting comes in M3, so the MVP doesn't depend on it. |
| FSEvents load from `node_modules`/`bin`/`obj` churn during builds in many worktrees | Drop ignored paths before debouncing. Refresh hidden worktrees' counts at most every 5 s. |

## 16. Open questions

- Writing on a pull request review: Seam threads there need somewhere for an answer to go, and
  posting to GitHub would end §3's read-only rule. Wanted later; not designed.
- Definitions for Swift, Python and Go: no grammar is vendored for them, so their files have no
  highlighting, hunk names, outlines or whole-definition gaps. Not planned now.
- Clearing a notification in Notification Center doesn't mark its bell entry read (§7.10):
  whether macOS reports dismissals to an app without a notification category asking for them
  is unverified. If it does, a dismissed notification could count as read.

Decided (2026-11-12): Seam stays a reviewer, not an editor: Go to Symbol and Find Definition
and Uses were dropped from M12, as features that navigate the code base rather than the
change. Whether a language server could add review facts (diagnostics a change introduces,
callers of a changed signature) is being looked into separately.

Decided (2026-11-11): other people's open pull requests are listed under the worktrees and
reviewed from a store Seam fetches into (ADR 0008), measured against `gh pr diff`, which gives
no full files or commits and refuses diffs over 20,000 lines. GitHub's threads only on them for
now. Navigation by definitions (M12) and reading aids (M13) follow; a "worth a look" list of
suspicious changes (deleted tests, suppressions) was considered and dropped, as was a per-file
risk score.

Decided (2026-10-23): the next layout work is worktree rows that say what needs the reader
(replies, failed checks), grouped by attention, and an Inbox navigator listing what awaits the
reader across worktrees. Turning the sidebar into one branch's review waits. Both come after the
current bug fixes and design-debt work.

Decided (2026-10-23): GitHub is read-only, on by default when `gh` is found, and suggests bases
rather than switching them; PR data persists across launches (M6).

Decided (2026-10-21): a local parent's unpushed commits count as the base (§5.1); one window per
repo (§7.1); the name is Seam; viewed marks survive a rebase for files whose content is unchanged (§11).

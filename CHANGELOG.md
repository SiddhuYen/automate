# Changelog

## Unreleased

- **A folder per goal**: every top-level goal of a track ("subtrack") works in its own subfolder of the track's
  project folder (`<project>/<goal id>`, or `<project>/<folder>` when the goal sets `"folder"`, a relative path such
  as `"checker"`). Its chat runs there and is the main thread for that folder; task threads and threads a chat
  hands work to run in the folder of the goal they're under (the folder is made when needed). Chats made earlier
  move to their goal's folder and project the next time you open them, conversation included. The chat's prompt
  names its folder and every goal's subfolder. Lint rejects a `folder` that is absolute or climbs out with `..`.

- **Email page** (sidebar, next to Tracks; badge = threads that need you): the email board in `mail/mail.json`,
  where each email thread is filed under a track node (or a custom `x/…` thread, or Untagged) with a state (Reply,
  To do, In Drafts, Waiting, FYI, Done) and a one-line next step. "Needs you" lists what you owe, what isn't filed
  yet and what you're waiting on; "By thread" groups everything under its track and goal in tree order.
  Right-click a thread to change its state, file it under any node or custom thread, or Show in Tracks;
  double-click opens it in Outlook or Gmail. Sort new mail runs the "Email board sorter" loop. The file is
  re-read when it changes, and edits go to a fresh read that keeps every other key. Threads learn where the
  board is, so "tag m36 to …" works from any chat. `automate://open/email` opens the page.

- **Tree view for tracks** (Cards | Tree | Timeline on every track and goal): the level you're on sits at the left
  and each deeper level is the next column out, siblings top to bottom by date (a goal by its earliest open part,
  undated last), so the dates move forward as you read down and out. A step with an `after` in view forks out of
  that prerequisite on a dashed orange line (the latest-dated one if it has several; the rest read "also waits on
  …"), with "in: <its goal>" underneath; `after`s in other tracks show as "waits on <track>: <title>". Cards show
  owner color, due, done / dropped / waiting, a goal's %, and fold with a chevron; Show done is off by default.
  Click a goal to open it there, a task to select it; right-click for its thread and Show in Cards.

- **Connections** (Settings → Connections): add MCP servers, claude.ai connectors and web APIs from inside Automate.
  The list shows every server and connector Claude Code sees, with its health (`claude mcp list`). Add MCP Server…
  takes a command (stdio) or a URL (HTTP/SSE) with env vars or headers, or a pasted JSON config (Claude Desktop,
  README, VS Code); it goes into Claude Code's user config, so Terminal `claude` gets it too. Sign In runs
  `claude mcp login` for OAuth servers and connectors that need authentication; Remove takes your own servers out;
  "Ask first" off lets threads use a server's tools without a permission check. Add claude.ai Connector… opens
  claude.ai's connector settings. APIs: name, base URL, key (kept in the owner-only secrets file) and how the key
  is sent (Bearer, header, query); switched-on APIs reach every thread and loop as `AUTOMATE_API_<NAME>_URL` /
  `_KEY` environment variables with a note telling Claude how to curl them and never to print the key. Test checks
  the URL and key. The Access tab lists both.

- **Local models**: a model running on your Mac in Ollama is a choice in every model picker, next to Opus, Sonnet,
  Haiku and Fable (first: Local · Qwen3.5 9B (abliterated)), and `model: local:<ollama model>` works in loop
  files. Claude Code runs as usual but talks to Ollama for that run only; other models are unchanged. Local runs
  keep Chrome, claude.ai connectors (Gmail, Calendar…), MCP servers and APIs (Canvas): a small local router keeps
  Claude Code on your login, sends the model's requests to Ollama without your token, and sends Auto mode's safety
  check and web searches to Sonnet. If Ollama isn't open, the thread says "Open the Ollama app" right away. Setup
  is in README → Local models.

- **Tracks, one level at a time**: the Tracks page is just your tracks as cards (name, % ring, goal date, and the
  one next task; the standing shows on hover). Click a track and its parts show the same way: goal cards with
  their own ring, rule and next task, and tasks as a clean list (checkbox, title, due, thread button; estimate and
  planned block on hover). Click a card to go down a level; the breadcrumb, Esc or ⌘[ go back up. Every level
  starts with **Next steps**: the next 3 open tasks under it, soonest first, each labelled with the part it's in.
  Met and not-needed branches sit dimmed at the end. Cards | Timeline is a small switch on every level. Notes,
  loops, threads, lint and Re-plan / Work on This Goal / Make Recurring are folded into Details (or the ⋯ menu).
  The Today strip, Looks done, Proposed tracks and the capture box moved off Tracks: they're on Today, and
  Proposed tracks are in Inbox too (and count in its badge). `automate://track/<track>/<goal>/…` opens that level.

- **Cross things off Today's schedule**: every block on Today has a checkbox. A block for a task checks the task
  off in your tracks; a class, gym, meal or meeting is just crossed off for today (right-click for Done or Skipped;
  uncheck to undo). The list re-flows as you go, in any order: what's left stays in time order, finished blocks fold
  into "Done today", and a passed work block you didn't check is marked missed (Reschedule / Skip). Finish a later
  block early and its slot shows as "freed 7:00–8:00 PM" with a task to pull in; finish the current one early and
  Now says "Free until …" with the best open task (overdue first, then due soonest, that fits) and Do This Now (marks
  it in progress, no calendar change). The due list, morning-text numbers and evening check-in follow the same
  state. For blocks Automate's scheduler made, a freed slot offers "Free This Slot on My Calendar" (one click deletes
  or shortens only that block; Settings → General → Tracks to hide it). Your own events are never changed. ↑/↓ and
  space work in the list.

- **Timeline view** on a track (Tree | Timeline at the top right): every task in calendar order under Overdue, Today,
  Tomorrow, each day for two weeks, then by week, then No date. Each row carries a small sub-goal label (click it to
  jump to that spot in the tree), its owner, estimate, status, evidence and thread button. A task with a calendar
  block before its due sorts on the block and shows both ("planned Thu 7:15 PM · due Fri"); moments show their time
  with a clock. Show done and Include not-needed paths are off by default. The Tracks page has the same toggle for
  one timeline across all your tracks.

- **Today** (⌘1, where Automate opens): one page for "what do I do now". The capture box, Now/Next (the block
  you're in and the next one, with its task and thread button), today's blocks, what's due and overdue (with the
  numbers from this morning's text), Looks done? / Did it happen? / Did you do it?, who you're waiting on, capacity
  warnings, idle threads, what Claude can start, and this week's plan to approve. Everything links into its track.
- **Sidebar**: Today · Tracks · Threads · Inbox, then Unread, Activity, loops and projects. Threads are grouped by
  track (or by project, with the toggle). Inbox also lists emails to file, new Canvas assignments and this week's
  threads that aren't filed yet. Shortcuts: ⌘1 Today, ⌘2 Tracks, ⌘3 Threads, ⌘4 Inbox, ⌘5 Unread, ⌘6 Activity.
- **The tree shows what's attached**: a count of threads and loops filed at each goal and task (click for the list).
- **Weekly review** (Sundays 21:30): what moved, what stalled 7+ days, what's at risk, "any" goals whose every path
  stalled, parked tracks due a look (`revisit`). On Today and by text.
- **Weekend planning window**: Friday and Saturday plan from 11:00 to 01:30 (Settings → General → Tracks).

- **Moments**: tasks that happen at a set time (ask in person, in-class quiz, a call, an exam, a meeting) are never
  planned or moved. When their time passes and they're still open, Automate asks "Did it happen?" (Done / Missed →
  pick a new time). A moment that isn't on your calendar yet is suggested as that event. Admin slots never go past
  midnight.
- **Email router**: the Morning inbox loop now also matches each meaningful email to your tracks (same read-only rules,
  same texted report). A rejection drops that path of an "any" goal; an invite, OA or next step becomes a task (an
  interview at a set time becomes a moment); a reply from someone you're waiting on ends the wait and adds the next
  step; a confirmation checks the task off. Important email that fits nowhere waits under Captured to be filed.
- **Gmail drafts and follow-ups**: right-click a draft task → Create Gmail Draft (Claude writes it in your Gmail;
  you send it). Once it's in Sent the task checks off and a 7-day reply clock starts; no reply → a follow-up draft
  task appears (one follow-up, adding something new).
- **Text replies**: the morning text numbers what's actionable; reply `done 2`, `y 4` / `n 4` (Looks done?),
  `snooze 3 thu`, `add career: …`, `plan` (add this week's suggested blocks), or `?`. Anything else goes to the
  Automate Inbox.
- **Evening check-in** (22:30, Sunday–Thursday, Settings → General → Tracks): "What did you finish today?" with
  today's open blocks. Your reply is processed by the Automate Inbox: things get checked off, notes written, and what
  slipped is planned again. Skipped when nothing was planned.
- **`remind: true`** on a task: an URGENT text at its due time, like a reminder.

- **Tracks plan your calendar** (Settings → General → Tracks): every 3 hours one quick read-only run reads the
  next 14 days of your Google Calendar. Automate then plans your open tasks into free time: after 10:00 and before
  00:30 (adjustable), not over meals, 15 minutes from other events, deep work in 60–180 min afternoon/evening blocks,
  admin in 15–45 min slots, a day before the due date when there's room, overdue work first, nothing blocked or
  waiting. The "Planned this week" panel shows the suggestions: Add, Skip, or Approve All; approved blocks are
  created in one batch with no notifications or guests, titled after the task and linked back to it. Your own
  #lifeplan blocks that name a task are linked to it instead of duplicated. Moved or deleted blocks update the task;
  a block that ended with the task still open asks "Did you do it?" (Done / Reschedule). Set it to add blocks on its
  own if you prefer. Events Automate didn't create are never changed.
- **Capacity warnings**: when a goal's remaining work doesn't fit in the free time before its due date (after
  other work due first), its card, the Today strip and the morning text say so, with what to trim or park.
- **Estimates**: your tasks show how long they should take (guessed from the title until you set it: right-click
  → Estimate…). New tracks get estimates from the start.
- **Work on This Goal** (right-click a goal): a coordinator thread hands out the goal's open Claude tasks, each to
  a thread filed under its task, and reports back at the goal level.

- **Tracks check themselves** (evidence): a task (or goal) can say how Automate can tell it's done: a Canvas
  submission, a confirmation email or a sent email, a git tag / merged branch / merged PR, a file count, or a number
  on a public page (with a target: 37/100 shows as partial progress). Automate checks these on its own, read-only:
  Canvas, git, files and web numbers every 10–45 minutes without Claude; email and calendar together in one quick
  read-only run every 4 hours. Clear evidence checks the task off as verified (a seal, with the proof) and writes it
  in the node's notes; calendar events and anything you've undone once ask first in a new "Looks done?" list (also
  in the morning text). New Canvas assignments with due dates show under "New on Canvas" to add as tasks.
  Settings → General → Tracks: verify on its own, or always ask.
- **Statuses and order**: mark any goal or task in progress, waiting on someone until a date, blocked by another
  node, or dropped (right-click → Status); `after` makes a task wait for another node. Only unblocked tasks count as
  next, today, or startable; blocked ones show greyed with what they wait on; dropped parts leave the progress math.
- **Loops follow their node**: a loop with `track:` pauses itself when its node is done, dropped, no longer needed
  or its track is parked, and starts again if the node reopens (both noted in the loop's history and the node's
  notes). Loop pages show their node; a node shows its loops. Right-click a node → Make This Recurring for a new,
  switched-off loop already attached and briefed. A loop run that did something for its node leaves a note there.
- Threads can make one-field edits safely with `Automate --track-set <address> <key> '<json>'`.

- **Message Automate** (the Automate Inbox): text Automate anything that isn't a reply to one of its texts, or type
  it in the box on the Inbox and Tracks pages, the command palette ("Send to Automate Inbox: …") or Quick Ask
  (⇧⌘↩). One persistent coordinator thread works out what it is and does it: calendar events (blocks it invents are
  only suggested unless you switch that on), tasks in your tracks, reminders, facts in a node's notes, and prep or
  research handed to a thread filed under the right node. It drafts, never sends. It texts back what it did; the
  Inbox page lists each capture with its outcome ("→ calendar …", "→ thread …") and any failures.
- **Tracks are the spine** (phase 1): every goal and task has an address (`career/summer/apps`) and a notes log
  (tracks/notes/). Threads filed under a node (Start thread, File Under Track, or dispatched by a coordinator with
  "track") start with why it matters, how its siblings stand, its notes and earlier handoffs on that branch, and
  leave a handoff after each turn (Automate writes a short one if the thread didn't). Loops can serve a node
  (`track:` in the loop file). New "Threads by Track" page, a node chip on each thread, notes and threads on a
  focused node, and threads idle 3+ days on an open task are flagged (and listed in the morning text).

- **New Track / Re-plan**: the Tracks page's New Track button (and Re-plan on any track) starts a thread that
  builds the goal tree the way your approved tracks are built: pillars, any/all alternatives that end in the outcome,
  dated next steps in free slots, done work marked done, owners and prompts. It reads the project's memory, your
  other tracks and (if available) your calendar, writes the track to tracks/staging/, checks it with the track
  linter, and lists the judgment calls for you to confirm. Proposed tracks show at the top of the page with a
  preview and lint result: Accept adds it (or replaces the track with the same id), Discard moves it to
  staging/discarded/. Accept is blocked while it has lint errors. Any thread asked to create or re-plan a track
  does the same instead of editing tracks.json.

- **Tracks as goal trees** (tracks.json version 2): each track is a big goal broken into smaller goals, down to
  tasks. A goal can need all its parts (weighted), any one of them, or at least N. Cards show the vision, overall
  progress, and each top-level part as a bar with its rule ("any 1 of 6", "all 4", "2 of 4"). Next tasks, the Today
  strip, the morning text and the sidebar badge only come from goals that still need them: once an "any" goal is
  met, its other branches are dimmed and drop out. The track page is a collapsible tree with progress bars; focus on
  any goal and use the breadcrumb to go back up. Version 1 files (milestones and tasks) still work as before.

- **Tracks keep themselves current**: threads, and loops that may act, now update tracks.json without being asked:
  they check off tasks they finish or you say you did, and add new due dates, next steps and standing. Only the
  changed fields are edited, and a reply mentions it in one last line ("Tracks: checked off 'Submit A6'"). A thread
  started with Start thread is told its task's ids, so it checks that task off when it's done. Switch it off in
  Settings → General → Tracks.
- **Morning tracks text** (9:45 by default, Settings → General → Tracks): what's overdue, what's due today, and
  which tasks Claude can start in one click, texted like reminders. Built from tracks.json, no Claude run. Skipped
  when there's nothing; if the Mac slept through the time, it goes out later that morning (not after 3 PM).

- **Tracks** (⌘4): every goal you're working toward, from `tracks/tracks.json` in Automate's data folder. A Today
  strip lists what's due today or overdue across all of them; each track gets a card with its goal date, days
  left, a progress ring (milestones weighted, partly-done ones counted by their tasks), its current standing, the
  next few tasks and a milestone timeline. Click a card for every milestone and task: check things off (written
  straight back to the file), and press **Start thread** on a task Claude can do to start a thread in the track's
  project with the task's prompt; after that the button opens that thread. The file is re-read whenever a thread or
  loop changes it, and every thread knows where it is, so "update tracks" works anywhere.

- **Reminders**: say "let's do this after break" or "remind me in three hours" in any thread and it sets a
  reminder (not a one-time loop). When it's due, Automate texts it to your phone as "URGENT: …" (even in quiet
  hours) and shows a Mac notification; replying to the text continues that thread. Missed ones (Mac asleep) go out
  on wake, saying when they were due. See and cancel them on the new Reminders page or above the thread's message
  box.

- **Signed out? Automate stops instead of retrying**: when a run fails because Claude Code's sign-in has expired,
  Automate no longer sends the thread's next queued message, passes the failure to its coordinator, or starts loops,
  all of which only failed the same way. The failed message waits first in line, a bar says to run `claude` and
  /login, and Try Again sends one waiting message: if it works, everything else follows. A message you type
  yourself is always tried. Sign-in failures no longer count toward switching a loop off after three failures.

- **Coordinator threads**: switch on Coordinator in a thread and it can start threads in your projects and give
  them more instructions. Each one's answer comes back to the coordinator, which decides what's next. Up to 25 tasks
  per message you send it. Listed in Settings → Access.
- **No starter loops**: new installs start empty (make loops with New Loop from Description, or the blank
  loop in the + menu), and the template gallery is gone. Loops you already have are untouched.
- **Project loops**: a loop can live in a project's `.automate/loops/` folder, with its notes in
  `.automate/loop-data/` (git-ignored), so it travels with the project. Shown under the project in the sidebar; runs
  in the project folder with its memory. Create from the project's menu or the wizard, or move an existing loop
  (⋯ → Move to Project; notes and run history come along). Loop files that arrive in a project from outside
  Automate (e.g. `git pull`) are switched off until you OK them. Threads in the project can edit its loops in place;
  an edit that changes what lets the loop act on its own (permission, write/shell tools, `cwd`) switches it off
  until you OK it, like `check:`, bypass and Chrome.

- **Swipe-reply on iMessage too**, and to any of Automate's texts: replying to a loop's text asks about that run
  (or answers its approval request with "yes"/"no"); replying to Claude's reply continues that thread. On iMessage a
  swipe-reply needs no keyword.
- **Photon** as a messaging channel: iMessage from Photon's line (live event stream, swipe-replies by message id),
  with no Messages.app, Full Disk Access or keyword. Settings → Messaging → Photon.
- **Run skills by text**: `skills` lists them (learned from Claude's session start), `skill morning [details]` runs
  one in a new thread. `run <name>` falls back to a skill with that name when no loop matches.

## 0.2.0 (2026-11-01)

### Messaging: text Automate, and it texts you
- **Telegram** bot (free, works anywhere): loop results and approval requests with ✅ Approve / ⏭ Skip buttons
  (also ▶️ run buttons on `loops` and per-run buttons on `status`), with formatting (bold, code, links), chat with
  Claude, send photos and files, swipe-reply to a loop's text to ask about that run. Pairing uses an 8-digit code
  that rotates, private chats only.
- **iMessage** through Messages.app; replies are read from the Messages database (needs Full Disk Access). Only
  messages starting with a keyword (`automate status`) count, so texting yourself stays safe.
- **Webhooks** (send only): Discord, Slack, or ntfy for free phone push without an account.
- Text commands: `status`, `approve 12 [1,3] [note]`, `skip 12`, `loops`, `run <loop>`, `result <loop>`, `threads`,
  `use 3`, `/new`, `stop`, `pause 2h`, `resume`. Anything else is a message to Claude. Casual "yes"/"no" only
  count as approvals right after Automate asked.
- Quiet hours, a daily summary text, "text me thread replies when I'm away", a per-loop `message:` setting, and a
  **Messages** page with the full history each way.

### Threads
- Replies stream word by word; markdown renders properly (headings, lists, tables, code blocks with Copy).
- File edits show as colored diffs; a bar lists the files Claude changed; the header shows git branch and changes
  with one-click *Review Changes* / *Commit…*.
- Queue messages while Claude works; **Send Later**; drafts survive switching threads; Return-to-send option.
- Attach files and screenshots (📎 or drag and drop); ⚡ saved prompts.
- **Own branch**: a project thread can work in its own git worktree so parallel threads don't collide.
- **Continue in Terminal** (interactive `claude --resume`, for permission prompts) and **Open in your editor**.
- **Continue a Claude Code Session** from Terminal or your IDE (⇧⌘I).
- Duplicate (fork), export to Markdown, copy, archive and unarchive, Undo after delete (kept 30 days in `trash/`).
- Unread dots, sidebar search across all messages, collapsible sections; per-project defaults (Project Settings…);
  shorter thread titles ("can you please help me fix X" → "Fix X").
- Project memory now actually refreshes on every message (it used to stay as it was at a thread's first message).

### Loops
- **New Loop from Description** (Claude writes it), **Suggest from My Work** (from your recent sessions), and
  **Turn into Loop…** from any thread. Ask any thread for something recurring or a reminder and it sets one up.
- Quick-settings bar (schedule, triggers, autonomy, model, notify, texts) without editing YAML.
- Schedules: cron (`30 8 * * 1-5`), one-offs (`once 2026-11-02 17:00`); `timeout: 2h`; `after: [other-loop]` chains.
- `check: <command>`: a free pre-check, so polling loops only use Claude when something changed.
- Pick individual proposed actions to approve (checkboxes, or `approve 12 1,3` by text), or snooze an approval.
- **Dry Run** (propose only), **Run with Note…**, Run Again, the Notes tab (renders CSV/JSON/markdown, *Ask
  Claude…*), run-history dots, and each run shows what it changed in its notes folder.
- Loops learn: each run sees its recent results, and approvals and skips are recorded in `feedback.md`.
- Safety: pause loops (menu bar or `pause` by text), hold loops near your usage limit, `max_runs_per_day`,
  auto-pause after 3 failures, and settings that act beyond Claude's permission checks (`check:`, bypass, Chrome)
  need your OK in Automate: a loop file that appears or changes with ones you haven't OK'd is switched off.
- Four new templates (AI news digest, weekly git recap, page watcher, PR reviews waiting) and a template gallery.

### Everywhere
- ⌘K command palette, ⌃⌥Space **Quick Ask** (answers stream right in the floating box), Services → **Ask Automate**
  (text) and **Ask Automate about Files**.
- `automate://` links for Shortcuts, Raycast and scripts (they can't act unless you allow it).
- Usage meter (5-hour and 7-day limits) and a warning if Claude Code is ever signed in with a pay-per-use API key.
- Inbox home: Getting Started checklist, *Coming up* and *Today*; Activity filters and weekly summary; a Running page.
- Continue on Phone: hand a thread to your phone when you leave the Mac.
- The menu bar shows how many runs are waiting for you; drag a folder onto the sidebar to add a project.
- Notification actions: Approve with Note, and Reply (to a thread or about a loop result).
- Run transcripts older than 90 days are now cleaned up at launch (runs still waiting for you are kept).
- Standing instructions for every thread and loop; back up your data to a zip; an app icon; Help (⌘?);
  notification status and test in Settings; a Retry bar when a reply fails.

### Under the hood
- 69 unit tests (was 16). Debug builds add three end-to-end modes:
  - `--selftest`: 73 checks that drive the real app model against `claude` with Haiku (streaming, queueing, memory
    refresh, worktrees, text commands, approvals, chains, checks, reminders, follow-ups, safety rules).
  - `--telegramtest`: the whole Telegram flow against a local fake Bot API server (`scripts/fake-telegram.py`).
  - `--snapshot <dir>`: renders the main screens to PNGs.

  `AUTOMATE_DATA_DIR` runs a copy against a scratch folder with its own preferences.

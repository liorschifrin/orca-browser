# Orca Browser

Instructions change on `main` while branches are in flight. Before following
this file or a skill, run `git fetch` and
`git diff HEAD...origin/main --name-only -- AGENTS.md .claude/skills`. For each
file it lists, `main` has changed it since your branch started: read it with
`git show origin/main:<path>` and follow that version, not your copy. Skip
files `main` deleted.

## Building and testing on this Mac

One build uses every core, and several threads share this Mac. Overlapping
builds make each other's tests time out, so:

- Run tests with `scripts/run-tests.sh SomeTests OtherTests`, naming the suites
  your change affects. It waits its turn, reuses this worktree's build and the
  one shared simulator, and turns the simulator off afterwards. Run it in the
  background or with a 10-minute timeout.
- Leave the full suite to CI, which runs it on every PR. Run `--all` here only
  for changes that reach across the app, and once, not after every edit.
- Any other `xcodebuild` goes through `scripts/one-build-at-a-time.sh`, with
  `-derivedDataPath build -xcconfig scripts/compile-cache.xcconfig`. The second
  reuses what other worktrees compiled; a new build folder without it compiles
  everything again.
- To see more output, read `build/tests.log`. Don't run the tests again for it.
- If a test fails that your change doesn't touch, run that one test again, not
  the whole suite.
- Screenshots and hands-on checks: use a simulator that already exists, and
  shut it down when you're done if you booted it.

## Testing a change on the phone

### Shared build queue

For work managed by the build queue, read `docs/build-queue.md`. Once committed,
checked, and ready for phone testing, register with
`python3 scripts/build-queue.py ready --label "two to four words" --changed "..." --thread <thread id>`.
Do not edit a queued/building worktree; defer first and re-register after changes.
The managing T3 thread builds ready items into available slots. Feedback stays in
the owning thread through the existing Open Thread button. A successful build is
not a successful user test. When the user is done testing and agrees the slot can
be freed, run `python3 scripts/build-queue.py release`; this does not close the
branch. After ready/release/defer/prioritize succeeds, send the command's printed
notification to the configured manager with `t3_thread_send` (`mode: "auto"`).
Saving queue state alone does not wake it. The manager advances on those messages;
there is no scheduled check or polling. See `docs/build-queue.md` for setup and
handling incoming notifications. A phone/build failure
pauses automatic attempts until the user says "build next". Never bypass that
pause, take over a slot, or overwrite the regular app through the queue.

### Direct builds

Each branch tests in its own app, so agents don't overwrite each other:

- **Orca Browser** is the regular app, built from `main` by `--main`. Only `--main` and `--as-main` install it.
- **Orca 1** and **Orca 2** are test slots. A branch claims one on its first build and keeps it.

To try a change, run from the worktree:
`scripts/ship-to-phone.sh --label "two to four words" --changed "..." --thread <thread id>`

- `--label` is remembered. `--thread` is your T3 thread id (`currentThreadId` from
  `t3_thread_list`); it adds a link back to you in the panel. Leave it off if you can't find it.
- `--changed` and `--test` (repeatable, one short line each) fill the what's-new
  panel and aren't remembered, so pass them every build. `--changed` covers only
  what's new since this branch's last build. Use `--test` only when what to try
  isn't obvious (a specific action to reproduce, an unusual situation).
- Rebuild only for changes a user would notice, not for code that doesn't change behavior.
- Before rebuilding, check `--status` that you still hold your slot or the regular app.

Rules:

- Both slots held by other branches: the script exits 3 and builds nothing.
  Report each holder, its label and age, and let the user decide. Never take a
  slot unasked; if told to, use `--takeover N`.
- Phone locked or unplugged: say so and stop.
- Builds go to the iPhone. Add `--ipad` only when the thread is about the iPad or the user asks.
- `--status` shows who holds each slot and the regular app.
- `--as-main` installs your branch over the regular app, only when the user asks.
  It holds the app until the PR is merged or closed or you run `--main`; another
  branch's `--as-main` or `--main` then exits 4. Report the holder and let the user decide.
- PRs: `merge-pr` merges; `watch-pr` asks the user to confirm first. After a
  merge, `--release` then `--main`. Its panel lists the latest 5 PR titles
  (squash subjects), so write titles for the user to read on the phone. For an
  abandoned branch, just `--release`.

Slot names, bundle IDs and the stamp are build settings; nothing for them is
committed. Don't hard-code any of it.

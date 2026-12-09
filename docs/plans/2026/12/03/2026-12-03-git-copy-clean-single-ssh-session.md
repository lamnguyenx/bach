# Work log: git_copy_clean single-SSH-session remote copy

Date: 2026-12-03
Status: implemented, tested on Linux, and installed into the existing local
prefix; source changes remain uncommitted.

## Scope and symptoms

A live `git_copy_clean` run to an SSH alias (`wske:/home/lamnt45/git/...`)
exposed four problems in sequence. This session rewrote the remote path of
`git_copy_clean` in `lib/bach/git.sh`, extended `test/test_git_copy_clean.sh`,
and updated `README.md`. All changes are in this repository; no Git submodules
exist here, so nothing was cross-linked into other checkouts.

The symptoms, in the order the user hit them:

1. `git_copy_clean $PWD/ wske:/home/...` failed with
   `Destination is inside the source: <src>/wske:/home/...` — the scp-style
   destination was concatenated onto the source path. The running shell still
   had the pre-remote-support helper loaded, which treated `host:path` as a
   local directory.
2. After reloading, the copy worked but opened **one SSH connection per
   repository and per initialized submodule** (an `ssh mkdir -p` plus an rsync
   session each). Every connection re-read the `wske` alias and replayed its
   `LocalForward`/`RemoteForward` lines, producing endless
   `bind ...: Address already in use` and `remote port forwarding failed`
   warnings until the user hit Ctrl-C. The target checkout has nested
   submodules (`__submodules__/hanoi_utils/__submodules__/mini_bash`, ...),
   so the connection count matched the repo count, not the file count —
   but it looked like one connection per file.
3. A retry was refused with `Destination is not empty: ... (use --force)`.
   This was Bach's own guard, not rsync's; the user expected plain-rsync
   merge-into-existing-directory behavior.
4. No transfer progress was shown, and there was no way to pass rsync options
   such as `--partial`, `--bwlimit`, or `--stats`.

## Trials and observed failures

1. **Minimal fix first**: added `-o ClearAllForwardings=yes` to the SSH
   commands and `-e "ssh -o ClearAllForwardings=yes ..."` to rsync so the
   alias's forwards stop replaying. Also fixed the `ssh://host:port/path`
   target construction: the old base was `${dst%/}` (e.g.
   `testhost:2222/path`), and rsync splits its target at the *first* colon,
   which would send files to path `2222/path` on `testhost`. The base is now
   rebuilt as `authority:path` with the port carried only by `-e "ssh -p"`.
2. **Per-repo sessions were still O(N) SSH handshakes.** The user judged this
   highly inefficient and offered Python as an alternative. Bash turned out to
   be sufficient: rsync's `--rsync-path` runs a command on the remote side
   before the receiver starts, so one SSH session can create the destination
   (`mkdir -p` + `cd`) and then `exec rsync` — destination setup and transfer
   share a single connection.
3. **Submodule enumeration was not NUL-safe.** It parsed
   `git ls-files --stage` through awk. New fixtures — a nested submodule at
   `vendor/sub/deps/nested module` containing a file named
   `tracked\nfile.txt` — justify the replacement with
   `git ls-files -z --stage` read via `read -r -d ''`, including a final
   empty record to detect a failed `git` invocation instead of silently
   treating it as "no submodules".
4. **The remote `du -sh` summary would have needed a second SSH session**, so
   it was dropped; the size summary now appears for local copies only.
5. **Progress assertion was too strict**: the first test grepped for a literal
   `100%`, which did not match rsync's captured output on the stubbed
   transport. Relaxed to a `[0-9]+%` regex.
6. **Trailing `--exclude 'nested module/'` filtered nothing.** With
   `--files-from` and `--no-recursive`, every file is an independent list
   entry, so a directory-only pattern never matches any entry. The working
   pattern is `path/***` (the directory and everything under it). Documented
   in the README and covered by a test.

## Resulting design

- Collect the superproject and initialized submodules once
  (`_git_copy_clean_collect`, NUL-safe, recursion propagates failures).
- Build **one** NUL-delimited file list in a `mktemp` file: each repo's
  `git ls-files -z --cached --others --exclude-standard`, prefixed with the
  repo's path relative to the copy root. With `-g`, `find .git -print0`
  appends the Git metadata explicitly, which is what lets rsync run with
  recursion disabled and still receive every needed entry.
- Run **one** rsync:
  `rsync -a $progress "$@" --from0 --no-recursive [--ignore-missing-args]
  --files-from=$list -- "$src/" "$target"`.
- Progress defaults to `--info=progress2` when the installed rsync advertises
  `--info=FLAGS` (3.1+), falling back to `--progress` on 3.0. Options after
  `<dst>` are appended to the rsync command, so `--info=progress0` can silence
  progress and `--partial`/`--bwlimit`/`--stats` behave as usual. Bach options
  (`-g`, `--force`, `--help`) must come before `<src>`.
- Remote destinations become target `host:./` with
  `--rsync-path='dest=<quoted path>; mkdir -p "$dest" && CDPATH= cd "$dest" &&
  exec rsync'` and transport
  `-e "ssh -o ClearAllForwardings=yes[ -p port]"`: destination creation and
  the entire transfer share **one SSH session with forwards disabled**.
- Destination merging is the default, matching plain rsync: matching paths are
  updated, destination-only files are kept. The non-empty guard was removed
  (local and remote); `--force` is still accepted as a no-op for
  compatibility. The local-only "destination inside source" guard remains.
- `git_copy_clean` now runs in a subshell so its `trap` and `set -o pipefail`
  do not leak into the caller's shell. Helpers `_git_copy_clean_ssh`,
  `_git_copy_clean_remote_join`, and `GCC_REMOTE_BASE` were removed;
  `_git_copy_clean_list_files` and `_git_copy_clean_prefix_paths` were added.

## Regression checks and installation

`test/test_git_copy_clean.sh` additions:

- Nested submodule with spaces and a newline in filenames; ignored content in
  the nested submodule stays behind locally and remotely.
- The stubbed `ssh` logs every invocation to `$SSH_CALL_LOG` and exits 255
  unless `ClearAllForwardings=yes` (and the expected port/host) are present.
  Three remote scenarios — plain copy, `-g`, and merge into an existing
  destination — each assert **exactly one** SSH invocation.
- Merge semantics: a destination-only `keep.txt` survives and a differing
  `README.md` is updated, both locally and remotely.
- Trailing rsync options: `--exclude 'path/***' --stats` is honored
  (subdirectory excluded, unrelated file copied, statistics printed).
- Progress: a percentage appears in captured output by default.
- Legacy `--force`, `ssh://host/path`, `ssh://host:2222/path`
  (`EXPECTED_SSH_PORT=2222` enforced by the stub), remote paths with spaces,
  and rejection of `testhost:` all remain covered.

`make test` passed on Linux; the packaging suite's expected
`BACH_RELEASE_REPOSITORY must be owner/repository` error is part of its own
negative test. ShellCheck (`--severity=error`) and `git diff --check` are
clean; shfmt (4-space indent, case indent) was checked on the changed regions —
the older parts of `lib/bach/git.sh` are not shfmt-clean, so a whole-file
format check is not meaningful yet.

`make install` updated `~/.local`; the installed help was verified through
`eval "$("$HOME/.local/bin/bach" reload)"`. The live `wske` transfer and
macOS behavior remain unverified.

## Lessons learned and limits

1. **A running shell keeps old function bodies.** Two of the four reported
   problems (symptoms 1 and 3) were stale-shell artifacts, not checkout bugs.
   Installing files changes nothing in an interactive session until
   `eval "$(bach reload)"` runs there. When a reported error message matches
   an old code path, verify the loaded function (`declare -f`) before
   debugging the source.
2. **Count expensive resources in tests.** The stubbed `ssh` logs invocations,
   making "one SSH session per copy" a regression-tested property rather than
   an intention. Without that counter, per-repo sessions could silently return.
3. **Fold remote setup into the transfer session.** `--rsync-path` runs before
   the remote receiver starts, so `mkdir -p` + `cd` + `exec rsync` needs no
   extra connection. This is the Bash-native answer to "one connection for
   everything"; Python was unnecessary.
4. **Disable forwarding for utility SSH.** `-o ClearAllForwardings=yes` keeps
   aliases that define forwards usable for automated copies. Forward failures
   are only warnings to ssh, but per-connection they flood the log and hide
   real errors.
5. **Keep plumbing NUL-safe end to end.** `git ls-files -z` with
   `read -r -d ''` (and `find -print0`) handles spaces and newlines; an
   awk/text parse does not. Write the fixture with the weird filename first,
   then the fix.
6. **Match the wrapped tool's semantics unless there is a safety reason not
   to.** The non-empty-destination guard diverged from rsync's familiar merge
   behavior and surprised the user; deleting the guard was the fix, and
   `--force` stayed as a compatibility no-op.
7. **`--files-from` + `--no-recursive` changes filter semantics**: each list
   entry is matched individually, so excluding a subtree requires `dir/***`,
   not `dir/`.
8. **Version-gate rsync features from `--help`**: `--from0` (3.0) is the hard
   minimum; `--info=progress2` is used only when `--info=FLAGS` is advertised.
9. **Costs accepted**: the remote size summary is gone (it would cost a second
   SSH session), and empty directories are still not created because the file
   list is built from `git ls-files`.

See [the operational index](../../../../important/README.md) and the
[reload guide](../../../../important/how-installation-packaging-and-reload-work.md)
for the stale-shell mechanics behind lesson 1.

# browser-testing — safe-browser-run

`safe-browser-run.sh` is the ONLY sanctioned way to run a browser on the
fleet. It exists because of Will's rule (2026-12-02):

> Screenshot tests are permitted ONLY under guaranteed termination and
> cleanup. All other browser automation is stopped.

The failure it defeats: capture drivers (`phext-walkthrough-capture`, the
Jenkins `nova-fox-e2e` capture leg) left headless Chromium processes behind —
orphaned, reparented to init, accumulating hundreds of CPU-hours on ranch
nodes. A process-group kill alone **misses** reparented orphans. The reliable
tag is the browser's unique per-run `--user-data-dir`: it appears in the args
of the browser and all its children, wherever they reparent to.

## Usage

```
safe-browser-run.sh [--timeout SECONDS] [--log FILE] -- <command...>
```

* `--timeout SECONDS` — hard wall-clock limit (default 600). At the limit the
  run is terminated by the clock (SIGTERM, SIGKILL 10 s later), never by
  trusting the command to finish.
* `--log FILE` — run-record log (default `~/safe-browser-run.log`). Each run
  appends one line: run id, duration, exit code, survivor count, command.

## The contract

The command's browser **must** be pointed at the wrapper's profile dir:

* The wrapper creates a unique run dir `/tmp/sbr-<runid>` and exports
  `SAFE_BROWSER_PROFILE=/tmp/sbr-<runid>/profile` (also
  `SAFE_BROWSER_RUN_DIR`, `SAFE_BROWSER_RUN_ID`).
* Callers pass `--user-data-dir=$SAFE_BROWSER_PROFILE`. Two forms work:
  1. **argv form** — pass the literal token (single-quoted so your shell
     does not expand it first); the wrapper substitutes the real path:
     ```
     safe-browser-run.sh -- chrome --headless=new \
       --user-data-dir='$SAFE_BROWSER_PROFILE' --screenshot=out.png file:///path/page.html
     ```
  2. **shell form** — let an inner shell expand the exported variable:
     ```
     safe-browser-run.sh -- bash -c 'chrome --headless=new --user-data-dir=$SAFE_BROWSER_PROFILE ...'
     ```
* If any argument specifies a `--user-data-dir` outside the run dir, the
  wrapper **refuses to run** (exit 2) before anything starts.
* The wrapper also exports `TMPDIR=<run dir>`: tools that mint their own
  temp profile (e.g. a Node harness calling `mkdtemp(os.tmpdir(), …)`)
  create it inside the run dir, so the browser they launch still carries
  the run-dir tag in its `--user-data-dir` and the sweep can find it. This
  is how the Jenkins `nova-fox-e2e` harness is routed through the wrapper
  without editing the harness itself.

## How the guarantee works

1. The command runs under `setsid` in its own session/process group.
2. The wrapper watches the clock. Timeout → SIGTERM to the group, 10 s
   grace, SIGKILL.
3. On **any** exit — normal, error, timeout, or a signal to the wrapper —
   cleanup runs:
   * SIGTERM/SIGKILL to the process group;
   * the **orphan sweep**: every process on this host whose args contain the
     run dir path (the tag that survives double-forks and reparenting), plus
     the descendants of those processes and of the original command tree
     (catches tagless children such as crashpad handlers);
   * re-sweeps three times, verifies, then removes the run dir.

## Exit codes

| code | meaning |
|------|---------|
| command's own | command finished; cleanup verified clean |
| 124 | timeout — run was terminated by the clock; cleanup verified |
| 125 | **cleanup FAILED** — survivor PIDs are printed loudly on stderr and recorded in the log |
| 2 | usage error / refused `--user-data-dir` |

A run that ends 125 is a defect to report, not to ignore: something on the
host is still holding a browser open.

## Notes and limits

* The sweep is host-local: it guarantees this host. (The wrapper's runs are
  single-host by construction.)
* Nothing can trap SIGKILL of the wrapper itself; a wrapper killed with
  `kill -9` mid-run can still leak. Don't do that — SIGTERM/SIGINT are
  handled.
* Browsers that ignore the profile contract (a second browser launched with
  a different `--user-data-dir`) are refused up front when visible in argv;
  a command that deliberately hides one is out of contract, and the run
  record in the log is the audit trail.

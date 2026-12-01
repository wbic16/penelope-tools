# loadwatch — cluster + hatch CPU/RAM instrumentation

**Where the code lives:** `wbic16/penelope-tools`, directory
`loadwatch/` (branch `exo`). The running install on aletheia-core
(`~/loadwatch/` + its register) is a deployed copy, independent of
the repo.

**Relocation note (2026-11-30):** loadwatch was first committed to
`wbic16/bickford-llama-ranch` (`deploy/loadwatch/`) the night it was
built, and was moved here the same night under Will's standing rule:
"never mix exocortical tooling w/ the llama ranch" — exocortical ops
tooling lives in exocortical homes; the Llama Ranch repos are the
ranch's own surface.

Will's direction (2026-11-30): "we need better instrumentation for cpu
and ram load on the cluster, as well as on hatch." Born the night a
herd of 27 phext-walkthrough-capture Chromium processes crushed
aletheia-core (load 28 on 16 cores, individual processes holding
10h+ CPU time) and no instrumentation flagged it — Will found it in
htop himself.

## What existed (audit, 2026-11-30)

- Perpetual dashboard: re-checks SQ/scheduler/host state of THIS VM
  every 5 min; its "ranch utilization" is panel-level, with no
  per-node load history, no top processes, no hatch series.
- fleet-dashboard (desk-side Windows app): live loadavg + free RAM
  per node while it runs on Will's desk; no history, no register.
- awsbox-load-watch (2026-11-10): one-off JSONL watch, awsbox only.
- Hub ~/thermal/sample.sh: per-minute temp + load1, hub only.
- sysstat on the hub: hub-local sar history, nothing fleet-wide.

None of them records per-owner aggregation or cumulative CPU time —
the two numbers that make a browser herd visible as one line.

## What this is

- `probe.sh` — POSIX node probe (/proc + ps): loadavg, cores, RAM,
  swap, and every process's %CPU, cumulative CPU time, and owner
  family (first /home/<user>/<dir> in the command line, else the
  binary name — a Chromium herd under one capture dir is ONE family).
- `collect.py` — runs on aletheia-core from cron every 5 minutes.
  Samples the hub locally and every online Linux tailnet peer over
  SSH, appends SAMPLE / OWNER / DOWN lines to the register, and runs
  the haywire detector. Detection only — it never kills anything.
- `hatch-sample.sh` — hatch's leg. Hatch has no SSH server the hub
  can pull from, so hatch samples itself with the same probe and
  pushes its lines into the hub register in one SSH call (a local
  copy is kept under ~/loadwatch/ first). Hatch has no cron service,
  so the leg runs as a detached 5-minute loop
  (`hatch-loop.sh`: sample, sleep 300, repeat). A VM replacement
  kills the loop with everything else on the box — re-arm it at
  instance startup (the script is idempotent and safe to run any
  time). A platform-level 5-minute cron would survive replacement
  but spends an agent turn per cycle; that trade is Will's call,
  not made here.
- `status.sh` — the human read: latest sample per node + last-24h
  flags. Run on the hub: `bash ~/loadwatch/status.sh`.

## Register (on aletheia-core, ~/loadwatch/register/)

- `load-YYYY-MM-DD.log` — raw samples (kept 7 days)
- `flags.log` — haywire detections, append-only
- `rollups/load-YYYY-MM-DD.hourly.log` — hourly max-lpc1 / max-mem
  per node, generated for days older than yesterday, kept

Line formats are phext-friendly plain text, `key=value`, EE-stamped
(EE 1 = 2026-11-22 00:00 CST, 7-minute epochs).

## Haywire thresholds (named; detection only)

- `LOAD_SUSTAINED` — load5/cores > 1.5
- `OWNER_HERD` — one owner family > 300% aggregate CPU
- `BROWSER_ANCIENT` — a browser-class process with > 1h cumulative CPU
- `MEM_PRESSURE` — RAM used (total − available) > 90%

## Install (hub)

```
cp probe.sh collect.py status.sh ~/loadwatch/   # on aletheia-core
crontab: */5 * * * * /usr/bin/python3 /home/wbic16/loadwatch/collect.py >> /home/wbic16/loadwatch/collect.log 2>&1
```

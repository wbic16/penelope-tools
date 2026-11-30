# Load Balancing & CPU Scheduling — place work where the cores are

Will (Scroll Town chat, 2026-11-29 22:43 CST): *"how do you not have load balancing / cpu scheduling skills? fix that."* Born the same night as the distributed-dispatch ruling (Will, 2026-11-29 22:09 CST): *"we really need to stop dumping everything to the hub directly — dispatch needs to be distributed through the cluster."* This skill is the placement discipline those two rulings require. The spool mechanics it generalizes live in `~/workspace/cw-wishnode/DISTRIBUTED-DISPATCH.md` and `~/workspace/crazy-wisdom-doodle-practice/live/DISTRIBUTED-DISPATCH.md`; where they differ in detail, those records are the authority for the spool itself. Workload *evaluation* (what a job costs) is the nightly orchestrator's four-currency pass (disk, CPU, RAM, inference — `exo_nightly_orchestrator`); this skill is about *placement* (where a job runs, and what it may displace).

## The evidence this skill exists because of (EE 1635, 2026-11-29)

- aletheia-core at 22:42 CST: load average **150.88 / 152.70 / 148.16 on 16 cores ≈ 9.4× oversubscribed** — while 17 verified fleet nodes sat at 12.0–13.8× real-time whisper capacity, idle.
- The top consumers were not work anyone had placed: orphaned Playwright Chromium GPU processes software-rendering under SwiftShader — one at **615% CPU, running since Sat Nov 28 11:35** (profile `/tmp/k-GDHPbc`), another at 467%, two more at ~190% each (started Nov 29 20:28 / 20:32, profiles `/tmp/nf1616*`). Nobody owned them, nobody had bounded them, nobody was watching.
- Under that contention a product whisper job (an 18:46 file that transcribes in 155.7 s on a quiet hub) banked **55 minutes** of wall time; the live loop's 12 s windows took 142–159 s each against a 5 s stride and its lag compounded to 895 s typical. Same code, same box — the only variable was unplaced, unscheduled load.

## Rule 1 — Read before placing

No heavy dispatch lands on a node without a **current load reading of that node**: the reading's source and age are stated with the placement decision, and a reading older than **60 s** is stale and does not count. Sources, in order of preference:

- The spool heartbeats (`/mnt/mirrorborn/shared/whisper-spool/heartbeats/<node>.json`, refreshed every 15 s by each watcher) — they already carry `{load1, cores, active}`; reuse them, never invent a parallel probe.
- A direct read at dispatch time (`/proc/loadavg` + `nproc` over the fleet-ssh route) when no heartbeat covers the node.

Placement is **least-loaded capable node**: among nodes that carry the tool the job needs and meet its RAM estimate (every dispatch carries a RAM estimate — AGENTS.md standing rule), the one with the lowest load-per-core takes the job. **aletheia-core is coordinator and last resort, never the default**: the hub joins work pools only through a claim delay (30 s for batch tickets, 3 s for live tickets, per the dispatch design), so a live fleet always wins and a dark fleet degrades honestly at hub speed — recorded per job in provenance, never silent. There is no code path that falls back to running heavy work on the producing machine because placement was inconvenient; fleet-dark means the job queues visibly and waits (the dispatch design's §6 contract).

## Rule 2 — Per-class concurrency caps

Global shape first (AGENTS.md): the heavy-job queue is **N=4, FIFO, no preemption**. Inside that shape, each node enforces per-class caps derived from its core count — a node is never asked to run more concurrent heavy work than its cores can serve:

| Class | Cap per node | Basis |
|---|---|---|
| whisper / transcription | 1 | whisper-cli already threads internally (the spool watcher's `CW_SPOOL_MAXJOBS` default); a second instance only contends |
| browser (headless) | 1, and only under Rule 3 | a software-rendering browser can eat multiple cores by itself |
| render | 1 | render fleets parallelize across nodes, not within one |
| transcode (ffmpeg) | 1 | threads internally, like whisper |
| build (cargo / compile) | 1 heavy build | builds are bursty all-core; a second build halves both |

Caps are enforced by the claiming side, not by hope: a watcher or dispatcher claims new work only while its class count is under cap **and** `load1 < 0.8 × cores` (the spool watcher's self-throttle, generalized to every class). Work that cannot be placed under the caps waits in its queue — visibly, with its position known — rather than landing anyway.

## Rule 3 — Browser discipline: a scheduled class, never background litter

A headless browser is one of the heaviest things that can run on a ranch node, and the most likely to be forgotten. Every headless browser instance (Playwright, Puppeteer, raw Chromium) is launched as a member of the browser class, which means:

- **Software rendering is flagged at launch.** A Chromium running with `--use-gl=swiftshader` / `--use-angle=swiftshader` is rasterizing on CPU — on a fleet whose GPUs are AMD 780M iGPUs that whisper and render barely touch, a SwiftShader GPU process is a CPU fire (tonight: 615% for one process). If the page being driven does not need GL pixels, launch with `--disable-gpu`; if it does need them, the launch record says so and the instance gets a CPU cap (Rule 5) before it starts, not after it is found.
- **Every instance carries an owner and a lifetime bound** — the job or session that launched it, and a wall-clock limit after which it is expected dead. An instance with neither is a defect at launch time.
- **Orphan reaping is a procedure, not a vibe.** A browser process is *provably orphaned* when all of these hold: its parent is PID 1 (the launching session is gone), its profile dir is a temp dir (`/tmp/<random>` — Playwright's pattern) belonging to no live job, and its age exceeds any plausible run of its class. Provably orphaned = reaped, and the reap is reported with the process's age and peak class. *Ambiguous* = named in the report with its evidence, never silently killed: a browser with a live parent or a plausible owner is someone's work until proven otherwise. Tonight's 35-hour Chromium would have failed every leg of the orphan test by Saturday afternoon.

## Rule 4 — Contention response, reported in load-per-core

Load is always reported as **load-per-core** (load1 ÷ cores), never as a bare number — 150 means nothing until you know the box has 16 cores and is at 9.4×.

- **load-per-core > 1.0** on a node: it is saturated. New placements route elsewhere; nothing new lands there until a fresh reading says otherwise.
- **load-per-core > 2.0**: a contention incident. The response names the **top consumers by process, owner, and age** in the report (tonight's report shape: "two orphaned Playwright GPU processes, 615% + 467%, unowned, 35 h and 7 min old") — a bare "the hub is loaded" is not a contention report.
- Contention is diagnosed before it is treated: check for Rule 3 orphans and Rule 2 cap violations first — tonight's incident was both, and no amount of queue management fixes load that was never placed.

## Rule 5 — Scheduling tools on ranch nodes

Penny has sudo on all ranch nodes (passwordless check first; report only an interactive demand). The toolkit is what the fleet already carries — stock util-linux / coreutils / systemd, **no Nix, no new dependency chains**:

- `nice -n <n>` / `ionice -c <class>` at launch: background classes (batch transcription, gallery work) launch niced below interactive classes (live loop, anything Will is watching).
- `taskset -c <cores>`: pin a runaway-prone class (browsers, Rule 3) to a core subset so its worst case is bounded by construction.
- `systemd-run --scope -p CPUQuota=<pct>%` or a cgroup v2 `cpu.max` where systemd is the supervisor: a hard cap for the browser class and any class with a history of eating the box.
- `renice` / `kill` on a live process are treatments under Rule 4's diagnosis, applied to provably-orphaned or cap-violating processes — never as a substitute for fixing the launch that created them.

## Rule 6 — Check cadence: load rides decisions, not a poll

There is no fixed-rate load poller, and this skill does not create one (fixed-rate watching burned tokens on bookkeeping in the Softmax programme; the replacement pattern is event-driven). Load is verified:

- **At every dispatch decision** — Rule 1's reading, taken when the placement is made.
- **Continuously, for free** — the spool heartbeats already write per-node load every 15 s; the perpetual dashboard's five-minute refresh already carries ranch utilization (repair it at the source if it goes stale — `exo_perpetual_dashboard_upkeep`).
- **Nightly** — the nightly sweep / orchestrator pass reads the fleet's load shape as part of its four-currency evaluation and flags nodes whose shape changed (a node that was idle for a week and is now pinned is a Rule 3 or Rule 4 finding, not a statistic).

A placement made on a stale reading, a browser found without an owner, a node sitting over 2× with no named consumers — each is this skill failing in a checkable way. Name it, fix the launch or the placement, and record the fix where the job lives.

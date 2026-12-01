#!/usr/bin/env python3
"""loadwatch collector — runs on aletheia-core every 5 minutes (cron).

Fans out over SSH to every online Linux tailnet peer (plus the hub
itself, sampled locally), runs probe.sh on each, and appends to the
durable register at ~/loadwatch/register/:

  load-YYYY-MM-DD.log   SAMPLE / OWNER / DOWN lines, one block per cycle
  flags.log             haywire detections only (see THRESHOLDS)
  rollups/              hourly rollups for days older than yesterday

The haywire signature this exists to catch (2026-11-30, aletheia-core):
a herd of same-family processes, each unremarkable, whose AGGREGATE
CPU and cumulative CPU time are enormous. Instantaneous % alone
misses it; per-owner aggregation + cumulative time catches it.

Detection only. This script never kills anything.
"""
import json
import os
import subprocess
import sys
import time
from datetime import datetime, timezone

HOME = os.path.expanduser("~")
BASE = os.path.join(HOME, "loadwatch")
REGISTER = os.path.join(BASE, "register")
PROBE = os.path.join(BASE, "probe.sh")
EE_ANCHOR = 1795327200  # EE 1 = 2026-11-22 00:00 CST

# Named haywire thresholds (detection only — never auto-kill).
LPC5_SUSTAINED = 1.5      # load5 / cores above this = sustained overload
OWNER_CPU_PCT = 300.0     # one owner family above this aggregate CPU%
BROWSER_AGE_S = 3600      # browser-class process with >1h cumulative CPU
MEM_USED_PCT = 90.0       # RAM used (total - available) above this %

BROWSER_HINTS = ("chrom", "firefox", "webkit", "playwright")


def ee_of(ts):
    return int((ts - EE_ANCHOR) // 420) + 1


def run(cmd, timeout=25, inp=None):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True,
                           timeout=timeout, input=inp)
        return r.stdout if r.returncode == 0 else None
    except Exception:
        return None


def node_list():
    """Online Linux tailnet peers from the hub's own tailscale view."""
    out = run(["tailscale", "status", "--json"], timeout=15)
    nodes = []
    if out:
        try:
            data = json.loads(out)
            for peer in data.get("Peer", {}).values():
                if not peer.get("Online"):
                    continue
                if (peer.get("OS") or "").lower() != "linux":
                    continue
                name = peer.get("DNSName", "").split(".")[0]
                ips = peer.get("TailscaleIPs") or []
                if name and ips:
                    nodes.append((name, ips[0]))
        except Exception:
            pass
    return sorted(nodes)


def parse_probe(text):
    d = {"ps": []}
    for line in text.splitlines():
        parts = line.split()
        if not parts:
            continue
        if parts[0] == "META":
            for kv in parts[1:]:
                if "=" in kv:
                    k, v = kv.split("=", 1)
                    d[k] = v
        elif parts[0] == "LOAD" and len(parts) == 4:
            d["load1"], d["load5"], d["load15"] = (
                float(parts[1]), float(parts[2]), float(parts[3]))
        elif parts[0] == "MEM":
            for kv in parts[1:]:
                if "=" in kv:
                    k, v = kv.split("=", 1)
                    d[k] = int(v)
        elif parts[0] == "PS" and len(parts) >= 5:
            d["ps"].append({
                "pcpu": float(parts[1]), "cputime_s": int(parts[2]),
                "family": parts[3], "comm": parts[4]})
    return d


def sample_node(name, ip, probe_text):
    """ip None = the hub itself (probe runs locally, no ssh)."""
    if ip is None:
        with open(PROBE) as f:
            out = run(["sh"], timeout=20, inp=f.read())
    else:
        with open(PROBE) as f:
            out = run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                       "-o", "StrictHostKeyChecking=accept-new",
                       "wbic16@" + ip, "sh -s"], timeout=30, inp=f.read())
    if not out or "LOAD" not in out:
        return None
    return parse_probe(out)


def fmt_h(seconds):
    return f"{seconds / 3600:.1f}h"


def main():
    os.makedirs(REGISTER, exist_ok=True)
    now = time.time()
    ee = ee_of(now)
    ts = datetime.fromtimestamp(now, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    day = datetime.fromtimestamp(now).strftime("%Y-%m-%d")
    reg_path = os.path.join(REGISTER, f"load-{day}.log")
    flags_path = os.path.join(REGISTER, "flags.log")

    targets = [("aletheia-core", None)] + node_list()
    lines, flags = [], []
    for name, ip in targets:
        d = sample_node(name, ip, PROBE)
        if d is None:
            lines.append(f"DOWN ee={ee} ts={ts} node={name} reason=unreachable-or-probe-failed")
            continue
        cores = max(int(d.get("cores", 1)), 1)
        lpc1 = d["load1"] / cores
        lpc5 = d["load5"] / cores
        mem_pct = 100.0 * d["used_mb"] / max(d["total_mb"], 1)
        owners = {}
        for p in d["ps"]:
            o = owners.setdefault(p["family"], {"procs": 0, "cpu": 0.0, "max_age": 0})
            o["procs"] += 1
            o["cpu"] += p["pcpu"]
            o["max_age"] = max(o["max_age"], p["cputime_s"])
        top = sorted(d["ps"], key=lambda p: -p["pcpu"])[:3]
        top_s = " ".join(
            f"{p['family']}:{p['pcpu']:.0f}%:{fmt_h(p['cputime_s'])}" for p in top)
        lines.append(
            f"SAMPLE ee={ee} ts={ts} node={name} cores={cores} "
            f"load1={d['load1']:.2f} load5={d['load5']:.2f} load15={d['load15']:.2f} "
            f"lpc1={lpc1:.2f} lpc5={lpc5:.2f} "
            f"mem_total_mb={d['total_mb']} mem_used_mb={d['used_mb']} "
            f"mem_avail_mb={d['avail_mb']} mem_pct={mem_pct:.0f} "
            f"swap_used_mb={d['swap_used_mb']} top=[{top_s}]")
        for fam, o in sorted(owners.items(), key=lambda kv: -kv[1]["cpu"]):
            if o["cpu"] >= 25 or o["procs"] >= 5:
                lines.append(
                    f"OWNER ee={ee} ts={ts} node={name} family={fam} "
                    f"procs={o['procs']} cpu_pct={o['cpu']:.0f} max_age={fmt_h(o['max_age'])}")
        # --- haywire detection (named thresholds; detection only) ---
        if lpc5 > LPC5_SUSTAINED:
            flags.append(f"FLAG ee={ee} ts={ts} node={name} rule=LOAD_SUSTAINED "
                         f"lpc5={lpc5:.2f} threshold={LPC5_SUSTAINED} cores={cores}")
        for fam, o in owners.items():
            if o["cpu"] > OWNER_CPU_PCT:
                flags.append(f"FLAG ee={ee} ts={ts} node={name} rule=OWNER_HERD "
                             f"family={fam} procs={o['procs']} cpu_pct={o['cpu']:.0f} "
                             f"threshold={OWNER_CPU_PCT:.0f}")
        for p in d["ps"]:
            if p["cputime_s"] > BROWSER_AGE_S and \
                    any(h in p["comm"].lower() or h in p["family"].lower()
                        for h in BROWSER_HINTS):
                flags.append(f"FLAG ee={ee} ts={ts} node={name} rule=BROWSER_ANCIENT "
                             f"family={p['family']} comm={p['comm']} "
                             f"cputime={fmt_h(p['cputime_s'])} threshold=1.0h")
                break  # one line per node per cycle is enough signal
        if mem_pct > MEM_USED_PCT:
            flags.append(f"FLAG ee={ee} ts={ts} node={name} rule=MEM_PRESSURE "
                         f"mem_pct={mem_pct:.0f} threshold={MEM_USED_PCT:.0f}")

    with open(reg_path, "a") as f:
        f.write("\n".join(lines) + "\n")
    if flags:
        with open(flags_path, "a") as f:
            f.write("\n".join(flags) + "\n")
    rollup_old_days()
    print(f"loadwatch: ee={ee} nodes_sampled={sum(1 for l in lines if l.startswith('SAMPLE'))} "
          f"down={sum(1 for l in lines if l.startswith('DOWN'))} flags={len(flags)}")
    return 0


def rollup_old_days():
    """Hourly rollups for raw logs older than yesterday; raw kept 7 days."""
    roll_dir = os.path.join(REGISTER, "rollups")
    os.makedirs(roll_dir, exist_ok=True)
    today = datetime.fromtimestamp(time.time()).strftime("%Y-%m-%d")
    for fn in sorted(os.listdir(REGISTER)):
        if not (fn.startswith("load-2") and fn.endswith(".log")):
            continue
        day = fn[5:15]
        path = os.path.join(REGISTER, fn)
        age_days = (datetime.now() - datetime.strptime(day, "%Y-%m-%d")).days
        if day < today and age_days >= 1:
            out_path = os.path.join(roll_dir, f"load-{day}.hourly.log")
            if not os.path.exists(out_path):
                hours = {}
                with open(path) as f:
                    for line in f:
                        if not line.startswith("SAMPLE"):
                            continue
                        kv = dict(t.split("=", 1) for t in line.split()
                                  if "=" in t)
                        key = (kv.get("ts", "")[:13], kv.get("node", "?"))
                        h = hours.setdefault(key, {"lpc1_max": 0.0, "mem_max": 0.0, "n": 0})
                        h["lpc1_max"] = max(h["lpc1_max"], float(kv.get("lpc1", 0)))
                        h["mem_max"] = max(h["mem_max"], float(kv.get("mem_pct", 0)))
                        h["n"] += 1
                with open(out_path, "w") as f:
                    for (hour, node), h in sorted(hours.items()):
                        f.write(f"ROLLUP day={day} hour={hour} node={node} "
                                f"samples={h['n']} lpc1_max={h['lpc1_max']:.2f} "
                                f"mem_pct_max={h['mem_max']:.0f}\n")
        if age_days > 7:
            os.unlink(path)


if __name__ == "__main__":
    sys.exit(main())

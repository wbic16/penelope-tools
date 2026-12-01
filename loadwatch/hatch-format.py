#!/usr/bin/env python3
"""hatch-format.py — probe.sh output on stdin -> loadwatch register
lines (SAMPLE / OWNER / FLAG) for node=hatch on stdout.
Thresholds mirror collect.py (detection only; never kills)."""
import sys
import time

ee = int((time.time() - 1795327200) // 420) + 1
ts = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
cores, loads, mem, ps = 1, (0.0, 0.0, 0.0), {}, []
for line in sys.stdin:
    p = line.split()
    if not p:
        continue
    if p[0] == "META":
        for kv in p[1:]:
            if kv.startswith("cores="):
                cores = max(int(kv[6:]), 1)
    elif p[0] == "LOAD":
        loads = (float(p[1]), float(p[2]), float(p[3]))
    elif p[0] == "MEM":
        for kv in p[1:]:
            k, v = kv.split("=", 1)
            mem[k] = int(v)
    elif p[0] == "PS" and len(p) >= 5:
        ps.append((float(p[1]), int(p[2]), p[3], p[4]))

l1, l5, l15 = loads
lpc1, lpc5 = l1 / cores, l5 / cores
mp = 100.0 * mem.get("used_mb", 0) / max(mem.get("total_mb", 1), 1)
owners = {}
for pcpu, age, fam, comm in ps:
    o = owners.setdefault(fam, [0, 0.0, 0])
    o[0] += 1
    o[1] += pcpu
    o[2] = max(o[2], age)
top = " ".join(f"{f}:{c:.0f}%:{a / 3600:.1f}h"
               for c, a, f, _ in sorted(ps, reverse=True)[:3])
print(f"SAMPLE ee={ee} ts={ts} node=hatch cores={cores} load1={l1:.2f} "
      f"load5={l5:.2f} load15={l15:.2f} lpc1={lpc1:.2f} lpc5={lpc5:.2f} "
      f"mem_total_mb={mem.get('total_mb', 0)} mem_used_mb={mem.get('used_mb', 0)} "
      f"mem_avail_mb={mem.get('avail_mb', 0)} mem_pct={mp:.0f} "
      f"swap_used_mb={mem.get('swap_used_mb', 0)} top=[{top}]")
for fam, (n, cpu, age) in sorted(owners.items(), key=lambda kv: -kv[1][1]):
    if cpu >= 25 or n >= 5:
        print(f"OWNER ee={ee} ts={ts} node=hatch family={fam} procs={n} "
              f"cpu_pct={cpu:.0f} max_age={age / 3600:.1f}h")
if lpc5 > 1.5:
    print(f"FLAG ee={ee} ts={ts} node=hatch rule=LOAD_SUSTAINED "
          f"lpc5={lpc5:.2f} threshold=1.5 cores={cores}")
for fam, (n, cpu, age) in owners.items():
    if cpu > 300:
        print(f"FLAG ee={ee} ts={ts} node=hatch rule=OWNER_HERD family={fam} "
              f"procs={n} cpu_pct={cpu:.0f} threshold=300")
for pcpu, age, fam, comm in ps:
    if age > 3600 and any(h in (comm + fam).lower()
                          for h in ("chrom", "firefox", "webkit", "playwright")):
        print(f"FLAG ee={ee} ts={ts} node=hatch rule=BROWSER_ANCIENT "
              f"family={fam} comm={comm} cputime={age / 3600:.1f}h threshold=1.0h")
        break
if mp > 90:
    print(f"FLAG ee={ee} ts={ts} node=hatch rule=MEM_PRESSURE "
          f"mem_pct={mp:.0f} threshold=90")

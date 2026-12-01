#!/bin/sh
# probe.sh — loadwatch node probe. Runs ON a node (fed via ssh stdin),
# prints a small plain-text block. POSIX sh + /proc + ps only; no deps.
# Output:
#   META hostname=<h> cores=<n>
#   LOAD <load1> <load5> <load15>
#   MEM total_mb=<n> used_mb=<n> avail_mb=<n> swap_total_mb=<n> swap_used_mb=<n>
#   PS <pcpu> <cputime_sec> <family> <comm>     (one per process, pcpu desc)
set -u
echo "META hostname=$(hostname) cores=$(nproc 2>/dev/null || echo 1)"
set -- $(cat /proc/loadavg)
echo "LOAD $1 $2 $3"
awk '
  /^MemTotal:/     { mt = $2 }
  /^MemAvailable:/ { ma = $2 }
  /^SwapTotal:/    { st = $2 }
  /^SwapFree:/     { sf = $2 }
  END {
    mt_mb = int(mt/1024); ma_mb = int(ma/1024)
    printf "MEM total_mb=%d used_mb=%d avail_mb=%d swap_total_mb=%d swap_used_mb=%d\n", \
      mt_mb, mt_mb - ma_mb, ma_mb, int(st/1024), int((st - sf)/1024)
  }' /proc/meminfo
# Family = first /home/<user>/<dir> token in the command line (the owning
# workload's home), else the binary name. A Chromium herd under one
# capture dir therefore aggregates to ONE family line in the collector.
ps -eo pcpu=,time=,comm=,args= --width 220 2>/dev/null | awk '
  function tsec(t,   n, p, s) {
    n = split(t, p, "[:-]"); s = 0
    if (n == 4)      { s = p[1]*86400 + p[2]*3600 + p[3]*60 + p[4] }
    else if (n == 3) { s = p[1]*3600 + p[2]*60 + p[3] }
    else if (n == 2) { s = p[1]*60 + p[2] }
    else             { s = p[1] }
    return s
  }
  {
    pcpu = $1; cput = $2; comm = $3
    fam = comm
    for (i = 4; i <= NF; i++) {
      if ($i ~ /^\//) {
        # strip to /home/<user>/<dir> or /opt/<dir> or /source/<dir>
        if (split($i, seg, "/") >= 4 && (seg[2] == "home" || seg[2] == "opt" || seg[2] == "source")) {
          fam = seg[3] "/" seg[4]; break
        }
      }
    }
    printf "PS %s %d %s %s\n", pcpu, tsec(cput), fam, comm
  }' | sort -t' ' -k2 -rn

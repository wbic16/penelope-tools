#!/bin/bash
# hatch-loop.sh — hatch has no cron; this detached loop is the hatch
# leg's cadence (sample every 5 min). Started with:
#   nohup ~/loadwatch/hatch-loop.sh >> ~/loadwatch/hatch-loop.log 2>&1 &
# A VM replacement kills it; re-arm at instance startup.
set -u
while true; do
  bash "$HOME/loadwatch/hatch-sample.sh" >> "$HOME/loadwatch/hatch-loop.log" 2>&1
  sleep 300
done

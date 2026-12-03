#!/usr/bin/env bash
# safe-browser-run.sh — run a browser-touching command with GUARANTEED
# termination and cleanup.
#
# Will's rule (2026-12-02): screenshot tests are permitted ONLY under
# guaranteed termination and cleanup; all other browser automation is stopped.
# The failure this defeats: capture drivers (phext-walkthrough-capture, the
# Jenkins nova-fox-e2e capture leg) left headless Chromium processes behind —
# orphaned, reparented to init, accumulating hundreds of CPU-hours. A
# process-group kill alone MISSes reparented orphans. The reliable tag is the
# browser's unique per-run --user-data-dir: it appears in the args of the
# browser and all its children, wherever they reparent to.
#
# Usage: safe-browser-run.sh [--timeout SECONDS] [--log FILE] -- <command...>
#
# The command's browser MUST use --user-data-dir=$SAFE_BROWSER_PROFILE.
# $SAFE_BROWSER_PROFILE is exported by this wrapper and points inside the
# run's private dir (/tmp/sbr-<runid>/profile). Two calling forms work:
#   1) argv form: pass the literal token $SAFE_BROWSER_PROFILE in an argument
#      (single-quoted) — the wrapper substitutes the real path before running.
#   2) shell form: safe-browser-run.sh -- bash -c 'chrome --user-data-dir=$SAFE_BROWSER_PROFILE ...'
# A --user-data-dir pointing anywhere outside the run dir is REFUSED
# before anything runs.
#
# Guarantees:
#   * Hard clock: SIGTERM at --timeout (default 600s), SIGKILL 10s later.
#     Termination is by the clock, not by the command's code path.
#   * On ANY exit (normal, error, timeout, signal to the wrapper): cleanup
#     kills (a) the command's process group, and (b) EVERY process on this
#     host whose args contain the run dir path — the orphan sweep — plus
#     those processes' descendants; then re-sweeps and removes the run dir.
#   * Exit codes: the command's own code if cleanup verified clean;
#     124 on timeout (cleanup still verified); 125 if cleanup FAILED
#     (survivors remain — their PIDs are printed loudly).
#   * A one-line run record appends to the log (default ~/safe-browser-run.log).

set -u

TIMEOUT=600
LOGFILE="$HOME/safe-browser-run.log"
while [ $# -gt 0 ]; do
  case "$1" in
    --timeout)   TIMEOUT="${2:-}"; shift 2 ;;
    --timeout=*) TIMEOUT="${1#*=}"; shift ;;
    --log)       LOGFILE="${2:-}"; shift 2 ;;
    --log=*)     LOGFILE="${1#*=}"; shift ;;
    --)          shift; break ;;
    *)           break ;;
  esac
done
if [ $# -eq 0 ]; then
  echo "safe-browser-run: no command given" >&2
  echo "usage: safe-browser-run.sh [--timeout SECONDS] [--log FILE] -- <command...>" >&2
  exit 2
fi
case "$TIMEOUT" in
  ''|*[!0-9]*) echo "safe-browser-run: --timeout must be a whole number of seconds (got '$TIMEOUT')" >&2; exit 2 ;;
esac

RUN_ID="$(date +%s)-$$-$RANDOM$RANDOM"
RUNDIR="/tmp/sbr-$RUN_ID"
PROFILE="$RUNDIR/profile"
if ! mkdir -p "$PROFILE"; then
  echo "safe-browser-run: cannot create run dir $RUNDIR" >&2
  exit 2
fi
export SAFE_BROWSER_PROFILE="$PROFILE"
export SAFE_BROWSER_RUN_DIR="$RUNDIR"
export SAFE_BROWSER_RUN_ID="$RUN_ID"
# TMPDIR points inside the run dir too: tools that mint their own temp
# profile (e.g. a harness calling mkdtemp under tmpdir) then create it
# under the run dir, so the browser they launch carries the run-dir tag
# in its --user-data-dir and the orphan sweep can find it.
export TMPDIR="$RUNDIR"

# Substitute the $SAFE_BROWSER_PROFILE token in argv (form 1 above), then
# refuse any --user-data-dir that points outside the run dir.
ARGS=()
for a in "$@"; do
  a="${a//\$\{SAFE_BROWSER_PROFILE\}/$PROFILE}"
  a="${a//\$SAFE_BROWSER_PROFILE/$PROFILE}"
  ARGS+=("$a")
done
prev=""
for a in "${ARGS[@]}"; do
  val=""
  case "$a" in
    --user-data-dir=*) val="${a#*=}" ;;
    *) [ "$prev" = "--user-data-dir" ] && val="$a" ;;
  esac
  if [ -n "$val" ]; then
    case "$val" in
      "$RUNDIR"|"$RUNDIR"/*) : ;;
      *)
        echo "safe-browser-run: REFUSED — --user-data-dir '$val' is outside the run dir $RUNDIR" >&2
        echo "safe-browser-run: the browser must use --user-data-dir=\$SAFE_BROWSER_PROFILE" >&2
        rm -rf "$RUNDIR"
        exit 2
        ;;
    esac
  fi
  prev="$a"
done
CMD_STR="${ARGS[*]}"

START=$(date +%s)
CHILD=""
TIMED_OUT=0
INTERRUPTED=0
CLEANED=0
SURVIVORS=""
TAG_RESULT=""
DESC_RESULT=""
TARGETS=""

pid_alive() { # alive and not a zombie
  local st
  st=$(ps -o stat= -p "$1" 2>/dev/null) || return 1
  [ -n "$st" ] || return 1
  case "$st" in Z*) return 1 ;; *) return 0 ;; esac
}

# Sets TAG_RESULT to every pid on this host whose argv contains the run dir
# path (the orphan tag). Runs in the main shell with builtins only, so the
# scan itself never shows up as a false positive.
tag_pids() {
  TAG_RESULT=""
  local d pid arg
  local -a parts
  for d in /proc/[0-9]*; do
    pid="${d#/proc/}"
    [ "$pid" = "$$" ] && continue
    [ -r "$d/cmdline" ] || continue
    parts=()
    mapfile -t -d '' parts < "$d/cmdline" 2>/dev/null || continue
    for arg in "${parts[@]}"; do
      case "$arg" in
        *"$RUNDIR"*) TAG_RESULT="$TAG_RESULT $pid"; break ;;
      esac
    done
  done
}

# Sets DESC_RESULT to the current descendants of $CHILD (tree snapshot —
# catches tagless children such as crashpad handlers while the tree is
# still intact).
snapshot_descendants() {
  DESC_RESULT=""
  [ -n "$CHILD" ] || return 0
  local -A kids=() seen=()
  local p pp cur
  local -a queue=()
  while read -r p pp; do kids[$pp]="${kids[$pp]:-} $p"; done < <(ps -eo pid=,ppid=)
  queue=("$CHILD"); seen[$CHILD]=1
  while [ ${#queue[@]} -gt 0 ]; do
    cur="${queue[0]}"; queue=("${queue[@]:1}")
    for p in ${kids[$cur]:-}; do
      if [ -z "${seen[$p]:-}" ]; then
        seen[$p]=1; DESC_RESULT="$DESC_RESULT $p"; queue+=("$p")
      fi
    done
  done
}

# Sets TARGETS to: tag pids + snapshot descendants + CHILD, plus every
# descendant of any of those (fresh ppid map each call — catches children
# of orphans after the orphan reparents).
collect_targets() {
  tag_pids
  local -A kids=() seen=()
  local p pp cur
  local -a queue=()
  while read -r p pp; do kids[$pp]="${kids[$pp]:-} $p"; done < <(ps -eo pid=,ppid=)
  for p in $TAG_RESULT $DESC_RESULT $CHILD; do queue+=("$p"); done
  TARGETS=""
  while [ ${#queue[@]} -gt 0 ]; do
    cur="${queue[0]}"; queue=("${queue[@]:1}")
    [ -n "${seen[$cur]:-}" ] && continue
    seen[$cur]=1; TARGETS="$TARGETS $cur"
    for p in ${kids[$cur]:-}; do queue+=("$p"); done
  done
}

cleanup() {
  [ "$CLEANED" = 1 ] && return 0
  CLEANED=1
  snapshot_descendants
  # TERM phase: process group + every tagged/target process.
  if [ -n "$CHILD" ]; then kill -TERM -- "-$CHILD" 2>/dev/null; fi
  collect_targets
  for p in $TARGETS; do kill -TERM "$p" 2>/dev/null; done
  sleep 3
  # KILL rounds with a fresh sweep each round (late reparenting included).
  local round
  for round in 1 2 3; do
    if [ -n "$CHILD" ]; then kill -KILL -- "-$CHILD" 2>/dev/null; fi
    collect_targets
    for p in $TARGETS; do kill -KILL "$p" 2>/dev/null; done
    sleep 1
  done
  # Verify.
  collect_targets
  SURVIVORS=""
  for p in $TARGETS; do
    if pid_alive "$p"; then SURVIVORS="$SURVIVORS $p"; fi
  done
  rm -rf "$RUNDIR" 2>/dev/null
  if [ -n "$SURVIVORS" ]; then
    echo "safe-browser-run: *** CLEANUP FAILED — SURVIVING PROCESSES:$SURVIVORS ***" >&2
  fi
  return 0
}

trap 'INTERRUPTED=1' HUP
trap 'INTERRUPTED=2' INT
trap 'INTERRUPTED=15' TERM
trap cleanup EXIT

# Run the command in its own session (setsid: the child is session leader,
# so its pid is its process-group id).
setsid "${ARGS[@]}" &
CHILD=$!

elapsed=0
while pid_alive "$CHILD"; do
  if [ "$INTERRUPTED" != 0 ]; then break; fi
  if [ "$elapsed" -ge "$TIMEOUT" ]; then TIMED_OUT=1; break; fi
  sleep 1
  elapsed=$((elapsed + 1))
done

if [ "$TIMED_OUT" = 1 ]; then
  echo "safe-browser-run: TIMEOUT after ${TIMEOUT}s — terminating run $RUN_ID" >&2
fi
if [ "$TIMED_OUT" = 1 ] || [ "$INTERRUPTED" != 0 ]; then
  kill -TERM -- "-$CHILD" 2>/dev/null
  grace=0
  while pid_alive "$CHILD" && [ "$grace" -lt 10 ]; do
    sleep 1; grace=$((grace + 1))
  done
  kill -KILL -- "-$CHILD" 2>/dev/null
fi
wait "$CHILD" 2>/dev/null
CMD_EXIT=$?

cleanup

DUR=$(( $(date +%s) - START ))
if [ -n "$SURVIVORS" ]; then
  FINAL=125
elif [ "$TIMED_OUT" = 1 ]; then
  FINAL=124
elif [ "$INTERRUPTED" != 0 ]; then
  FINAL=$((128 + INTERRUPTED))
else
  FINAL=$CMD_EXIT
fi

SURV_COUNT=0
for p in $SURVIVORS; do SURV_COUNT=$((SURV_COUNT + 1)); done
{
  printf 'run_id=%s ended=%s duration_s=%s timeout_s=%s exit=%s cmd_exit=%s survivors=%s survivor_pids=%s cmd=%s\n' \
    "$RUN_ID" "$(date -Is)" "$DUR" "$TIMEOUT" "$FINAL" "$CMD_EXIT" \
    "$SURV_COUNT" "${SURVIVORS:-none}" "$CMD_STR"
} >> "$LOGFILE" 2>/dev/null

exit "$FINAL"

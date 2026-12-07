#!/bin/bash
# Runs art jobs (art/jobs/<job>.prompt) through Codex $imagegen, at most 4 at a
# time, and relaunches a job that stops with files missing (usage limits).
#
#   art/tools/jobs.sh <job> [job ...]
#
# Each job writes into art/inbox/<job>/ (git-ignored). The prompt sent to Codex
# is "$imagegen", the style bible (_style.txt), the 9-slice rules when the
# prompt says FRAME_RULES, the job prompt, then the skip-existing rule. The
# files a job must produce are the prompt lines that look like "3. name.png".
# Refs: any art/jobs/<job>.refs file lists repo paths copied in as ref_*.png.
# Logs: art/inbox/<job>.log. Then: uv run --with pillow python scripts/build-assets.py
set -u
cd "$(dirname "$0")/../.."
ROOT=$PWD
JOBS="$*"
[ -z "$JOBS" ] && { echo "usage: $0 <job> [job ...]  (jobs: $(ls art/jobs/*.prompt | xargs -n1 basename | sed 's/\.prompt$//' | tr '\n' ' '))"; exit 1; }
MAX=${MAX_JOBS:-4}

expected() { grep -oE "^[0-9]+\. [a-z_0-9-]+\.png" art/jobs/$1.prompt | awk '{print $2}'; }
missing() { for n in $(expected $1); do [ -f art/inbox/$1/$n ] || echo $n; done; }
running() { pgrep -f "codex exec.*$ROOT/art/inbox/$1 " >/dev/null; }
active() { local n=0; for j in $JOBS; do running $j && n=$((n + 1)); done; echo $n; }
prompt() {
  echo '$imagegen'
  echo "You are painting UI art for Glance. Write results into the current directory only; do not modify anything else. The image tool saves its renders to its own default location (for example ~/.codex/generated_images): that is expected and allowed, copy the finished PNGs from there into the current directory. This run is unattended: never ask questions or wait for approval, just do the work."
  echo
  cat art/jobs/_style.txt
  echo
  grep -q FRAME_RULES art/jobs/$1.prompt && { cat art/jobs/_frame_rules.txt; echo; }
  grep -v FRAME_RULES art/jobs/$1.prompt
  echo
  echo "Generate each item as its own separate PNG with exactly the given file name and size. Write true alpha where the item asks for transparency (no checkerboard painted in, no solid backdrop); if one comes back with a background, cut it out cleanly or regenerate it. Look at every result; regenerate any that breaks the style bible (colour where greyscale was asked, text where none was asked, perspective, noise, busy detail)."
  echo "Skip any item whose file already exists in the current directory (an earlier run made it); make only the missing ones. Reply with the files written and their pixel sizes."
}
setup() {
  local d=art/inbox/$1
  mkdir -p $d
  if [ -f art/jobs/$1.refs ]; then
    while read -r src; do [ -n "$src" ] && cp -n "$src" "$d/ref_$(basename "$src")"; done < art/jobs/$1.refs
  fi
}

declare -A tries
for j in $JOBS; do
  [ -f art/jobs/$j.prompt ] || { echo "no art/jobs/$j.prompt"; exit 1; }
  setup $j
done
while true; do
  left=0
  for j in $JOBS; do
    [ -z "$(missing $j)" ] && continue
    left=1
    running $j && continue
    [ "${tries[$j]:-0}" -ge 3 ] && continue
    [ "$(active)" -ge $MAX ] && continue
    tries[$j]=$(( ${tries[$j]:-0} + 1 ))
    echo "$(date +%T) launch $j (try ${tries[$j]}): $(missing $j | tr '\n' ' ')"
    p="$(prompt $j)"
    (cd art/inbox/$j && nohup codex exec --skip-git-repo-check --sandbox workspace-write -C "$PWD" "$p" \
      >> ../$j.log 2>&1 < /dev/null &)
    sleep 5
  done
  if [ $left = 0 ]; then echo "$(date +%T) all done"; break; fi
  if [ "$(active)" = 0 ]; then
    stuck=""
    for j in $JOBS; do [ -n "$(missing $j)" ] && [ "${tries[$j]:-0}" -ge 3 ] && stuck="$stuck $j"; done
    all_stuck=1
    for j in $JOBS; do [ -n "$(missing $j)" ] && [ "${tries[$j]:-0}" -lt 3 ] && all_stuck=0; done
    if [ $all_stuck = 1 ]; then echo "$(date +%T) gave up (usage limit?):$stuck"; break; fi
  fi
  sleep 20
done

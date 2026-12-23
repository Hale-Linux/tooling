#!/bin/bash
# Shows which programs use the memory of a running Hale. Run as root:  memory.sh [ROWS]
# Counts the proportional share, so memory that programs share is not counted twice.
set -uo pipefail

rows=${1:-30}
for process in /proc/[0-9]*; do
    share=$(sed -n 's/^Pss: *\([0-9]*\) kB$/\1/p' "$process/smaps_rollup" 2>/dev/null)
    [[ -n $share && $share != 0 ]] || continue
    printf '%s %s\n' "$share" "$(basename "$(tr '\0' ' ' < "$process/cmdline" | cut -d' ' -f1)")"
done | sort -k2 | while read -r share name; do
    if [[ $name == "${last:-}" ]]; then sum=$((sum + share)) count=$((count + 1)); continue; fi
    [[ -z ${last:-} ]] || printf '%s %s %s\n' "$sum" "$last" "$count"
    last=$name sum=$share count=1
    printf '%s %s %s\n' "$sum" "$last" "$count" > /run/memory.last
done > /run/memory.list
sort -rn /run/memory.list | head -"$rows" | while read -r share name count; do
    printf '%6s MiB  %s%s\n' "$(((share + 512) / 1024))" "$name" "$([[ $count == 1 ]] || echo " (${count}x)")"
done
total=0; while read -r share _; do total=$((total + share)); done < /run/memory.list
printf '%6s MiB  all programs together\n' "$((total / 1024))"
free -m | sed -n '1,3p'
rm -f /run/memory.list /run/memory.last

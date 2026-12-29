#!/bin/bash
# Prints the memory footprint (what Activity Monitor shows) of every NetWatch process and WebKit process, and the total.
#   scripts/memory.sh <description>
total=0
echo "== memory: $1"
for pid in $(pgrep -f 'NetWatch.app/Contents|com.apple.WebKit.(GPU|WebContent|Networking)|netwatch.helper'); do
  name=$(ps -o comm= -p "$pid") || continue
  size=$(sudo footprint -p "$pid" -f bytes 2>/dev/null | awk '/phys_footprint:/{print $2; exit}')
  [[ -n $size ]] || continue
  printf '  %6.1f MB  %s\n' "$(echo "$size / 1000000" | bc -l)" "${name##*/}"
  total=$((total + size))
done
printf '  %6.1f MB  total\n' "$(echo "$total / 1000000" | bc -l)"

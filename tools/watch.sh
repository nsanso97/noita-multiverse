#!/usr/bin/env bash
# Log save00 file changes once per second: time, mtime, size, path. Usage: tools/watch.sh SAVE00 LOG (from the repo root)
s=$1; log=$2; prev=$(mktemp -p .tmp)
while true; do
	cur=$(cd "$s" 2>/dev/null && find . -type f -printf '%T@ %s %p\n' | sort -k3)
	if [ -n "$cur" ] || [ -s "$prev" ]; then
		diff <(cut -d' ' -f1-3 "$prev") <(echo "$cur" | cut -d' ' -f1-3) | grep -E '^[<>]' | sed "s/^/$(date +%H:%M:%S) /" >> "$log"
	fi
	echo "$cur" > "$prev"
	sleep 1
done

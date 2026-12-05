#!/usr/bin/env bash
# Drive a running harness build (./build.sh harness; build/noita-multiverse-harness).
# ./harness.sh 'click Runs' 'type foo' dump ...   — one batch, prints the results.
# Commands: see exec in src/harness.odin.
set -euo pipefail
cd "$(dirname "$0")"
dir=${NMV_HARNESS_DIR:-.tmp/harness}
id=$$-$RANDOM
{
	echo "id $id"
	printf '%s\n' "$@"
} >"$dir/cmd.tmp"
mv "$dir/cmd.tmp" "$dir/cmd"
deadline=$((SECONDS + ${TIMEOUT:-300}))
while ((SECONDS < deadline)); do
	if [[ -f $dir/out ]] && [[ $(head -1 "$dir/out") == "id $id" ]]; then
		tail -n +2 "$dir/out"
		rm -f "$dir/out"
		exit 0
	fi
	sleep 0.1
done
echo "harness: timeout" >&2
exit 1

#!/usr/bin/env bash
# Drive a running harness build (./build.sh harness; build/noita-multiverse-harness).
# ./harness.sh --start | --stop
# ./harness.sh 'click Runs' 'type foo' dump ...   — one batch, prints the results.
# Commands: see exec in src/harness.odin.
set -euo pipefail
cd "$(dirname "$0")"
dir=${NMV_HARNESS_DIR:-.tmp/harness}
# --start: headless gamescope 1280x800 running build/noita-multiverse-harness (XDG_DATA_HOME defaults to .tmp/xdg);
# --stop: quit the app, then kill gamescope by its recorded PID.
case ${1:-} in
--start)
	mkdir -p "$dir"
	gamescope --backend headless -W 1280 -H 800 -- env NMV_HARNESS_DIR="$PWD/$dir" XDG_DATA_HOME="${XDG_DATA_HOME:-$PWD/.tmp/xdg}" "$PWD/build/noita-multiverse-harness" >"$dir/app.log" 2>&1 &
	echo $! >"$dir/gamescope.pid"
	for _ in $(seq 100); do grep -q listening "$dir/app.log" 2>/dev/null && exit 0; sleep 0.2; done
	echo "harness: did not start" >&2; exit 1 ;;
--stop)
	TIMEOUT=3 "$0" quit >/dev/null 2>&1 || true
	[[ -f $dir/gamescope.pid ]] && kill "$(cat "$dir/gamescope.pid")" 2>/dev/null
	rm -f "$dir/gamescope.pid"; exit 0 ;;
esac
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

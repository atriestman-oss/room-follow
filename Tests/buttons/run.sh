#!/bin/bash
# Tests how Room Follow presses Claude's buttons, on two stand-ins for Claude: real windows that nobody sees, and real sound
# that nobody hears. The real Claude is left alone.
#
#   Tests/buttons/run.sh          everything, 1 to 2 minutes
#   Tests/buttons/run.sh send     only one part: calls, send, chat or microphone
#
# macOS asks once whether your terminal may control this Mac. That is what pressing a button takes.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
app=${ROOM_FOLLOW:-$here/../../.build/debug/RoomFollow}
[ -x "$app" ] || { echo "Build it first: swift build"; exit 1; }

work=$(cd "$(mktemp -d)" && pwd -P)
trap 'kill $(jobs -p) 2>/dev/null || true; defaults delete room-follow-test 2>/dev/null || true; rm -rf "$work"' EXIT
swiftc -O "$here/StandIn.swift" -o "$work/StandIn"

chat() { printf "local_%s" "$(printf "$1%.0s" {1..36})"; }

part() {
  local name=$1 port=$2 folder=$work/$1
  mkdir -p "$folder/log"
  # Its own copy of everything, so that the parts can run side by side and leave your settings alone.
  cp "$work/StandIn" "$folder/StandIn"
  cp "$app" "$folder/room-follow-test"
  echo "start" > "$folder/log/main.log"
  export RF_LOG=$folder/log RF_WATCH=$folder/StandIn RF_PORT=$port RF_ONLY=$name
  export RF_OWNER="$(chat 1)=Stand-1,$(chat 2)=Stand-2,$(chat 3)=Stand-2"
  local pids=()
  for i in 1 2; do
    "$folder/StandIn" "--user-data-dir=/x/Stand-$i" "--page=$here/chat.html" > "$folder/$i.txt" 2>&1 &
    pids+=($!)
  done
  sleep 2
  local result=0
  "$folder/room-follow-test" --button-test > "$folder/result.txt" 2> "$folder/errors.txt" || result=$?
  kill "${pids[@]}" 2>/dev/null || true
  echo "== $name"
  cat "$folder/result.txt"
  [ $result = 0 ] || { echo "-- what the app noted"; cat "$folder/log/room-follow.log"; }
  return $result
}

running=()
port=8801
for name in ${1:-calls send chat microphone}; do
  part "$name" $port &
  running+=($!)
  port=$((port + 1))
done
failed=0
for pid in "${running[@]}"; do wait "$pid" || failed=1; done
exit $failed

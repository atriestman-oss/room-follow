#!/bin/bash
# Builds and starts the check in a temporary folder, and removes it afterwards. Plays nothing.
#   Tests/echo/run.sh              about a minute
#   Tests/echo/run.sh sanitize     slower: also stops at any mistake with memory or numbers
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
target="$here/../../Sources/CEcho"
work="$(mktemp -d "${TMPDIR:-/tmp}/echo.XXXXXX")"
trap 'rm -rf "$work"' EXIT

flags=(-std=c++20 -O3 -I "$target/shim" -I "$target/webrtc" -I "$target/include")
if [ "${1:-}" = sanitize ]; then
  # WebRTC's own checks run as well.
  flags+=(-g -fsanitize=address,undefined -fno-sanitize-recover=all -DRF_ECHO_CHECKS)
fi

compile() { nice clang++ "${flags[@]}" "$@"; }
# Four files at a time, unless JOBS says otherwise.
running=0
while IFS= read -r file; do
  compile -c "$file" -o "$work/$(echo "${file#"$target"/}" | tr / _).o" &
  running=$((running + 1))
  if [ $((running % ${JOBS:-4})) = 0 ]; then wait; fi
done < <(find "$target/webrtc" -name '*.cc')
wait
compile -c "$target/echo.cc" -o "$work/ours.o"
# The same file once more under other names, with the settings AEC3 comes with.
names=(-Drf_echo=stock_echo -Drf_echo_create=stock_create -Drf_echo_destroy=stock_destroy
  -Drf_echo_process=stock_process -Drf_echo_get_stats=stock_get_stats)
compile -c "$target/echo.cc" -o "$work/stock.o" -DRF_ECHO_STOCK "${names[@]}"
compile "$here/check.cc" "$work"/*.o -o "$work/check"
TMPDIR="$work" nice "$work/check"

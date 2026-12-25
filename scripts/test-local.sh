#!/bin/bash
# Runs the tests with the Command Line Tools alone: each suite in a process of
# its own, inside a copy of the app, where Xcode would host them all in one.
#
#   scripts/test-local.sh                              everything, two minutes or so
#   scripts/test-local.sh ThemeDefaultTests S3Tests    those suites
#   QUIET=1 scripts/test-local.sh                      while somebody uses this Mac
#
# Every suite brings the app's main window up, more than a hundred times in a full
# run, each time with the keyboard. QUIET leaves the app out, and with it the suites
# that need it or a window of their own.
#
# JOBS is how many run at once (6 unless set). The copies of the app have bundle
# ids of their own, so its real settings are left alone, and theirs are gone
# again afterwards. What each suite printed stays in build/tests/logs.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
jobs="${JOBS:-6}"
sdk="${TERMSTEAD_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk}"
testing=/Library/Developer/CommandLineTools/Library/Developer
work="$root/build/tests"
logs="$work/logs"
app_name="$(sed -n 's/^ *APP_NAME: &name //p' project.yml)"

# The settings of the copies, so that every run starts as a first launch does,
# and those of single tests. Removing them leaves an empty file of each among the
# user's own, so these go by name: a test's, and a UUID. macOS may write the last
# of them only after the run is over; the next run takes those.
forget_settings() {
  local n id='[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}'
  local names='termstead-[a-z-]+|sb-storage|local-files|(workspace|inspector)-restore'
  names+='|FileSearchRoutingTests|TransferNotificationTests'
  for n in $(seq "$jobs"); do defaults delete "dev.termstead.tests$n" >/dev/null 2>&1 || true; done
  find -E "$HOME/Library/Preferences" -maxdepth 1 -type f \
       -regex ".*/(dev\.termstead\.tests[0-9]+|($names)[-.]$id)\.plist" -delete
}
forget_settings
trap forget_settings EXIT

TERMSTEAD_OUT="$work" TERMSTEAD_BUNDLE_ID=dev.termstead.tests scripts/build-local.sh
swift build --build-tests --sdk "$sdk"
bundle="$(swift build --show-bin-path --sdk "$sdk")/TermsteadTests.xctest/Contents/MacOS/TermsteadTests"
swiftc -parse-as-library -sdk "$sdk" -target "$(uname -m)-apple-macos14.0" -F "$testing/Frameworks" \
       -Xlinker -rpath -Xlinker "$testing/Frameworks" -Xlinker -rpath -Xlinker "$testing/usr/lib" \
       -o "$work/host" scripts/test-host.swift

for n in $(seq "$jobs"); do
  copy="$work/$n/$app_name.app"
  rm -rf "$copy"
  mkdir -p "$work/$n"
  cp -cR "$work/$app_name.app" "$copy"
  cp "$work/host" "$copy/Contents/MacOS/$app_name"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier dev.termstead.tests$n" \
                          -c "Add :LSUIElement bool true" "$copy/Contents/Info.plist"
  codesign --force --sign - "$copy" 2>/dev/null
done

# macOS has `timeout` from some version on; without it a hung suite hangs the run.
limit=()
if command -v timeout >/dev/null; then limit=(timeout -k 5 150); fi
run() { # <copy> <arguments…>
  local copy="$1"; shift
  TEST_BUNDLE="$bundle" XCTestBundlePath="$bundle" ${limit[@]+"${limit[@]}"} \
    "$work/$copy/$app_name.app/Contents/MacOS/$app_name" --testing-library swift-testing "$@" </dev/null 2>&1
}

rm -rf "$logs" "$work/taken"
mkdir -p "$logs" "$work/taken"
QUIET=1 run 1 --list-tests > "$work/list" || true
# One entry per suite; per test for the suite that takes minutes by itself.
entries="$(sed -nE -e 's/^TermsteadTests\.(ConnectionIntegrationTests\/[A-Za-z0-9_]+).*/\1/p' \
                   -e 's/^TermsteadTests\.([A-Za-z0-9_]+)\/.*/\1/p' "$work/list" | sort -u)"
if [ $# -gt 0 ]; then
  entries="$(for name in "$@"; do grep -E "^$name(/|$)" <<< "$entries" || echo "no suite named $name" >&2; done)"
fi
if [ -n "${QUIET:-}" ]; then
  left_out=""
  loud="$(grep -lE 'WindowReader|NSWindow\(|NSPanel\(|orderFront|makeKey|NSAlert|NSApp\.' Tests/*.swift)"
  for suite in $(cut -d/ -f1 <<< "$entries" | sort -u); do
    file="$(grep -lE "(struct|class|enum|actor) $suite( |:|$)" Tests/*.swift | head -1)"
    if grep -qxF "$file" <<< "$loud"; then
      entries="$(grep -vE "^$suite(/|$)" <<< "$entries" || true)"
      left_out+=" $suite"
    fi
  done
fi
# The slow ones first, as the last run timed them, so that none is left for the
# end alone. New ones go before all.
touch "$work/times"
while read -r entry; do
  echo "$(awk -v entry="$entry" '$2 == entry { found = $1 } END { print (found == "" ? 999 : found) }' "$work/times") $entry"
done <<< "$entries" | sort -rn | cut -d' ' -f2 > "$work/queue"

worker() { # <copy>
  local entry log began
  while read -r entry; do
    mkdir "$work/taken/${entry//\//.}" 2>/dev/null || continue
    log="$logs/${entry//\//.}.log"
    began=$SECONDS
    case "$entry" in
      */*) run "$1" --filter "^TermsteadTests\.$entry\(" > "$log" || true ;;
      *)   run "$1" --filter "^TermsteadTests\.$entry/" > "$log" || true ;;
    esac
    grep -q "Test run with" "$log" || echo "✘ Test $entry did not finish: $(tail -1 "$log") failed after it stopped" >> "$log"
    echo "$((SECONDS - began)) $entry" >> "$work/times.new"
  done < "$work/queue"
}
rm -f "$work/times.new"
for n in $(seq "$jobs"); do worker "$n" & done
wait
# Kept for the suites this run left out.
{ cat "$work/times"; cat "$work/times.new" 2>/dev/null || true; } |
  awk '{ last[$2] = $1 } END { for (name in last) print last[name], name }' > "$work/times.all"
mv "$work/times.all" "$work/times"

count() { cat "$logs"/*.log | grep -cE "$1" || true; }
failed="$(cat "$logs"/*.log | grep -E '^✘ Test .* failed after' | grep -v '^✘ Test run with' || true)"
echo "$(( $(count '^✔ Test ') - $(count '^✔ Test (run with|case)') )) passed," \
     "$(count '^[^ ]+ Test .* skipped') skipped," \
     "$(grep -c . <<< "$failed" || true) failed in ${SECONDS} s"
if [ -n "${left_out:-}" ]; then echo "left out, as they need a window:$left_out"; fi
if [ -n "$failed" ]; then
  echo "$failed"
  grep -hE "recorded an issue" "$logs"/*.log || true
  exit 1
fi

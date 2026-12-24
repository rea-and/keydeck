#!/bin/zsh
# Runs one main Mac and two receivers on this machine and checks pairing, switching, clipboard,
# reconnecting and unpairing. Uses the debug build, which fakes all effects on the real system.
# Usage: scripts/rehearse.sh [folder for screenshots]
# Set APPEARANCE=light for light screenshots on a Mac in dark mode.
set -uo pipefail
cd "${0:a:h}/.."
app="$PWD/build/debug/Build/Products/Debug/Keydeck.app"
shots=${1:-}
work=$(mktemp -d)
# A suffix keeps several rehearsals apart, so they can run at the same time.
main=Studio${SUFFIX:-}; book=MacBook${SUFFIX:-}; mini=Mini${SUFFIX:-}
receivers=($book $mini)
failures=0

cat > $work/tool.swift <<'SWIFT'
import AppKit
let a = CommandLine.arguments
switch a[1] {
case "tell": DistributedNotificationCenter.default().postNotificationName(.init("keydeck.rehearsal.\(a[2])"), object: a[3], userInfo: nil, deliverImmediately: true)
case "copy":
    let board = NSPasteboard(name: .init("keydeck.rehearsal.\(a[2])"))
    board.clearContents(); board.setString(a[3], forType: .string)
case "paste": print(NSPasteboard(name: .init("keydeck.rehearsal.\(a[2])")).string(forType: .string) ?? "")
case "window":
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]]
    func area(_ window: [String: Any]) -> Double {
        let bounds = window[kCGWindowBounds as String] as! [String: Any]
        return (bounds["Width"] as! Double) * (bounds["Height"] as! Double)
    }
    let own = list.filter { ($0[kCGWindowOwnerPID as String] as? Int) == Int(a[2]) && $0[kCGWindowLayer as String] as? Int == 0 }
    if let window = own.max(by: { area($0) < area($1) }) { print(window[kCGWindowNumber as String]!) }
case "captures":
    // Whether any of these processes has an event tap.
    var count: UInt32 = 0
    CGGetEventTapList(0, nil, &count)
    var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
    CGGetEventTapList(count, &taps, &count)
    let pids = Set(a.dropFirst(2).compactMap { pid_t($0) })
    exit(taps.prefix(Int(count)).contains { pids.contains($0.tappingProcess) } ? 0 : 1)
default: break
}
SWIFT
swiftc -o $work/tool $work/tool.swift || exit 1
typeset -A pids
# Width and height in points, then in millimetres: a wide monitor, a laptop and a desktop monitor.
typeset -A displays=($main "3440 1440 800 335" $book "1512 982 302 196" $mini "1920 1080 531 299")
appearance=()
[[ ${APPEARANCE:-} == light ]] && appearance=(-NSRequiresAquaSystemAppearance YES)

launch() {
  "$app/Contents/MacOS/Keydeck" $appearance >> $work/$1.log 2>&1 &
  pids[$1]="${!}"
}
# Must never happen: these copies would take over the real mouse and keyboard.
stop_if_capturing() {
  $work/tool captures $pids || return 0
  echo "STOPPED: a rehearsal copy is capturing real input"; exit 2
}
run() { KEYDECK_PROFILE=$1 KEYDECK_DISPLAY=$displays[$1] launch $1 }
tell() { $work/tool tell $1 "$2" }
logs() { cat $work/$1.log }
shot() { [[ -n $shots ]] && screencapture -x -o -l "$($work/tool window ${pids[$1]})" "$shots/$2.png" }
# Retries until the command succeeds, for up to 8 seconds.
check() {
  local what=$1; shift
  for _ in {1..40}; do if eval "$@"; then echo "ok    $what"; return 0; fi; sleep 0.2; done
  echo "FAIL  $what"; ((failures++))
  return 1
}
report() {
  [[ $failures == 0 ]] && echo "All checks passed" || { echo "$failures failed"; for n in $main $receivers; do echo "--- $n"; logs $n; done }
  exit $failures
}
forget() {
  defaults delete com.rea-and.keydeck.$1 2>/dev/null
  security delete-generic-password -s com.rea-and.keydeck.$1 >/dev/null 2>&1
}
finish() {
  for pid in $pids; do kill $pid 2>/dev/null; done
  for name in $main $receivers; do forget $name; done
  rm -rf $work
}
trap finish EXIT
# Also clean up when stopped early, so no copy is left running.
trap 'exit 130' INT TERM HUP

# Always photograph the default window size.
defaults delete com.rea-and.keydeck.debug "NSWindow Frame Main" 2>/dev/null
for name in $main $receivers; do forget $name; $work/tool copy $name "empty"; run $name; done
sleep 1.5; shot $main welcome
tell $main "role main"; for name in $receivers; do tell $name "role receiver"; done
sleep 2; stop_if_capturing
for name in $receivers; do
  tell $main "pair $name"; sleep 1
  [[ $name == $book ]] && { shot $main pairing; shot $name pairing-receiver }
  tell $main confirm; tell $name confirm
  check "$name pairs and connects" "logs $main | grep -q 'Connected to $name'" || report
done
tell $main "left $mini"; sleep 0.8; shot $main screens; shot $book receiver
[[ -n $shots ]] && for page in shortcuts general activity; do tell $main "page $page"; sleep 0.4; shot $main $page; done

for round in {1..4}; do
  $work/tool copy $main "out $round"; tell $main "jump $book"
  check "round $round: clipboard follows to $book" "[[ \$($work/tool paste $book) == 'out $round' ]]"
  $work/tool copy $book "back $round"; tell $main "jump $mini"
  check "round $round: clipboard goes on to $mini" "[[ \$($work/tool paste $mini) == 'back $round' ]]"
  check "round $round: clipboard comes back to $main" "[[ \$($work/tool paste $main) == 'back $round' ]]"
  tell $main home; sleep 0.2
  $work/tool copy $book "late $round"
  check "round $round: a late copy still arrives" "[[ \$($work/tool paste $main) == 'late $round' ]]" || true
done
stop_if_capturing
tell $main lock
check "receivers lock with $main" "logs $book | grep -q 'Locking' && logs $mini | grep -q 'Locking'"

kill ${pids[$mini]}; check "$main notices $mini is gone" "logs $main | grep -q 'Disconnected from $mini'"
run $mini; check "$mini reconnects after a restart" "[[ \$(logs $main | grep -c 'Connected to $mini') == 2 ]]"
kill -STOP ${pids[$book]}; check "$main notices $book is frozen" "logs $main | grep -q '$book stopped answering'"
kill -CONT ${pids[$book]}; check "$book reconnects" "[[ \$(logs $main | grep -c 'Connected to $book') == 2 ]]"
tell $main "unpair $book"; check "unpairing reaches $book" "logs $book | grep -q 'removed the pairing'"
report

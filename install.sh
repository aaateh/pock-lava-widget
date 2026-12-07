#!/bin/zsh
# Build + install Lava.pock widget for Pock (Touch Bar) — «Лава-лампа».
# Toolchain: swiftc (CLT only). PockKit import is provided by a compile-time
# shim module (PockKitShim.swift); at runtime the REAL PockKit.framework
# (copied from the installed Dock.pock) is embedded in this bundle.
#
# Safety:
#   • tests run BEFORE anything is installed (GATE: a failed test aborts
#     the whole install, prefs untouched);
#   • prefs are backed up ONCE ([ -f ] guard);
#   • the widget is inserted into CurrentItems right AFTER
#     local.pock.practice (fallback: right BEFORE local.pock.stats; if
#     neither exists: at the END, with an explicit warning) — idempotently,
#     never duplicated; the new order is verified BEFORE it is written and
#     again after (a missing anchor once silently pushed a widget to the
#     end of the bar);
#   • NO_RESTART=1 skips the Pock restart AND the defaults reorder: build +
#     tests + bundle copy only.
#   • SKIP_START=1 does the full install but never STARTS Pock: the caller
#     guarantees the single restart (joint install of several widgets).
#   • BUILD_ONLY=1 runs the gates and packages the bundle, then stops:
#     nothing is installed, Pock settings are not even read.
# CRITICAL: the panel order is written ONLY while Pock is stopped (a live
# Pock rewrites the order on exit): pkill → defaults import → open.
set -e
cd "$(dirname "$0")"

SRC="$HOME/Library/Application Support/Pock/Widgets/Dock.pock/Contents/Frameworks"
W="$HOME/Library/Application Support/Pock/Widgets"
WIDGET_ID="local.pock.lava"
PRIMARY_ANCHOR="local.pock.practice"    # lava goes right AFTER it
FALLBACK_ANCHOR="local.pock.stats"      # …or right BEFORE it
BACKUP="$(pwd)/backup-pock-prefs.plist"
mkdir -p objs build

# CurrentItems helpers: "plan" prints what WOULD happen (no write, exit 2 if
# the verification fails), "apply" recomputes on the stopped Pock, verifies
# and writes. One code path for both, so the plan cannot drift from the write.
read -r -d '' REORDER_PY <<'PY' || true
import plistlib, subprocess, sys, tempfile, os
mode, widget, primary, fallback = sys.argv[1:5]
domain = "com.pigigaldi.pock"
key = "NSTouchBarConfig: PockTouchBarController"

def load():
    raw = subprocess.run(["defaults", "export", domain, "-"], capture_output=True).stdout
    return plistlib.loads(raw)

def plan(items):
    items = list(items)
    if widget in items:
        items.remove(widget)
    if primary in items:
        items.insert(items.index(primary) + 1, widget); where = "after " + primary
    elif fallback in items:
        items.insert(items.index(fallback), widget); where = "before " + fallback
    else:
        items.append(widget); where = "END"
    # Verify the result BEFORE anything is written.
    if primary in items:
        i = items.index(primary)
        ok = i + 1 < len(items) and items[i + 1] == widget
    elif fallback in items:
        i = items.index(fallback)
        ok = i > 0 and items[i - 1] == widget
    else:
        ok = items[-1] == widget
    return items, where, ok

d = load()
items = d.get(key, {}).get("CurrentItems", [])
print("current order:", items)
if not items:
    print("ERROR: no CurrentItems in Pock prefs — is Pock installed and set up?"); sys.exit(2)
new, where, ok = plan(items)
if not ok:
    print(f"VERIFY FAILED: {widget} is not at its anchor position in the plan — nothing written"); sys.exit(2)
if where == "END":
    print(f"WARNING: neither {primary} nor {fallback} is in the panel — {widget} is appended at the END; move it in Pock settings")
print(f"plan: {widget} {where}")
print("order now:", new)
if mode == "plan":
    print("PLAN OK" if ok else "PLAN BROKEN"); sys.exit(0)
if new == items:
    print("already in place, nothing to write"); sys.exit(0)
d.setdefault(key, {})["CurrentItems"] = new
fd, tmp = tempfile.mkstemp(suffix=".plist")
os.close(fd)
with open(tmp, "wb") as f:
    plistlib.dump(d, f)
subprocess.run(["defaults", "import", domain, tmp], check=True)
os.unlink(tmp)
print("defaults updated")
PY

# Read-back check after the write: the saved order must have lava at its anchor.
read -r -d '' VERIFY_PY <<'PY' || true
import plistlib, subprocess, sys
widget, primary, fallback = sys.argv[1:4]
raw = subprocess.run(["defaults", "export", "com.pigigaldi.pock", "-"], capture_output=True).stdout
items = plistlib.loads(raw).get("NSTouchBarConfig: PockTouchBarController", {}).get("CurrentItems", [])
print("saved order:", items)
if primary in items:
    i = items.index(primary); ok = i + 1 < len(items) and items[i + 1] == widget
elif fallback in items:
    i = items.index(fallback); ok = i > 0 and items[i - 1] == widget
else:
    ok = bool(items) and items[-1] == widget
if not ok:
    print(f"POST-CHECK FAILED: {widget} did not land at its anchor — restore prefs from the backup"); sys.exit(2)
print("POST-CHECK OK")
PY

echo "== 1. compile PockKit shim module (import stub) =="
mkdir -p build/PockKit.framework/Modules/PockKit.swiftmodule
swiftc -swift-version 5 -target x86_64-apple-macos10.15 -module-name PockKit \
  -parse-as-library -emit-module \
  -emit-module-path build/PockKit.framework/Modules/PockKit.swiftmodule/x86_64.swiftmodule \
  PockKitShim.swift || { echo "SHIM MODULE FAILED"; exit 1; }

echo "== 2. compile widget =="
swiftc -swift-version 5 -target x86_64-apple-macos10.15 -module-name Lava -parse-as-library \
  -whole-module-optimization \
  -F build -framework PockKit \
  -emit-object -o objs/LavaWidget.o \
  Sources/LavaScene.swift Sources/LavaRenderer.swift Sources/LavaWidget.swift || { echo "COMPILE FAILED"; exit 1; }

echo "== 3. link bundle binary =="
if swiftc -target x86_64-apple-macos10.15 -o build/Lava objs/LavaWidget.o \
     "$SRC/PockKit.framework/Versions/A/PockKit" "$SRC/TinyConstraints.framework/Versions/A/TinyConstraints" \
     -Xlinker -bundle -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" 2> build/link.log; then
  grep -vE "auto-linked" build/link.log | head -5 || true
else
  head -20 build/link.log
  echo "LINK FAILED"; exit 1
fi
otool -h build/Lava | grep -q "        8  " || { echo "filetype check failed"; exit 1; }
otool -L build/Lava | grep -E "PockKit|TinyConstraints|swift" | head -8

echo "== 4. build + run tests (GATE: nothing is installed on failure) =="
swiftc -swift-version 5 -O -target x86_64-apple-macos10.15 -o build/lavatest \
  Sources/LavaScene.swift Sources/LavaRenderer.swift Tests/main.swift || { echo "TEST BUILD FAILED"; exit 1; }
set +e
./build/lavatest > build/test.log 2>&1
test_status=$?
set -e
grep -E "^(LAVA TESTS|FAIL|render:)" build/test.log || true
# Both conditions matter: exit 0 AND a real "ALL GREEN" line with a sane
# number of checks (an empty or stub test binary must not pass the gate).
if [ "$test_status" -ne 0 ] || ! grep -q "LAVA TESTS: 248 checks, ALL GREEN" build/test.log; then
  echo "TESTS FAILED — install aborted, prefs untouched (details: build/test.log)"
  tail -n 25 build/test.log
  exit 1
fi

# Privacy gate: the widget sources are shared as-is — no local usernames,
# no absolute home paths. (Binaries and the prefs backup are not sources.)
# The patterns are split so this gate does not match its own text.
PRIVACY_USER="ilya""art|Ил""ья|Вайб""кодинг"
PRIVACY_PATH="/Users""/"
if grep -rnIiE --exclude-dir=__pycache__ "$PRIVACY_USER" Sources Tests install.sh README.md CREDITS.txt PockKitShim.swift 2>/dev/null; then
  echo "PRIVACY GATE FAILED — a local username is in the sources"; exit 1
fi
if grep -rnI --exclude-dir=__pycache__ -E "$PRIVACY_PATH" Sources Tests install.sh README.md CREDITS.txt PockKitShim.swift 2>/dev/null; then
  echo "PRIVACY GATE FAILED — an absolute home path is in the sources"; exit 1
fi

echo "== 4b. widget lifecycle test (the REAL widget object, linked with the real PockKit) =="
swiftc -swift-version 5 -target x86_64-apple-macos10.15 -F build -framework PockKit \
  -emit-object -o objs/lavacycletest.o Tests/lifecycle/main.swift 2> build/cycle-build.log \
  && swiftc -target x86_64-apple-macos10.15 -o build/lavacycletest objs/lavacycletest.o objs/LavaWidget.o \
     "$SRC/PockKit.framework/Versions/A/PockKit" "$SRC/TinyConstraints.framework/Versions/A/TinyConstraints" \
     -Xlinker -rpath -Xlinker "$SRC" 2>> build/cycle-build.log \
  || { grep -E "error" build/cycle-build.log | head -10; echo "LIFECYCLE TEST BUILD FAILED"; exit 1; }
if ! ./build/lavacycletest > build/cycle.log 2>&1; then
  grep -E "^FAIL|Terminating|fatal|LAVA " build/cycle.log | head -20
  echo "LIFECYCLE TESTS FAILED — install aborted, prefs untouched (details: build/cycle.log)"
  exit 1
fi
tail -1 build/cycle.log
grep -q "LAVA LIFECYCLE TESTS: 60 checks, ALL GREEN" build/cycle.log || { echo "LIFECYCLE TESTS: no green summary — install aborted"; exit 1; }
# The lifecycle test wipes its own defaults domain before exiting, but
# cfprefsd flushes that now-empty domain to disk once the process is gone
# (a second or more later). Wait for the leftover and drop it.
for i in 1 2 3 4 5 6 7 8 9 10; do
  if [ -f "$HOME/Library/Preferences/lavacycletest.plist" ]; then
    sleep 1
    rm -f "$HOME/Library/Preferences/lavacycletest.plist"
    break
  fi
  sleep 1
done
rm -f "$HOME/Library/Preferences/lavacycletest.plist"

echo "== 5. package Lava.pock =="
rm -rf build/Lava.pock
mkdir -p build/Lava.pock/Contents/MacOS build/Lava.pock/Contents/Resources build/Lava.pock/Contents/Frameworks
cat > build/Lava.pock/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleExecutable</key><string>Lava</string>
	<key>CFBundleIdentifier</key><string>local.pock.lava</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>Lava</string>
	<key>CFBundlePackageType</key><string>BNDL</string>
	<key>CFBundleShortVersionString</key><string>1.0.0</string>
	<key>CFBundleSupportedPlatforms</key>
	<array><string>MacOSX</string></array>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSMinimumSystemVersion</key><string>10.15</string>
	<key>NSPrincipalClass</key><string>Lava.LavaWidget</string>
	<key>PKWidgetAuthor</key><string>aaateh</string>
</dict>
</plist>
PLIST
cp build/Lava build/Lava.pock/Contents/MacOS/Lava
cp -R "$SRC/PockKit.framework" build/Lava.pock/Contents/Frameworks/
cp -R "$SRC/TinyConstraints.framework" build/Lava.pock/Contents/Frameworks/
codesign --force --deep -s - build/Lava.pock >/dev/null 2>&1
echo "signed: $(codesign -dv build/Lava.pock 2>&1 | grep -m1 Identifier)"

if [ "${BUILD_ONLY:-0}" = "1" ]; then
  echo "BUILD_ONLY: bundle built, tests green, NOTHING installed — Pock and its settings untouched."
  exit 0
fi

echo "== 6. panel order (skipped by NO_RESTART) =="
if [ "${NO_RESTART:-0}" = "1" ]; then
  # NO_RESTART never touches the order: say honestly whether the widget is
  # in it — a bare bundle copy puts nothing on the bar.
  if defaults export com.pigigaldi.pock - 2>/dev/null | grep -q "<string>${WIDGET_ID}</string>"; then
    echo "NO_RESTART: skipping Pock restart and defaults reorder (${WIDGET_ID} is already in the panel order)"
  else
    echo "NO_RESTART: skipping Pock restart and defaults reorder"
    echo "WARNING: ${WIDGET_ID} is NOT in the panel order — it appears on the bar only after a full install (./install.sh without NO_RESTART)"
  fi
else
  # Dry run WHILE Pock still runs: a broken plan (or no CurrentItems at all)
  # aborts here — no pkill, no backup, no defaults write.
  if ! python3 -c "$REORDER_PY" plan "$WIDGET_ID" "$PRIMARY_ANCHOR" "$FALLBACK_ANCHOR"; then
    echo "ORDER PLAN FAILED — widget NOT installed, prefs NOT modified (Pock left running)"
    exit 1
  fi
  pkill -x Pock 2>/dev/null || true
  sleep 2
  # Keep the FIRST backup: a repeated install must not overwrite the original
  # (pre-widget) prefs with ones that already contain the widget.
  if [ -f "$BACKUP" ]; then
    echo "backup already exists, kept untouched: $BACKUP"
  else
    defaults export com.pigigaldi.pock "$BACKUP"
    echo "backup saved: $BACKUP"
  fi
  # Recompute on the STOPPED Pock (its exit may have rewritten the order),
  # verify the plan, write, then read the saved order back and verify again.
  python3 -c "$REORDER_PY" apply "$WIDGET_ID" "$PRIMARY_ANCHOR" "$FALLBACK_ANCHOR" || { echo "REORDER FAILED — restore prefs: defaults import com.pigigaldi.pock $BACKUP (with Pock stopped), then open -a Pock"; exit 1; }
  python3 -c "$VERIFY_PY" "$WIDGET_ID" "$PRIMARY_ANCHOR" "$FALLBACK_ANCHOR" || { echo "POST-CHECK FAILED — restore prefs: defaults import com.pigigaldi.pock $BACKUP (with Pock stopped), then open -a Pock"; exit 1; }
fi

echo "== 7. install widget =="
mkdir -p "$W"
rm -rf "$W/Lava.pock"
cp -R build/Lava.pock "$W/Lava.pock"
echo "installed: $W/Lava.pock"

echo "== 8. start Pock =="
if [ "${NO_RESTART:-0}" = "1" ]; then
  echo "NO_RESTART: Pock not restarted; the panel order was not touched"
elif [ "${SKIP_START:-0}" = "1" ]; then
  echo "SKIP_START: Pock not started — the caller starts it (one restart for all widgets)"
else
  open -a Pock
  sleep 6
  pgrep -lx Pock && echo "POCK RUNNING" || echo "WARNING: Pock is not running (check manually: open -a Pock)"
fi

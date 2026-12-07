#!/usr/bin/env python3
"""Runs the reorder / verify logic embedded in install.sh against a TEMPORARY
preferences domain (never against the real Pock prefs) and checks every
anchor scenario. Cleans the temp domain up afterwards."""
import plistlib, re, subprocess, sys, tempfile, os

install_sh = sys.argv[1]
domain = "local.pock.lava.selftest"
text = open(install_sh, encoding="utf-8").read()

def block(name):
    m = re.search(r"read -r -d '' %s <<'PY' \|\| true\n(.*?)\nPY\n" % name, text, re.S)
    assert m, "script block not found: " + name
    return m.group(1).replace("com.pigigaldi.pock", domain)

reorder, verify = block("REORDER_PY"), block("VERIFY_PY")
W, P, S = "local.pock.lava", "local.pock.practice", "local.pock.stats"
SPACE = "NSTouchBarItemIdentifierFlexibleSpace"

def run(code, *args):
    r = subprocess.run(["python3", "-c", code, *args], capture_output=True, text=True)
    return r.returncode, (r.stdout + r.stderr).strip().splitlines()

def set_order(items, with_config=True):
    subprocess.run(["defaults", "delete", domain], capture_output=True)
    if items is None:
        return
    d = {"AppleLanguages": ["ru"]}
    if with_config:
        d["NSTouchBarConfig: PockTouchBarController"] = {"CurrentItems": items, "Other": 1}
    fd, tmp = tempfile.mkstemp(suffix=".plist"); os.close(fd)
    with open(tmp, "wb") as f:
        plistlib.dump(d, f)
    subprocess.run(["defaults", "import", domain, tmp], check=True)
    os.unlink(tmp)

def order():
    raw = subprocess.run(["defaults", "export", domain, "-"], capture_output=True).stdout
    return plistlib.loads(raw).get("NSTouchBarConfig: PockTouchBarController", {}).get("CurrentItems", [])

results = []
def case(name, ok, detail=""):
    results.append(ok)
    print(("PASS" if ok else "FAIL") + f": {name}" + (f" — {detail}" if detail and not ok else ""))

# A: the real panel order as it is now → right after practice.
base = ["local.pock.clipboard", "com.pigigaldi.pock.Dock", SPACE, "com.pigigaldi.pock.NowPlaying", SPACE, SPACE,
        "local.pock.openchamber", P, S, "local.pock.batterydate"]
wanted = base[:8] + [W] + base[8:]          # …, practice, lava, stats, …
set_order(base)
code, out = run(reorder, "plan", W, P, S)
case("A1 plan on the current real order: OK, says 'after local.pock.practice'", code == 0 and "plan: local.pock.lava after local.pock.practice" in out, "\n".join(out))
case("A2 plan does not write", order() == base)
code, out = run(reorder, "apply", W, P, S)
case("A3 apply inserts lava right AFTER practice", code == 0 and order() == wanted, str(order()))
code, out = run(verify, W, P, S)
case("A4 post-check OK", code == 0 and "POST-CHECK OK" in out)
code, out = run(reorder, "apply", W, P, S)
case("A5 idempotent: second apply writes nothing ('already in place')", code == 0 and "already in place, nothing to write" in out and order() == wanted)
raw_before = subprocess.run(["defaults", "export", domain, "-"], capture_output=True).stdout
run(reorder, "apply", W, P, S)
case("A6 untouched prefs are byte-identical after a no-op apply",
     subprocess.run(["defaults", "export", domain, "-"], capture_output=True).stdout == raw_before)

# B: no practice → before stats.
set_order(["local.pock.clipboard", S, "local.pock.batterydate"])
code, out = run(reorder, "plan", W, P, S)
case("B1 no practice: plan says 'before local.pock.stats'", code == 0 and any("before local.pock.stats" in l for l in out), "\n".join(out))
code, _ = run(reorder, "apply", W, P, S)
case("B2 lava lands right BEFORE stats", code == 0 and order() == ["local.pock.clipboard", W, S, "local.pock.batterydate"], str(order()))
code, out = run(verify, W, P, S)
case("B3 post-check OK on the fallback anchor", code == 0)

# C: neither anchor → END with an explicit warning.
set_order(["local.pock.clipboard", "com.pigigaldi.pock.Dock"])
code, out = run(reorder, "plan", W, P, S)
case("C1 no anchors: plan is 'END' with an explicit WARNING", code == 0 and "plan: local.pock.lava END" in out and any("WARNING" in l for l in out))
code, _ = run(reorder, "apply", W, P, S)
case("C2 lava appended at the END", code == 0 and order() == ["local.pock.clipboard", "com.pigigaldi.pock.Dock", W], str(order()))
code, out = run(verify, W, P, S)
case("C3 post-check OK (last item)", code == 0)

# D: the old bug — lava sitting elsewhere while practice exists → moved after practice.
set_order(base + [W])
code, _ = run(reorder, "apply", W, P, S)
case("D1 lava at the END (old bug) is moved right after practice", code == 0 and order() == wanted, str(order()))
set_order(base[:7] + [W] + base[7:])             # lava right BEFORE practice
code, _ = run(reorder, "apply", W, P, S)
case("D2 lava on the wrong side of practice (before it) is moved after it", code == 0 and order() == wanted, str(order()))
set_order(base[:7] + [W, S, P] + base[9:])       # lava far from practice, stats before it
code, _ = run(reorder, "apply", W, P, S)
case("D3 lava lost in the middle is moved right after practice (stats stays before it)",
     code == 0 and order() == base[:7] + [S, P, W] + base[9:], str(order()))
set_order(wanted)
code, out = run(reorder, "apply", W, P, S)
case("D4 lava already right after practice: no write", code == 0 and "already in place, nothing to write" in out and order() == wanted)

# E: no CurrentItems at all → abort before anything is touched.
set_order(None)
code, out = run(reorder, "plan", W, P, S)
case("E1 empty prefs: plan aborts (exit 2), nothing written", code == 2 and order() == [])

# F: other keys in the domain survive the write.
set_order(base); run(reorder, "apply", W, P, S)
raw = plistlib.loads(subprocess.run(["defaults", "export", domain, "-"], capture_output=True).stdout)
case("F1 unrelated keys survive the reorder (AppleLanguages, Other)", raw.get("AppleLanguages") == ["ru"] and raw["NSTouchBarConfig: PockTouchBarController"].get("Other") == 1)

subprocess.run(["defaults", "delete", domain], capture_output=True)
# cfprefsd may leave an empty plist behind: remove the file of the temp domain too.
for leftover in [os.path.expanduser(f"~/Library/Preferences/{domain}.plist")]:
    if os.path.exists(leftover):
        os.unlink(leftover)
gone = subprocess.run(["defaults", "read", domain], capture_output=True).returncode != 0 and not os.path.exists(os.path.expanduser(f"~/Library/Preferences/{domain}.plist"))
print(f"REORDER TESTS: {sum(results)}/{len(results)} passed; temp domain removed: {gone}")
sys.exit(0 if all(results) and gone else 2)

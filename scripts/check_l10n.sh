#!/usr/bin/env bash
# Bilingual check: every Chinese interface string the code uses must have an English entry.
#   bash scripts/check_l10n.sh            -> build once with string extraction, then compare against en.lproj
#   ECHOWISE_NO_SANDBOX=1                 -> skip SwiftPM's manifest sandbox (needed inside a sandbox, e.g. an agent)
#   L10N_BUILD_DIR=/path                  -> scratch build folder (default /tmp/echowise-l10n)
# Exits 1 and lists the missing keys (ready to paste into Localization/en.lproj/Localizable.strings) when any is
# missing, or when a .strings file does not parse. Keys are the Chinese source strings (String(localized:), Text("…")).
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD="${L10N_BUILD_DIR:-/tmp/echowise-l10n}"
OUT="$(mktemp -d /tmp/echowise-strings.XXXXXX)"
trap 'rm -rf "$OUT"' EXIT
SANDBOX=(); [[ "${ECHOWISE_NO_SANDBOX:-}" == 1 ]] && SANDBOX=(--disable-sandbox)

for f in Localization/*.lproj/Localizable.strings; do plutil -lint -s "$f" || { echo "✗ $f does not parse"; exit 1; }; done

# Extraction only writes .stringsdata for files that compile, so start from a clean build folder.
rm -rf "$BUILD"
echo "Extracting strings (clean build in $BUILD)…"
if ! swift build ${SANDBOX[@]+"${SANDBOX[@]}"} --scratch-path "$BUILD" \
  -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$OUT" >"$OUT/build.log" 2>&1; then
  echo "✗ the build failed; last lines of the build log:"
  grep -E "error:" "$OUT/build.log" | head -20 || true
  tail -30 "$OUT/build.log"
  exit 1
fi

python3 - "$OUT" Localization/en.lproj/Localizable.strings <<'PY'
import glob, json, plistlib, re, subprocess, sys
out, table = sys.argv[1], sys.argv[2]
keys = set()
for f in glob.glob(out + "/*.stringsdata"):
    for entries in json.load(open(f, encoding="utf-8")).get("tables", {}).values():
        keys.update(e["key"] for e in entries)
if not keys:
    sys.exit("✗ no strings were extracted; the build may have failed")
en = plistlib.loads(subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", table]))
chinese = re.compile(r"[\u3000-\u303f\u4e00-\u9fff\uff00-\uffef]")
missing = sorted(k for k in keys if chinese.search(k) and k not in en)
empty = sorted(k for k, v in en.items() if chinese.search(k) and not str(v).strip())
print(f"{len(keys)} strings in the code, {len(en)} in en.lproj")
if empty:
    print(f"✗ {len(empty)} empty English entries:")
    for k in empty: print("  " + json.dumps(k, ensure_ascii=False))
if missing:
    print(f"✗ {len(missing)} Chinese strings have no English entry. Add to {table}:")
    for k in missing: print(f'{json.dumps(k, ensure_ascii=False)} = "";')
if missing or empty: sys.exit(1)
print("✓ every Chinese string has an English entry")
PY

#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OMARCHY_VALIDATOR="${OMARCHY_VALIDATOR:-/Users/medhatmohammed/Projects/omarchy/bin/omarchy-plugin-validate}"

pass() { printf "\033[32m[PASS]\033[0m %s\n" "$*"; }
fail() { printf "\033[31m[FAIL]\033[0m %s\n" "$*" >&2; exit 1; }

echo "==> Validating OmaLink plugin at $REPO_ROOT"

# 1. Run official Omarchy 4.6 plugin validator when present
if [[ -x "$OMARCHY_VALIDATOR" ]]; then
  "$OMARCHY_VALIDATOR" "$REPO_ROOT" || fail "omarchy-plugin-validate failed"
  pass "omarchy-plugin-validate passed"
else
  echo "    (omarchy-plugin-validate not present at $OMARCHY_VALIDATOR; running standalone checks)"
fi

# 2. Standalone manifest.json jq checks (works identically in GitHub Actions CI)
MANIFEST="$REPO_ROOT/manifest.json"
[[ -f "$MANIFEST" ]] || fail "manifest.json missing"
jq -e '.schemaVersion == 1' "$MANIFEST" >/dev/null || fail "schemaVersion must be number 1"
jq -e '.id == "standard-librarian.omalink"' "$MANIFEST" >/dev/null || fail "unexpected plugin id"
jq -e '(.kinds | index("bar-widget")) != null and (.kinds | index("service")) != null' "$MANIFEST" >/dev/null \
  || fail "kinds must include bar-widget and service"
jq -e '.keepLoaded == true' "$MANIFEST" >/dev/null || fail "keepLoaded must be true"
jq -e '.entryPoints.barWidget == "BarWidget.qml" and .entryPoints.service == "Service.qml"' "$MANIFEST" >/dev/null \
  || fail "entryPoints must declare barWidget and service"
jq -e '
  (.barWidget.defaults | keys | sort) == ([.barWidget.schema[].key] | sort)
' "$MANIFEST" >/dev/null || fail "barWidget.schema keys must match barWidget.defaults keys"
pass "manifest.json schema & defaults/schema parity valid"

# 3. Verify entry point files exist and zero symlinks exist anywhere
for ep in $(jq -r '.entryPoints | to_entries[] | .value' "$MANIFEST"); do
  [[ -f "$REPO_ROOT/$ep" ]] || fail "missing entry point file: $ep"
done
SYMLINK="$(find "$REPO_ROOT" -name .git -prune -o -type l -print -quit 2>/dev/null || true)"
[[ -z "$SYMLINK" ]] || fail "symlink detected (forbidden by Omarchy validator): $SYMLINK"
pass "all entry points exist and zero symlinks found"

# 4. QML hygiene checks (Qt 6.12 safety: no bare Color., dual qs.Commons imports, PlainText)
QML_FILES=()
while IFS= read -r qml_file; do
  QML_FILES+=("$qml_file")
done < <(find "$REPO_ROOT" -name '*.qml' -not -path '*/.git/*' | sort)
[[ ${#QML_FILES[@]} -gt 0 ]] || fail "no QML files found"

for f in "${QML_FILES[@]}"; do
  # Strip line comments before checking for bare Color. (not preceded by Commons.)
  if sed 's://.*$::' "$f" | grep -E '(^|[^A-Za-z0-9_.])Color\.' >/dev/null; then
    fail "bare Color. reference found in $f (must use Commons.Color.*)"
  fi

  # Ensure both `import qs.Commons` and `import qs.Commons as Commons` exist
  grep -qE '^import qs\.Commons$' "$f" || fail "missing 'import qs.Commons' in $f"
  grep -qE '^import qs\.Commons as Commons$' "$f" || fail "missing 'import qs.Commons as Commons' in $f"
done
pass "QML Qt 6.12 safety checks passed (${#QML_FILES[@]} QML files)"

# 5. Python syntax check & unit test suite
python3 -m py_compile "$REPO_ROOT/scripts/link-dbus.py" "$REPO_ROOT/tests/test_link_dbus.py" \
  || fail "Python syntax check failed"
pass "Python syntax check passed"

python3 -m unittest discover -s "$REPO_ROOT/tests" -p "test_*.py" -v \
  || fail "Python unit tests failed"
pass "Python unit test suite passed"

echo "==> All OmaLink validation checks passed!"

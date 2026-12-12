#!/bin/bash
# tests/lint.sh: syntax checks for every script, plist, the dispatcher and the formula.
# Runs shellcheck too when it is installed. Exit 1 on any problem.
cd "$(dirname "$0")/.." || exit 1
fail=0
bad() { echo "FAIL $*"; fail=1; }

shell_scripts=() python_scripts=()
for f in scripts/* scripts/lib/config.sh tests/*.sh tests/stubs/* tests/fixtures/*/*.py; do
  [ -f "$f" ] || continue
  case $(head -1 "$f") in
    '#!/bin/bash'* | '#!/usr/bin/env bash'*) shell_scripts+=("$f") ;;
    '#!/usr/bin/env python3'*) python_scripts+=("$f") ;;
    *) case $f in *.sh) shell_scripts+=("$f") ;; *.py) python_scripts+=("$f") ;; esac ;;
  esac
done
python_scripts+=(scripts/lib/satlib.py)

for f in "${shell_scripts[@]}"; do
  /bin/bash -n "$f" || bad "bash -n $f"
done
zsh -n bin/satellites || bad "zsh -n bin/satellites"

# Python: the grammar of 3.9 (the oldest supported version), without writing bytecode.
python3 - "${python_scripts[@]}" <<'EOF' || fail=1
import ast, sys
bad = 0
for path in sys.argv[1:]:
    try:
        ast.parse(open(path, encoding="utf-8").read(), path, feature_version=(3, 9))
    except SyntaxError as e:
        print(f"FAIL python 3.9 syntax {path}: {e}")
        bad = 1
sys.exit(bad)
EOF

for f in scripts/launchd/*.plist; do
  /usr/bin/plutil -lint -s "$f" || bad "plutil $f"
done

if command -v ruby >/dev/null 2>&1; then
  ruby -c packaging/homebrew/Formula/satellites.rb >/dev/null || bad "ruby -c packaging/homebrew/Formula/satellites.rb"
fi

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -x -S warning "${shell_scripts[@]}" || bad "shellcheck"
else
  echo "note: shellcheck is not installed; skipped (CI runs it)"
fi

[ "$fail" -eq 0 ] && echo "lint: OK"
exit "$fail"

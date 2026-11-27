#!/usr/bin/env bash
# Differential harness: run the reference Python script (scripts/statusline.py)
# and the Rust binary on every fixture in tests/fixtures with the same frozen
# clock, HOME and project dir, and compare stdout plus the session state file.
#
# Usage: scripts/diff-vs-python.sh [--write] [fixture-dir...]
#   --write  regenerate expected.out / expected.state: from Python for normal
#            cases, from Rust for cases with a DRIFT file (accepted drift).
# Needs: python3, libfaketime (faketime), a release build (BIN overrides it).
# faketime -f with an absolute date freezes the clock (without -f it advances).
# Fixture layout: input.json (@PROJ@ = project dir), meta (NOW_MS, COLUMNS,
# EMOJI, REPO=branch|detached|none), optional claude/ seed files (stored
# without the leading dot, which is added on copy), optional
# DRIFT (one-line reason).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
write=0
if [ "${1:-}" = --write ]; then write=1; shift; fi
bin=${BIN:-$root/target/release/claude-statusline}
py=$root/scripts/statusline.py
[ -x "$bin" ] || { echo "no binary at $bin (cargo build --release)" >&2; exit 2; }
command -v faketime >/dev/null || { echo "faketime missing (nix shell nixpkgs#libfaketime)" >&2; exit 2; }
if [ $# -gt 0 ]; then cases=("$@"); else cases=("$root"/tests/fixtures/*/); fi

meta() { sed -n "s/^$2=//p" "$1/meta"; }

# run_one <impl: py|rs> <case> <outdir>: writes <outdir>/out and <outdir>/state
run_one() {
  local impl=$1 case=$2 o=$3 t
  t=$(mktemp -d)
  mkdir -p "$t/home/.claude" "$t/proj"
  # Seeds are stored without their leading dot (the repo ignores dotfiles).
  if [ -d "$case/claude" ]; then
    for f in "$case/claude"/*; do cp "$f" "$t/home/.claude/.${f##*/}"; done
  fi
  case "$(meta "$case" REPO)" in
    branch) mkdir "$t/proj/.git"; printf 'ref: refs/heads/main\n' > "$t/proj/.git/HEAD" ;;
    detached) mkdir "$t/proj/.git"; printf '0123456789abcdef0123456789abcdef01234567\n' > "$t/proj/.git/HEAD" ;;
  esac
  LC_ALL=C sed "s|@PROJ@|$t/proj|g" "$case/input.json" > "$t/in"
  local now cols emoji when
  now=$(meta "$case" NOW_MS); cols=$(meta "$case" COLUMNS); emoji=$(meta "$case" EMOJI)
  when=$(date -u -d "@$((now / 1000))" '+%Y-%m-%d %H:%M:%S')
  local cmd=("$bin")
  [ "$impl" = py ] && cmd=(python3 -S -E "$py")
  local envs=(HOME="$t/home" TZ=UTC PATH="$PATH" CCSTATUS_EMOJI="$emoji")
  [ "${cols:-0}" != 0 ] && envs+=(COLUMNS="$cols")
  env -i "${envs[@]}" faketime -f "$when" "${cmd[@]}" < "$t/in" > "$o/out"
  : > "$o/state"
  for f in "$t/home/.claude"/.statusline-state-*; do
    [ -e "$f" ] && printf '%s\t%s\n' "${f##*/}" "$(cat "$f")" >> "$o/state"
  done
  rm -rf "${t:?}"
}

fail=0
for case in "${cases[@]}"; do
  case=${case%/}; name=${case##*/}
  w=$(mktemp -d); mkdir "$w/py" "$w/rs"
  run_one py "$case" "$w/py"; run_one rs "$case" "$w/rs"
  if [ -f "$case/DRIFT" ]; then src=rs; else src=py; fi
  if [ $write = 1 ]; then
    cp "$w/$src/out" "$case/expected.out"
    if [ -s "$w/$src/state" ]; then cp "$w/$src/state" "$case/expected.state"; else rm -f "$case/expected.state"; fi
  fi
  if cmp -s "$w/py/out" "$w/rs/out" && cmp -s "$w/py/state" "$w/rs/state"; then
    echo "SAME   $name"
  elif [ "$src" = rs ]; then
    echo "DRIFT  $name: $(cat "$case/DRIFT")"
  else
    echo "DIFF   $name"; fail=1
    diff <(cat -v "$w/py/out"; echo; cat "$w/py/state") <(cat -v "$w/rs/out"; echo; cat "$w/rs/state") | sed 's/^/       /' || true
  fi
  rm -rf "${w:?}"
done
exit $fail

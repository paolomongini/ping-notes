#!/usr/bin/env bash
# Pin dev helper. Uses the Flutter SDK pinned in submodules/flutter.
#   ./dev.sh          run the app on Linux with hot reload (r = reload, R = restart, q = quit)
#   ./dev.sh test     run the test suite (extra args are passed to flutter test)
#   ./dev.sh analyze  static analysis
#   ./dev.sh check    format check + analyze + all tests (required before merging into pin)
#   ./dev.sh probe    pen/tablet probe: what Flutter reports for each device
#   ./dev.sh demo [N] viewport demo with N pages (default 1000)
#   ./dev.sh build    release build -> build/linux/x64/release/bundle/ping-notes
#   ./dev.sh <args>   any other flutter command, e.g. ./dev.sh pub get
set -e
cd "$(dirname "$0")"
export PATH="$PWD/submodules/flutter/bin:$HOME/.cargo/bin:$PATH"

# Runs a command with a memory ceiling (PIN_TEST_MEM, default 5G) in its own
# cgroup: a runaway test is killed on its own instead of the kernel's OOM
# killer picking the editor or the desktop.
# OOMPolicy=continue: by default systemd then also stops flutter, which exits
# with 0 as if every test had passed.
capped() {
  if command -v systemd-run >/dev/null && systemctl --user is-active -q default.target 2>/dev/null; then
    local status=0
    systemd-run --user --scope --quiet --same-dir \
      -p MemoryMax="${PIN_TEST_MEM:-5G}" -p MemorySwapMax=0 \
      -p OOMPolicy=continue -- "$@" || status=$?
    if [ "$status" -eq 137 ]; then
      echo "dev.sh: stopped by the memory limit (PIN_TEST_MEM=${PIN_TEST_MEM:-5G})." >&2
      echo "        Retry with fewer jobs (PIN_TEST_JOBS=1) or a higher limit." >&2
    fi
    return "$status"
  else
    "$@"
  fi
}

case "${1:-run}" in
  run)     shift || true; exec flutter run -d linux "$@" ;;
  test)    shift; capped flutter test --concurrency="${PIN_TEST_JOBS:-2}" "$@"; exit ;;
  analyze) exec flutter analyze ;;
  check)
    echo '== format'; dart format --output=none --set-exit-if-changed lib test
    echo '== analyze'; flutter analyze
    # Limited concurrency: the full suite in parallel can exhaust RAM on a
    # 16 GB machine with an editor open (override with PIN_TEST_JOBS).
    # sbn_test alone takes about 2 GB, so it does not run beside the others.
    heavy=test/sbn_test.dart
    mapfile -t light < <(find test -name '*_test.dart' ! -path "$heavy" | sort)
    status=0
    echo '== test'
    capped flutter test --concurrency="${PIN_TEST_JOBS:-2}" "${light[@]}" || status=1
    capped flutter test --concurrency=1 "$heavy" || status=1
    if [ "$status" -ne 0 ]; then echo '== FAILED' >&2; exit 1; fi
    echo '== OK' ;;
  probe)   exec flutter run -d linux -t lib/pin/debug/pointer_probe_main.dart ;;
  demo)    exec flutter run -d linux --profile -t lib/pin/debug/viewport_demo_main.dart \
             --dart-define=PAGES="${2:-1000}" ;;
  build)   exec flutter build linux --release ;;
  *)       exec flutter "$@" ;;
esac

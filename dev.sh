#!/usr/bin/env bash
# Pin dev helper. Uses the Flutter SDK pinned in submodules/flutter.
#   ./dev.sh          run the app on Linux with hot reload (r = reload, R = restart, q = quit)
#   ./dev.sh test     run the test suite
#   ./dev.sh build    release build -> build/linux/x64/release/bundle/saber
#   ./dev.sh <args>   any other flutter command, e.g. ./dev.sh pub get
set -e
cd "$(dirname "$0")"
export PATH="$PWD/submodules/flutter/bin:$HOME/.cargo/bin:$PATH"

case "${1:-run}" in
  run)   shift || true; exec flutter run -d linux "$@" ;;
  test)  shift; exec flutter test "$@" ;;
  build) exec flutter build linux --release ;;
  *)     exec flutter "$@" ;;
esac

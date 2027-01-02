#!/bin/bash
# Voice mode (tests/voice): `--window`, what becomes of spoken words and replies read aloud, for real
# when the voice helper is installed on this Mac (Chatterbox Dev's or the real one's; silent, no
# microphone); `--service`, how the service runs the helper. Both without either.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-voice.XXXXXX)
export CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_PREFERENCES_SUITE="chatterbox.voice.$(basename "$fixture")"
bash -n bin/voice-lib/install.sh
/usr/bin/python3 -I -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' bin/voice-lib/helper.py
if [[ "${1:-}" != --service ]]; then
  voice=''
  for app in "Chatterbox Dev" Chatterbox; do
    folder="$HOME/Library/Application Support/$app/Voice"
    if [[ -z "$voice" && "$(cat "$folder/installed" 2>/dev/null)" == "$(cat bin/voice-lib/VERSION)" ]]; then voice=$folder; fi
  done
  compile_mac_engine_test "$fixture/window" tests/voice/main.swift
  "$fixture/window" "$fixture" "$voice" "$PWD/bin/voice-lib"
fi
if [[ "${1:-}" != --window ]]; then
  compile_daemon_engine_test "$fixture/service" tests/voice/service.swift
  "$fixture/service" "$fixture"
fi

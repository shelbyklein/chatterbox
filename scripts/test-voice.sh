#!/bin/bash
# Voice mode (tests/voice): `--window`, what becomes of spoken words and replies read aloud, for real
# when the voice helper is installed on this Mac (Chatterbox Dev's or the real one's; silent, no
# microphone), and what the phone may ask for; `--service`, how the service runs the helper, and the
# voice it reads to the phone with; `--phone`, the phone's own listening. All three without any.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-voice.XXXXXX)
export CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_PREFERENCES_SUITE="chatterbox.voice.$(basename "$fixture")"
bash -n bin/voice-lib/install.sh
/usr/bin/python3 -I -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' bin/voice-lib/helper.py
part=${1:-all}
voice=''
for app in "Chatterbox Dev" Chatterbox; do
  folder="$HOME/Library/Application Support/$app/Voice"
  if [[ -z "$voice" && "$(cat "$folder/installed" 2>/dev/null)" == "$(cat bin/voice-lib/VERSION)" ]]; then voice=$folder; fi
done
if [[ "$part" == all || "$part" == --window ]]; then
  compile_mac_engine_test "$fixture/window" tests/voice/main.swift
  "$fixture/window" "$fixture" "$voice" "$PWD/bin/voice-lib"
fi
if [[ "$part" == all || "$part" == --service ]]; then
  compile_daemon_engine_test "$fixture/service" tests/voice/service.swift
  "$fixture/service" "$fixture" "$voice" "$PWD/bin/voice-lib"
fi
if [[ "$part" == all || "$part" == --phone ]]; then
  mkdir "$fixture/phone-source"; cp tests/voice/listener.swift "$fixture/phone-source/main.swift"
  swiftc -swift-version 5 -o "$fixture/phone" "$fixture/phone-source/main.swift" Core/ChatterboxMobile/SpeechListener.swift
  "$fixture/phone" "$fixture"
fi

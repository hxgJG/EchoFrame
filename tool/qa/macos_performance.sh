#!/bin/bash
# Run from the repository root. The probe modifies only a fresh temporary copy.
set -euo pipefail
root=$PWD
[[ -f "$root/lib/app/app_state.dart" && -f "$root/tool/qa/performance_part.dart.in" ]]
scratch=$(mktemp -d "${TMPDIR:-/tmp}/lumio-perf.XXXXXXXX")
printf 'Profile checkout and logs: %s\n' "$scratch"
rsync -a --exclude=ephemeral --exclude=.symlinks --exclude=.dart_tool \
  --exclude=build lib assets music_downloader macos pubspec.yaml pubspec.lock "$scratch/"
(
  cd "$scratch"
  cp "$root/tool/qa/performance_part.dart.in" lib/app/performance_part.dart
  cp "$root/tool/qa/performance_main.dart.in" lib/performance_main.dart
  python3 - <<'PY'
from pathlib import Path
state = Path('lib/app/app_state.dart')
text = state.read_text()
anchor = "part 'portable_backup_state.dart';"
assert text.count(anchor) == 1
state.write_text(text.replace(anchor, anchor + "\npart 'performance_part.dart';"))
main = Path('lib/main.dart')
text = main.read_text()
anchor = 'return MaterialApp('
assert text.count(anchor) == 1
main.write_text(text.replace(anchor, 'perfRootBuilds++;\n        ' + anchor))
config = Path('macos/Runner/Configs/AppInfo.xcconfig')
config.write_text(config.read_text().replace('com.hxg.lumio', 'com.hxg.lumio.profileqa'))
PY
  flutter pub get --offline
  flutter build macos --profile --no-pub --target lib/performance_main.dart
  app=build/macos/Build/Products/Profile/Lumio.app
  dart "$root/tool/sign_macos.dart" "$app"
  "$app/Contents/MacOS/Lumio"
) 2>&1 | tee "$scratch/profile.log"

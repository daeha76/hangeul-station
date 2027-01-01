#!/bin/bash
# 이전 버전 점검 (개발용 빌드 전용). 앱은 숨긴 채 뜨고 점검 전용 저장소를 쓰며, 문서는 복사본만 연다.
# 사용: app/tools/version-check.sh <개발용 HangeulStation.app> <hwp|hwpx>
set -u
APP="$1"; SRC="$2"
WORK="$(mktemp -d)"; LOG="$WORK/out.log"; : > "$LOG"; cp "$SRC" "$WORK/t1.${SRC##*.}"
open -g -j -n --stdout "$LOG" --stderr "$LOG" --env OPENHWP_VERSIONTEST=1 -a "$APP" "$WORK/t1.${SRC##*.}" --args -ApplePersistenceIgnoreState YES
for _ in $(seq 1 45); do sleep 1; pgrep -f "$APP/Contents/MacOS/" >/dev/null || break; done
pkill -f "$APP/Contents/MacOS/" && echo "(시간 초과로 종료)"
grep "^\[version\]" "$LOG"
grep -q "모두 통과" "$LOG"; ok=$?
rm -rf "$WORK"; exit $ok

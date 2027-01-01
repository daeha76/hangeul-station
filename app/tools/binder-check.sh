#!/bin/bash
# 문서 묶음 점검 (개발용 빌드 전용). 앱은 숨긴 채 뜨고 점검 전용 저장소를 쓰며, 오픈소스 샘플 복사본만 연다.
# 사용: app/tools/binder-check.sh <개발용 HangeulStation.app> [스크린샷.png]   (web/build.sh를 먼저 돌려 샘플이 있어야 한다)
set -u
APP="$1"; SHOT="${2:-}"
SAMPLES="$(cd "$(dirname "$0")/../.." && pwd)/web/.vendor/rhwp-0.9.2/rhwp-studio/public/samples"
WORK="$(mktemp -d)"; LOG="$WORK/out.log"; : > "$LOG"; DIR="$WORK/점검 묶음"; mkdir "$DIR"
cp "$SAMPLES/form-002.hwpx" "$DIR/1 신청서.hwpx"
cp "$SAMPLES/footnote-01.hwp" "$DIR/2 서약서.hwp"
cp "$SAMPLES/biz_plan.hwp" "$DIR/10 계획표.hwp"
echo "한글 문서가 아님" > "$DIR/깨진 문서.hwp"; echo "메모" > "$DIR/메모.txt"
open -g -j -n --stdout "$LOG" --stderr "$LOG" --env OPENHWP_BINDERTEST=1 -a "$APP" "$DIR" --args -ApplePersistenceIgnoreState YES
for _ in $(seq 1 220); do sleep 1; pgrep -f "$APP/Contents/MacOS/" >/dev/null || break; done
pkill -f "$APP/Contents/MacOS/" && echo "(시간 초과로 종료)"
grep "^\[binder[] ]" "$LOG"
[ -n "$SHOT" ] && sed -n 's/^\[binder-shot\] //p' "$LOG" | base64 -d > "$SHOT"
grep -q "모두 통과" "$LOG"; ok=$?
[ $ok = 0 ] || grep -v "^\[binder" "$LOG" | tail -20
rm -rf "$WORK"; exit $ok

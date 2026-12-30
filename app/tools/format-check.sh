#!/bin/bash
# 마크다운·엑셀 미리보기 점검 (개발용 빌드 전용). 앱은 숨긴 채 뜨고 문서는 복사본만 연다.
# 사용: app/tools/format-check.sh <개발용 HangeulStation.app> <문서.md|문서.xlsx> [스크린샷 폴더]
set -u
APP="$1"; SRC="$2"; SHOTS="${3:-}"
WORK="$(mktemp -d)"; LOG="$WORK/out.log"; : > "$LOG"; DOC="$WORK/t1.${SRC##*.}"; cp "$SRC" "$DOC"
open -g -j -n --stdout "$LOG" --stderr "$LOG" --env OPENHWP_FORMATTEST=1 -a "$APP" "$DOC" --args -ApplePersistenceIgnoreState YES
for _ in $(seq 1 90); do sleep 0.5; pgrep -f "$APP/Contents/MacOS/" >/dev/null || break; done
pkill -f "$APP/Contents/MacOS/" && echo "(시간 초과로 종료)"
grep "^\[format\]" "$LOG"
if [ -n "$SHOTS" ]; then
  mkdir -p "$SHOTS"
  grep '^\[format-shot\]' "$LOG" | while read -r _ name data; do printf %s "$data" | base64 -d > "$SHOTS/$name.png"; done
fi
ok=1
if grep -q "모두 통과" "$LOG"; then ok=0
elif grep -q "끄기 전까지 통과" "$LOG"; then
  # CP949 문서도 있어 UTF-8로 읽히지 않으면 바꿔서 본다
  text="$(iconv -f UTF-8 -t UTF-8 "$DOC" 2>/dev/null || iconv -f CP949 -t UTF-8 "$DOC")"
  if [ "${text%끄기 직전}" != "$text" ]; then echo "[format] PASS 끌 때 자동 저장"; ok=0; else echo "[format] FAIL 끌 때 자동 저장"; fi
fi
cmp -s "$SRC" "$DOC" && echo "[format] 원본과 같음"
ls "$WORK" | grep -v out.log | tr '\n' ' '; echo
rm -rf "$WORK"; exit $ok

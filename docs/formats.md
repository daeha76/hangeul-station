# 여러 형식을 다루는 구조

한글스테이션은 형식마다 읽기·쓰기를 따로 붙인다. 형식끼리는 서로 모르고, 모두 `FileFormat.all` 목록으로만 이어진다.

```
메뉴 · 열기 · (앞으로) 파일 탐색기
        │  무엇으로 열지는 FileFormat.all만 본다
        ▼
FileFormat ─┬─ 한글(HWP·HWPX)  고치기      HwpFileDocument → 웹 에디터(rhwp), 저장 전 코어 검증
            ├─ 마크다운          고치기      MarkdownDocument → MarkdownKit
            └─ 엑셀             미리보기만   PreviewDocument → macOS 훑어보기, 고치기는 다른 앱으로
```

## 새 형식 붙이기

1. `NSDocument` 하위 클래스를 만든다. 미리보기만 할 형식이면 `PreviewDocument`를 그대로 쓴다.
2. `app/OpenHWP/Formats/FileFormat.swift`의 `all`에 한 항목을 넣는다. `newTitle`을 주면 파일 메뉴에 "새 …"가 생긴다.
3. `app/OpenHWP/Info.plist`의 `CFBundleDocumentTypes`에 한 항목을 넣는다. 둘이 다르면 개발용 빌드가 켜질 때 멈춘다.
4. 화면이 필요 없는 계산은 `MarkdownKit`처럼 따로 패키지로 두고 `swift test`로 확인한다.

공통 메뉴(넘겨보기/수정하기, PDF로 내보내기, 인쇄)는 같은 이름의 메서드(`toggleReader:`, `exportPDF:`, `printDocument:`)를 만들면 그대로 이어진다.

## 마크다운

- 있는 파일은 보기, 새 문서는 나란히 연다. 보기 메뉴(⌥⌘E)나 창 위 단추로 보기·나란히·편집을 바꾼다.
- 글자 방식(UTF-8, UTF-16, CP949), BOM, 줄바꿈을 유지한다. CP949에 없는 글자를 쓰면 UTF-8로 저장하고 창 아래에 보인다.
- 해석은 macOS의 Foundation이 한다. 문서 안의 HTML과 스크립트는 실행하지 않고, 외부 그림은 불러오지 않는다.
- 문서 옆의 그림은 앱이 그 파일을 읽을 수 있을 때만 보인다. 샌드박스 앱은 사용자가 고른 파일만 읽을 수 있어 지금은 자리표시로 보이고, 폴더를 허락받는 기능이 생기면 그대로 보인다.

## 엑셀

- 미리보기만 한다. 저장하는 길이 없어 원본이 바뀌지 않는다.
- 창 위의 "다른 앱에서 열기"에 이 파일을 열 수 있는 앱이 나온다. 다른 앱에서 고치고 돌아오면 미리보기를 새로 읽는다.
- 계산된 값이 저장되지 않은 파일(프로그램이 만든 xlsx 등)은 수식 칸이 0으로 보인다. macOS 훑어보기의 한계다.

## 점검

`app/tools/format-check.sh <개발용 앱> <문서.md|문서.xlsx> [스크린샷 폴더]`. 앱은 숨긴 채 뜨고 문서는 복사본만 연다.

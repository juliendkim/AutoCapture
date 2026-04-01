# AutoCapture

화면을 자동 캡쳐하여 순서대로 저장하는 macOS SwiftUI 앱입니다.

---

## 프로젝트 구조

```
AutoCapture/
├── AutoCapture.xcodeproj/       ← Xcode 프로젝트
│   └── project.pbxproj
└── AutoCapture/                 ← 소스 파일
    ├── AutoCaptureApp.swift         앱 진입점
    ├── ContentView.swift            메인 UI
    ├── CaptureManager.swift         캡쳐 로직 (ObservableObject)
    ├── OverlayWindowController.swift  오버레이 (영역/클릭 선택)
    ├── ConfirmationWindowController.swift  확인 팝업
    ├── Info.plist                   권한 설명 문자열
    └── AutoCapture.entitlements     앱 권한 선언
```

---

## Xcode에서 빌드하기

1. `AutoCapture.xcodeproj`를 Xcode (15 이상)로 열기
2. **Signing & Capabilities** → Team 설정 (개인 Apple ID 가능)
3. 빌드 타겟을 **My Mac** 으로 설정
4. `Cmd+R` 실행

---

## 필요 권한 (macOS 설정)

앱 최초 실행 시 다음 두 권한이 필요합니다:

| 권한 | 위치 | 용도 |
|------|------|------|
| **화면 녹화** | 시스템 설정 → 개인 정보 보호 → 화면 기록 | 화면 캡쳐 |
| **접근성** | 시스템 설정 → 개인 정보 보호 → 접근성 | 마우스 클릭 시뮬레이션 |

---

## 사용법

1. **반복 횟수** 설정 (기본 360, 화살표 또는 직접 입력)
2. **캡쳐 딜레이** 설정 (기본 1.0초, ±0.1초 조절)
3. **저장 폴더** 선택 (마지막 사용 폴더 자동 기억)
4. **캡쳐 시작** 버튼 클릭
5. 앱이 최소화되고 화면 dimming
6. **드래그**로 캡쳐 영역 지정
   - Space 누른 채 드래그: 선택 사각형 이동
   - ESC: 취소
7. **클릭**으로 다음 페이지 버튼 위치 지정
8. 확인 팝업에서 **시작** 클릭
9. `0001.png` ~ `NNNN.png` 순으로 저장됨
10. 완료 후 메인 창 복귀

---

## 저장 파일명

`0001.png`, `0002.png`, ... `9999.png` (4자리 zero-padding, PNG 형식)

---

## 주의사항

- **App Sandbox 비활성화**: CGEvent 마우스 클릭 시뮬레이션을 위해 필수
- **개발자 서명 없이 배포 시**: `시스템 설정 → 개인 정보 보호 → 개발자 도구` 에서 Terminal/Xcode 허용 필요
- 멀티 모니터 환경: 모든 화면에 dim 오버레이 표시, 드래그는 메인 스크린에서

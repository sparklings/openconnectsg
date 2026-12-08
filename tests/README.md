# OpenConnectSg Tests

Pester 테스트 모음입니다. CI에서는 실행하지 않으며 **로컬에서 수동 실행**합니다. (이슈 [#21](https://github.com/sparklings/openconnectsg/issues/21))

## 실행

Windows PowerShell 5.1에는 Pester 3.4가 내장되어 있어 별도 설치 없이 실행됩니다.

```powershell
# 저장소 루트에서
Invoke-Pester -Path .\tests
```

특정 파일만 실행하려면:

```powershell
Invoke-Pester -Path .\tests\CompareVersionString.Tests.ps1
```

## push 전 자동 실행 (필수)

저장소를 clone한 뒤 **한 번** 실행하면, 이후 모든 `git push` 전에 전체 테스트가 자동 실행되고 실패 시 push가 중단됩니다.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Install-GitHooks.ps1
```

## 구성

| 파일 | 내용 |
|---|---|
| `Conventions.Tests.ps1` | `.ps1` UTF-8 BOM·CRLF, 구문 오류, 소문자 파일명, 동적 스크립트 금지, DPAPI 사용 |
| `Version.Tests.ps1` | `$script:Version` ↔ `CHANGELOG.md` 최신 항목 ↔ `README.md` 배지 일관성 |
| `CompareVersionString.Tests.ps1` | 업그레이드 버전 비교 함수 단위 테스트 |
| `EventIds.Tests.ps1` | EventID 분류 규칙(1000~5001)과 로깅 정책 |
| `Functions.Tests.ps1` | 단위 테스트: `Get-ConnectArgs`, `Resolve-Profile` |
| `Integration.Tests.ps1` | 통합 테스트: 실제 CLI를 자식 프로세스로 실행(`-v`, `version`, `help`, 알 수 없는 명령의 종료 코드) |
| `Distribution.Tests.ps1` | `src\` 파일이 설치·업그레이드 복사 목록에 모두 포함되는지, `.gitattributes` 바이너리/CRLF 규칙, PS 5.1 실행 |
| `Invoke-AllTests.ps1` | 전체 실행기 (실패 시 종료 코드 1) |
| `Install-GitHooks.ps1` | `core.hooksPath`를 `.githooks`로 설정 (push 전 자동 테스트) |
| `Tray.Tests.ps1` | 트레이: 순수 함수, 설계 규칙, 아이콘(.ico) 구조, 실제 창 스모크 테스트(라이트/다크/2배 DPI 시뮬레이션) |
| `helpers/OcsTestHelper.ps1` | 공용 헬퍼 (AST로 함수 정의만 추출) |

## 작성 규칙

- 제품 스크립트(`src\`, `install\`)는 로드 시 명령 디스패처를 실행하므로 **dot-source 하지 않습니다.** `Get-OcsFunctionText`로 함수 정의만 추출해 사용합니다.
- 테스트 `.ps1`도 프로젝트 규칙에 따라 **UTF-8 BOM + CRLF**로 저장합니다(`Conventions.Tests.ps1`이 검사).
- Pester 3.4 문법(`Should Be`, `Should Match`)을 사용합니다.
- 테스트는 관리자 권한, 네트워크, 이벤트 로그 쓰기를 필요로 하지 않아야 합니다.

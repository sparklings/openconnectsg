# OpenConnectSg

> PowerShell automation wrapper for OpenConnect on Windows: DPAPI-secured, NSSM background service daemon with Wintun support and multi-profile management.

프로젝트 공식 명칭은 **OpenConnectSg** 로 정의하며, 실행 명령·스크립트 소스코드·문서 및 내부 식별자는 모두 소문자 `openconnectsg`로 표기합니다.

`openconnectsg`은 Windows 환경에서 `openconnect.exe` CLI 도구를 사용할 때 발생하는 반복적인 수작업(매번 비밀번호 입력, 콘솔 창 유지, 다중 접속 관리, 재부팅 시 수동 재연결)을 제거하기 위한 PowerShell 기반 백그라운드 서비스 자동화 도구입니다.

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Platform: Windows](https://img.shields.io/badge/Platform-Windows%2010%2F11%2FServer-blue.svg)]()
[![Shell: PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%2B-blue.svg)]()
[![Version: v1.2.2](https://img.shields.io/badge/Version-v1.2.2-green.svg)](CHANGELOG.md)

---

## Key Features

* **멀티 벤더 자동 감지 및 지원**: Cisco AnyConnect (Firepower/ASA) 및 Fortinet FortiGate SSL-VPN 게이트웨이 시그니처를 패킷 및 인증서 레벨에서 자동 판별
* **Cisco 터널 그룹(AuthGroup) 자동 수집**: WebVPN 포털에서 운영 중인 터널 그룹을 실시간으로 질의하여 마법사에서 선택 제공
* **백그라운드 무중단 데몬**: NSSM 2.24와 결합하여 터미널 창을 띄우지 않고 Windows 서비스로 구동하며, OS 부팅 시 자동 연결
* **DPAPI 비밀번호 암호화 보관**: Windows DPAPI(`LocalMachine`)를 통해 암호를 `pw.bin`에 암호화 저장하고 `icacls`로 접근을 통제
* **Wintun 커널 터널링**: WireGuard Wintun 고속 가상 인터페이스와 `vpnc-script-win.js`를 통한 안정적인 Split Routing 구성
* **단일 터널 보장**: 전역 뮤텍스로 세션 충돌을 원천 방지

---

## Documentation Hub

본 프로젝트는 산출물 및 기능별로 세분화된 전용 문서를 제공합니다. 상세 내용은 아래 개별 문서를 참조하십시오:

| 기능 / 도메인 | 대상 산출물 파일 | 주요 내용 및 링크 |
| :--- | :--- | :--- |
| **시스템 아키텍처** | `src/openconnectsg.ps1` | [시스템 구조 및 코어 설계](docs/architecture.md)<br>통합 데몬 러너, Wintun 터널 메커니즘, 프로세스 수명주기 |
| **설치 및 배포** | `install/install-openconnectsg.ps1` | [배포 및 설치 가이드](docs/install-guide.md)<br>온라인/오프라인 환경별 배포 절차, 환경변수(PATH) 및 시스템 요구사항 |
| **CLI 커맨드 레퍼런스** | `src/openconnectsg.cmd` | [서브커맨드 전체 매뉴얼](docs/subcommand-manual.md)<br>14개 서브커맨드 명세, 단축 별칭, 파라미터 및 TUI 출력 규격 |
| **보안 및 자격 증명** | `src/init-openconnectsg.ps1`<br>`pw.bin`, `pin.txt` | [보안 및 자격 증명 관리](docs/security-credentials.md)<br>DPAPI LocalMachine 암호화, icacls 권한 잠금, pin-sha256 지문 고정 |
| **DPAPI 심층 기술 가이드** | `.NET ProtectedData`<br>`pw.bin` | [DPAPI 심층 기술 가이드](docs/dpapi-technical-guide.md)<br>DPAPI 키 도출 구조, LocalMachine 스코프, 무인 데몬 주입 설계 |
| **icacls 접근 제어 가이드** | `icacls.exe`<br>`NTFS DACL` | [icacls 접근 제어 가이드](docs/icacls-technical-guide.md)<br>NTFS 보안 모델, 상속 완전 차단(/inheritance:r), Well-Known SID 하드닝 |
| **Windows 이벤트 로그 (EVTX)** | `Application` 채널 / `OpenConnectSg` 소스<br>`OpenConnectSg.xml` Custom View | [EVTX 기술 가이드](docs/evtx-technical-guide.md)<br>텍스트 로그 폐지, 인메모리 스트림 드레이너, EventID 체계, XPath/WEF 운영 |
| **장애 진단 및 트러블슈팅** | Windows 이벤트 뷰어 / `openconnectsg logs` | [장애 진단 및 문제 해결 가이드](docs/troubleshooting.md)<br>이벤트 로그 분석법, Wintun 어댑터 0x102 타임아웃 해결, 계정 잠금 대응 |
| **버전 및 변경 이력** | 전체 프로젝트 리포지토리 | [변경 이력 (CHANGELOG.md)](CHANGELOG.md)<br>버전별(v0.1.0 ~ v1.2.2) 추가/수정/보안 패치 및 산출물 추적 |

---

## Quick Start

### 1) Clone Repository and System Installation
관리자 권한으로 PowerShell 다음의 명령을 실행합니다:

```powershell
# 1. 저장소 clone
git clone https://github.com/sparklings/openconnectsg.git "C:\Program Files\OpenConnect\repo"

# 2. 시스템 배포 (C:\Program Files\OpenConnect\bin 자동 배치 및 PATH 등록)
powershell -ExecutionPolicy Bypass -File "C:\Program Files\OpenConnect\repo\install\install-openconnectsg.ps1"
```

### 2) Profile Setup in New Terminal (Interactive Wizard)
새 PowerShell 창을 열고 설정 마법사를 실행합니다:
```powershell
openconnectsg setup
```
> 서버 주소, 포트, 계정, 비밀번호를 입력하면 NSSM·openconnect 의존성 검증, 비밀번호 DPAPI 암호화 및 서비스 등록이 원스톱으로 진행됩니다.

### 3) Tray GUI (Optional)
시작 메뉴의 **OpenConnectSg** 또는 다음 명령어로 알림 영역 트레이 GUI를 실행합니다:
```powershell
openconnectsg tray
```
> 프로필 간편 전환, 창 닫기 시 트레이 최소화, 아이콘 색상별 상태 표시(초록/노랑/회색).
> 현재 연결의 물리 네트워크 경로, VPN IP/DNS, Full/Split Tunnel 여부 및 서브넷 계층도 확인과 특정 주소 라우팅 조회를 지원합니다.
> **호스트 북마크**: 목록 위 *호스트 북마크* 탭에서 더블클릭/`Enter`/**Quick Connect** 로 필요 시 VPN 연결 후 SSH·웹·RDP를 바로 실행하고, 트레이 우클릭 메뉴 **북마크 → [VPN 프로필] → 항목** 으로도 실행합니다. `Ctrl+B` 로 북마크 추가/수정/삭제 창을 엽니다.

### 4) Host Bookmarks (SSH / Web / RDP)
접속 대상을 VPN 프로필에 매핑해 두면 한 번의 명령으로 "터널 확인 → (필요 시) 자동 연결 → 도달성 점검 → 클라이언트 실행"까지 수행합니다.
```powershell
openconnectsg bm add -Name "Prod Web 01" -Host 10.20.1.15 -Proto ssh -User ops -Vpn office
openconnectsg bm add -Name Wiki -Host wiki.corp -Proto https -Vpn office   # 옵션 없이 `bm add` 만 입력하면 대화형 마법사
openconnectsg bm list                      # 북마크 목록 (ID/NAME/TARGET/PROTO/VPN/AUTO)
openconnectsg open "Prod Web 01"           # 필요 시 VPN 연결 후 Windows Terminal(ssh) 실행
openconnectsg open Wiki --dry-run          # 실행 없이 단계별 계획만 출력
```
> 북마크는 `%LOCALAPPDATA%\OpenConnectSg\bookmarks.json` 에 저장되며 비밀번호는 저장하지 않습니다. 트레이 GUI(`Ctrl+B`)에서도 동일한 저장소를 편집할 수 있습니다. 전체 문법은 [서브커맨드 매뉴얼 3.15](docs/subcommand-manual.md#315-bookmark--bm--open-host-bookmarks), 구조는 [아키텍처 6장](docs/architecture.md)을 참고하세요.

### 5) Routine VPN Operations
```powershell
openconnectsg list                 # 등록된 프로필 목록 및 연결 상태 확인
openconnectsg connect 1            # 1번 프로필로 연결 (기존 활성 터널 자동 해제)
openconnectsg alias 1 office       # 1번 프로필에 'office' 별칭 부여
openconnectsg connect office       # 별칭으로 간편 연결
openconnectsg disconnect all       # 모든 활성 VPN 연결 해제
openconnectsg logs --level error   # Windows 이벤트 로그에서 오류 조회 (텍스트 로그 없음)
```

---

## Quick Command Reference

| 명령어 | 단축 별칭 | 설명 |
|---|---|---|
| `openconnectsg list` | `ls` | 등록된 프로필 및 런타임 연결 상태 표 출력 |
| `openconnectsg status [<p>]` | - | 특정 프로필의 런타임 상태 단일 라인 조회 |
| `openconnectsg connect [<p>] [--debug]` | `up`, `start` | 지정 프로필로 VPN 터널 연결 (단일 연결 강제) |
| `openconnectsg disconnect [<p\|all>]` | `down`, `stop` | 지정 프로필 또는 전체 활성 터널 안전 해제 |
| `openconnectsg setup` | `add` | 새 VPN 프로필 추가 대화형 설정 마법사 |
| `openconnectsg tray` | `gui` | 트레이 GUI 실행 (연결 제어, 네트워크/라우팅 뷰, 주소 경로 조회) |
| `openconnectsg bookmark <list\|add\|edit\|remove\|show>` | `bm` | 호스트 북마크(SSH/Web/RDP ↔ VPN 프로필 매핑) 관리 |
| `openconnectsg open <북마크>` | - | 매핑된 VPN을 (필요 시) 연결하고 SSH/브라우저/RDP 클라이언트 실행 (`--dry-run`, `--no-connect`) |
| `openconnectsg logs [<p>]` | `log` | Windows 이벤트 로그(EVTX) 조회 (`--tail`, `--level`, `--raw`, `--gui`) |
| `openconnectsg alias <p> <별칭>` | `label` | 프로필에 호출용 별칭 부여 |
| `openconnectsg default <p>` | - | 기본 접속 대상 프로필 포인터 지정 |
| `openconnectsg remove <p>` | `rm`, `delete` | 프로필 구성 삭제 및 Windows 서비스 영구 등록 해제 |
| `openconnectsg upgrade [<p>]` | `update` | 최신 소스로 바이너리 업그레이드 및 버전 검증 (`--force` 지원) |
| `openconnectsg uninstall [<s\>]` | `un`, `purge` | 도구 제거 (범위: `app` 앱 전용 삭제, `full` 전체 완전 삭제) |
| `openconnectsg version` | `-v` | 현재 버전 및 시스템 정보 출력 (`1.2.2`) |
| `openconnectsg banner` | - | 웰컴 Slant ASCII Figlet 배너 출력 |
| `openconnectsg help` | `-h` | CLI 도움말 및 배너 출력 |

> 각 명령어의 상세 옵션 및 TUI 출력 화면은 [서브커맨드 전체 매뉴얼](docs/subcommand-manual.md)을 참조하십시오.

---

## Latest Release Information (v1.2.2)

* **트레이 UI 개선 ([#33](https://github.com/sparklings/openconnectsg/issues/33), [#34](https://github.com/sparklings/openconnectsg/issues/34))**: 다크 테마에서 비활성 버튼 글자 대비 개선, 네트워크 정보 영역이 일부만 그려지던 문제 수정(전체 다시 그리기, 프로필 변경 시 맨 위에서 시작), 트레이 메뉴 글자 세로 가운데 정렬, ✓ 대신 연결 색 동그라미(Colored-Dot) 표시.

### 이전 릴리스 (v1.2.1)

* **설치 자가 점검 ([#23](https://github.com/sparklings/openconnectsg/issues/23), [#27](https://github.com/sparklings/openconnectsg/issues/27))**: `openconnectsg version`이 *Install check* 줄로 누락 파일(CLI·트레이·북마크 라이브러리·아이콘)을 알려 주고, `upgrade`는 누락이 있으면 재설치하며, `bookmark`/`open`은 누락 시 `upgrade --force` 안내로 중단합니다. 트레이는 시작 시 레거시 `logs\` 폴더/NSSM 로그 값을 정리하고 누락 파일을 상태 표시줄에 알립니다.
* **트레이 GUI 개선 ([#30](https://github.com/sparklings/openconnectsg/issues/30), [#31](https://github.com/sparklings/openconnectsg/issues/31), [#32](https://github.com/sparklings/openconnectsg/issues/32))**: 다크 테마의 목록 헤더·입력 컨트롤·스크롤 바, Windows 11 스타일 계단식 트레이 메뉴(프로필별 연결/해제 하위 메뉴), 메뉴 재구성 시 창 핸들이 누수되던 문제 수정.
* **CLI 출력 ([#28](https://github.com/sparklings/openconnectsg/issues/28), [#29](https://github.com/sparklings/openconnectsg/issues/29))**: `help`의 긴 명령/설명 줄바꿈, 배너 `=` 줄 길이를 제목에 맞춤.
* **검증 ([#11](https://github.com/sparklings/openconnectsg/issues/11))**: DPI(100/125/150/200%) 레이아웃 점검, 네트워크 전환 복구 테스트, 상주 점검 도구(`tests	ools\Measure-TrayResidency.ps1`), 북마크 아키텍처 문서.

### 이전 릴리스 (v1.2.0)

* **트레이 GUI 호스트 북마크 연동 ([#9](https://github.com/sparklings/openconnectsg/issues/9))**: 메인 창의 *호스트 북마크* 보기(상태·이름·대상·종류·VPN, 연결된 VPN의 대상 포트 응답 점검), **Quick Connect**(더블클릭/`Enter`) = 터널 확인 → 필요 시 자동 연결 → SSH·웹·RDP 실행, 트레이 우클릭 **북마크 → [VPN 프로필] → 항목**, `Ctrl+B` 북마크 추가/수정/삭제 창. CLI와 동일한 검증·저장소를 사용합니다.

### 이전 릴리스 (v1.1.0)


* **호스트 북마크 ([#6](https://github.com/sparklings/openconnectsg/issues/6), [#7](https://github.com/sparklings/openconnectsg/issues/7), [#8](https://github.com/sparklings/openconnectsg/issues/8))**: 접속 대상(SSH/HTTP(S)/RDP)을 VPN 프로필에 매핑해 두고 `openconnectsg open <북마크>` 한 번으로 터널 확인 → (필요 시) 자동 연결 → 도달성 점검 → 클라이언트(`wt.exe`/`ssh.exe`, 기본 브라우저, `mstsc.exe`) 실행까지 수행합니다. `bookmark`(`bm`) `list/add/edit/remove/show`, 대화형 마법사, `--dry-run`/`--no-connect`/`--no-check`/`--yes` 지원. 비밀번호는 저장하지 않으며 입력은 화이트리스트로 검증합니다. 자세한 내용은 [서브커맨드 매뉴얼 3.15](docs/subcommand-manual.md).
* **업그레이드 시 신규 모듈 배포**: `openconnectsg-bookmarks.ps1` 이 설치/`upgrade` 복사 목록에 포함됩니다. 트레이 GUI 연동은 v1.2.0([#9](https://github.com/sparklings/openconnectsg/issues/9))에서 제공됩니다.

### 이전 릴리스 (v1.0.6)


* **트레이 GUI 현대화 ([#10](https://github.com/sparklings/openconnectsg/issues/10))**: 크기 조절 가능한 `SplitContainer` 레이아웃과 표준 `StatusStrip`, 상태별 멀티 해상도 아이콘(`.ico`), 깜빡임 없는 목록 갱신(선택·스크롤 유지), 라이트/다크 테마 자동 적용, 상태 색상 뱃지, 단축키(F5 / Enter / Delete / Ctrl+N).
* **테스트**: `tests\` Pester 테스트 모음과 push 전 자동 실행 훅(`tests\Install-GitHooks.ps1`).

### 이전 릴리스 (v1.0.5)

* **순수 Windows 이벤트 로그(EVTX) 아키텍처 ([#12](https://github.com/sparklings/openconnectsg/issues/12))**: `out.log` / `err.log` 텍스트 로그 파일을 전면 폐지하고 `Application` 이벤트 로그(소스 `OpenConnectSg`)를 단일 신뢰 원천으로 전환했습니다. 디스크 쓰레기 파일, 파일 잠금, 로그 회전 문제가 사라집니다.
* **인메모리 스트림 드레이너**: `openconnect.exe`의 stdout/stderr를 메모리에서 즉시 소비하여 OS 파이프 버퍼(4KB) 고갈로 인한 데몬 멈춤을 방지하고, 15개 표준 EventID(1000~5001)로 정형화하여 기록합니다.
* **`openconnectsg logs`**: 컬러 TUI로 최근 이벤트 조회 (`--tail`, `--level`, `--raw`, `--gui`). `openconnectsg connect <profile> --debug` 는 파일 생성 없이 원시 스트림을 콘솔에 출력합니다.
* **이벤트 뷰어 바로가기**: 설치/설정/업그레이드 시 `OpenConnectSg` 사용자 지정 보기(Custom View)를 배포하고, 트레이 GUI의 **이벤트 뷰어** 버튼과 트레이 우클릭 메뉴에서 즉시 엽니다.
* **자동 마이그레이션**: 기존 설치의 NSSM 로그 리다이렉션과 `logs` 폴더는 다음 연결/서비스 시작/업그레이드 시 자동 제거됩니다.
* **알려진 제한**: v1.0.4c 이하에서의 *최초* 업그레이드는 구버전 코드가 수행하므로 정리가 각 프로필의 다음 서비스 시작/`connect`로 지연됩니다(Windows 재시작만으로는 수동 시작 프로필이 정리되지 않음). 즉시 정리하려면 `openconnectsg upgrade --force` 를 한 번 더 실행하십시오. ([트러블슈팅 ⑦](docs/troubleshooting.md))

전체 버전별 세부 변경 사항은 [CHANGELOG.md](CHANGELOG.md)에서 확인하실 수 있습니다.

---

## Dependencies and Prerequisites

`openconnectsg setup` 실행 시 공식 체크섬을 검증하여 자동으로 다운로드 및 배치됩니다:
* **[OpenConnect CLI v9.21 (MinGW64-GnuTLS)](https://www.infradead.org/openconnect/)**: SSL-VPN 터널링 연결 수립
* **[NSSM 2.24](https://nssm.cc/)**: Windows 서비스 수명주기 감시 및 데몬화 관리 (SHA256 체크섬 검증)
* **PowerShell 5.1+**: 관리자 권한 필수

---

## LLM & AI Agent Indexing (AI Ingestion)

* **간략 요약 명세**: [`llms.txt`](llms.txt)
* **심층 아키텍처 및 구현 명세**: [`llms-full.txt`](llms-full.txt)
* **AI 코딩 에이전트 제약 규칙**: [`.github/copilot-instructions.md`](.github/copilot-instructions.md)
* **소프트웨어 메타데이터**: [`CITATION.cff`](CITATION.cff)

---

## License

본 프로젝트는 [MIT License](LICENSE)에 따라 자유롭게 사용, 수정 및 배포할 수 있습니다.

---

## Trademark Disclaimer

> **Disclaimer**: All product names, logos, and brands are property of their respective owners. Fortinet® and FortiGate® are registered trademarks of Fortinet, Inc. Use of these names in this project is strictly for interoperability demonstration and does not imply any affiliation, sponsorship, or endorsement.

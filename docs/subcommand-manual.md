# openconnectsg Subcommand Manual

`openconnectsg` CLI 도구에서 지원하는 모든 서브커맨드의 구문, 파라미터, 동작 정책 및 실행 예시를 정리한 사용자 메뉴얼입니다.

> **관련 문서**: [아키텍처](architecture.md) | [설치 가이드](install-guide.md) | [보안 및 자격 증명](security-credentials.md) | [트러블슈팅](troubleshooting.md) | [Changelog](../CHANGELOG.md)

---

## 1. Overview and Syntax Rules

### Basic Syntax

```
openconnectsg <서브커맨드> [인자1] [인자2] ...
```

- 서브커맨드를 지정하지 않고 `openconnectsg`만 실행할 경우, 기본적으로 `openconnectsg list`가 실행되어 등록된 프로필 목록이 표시됩니다.
- 대소문자 구분 없이 입력할 수 있습니다(예: `LIST`, `list` 동일 취급).
- 종료 코드(Exit Code):
  - `0`: 성공
  - `1`: 실행 오류(프로필 미존재, 서비스 시작 실패 등)
  - `2`: 사용법 오류(알 수 없는 서브커맨드 입력)

---

## 2. Profile Identifier (`profile`) Specification Rules

서브커맨드에서 대상 프로필을 지정할 때 다음 4가지 식별자 중 하나를 유연하게 사용할 수 있습니다.

| 식별자 유형 | 설명 | 예시 |
|---|---|---|
| **번호 (Index)** | `list` 명령어로 출력되는 목록의 순번(1부터 시작하는 정수) | `1`, `2` |
| **별칭 (Alias)** | `alias` 명령어로 등록된 별칭(`label.txt`) | `office`, `dev` |
| **계정명 (User)** | VPN 로그인 시 사용되는 계정명(`user.txt`) | `user01`, `admin` |
| **서비스명 부분 일치** | NSSM 서비스 이름의 일부 문자열 | `443`, `203.0.113` |

### Identifier Resolution Precedence
1. 입력값이 숫자인 경우 $\rightarrow$ **번호(Index)** 일치 우선
2. **별칭(Alias)** 정확 일치
3. **계정명(User)** 정확 일치
4. **부분 일치(Substring Match)**: 별칭, 계정, 서버 주소, 서비스명 중 포함 여부 검색
> [!NOTE]
> 만약 별칭이나 계정명, 부분 일치 검색 결과가 2개 이상 중복되어 모호한 경우, 오류를 반환하고 고유 번호(Index)로 지정할 것을 안내합니다.

---

## 3. Detailed Subcommand Reference

### 3.1. `list` / `ls` (List Profiles)

등록되어 있는 모든 VPN 프로필과 현재 연결 상태를 표 형태로 출력합니다.

- **문법**:
  ```powershell
  openconnectsg list
  openconnectsg ls
  openconnectsg        # 인자 생략 시 자동 실행
  ```
- **출력 항목**:
  - `*`: 기본 서비스(`default`)로 지정된 프로필 앞에 표시
  - `#`: 프로필 번호(Index)
  - `User`: 등록된 사용자 계정명
  - `Server`: VPN 서버 주소 및 포트
  - `PROTO`: VPN 게이트웨이 프로토콜 (`cisco`, `fortinet` 등)
  - `Alias`: 사용자가 지정한 별칭
  - `Status`: 윈도우 서비스 실행 상태 (`Running`, `Stopped`, `N/A`)
- **실행 예시**:
  ```powershell
  > openconnectsg list

   ==============================================================================
    OpenConnectSg :: Profiles
   ==============================================================================
    #   DEF USER           SERVER                   PROTO      ALIAS    STATUS
   ------------------------------------------------------------------------------
    1       user01   203.0.113.10:10443      fortinet   -        Stopped
    2   *   user01   198.51.100.50:443        cisco      -        Running
   ------------------------------------------------------------------------------
    Default profile: openconnect_198.51.100.50_443_3bd426a3
   ==============================================================================
  ```

---

### 3.2. `status` (Detailed Profile Status)

지정한 프로필의 서비스명, 계정, 서버, 별칭, 하트비트 수신 상태 및 최근 오류 로그를 확인합니다.

- **문법**:
  ```powershell
  openconnectsg status [<profile>]
  ```
- **인자**:
  - `<profile>` *(선택)*: 프로필 번호, 별칭, 계정 또는 서비스명 일부. 생략 시 기본 프로필(또는 실행 중인 프로필)을 조회합니다.
- **실행 예시**:
  ```powershell
  > openconnectsg status 1

   ==============================================================================
    OpenConnectSg :: Profile Status
   ==============================================================================

   [Profile Details]
     Name       : openconnect_198.51.100.50_443_3bd426a3
     Index      : 2
     Alias      : (none)
     Protocol   : cisco (anyconnect)
     AuthGroup  : Corporate_VPN
     User       : user01
     Server     : 198.51.100.50:443
     Status     : Running
     Default    : Yes

   [Heartbeat Monitor]
     Status     : ALIVE (4s ago, packets: 142)

   [Recent Error]
     None (Logs are clean)

   ==============================================================================
  ```

---

### 3.3. `connect` / `up` / `start` (VPN Connect)

> **v1.0.5 `--debug` 옵션**: `openconnectsg connect [<profile>] --debug` 는 서비스를 거치지 않고 현재 콘솔에서 `openconnect.exe` 를 직접 실행하여 원시 출력을 실시간으로 표시합니다. 어떤 파일도 생성하지 않으며 `Ctrl+C` 로 종료합니다. 연결 실패 시에는 이벤트 로그 안내(`openconnectsg logs <profile>`)가 표시됩니다.

선택한 프로필로 VPN 터널 연결을 시작합니다.

- **문법**:
  ```powershell
  openconnectsg connect [<profile>]
  openconnectsg up [<profile>]         # connect의 단축 별칭
  openconnectsg start [<profile>]      # connect의 호환 별칭
  ```
- **인자**:
  - `<profile>` *(선택)*: 연결할 프로필의 번호, 별칭, 계정명 등. 생략 시 기본 프로필(`default`)로 연결합니다.
- **주요 동작 및 정책**:
  - **단일 접속 정책(Single Connection Policy)**: 다중 터널 충돌을 방지하기 위해 대상 외에 현재 실행 중인 다른 모든 `openconnect_*` 서비스를 **자동으로 정지(`disconnect`)** 한 뒤 연결합니다.
  - 연결 성공 시 해당 프로필을 **기본 프로필(`default`)로 자동 갱신** 합니다.
  - 서비스 시작 후 최대 15초간 상태를 폴링하여 `Running` 여부를 확인합니다.
- **실행 예시**:
  ```powershell
  > openconnectsg connect 1

   ==============================================================================
    OpenConnectSg :: Connect
   ==============================================================================

   [2/2] Starting service...
     Target Service : openconnect_203.0.113.10_443_a1b2c3d4
     Waiting for running status...
     Service reached Running status.

   ==============================================================================
    Status: Running
   ==============================================================================

  > openconnectsg connect 2

   ==============================================================================
    OpenConnectSg :: Connect
   ==============================================================================

   [1/2] Enforcing single-tunnel policy...
     Disconnecting other active session: openconnect_203.0.113.10_443_a1b2c3d4...
     Conflicting sessions closed.

   [2/2] Starting service...
     Target Service : openconnect_198.51.100.50_443_e5f6g7h8
     Waiting for running status...
     Service reached Running status.

   ==============================================================================
    Status: Running
   ==============================================================================
  ```

---

### 3.4. `disconnect` / `down` / `stop` (VPN Disconnect)

지정한 프로필 또는 실행 중인 모든 VPN 연결을 안전하게 해제합니다.

- **문법**:
  ```powershell
  openconnectsg disconnect [<profile|all>]
  openconnectsg down [<profile|all>]       # disconnect의 단축 별칭
  openconnectsg stop [<profile|all>]       # disconnect의 호환 별칭
  ```
- **인자**:
  - `<profile>`: 해제할 특정 프로필 번호, 별칭, 계정명.
  - `all` *(또는 인자 생략)*: 현재 실행 중인 모든 openconnect VPN 서비스를 일괄 정지.
- **실행 예시**:
  ```powershell
  # 전체 연결 일괄 해제
  > openconnectsg disconnect all

   ==============================================================================
    OpenConnectSg :: Disconnect
   ==============================================================================

   Stopping active tunnels:
     - openconnect_203.0.113.10_443_a1b2c3d4 ... Stopped.

   ==============================================================================
    Status: Disconnected
   ==============================================================================
  ```

---

### 3.5. `setup` / `add` (New Profile Setup Wizard)

새로운 VPN 접속 정보를 대화형으로 입력받아 서비스 및 자격증명을 안전하게 등록합니다.

- **문법**:
  ```powershell
  openconnectsg setup
  openconnectsg add         # setup의 별칭
  openconnectsg install     # 이전 버전과의 호환 별칭
  ```
- **대화형 입력 및 자동 감지 항목**:
  1. **원격VPN서버 주소(IP 또는 도메인)**: 예: `198.51.100.50` 또는 `vpn.example.com`
  2. **원격VPN서버 포트 [443]**: 엔터 입력 시 기본 443 포트 적용
  3. **게이트웨이 시그니처 자동 감지 및 벤더 선택**:
     - TLS 인증서(Subject/Issuer), HTTP 쿠키(`webvpn`, `SVPNCOOKIE`), 리다이렉트 응답을 분석하여 게이트웨이(Cisco AnyConnect / Fortinet SSL-VPN) 자동 감지
     - 감지된 벤더를 추천 기본값으로 제안 (`[1] Cisco AnyConnect (Auto-detected) [2] Fortinet SSL-VPN [3] Other`)
  4. **터널 그룹(AuthGroup) 자동 탐색 (Cisco AnyConnect 선택 시)**:
     - Cisco WebVPN 포털에서 실시간으로 구성된 터널 그룹 목록을 질의·표시하고 원하는 그룹 입력/선택
  5. **사용자 계정**: VPN 계정 아이디
  6. **비밀번호 (숨김 입력)**: 마스킹 처리되어 화면에 노출되지 않음
- **자동 수행 작업 (7단계)**:
  1. 프로필 디렉터리 생성 (`profiles/<service_name>/`)
  2. NSSM 2.24 바이너리 확인 및 **공식 SHA256 체크섬 무결성 검증**
  3. openconnect v9.21 다운로드 및 설치
  4. 프로필 설정 파일(`openconnect.conf`, `user.txt`, `group.txt`) 생성 (벤더별 최적 옵션 자동 주입)
  5. Windows DPAPI(LocalMachine)를 이용한 비밀번호 암호화 저장(`pw.bin`) 및 SYSTEM/Admin NTFS ACL 적용
  6. 서버 인증서 지문(`pin-sha256`, RFC7469) 자동 프로빙 및 저장
  7. 통합 데몬 러너(`service-run`) 기반 NSSM Windows Service 등록 및 기동

---

### 3.6. `tray` / `gui` (System Tray GUI & Network Route Inspector)

Windows 시스템 트레이(알림 영역)에 상주하는 WinForms GUI 도구를 실행합니다.

- **문법**:
  ```powershell
  openconnectsg tray
  openconnectsg gui          # 호환 별칭
  ```
- **주요 기능**:
  - 알림 영역 트레이 아이콘 색상으로 터널 연결 상태 실시간 표시 (초록=연결됨, 노랑=연결 중, 회색=연결 끊김)
  - 메인 UI 창 및 트레이 우클릭 컨텍스트 메뉴(프로필별 하위 메뉴 ▸ 연결 / 연결 해제)에서 프로필 연결/해제 제어
  - 창 닫기(`X`) 클릭 시 백그라운드 트레이로 안전하게 최소화 (Close-to-tray)
  - **네트워크 경로 분석**: 물리 Egress 어댑터(Wi-Fi SSID, 로컬 IP, 게이트웨이), VPN 가상 IP/DNS, Full vs Split 터널 판별
  - **대역 계층도(Route Hierarchy View)**: 사설 및 공인 CIDR 대역을 트리 형태로 그룹화하여 시각화
  - **주소 경로 조회기(Route Resolver)**: 특정 IP 또는 도메인이 VPN 터널 또는 로컬 물리망 중 어디로 라우팅되는지 실시간 조회
  - **로그온 시 자동 실행**: 작업 스케줄러(`RunLevel=Highest`)를 통해 부팅 시 UAC 팝업 없이 트레이 무인 자동 기동 지원
  - **호스트 북마크 연동** ([3.15](#315-bookmark--bm--open-host-bookmarks) 참조):
    - 메인 창 목록 위의 **VPN 프로필 / 호스트 북마크** 토글로 북마크 목록(상태·이름·대상·종류·VPN)을 표시합니다. 상태는 VPN이 연결된 북마크에 한해 대상 `host:port` TCP 응답 여부(`응답` / `응답 없음` / `확인 중…`)를 비동기로 점검하며, VPN이 꺼져 있으면 `VPN 꺼짐`, 매핑된 프로필이 없으면 `VPN 미등록` 으로 표시합니다.
    - **Quick Connect**(더블클릭, `Enter`)는 CLI `openconnectsg open <id> --yes` 와 같은 엔진을 호출합니다: 터널 확인 → 필요 시 자동 연결 → 도달성 점검 → SSH(`wt.exe`/`ssh.exe`)·브라우저·`mstsc.exe` 실행. 다른 VPN이 연결되어 있으면 단일 터널 정책에 따라 먼저 전환 여부를 묻습니다.
    - 트레이 우클릭 메뉴: **북마크 → [VPN 프로필] → 북마크(SSH/Web/RDP)**, 하단의 **북마크 관리…**.
    - **`Ctrl+B`** 또는 **북마크 관리…** 로 추가/수정/삭제 대화상자를 엽니다. 입력은 CLI와 같은 검증을 거치며 `bookmarks.json`(기본 `%LOCALAPPDATA%\OpenConnectSg`)에 즉시 저장되고, CLI에서 파일을 바꾸면 3초 이내에 목록에 반영됩니다. 비밀번호/토큰 입력란은 없습니다.
  - **단축키**: `F5` 새로고침, `Enter` 연결 / 북마크 열기, `Delete` 연결 해제, `Ctrl+N` 새 프로필, `Ctrl+B` 북마크 관리

---

### 3.7. `alias` / `label` (Assign Profile Alias)

프로필을 번호나 복잡한 서비스명 대신 짧은 단어로 호출할 수 있도록 별칭(Alias)을 부여합니다.

- **문법**:
  ```powershell
  openconnectsg alias <profile> <alias>
  openconnectsg label <profile> <alias>    # 호환 별칭
  ```
- **인자**:
  - `<profile>` *(필수)*: 대상 프로필 번호, 계정명.
  - `<alias>` *(필수)*: 새로 부여할 별칭 문자열 (공백 없음).
- **실행 예시**:
  ```powershell
  > openconnectsg alias 1 office

   ==============================================================================
    OpenConnectSg :: Assign Alias
   ==============================================================================
     Target Profile  : openconnect_203.0.113.10_443_a1b2c3d4
     Assigned Alias  : office
   ==============================================================================

  # 이후 별칭으로 바로 접속 가능
  > openconnectsg connect office
  ```

---

### 3.7. `default` (Set Default Profile)

기본 프로필 포인터(`profiles/default.txt`)를 수동으로 지정합니다.

- **문법**:
  ```powershell
  openconnectsg default <profile>
  ```
- **인자**:
  - `<profile>` *(필수)*: 기본으로 설정할 프로필 번호, 별칭 등.
- **실행 예시**:
  ```powershell
  > openconnectsg default 2

   ==============================================================================
    OpenConnectSg :: Set Default Profile
   ==============================================================================
     Default Profile : openconnect_198.51.100.50_443_e5f6g7h8
     Alias / User    : lab (dev_user)
   ==============================================================================
  ```

---

### 3.8. `remove` / `rm` / `delete` (Delete Profile & Service)

등록된 프로필 구성 및 윈도우 서비스를 완전히 삭제합니다.

- **문법**:
  ```powershell
  openconnectsg remove <profile>
  openconnectsg rm <profile>       # 단축 별칭
  openconnectsg delete <profile>   # 별칭
  ```
- **인자**:
  - `<profile>` *(필수)*: 삭제할 대상 프로필.
- **주요 동작**:
  1. 서비스가 현재 실행 중인 경우 자동으로 먼저 정지합니다.
  2. 안전을 위해 사용자에게 확인 프롬프트를 요청합니다 (`yes` 입력 시 진행).
  3. NSSM 서비스 등록을 완전히 제거(`nssm remove confirm`)합니다.
  4. 프로필 폴더(`profiles/<svc>`)를 디스크에서 영구 삭제합니다.
- **실행 예시**:
  ```powershell
  > openconnectsg rm 2

   ==============================================================================
    OpenConnectSg :: Remove Profile
   ==============================================================================

   Target Profile:
     Name   : openconnect_198.51.100.50_443_e5f6g7h8
     User   : dev_user
     Status : Stopped

   This will stop the service, unregister it, and purge the profile directory.
   Type 'yes' to proceed: yes

   Removing profile and service...
     - Service stopped
     - Service unregistered
     - Profile files purged

   ==============================================================================
    Profile removed successfully.
   ==============================================================================
  ```

---

### 3.9. `uninstall` / `un` / `purge` (Remove Tool & Dependencies)

등록된 모든 VPN 터널과 서비스를 중지 및 해제하고, 사용자가 선택한 범위에 따라 `openconnectsg` 또는 OpenConnect CLI/NSSM을 삭제합니다.

- **문법**:
  ```powershell
  openconnectsg uninstall [<scope>]
  openconnectsg un [<scope>]        # 단축 별칭
  openconnectsg purge [<scope>]     # 별칭
  ```
- **인자**:
  - `<scope>` *(선택)*: 삭제 범위 (`app`: openconnectsg만 삭제 / `full`: CLI 및 NSSM 포함 전체 삭제). 생략 시 대화형 프롬프트가 표시됩니다.
- **삭제 범위 (Scope)**:
  1. **openconnectsg only (`app`)**:
     - 모든 등록된 윈도우 서비스 중지 및 등록 해제
     - `profiles` 및 `bin` 디렉터리 삭제
     - 시스템 PATH에서 `bin` 제거
     - OpenConnect CLI(`openconnect.exe`) 및 NSSM 유지
  2. **Full Purge (`full`)**:
     - `openconnectsg` 전체 삭제
     - OpenConnect CLI 무인 제거 및 디렉터리 정리
     - NSSM(`C:\Program Files\nssm`) 디렉터리 완전 삭제
     - 모든 시스템 환경변수 정리
- **실행 예시**:
  ```powershell
  > openconnectsg uninstall

   ==============================================================================
    OpenConnectSg :: Uninstaller & Purge Utility
   ==============================================================================

   Select uninstallation scope:
     [1] openconnectsg only (Recommended)
     [2] Full Purge
     [q] Cancel / Abort

   Enter your choice [1/2/q]: 1
   Are you sure you want to proceed with uninstallation? (Type 'yes' to proceed): yes

   [1/3] Terminating active tunnels and unregistering services...
   [2/3] Cleaning openconnectsg profiles and System PATH...
   [3/3] Preserving OpenConnect CLI and NSSM binaries.

   ==============================================================================
    openconnectsg uninstallation completed successfully.
    OpenConnect CLI and NSSM have been preserved.
   ==============================================================================
  ```

---

### 3.10. `upgrade` / `update` (System Upgrade)

> **v1.0.5 참고**: v1.0.4c 이하에서 v1.0.5로의 *최초* 업그레이드는 구버전 코드가 수행하므로, 기존 텍스트 로그(`logs\`, NSSM `AppStdout`/`AppStderr`) 정리가 각 프로필의 다음 서비스 시작/`connect` 시점으로 지연됩니다. 즉시 정리하려면 `openconnectsg upgrade --force` 를 한 번 더 실행하십시오. 자세한 내용은 [트러블슈팅 ⑦](troubleshooting.md)을 참조하십시오.

설치된 `openconnectsg` 바이너리를 최신 버전으로 갱신하고, 변경 사항이 있을 경우 실행 중인 터널 서비스를 동기화합니다. 이미 최신 버전인 경우 터널 중단 없이 업그레이드를 건너뜁니다.

- **문법**:
  ```powershell
  openconnectsg upgrade [<source_path>] [--force]
  openconnectsg update [<source_path>] [--force]    # upgrade의 단축 별칭
  ```
- **인자 및 옵션**:
  - `<source_path>` *(선택)*: 업데이트할 Git 저장소 또는 소스 디렉터리 경로. 생략 시 원격 저장소(`https://github.com/sparklings/openconnectsg`)에서 직접 갱신합니다.
  - `--force`, `-f` *(선택)*: 최신 버전이 이미 설치되어 있어도 바이너리를 강제로 재배포하고 서비스를 재시작합니다.
- **주요 동작**:
  1. 관리자 권한을 확인하고, 일반 터미널인 경우 UAC 승격 팝업을 호출하여 안전하게 수행합니다.
  2. Git이 설치된 경우 원격 저장소를 최신으로 클론(`git clone --depth 1`)하여 소스를 확보합니다.
  3. Git이 없는 일반 PC인 경우, GitHub HTTPS 아카이브(ZIP)를 자동 다운로드 및 압축 해제합니다.
  4. **버전 비교 및 무중단 보호**: 설치된 버전과 대상 버전이 동일하면 파일 배포 및 서비스 재시작을 건너뛰어 활성 VPN 연결이 끊어지지 않도록 보호합니다.
  5. 새 버전이 감지되거나 `--force`가 지정된 경우 바이너리를 `C:\Program Files\OpenConnect\bin`으로 재배포하고 활성 서비스를 안전하게 재시작합니다.
- **실행 예시 (이미 최신 버전인 경우)**:
  ```powershell
  > openconnectsg upgrade

     ____                   ______                            __  _____      
    / __ \____  ___  ____  / ____/___  ____  ____  ___  _____/ /_/ ___/____ _
   / / / / __ \/ _ \/ __ \/ /   / __ \/ __ \/ __ \/ _ \/ ___/ __/\__ \/ __ `/
  / /_/ / /_/ /  __/ / / / /___/ /_/ / / / / / / /  __/ /__/ /_ ___/ / /_/ / 
  \____/ .___/\___/_/ /_/\____/\____/_/ /_/_/ /_/\___/\___/\__//____/\__, /  
      /_/                                                           /____/   
   ==============================================================================
    OpenConnectSg :: System Upgrade & Maintenance (v1.2.1)
   ==============================================================================

   [Step 1/3] Fetching latest release package...

     Source Type       : Remote Git Repository
     Repository URL    : https://github.com/sparklings/openconnectsg.git
     Cloning repository (depth 1)...
     Status            : Repository cloned successfully.

   [Step 2/3] Deploying updated binaries...

     Target Directory  : C:\Program Files\OpenConnect\bin
     Target Version    : openconnectsg 1.2.1 (Current: 1.2.0)
     Status            : Already up to date. No upgrade required.

   ==============================================================================
    Already up to date! (openconnectsg 1.2.1)
    No changes were made to binaries or active background services.
   ==============================================================================
  ```

---

### 3.11. `version` (Check Version & System Information)

현재 설치된 `openconnectsg`의 버전 및 저장소, 설치 경로 정보를 확인합니다.

- **문법**:
  ```powershell
  openconnectsg version      # 배너 및 상세 시스템 정보 표시
  openconnectsg -v           # 단일 라인 버전 문자열 출력 (스크립트 파싱용)
  openconnectsg --version
  ```
- **실행 결과 (`openconnectsg version`)**:
  ```powershell
     ____                   ______                            __  _____      
    / __ \____  ___  ____  / ____/___  ____  ____  ___  _____/ /_/ ___/____ _
   / / / / __ \/ _ \/ __ \/ /   / __ \/ __ \/ __ \/ _ \/ ___/ __/\__ \/ __ `/
  / /_/ / /_/ /  __/ / / / /___/ /_/ / / / / / / /  __/ /__/ /_ ___/ / /_/ / 
  \____/ .___/\___/_/ /_/\____/\____/_/ /_/_/ /_/\___/\___/\__//____/\__, /  
      /_/                                                           /____/   
   ==============================================================================
    OpenConnectSg :: System & Version Information (v1.2.1)
   ==============================================================================

    Version       : openconnectsg 1.2.1
    Binary Path   : C:\Program Files\OpenConnect\bin
    Profiles Path : C:\Program Files\OpenConnect\profiles
    Repository    : https://github.com/sparklings/openconnectsg
    Documentation : https://github.com/sparklings/openconnectsg#readme
  ```

---

### 3.12. `banner` (Display Welcome ASCII Banner)

`openconnectsg` 공식 Slant ASCII Figlet 웰컴 배너를 출력합니다.

- **문법**:
  ```powershell
  openconnectsg banner
  ```

---

### 3.13. `help` (Display Help)

전체 서브커맨드 요약 안내문과 아스키 배너를 출력합니다.

- **문법**:
  ```powershell
  openconnectsg help
  openconnectsg -h
  openconnectsg --help
  ```

### 3.14. `logs` / `log` (Windows Event Log Viewer)

OpenConnectSg 이벤트 로그(EVTX)를 터미널에서 조회합니다. 텍스트 로그 파일은 더 이상 존재하지 않습니다.

```powershell
openconnectsg logs [<profile>] [--tail <n>] [--level error|warn] [--raw] [--gui]
```

| 옵션 | 설명 |
|---|---|
| `<profile>` | 프로필 식별자(인덱스/별칭/계정명/서비스명 일부). 생략 시 전체 프로필 |
| `--tail <n>` | 표시할 최근 이벤트 수 (기본 15) |
| `--level error` / `--level warn` | `error` 는 오류만, `warn` 은 경고+오류만 |
| `--raw` | 이벤트 본문 전체(Profile/Server/Detail)를 한 줄로 표시 |
| `--gui` | Windows 이벤트 뷰어(`eventvwr.msc`)를 OpenConnectSg 사용자 지정 보기로 실행 |

**출력 예시**

```text
 ==============================================================================
  OpenConnectSg :: Windows Event Log Viewer (EVTX)
 ==============================================================================
  Filter     : Source=OpenConnectSg, Profile=All, Level=All, Tail=15
 ------------------------------------------------------------------------------
  TIME (LOCAL)       LEVEL  EID   PROFILE / MESSAGE
 ------------------------------------------------------------------------------
  11-27 09:30:10.002 INFO   1000  openconnect_gw_443_ab12cd34  Service started. Server: gw.corp.com:443
  11-27 09:30:14.890 INFO   2001  openconnect_gw_443_ab12cd34  VPN tunnel established. Detail: Connected as 10.20.1.50
  11-27 09:30:15.120 WARN   3000  openconnect_gw_443_ab12cd34  DTLS handshake failed; falling back to TLS.
 ==============================================================================
```

심각도별 색상: `ERROR`=Red, `WARN`=Yellow, `INFO`=Green. EventID 체계는 [EVTX 기술 가이드](evtx-technical-guide.md)를 참조하십시오.


---

### 3.15. `bookmark` / `bm` / `open` (Host Bookmarks)

접속 대상 호스트(SSH/HTTP(S)/RDP)를 VPN 프로필에 매핑해 두고 한 번에 실행합니다. 북마크에는 **비밀번호·토큰을 저장하지 않으며** (`password`/`token` 계열 키는 거부), SSH 키·브라우저·Windows 자격 증명 관리자에 인증을 위임합니다.

```powershell
openconnectsg bookmark list [--tag <tag>]            # 별칭: ls (인자 없이 bm 만 입력해도 목록)
openconnectsg bookmark add  [옵션]                   # -Name 이 없으면 대화형 마법사
openconnectsg bookmark edit <name|id> [옵션]         # 옵션이 없으면 현재값을 기본값으로 하는 대화형 편집
openconnectsg bookmark remove <name|id> [-Force]     # 별칭: rm, delete. 기본은 [y/N] 확인
openconnectsg bookmark show <name|id>                # 상세 + 매핑된 VPN 상태 + 실행 명령
openconnectsg open <name|id> [--no-connect] [--dry-run] [--no-check] [--yes]
```

`bm` 은 `bookmark` 의 별칭이고, `bookmark open` 은 `open` 과 같습니다. `--file <path>` 로 저장 파일을 지정할 수 있습니다.

| 추가/수정 옵션 | 설명 |
|---|---|
| `-Name` / `-Host` | 이름(1~64자), 호스트명 또는 IP |
| `-Proto` | `ssh` \| `http` \| `https` \| `rdp` |
| `-Port` | 1~65535 (생략 시 22/80/443/3389) |
| `-Vpn` | 매핑할 VPN 프로필(이름 또는 별칭, 등록된 프로필만 허용) |
| `-User` | SSH 계정 (`user@host`) |
| `-Path` | http/https URL 경로 (`/`로 시작) |
| `-Key` | SSH 개인키 파일 경로 (`ssh -i`) |
| `-Desc` / `-Tags a,b` | 설명, 태그 |
| `-Timeout` | VPN 연결 대기 시간(초, 기본 30) |
| `-AutoConnect` / `-NoAutoConnect` | 미연결 시 VPN 자동 연결 여부 (기본 true) |

**저장 위치(우선순위)**: `--file` > `OCSG_BOOKMARKS_FILE` > `%LOCALAPPDATA%\OpenConnectSg\bookmarks.json` > `%ProgramData%\OpenConnectSg\bookmarks.json` > `%ProgramFiles%\OpenConnectSg\bookmarks.json`. 읽기는 처음 존재하는 파일을 사용하고, 쓰기는 항상 사용자 저장소(`%LOCALAPPDATA%`)에 합니다(copy-on-write). 파일은 UTF-8(BOM 없음) 평문 JSON입니다.

**종료 코드**: `0` 성공, `1` 실행 오류(검증 실패, 대상 없음 등), `2` 사용법 오류(알 수 없는 하위 명령/옵션, 인자 누락).

**출력 예시 (`bm list`)**

```text
 ==============================================================================
  OpenConnectSg :: Bookmarks (2)
 ==============================================================================
  ID           NAME           TARGET               PROTO VPN            AUTO
 ------------------------------------------------------------------------------
  bm-prod-web  Prod Web 01    10.20.1.15:22        ssh   seoul          yes
  bm-wiki      Wiki           wiki.corp:443        https corp           no
 ------------------------------------------------------------------------------
  Store: C:\Users\me\AppData\Local\OpenConnectSg\bookmarks.json
 ==============================================================================
```

#### `open` 동작 순서와 옵션

1. **터널 상태 확인**: 매핑된 VPN 서비스가 `Running` 이고 터널 어댑터(`OpenConnect Tunnel`)가 올라와 있으면 `Connected` 로 보고 즉시 3단계로 진행합니다(재연결 없음).
2. **자동 연결** (`autoConnect=true` 이고 `--no-connect` 가 없을 때): 일반 사용자 세션이면 `connect` 단계만 UAC로 승격(숨김 창)하고 클라이언트는 승격하지 않은 채로 실행합니다. 다른 VPN이 연결되어 있으면 단일 터널 정책에 따라 전환 여부를 `[y/N]` 로 묻습니다(`--yes` 로 생략). 이후 `connectTimeout`(초) 동안 `Connected` 를 기다리며, 초과하면 원인 안내와 함께 종료 코드 1로 끝납니다.
3. **도달 가능성 점검**: 대상 `host:port` 로 TCP 연결을 시도합니다(`--no-check` 로 생략). 실패하면 원인(호스트 다운, 방화벽, 스플릿 터널 라우트 미전달, 잘못된 포트)을 안내하고 클라이언트를 실행하지 않습니다.
4. **클라이언트 실행**:

| 프로토콜 | 실행 |
|---|---|
| `ssh` | Windows Terminal이 있으면 `wt.exe new-tab --title <name> ssh -p <port> [-i <key>] [user@]host`, 없으면 `ssh.exe -p <port> ...` |
| `http` / `https` | 기본 브라우저로 `scheme://host[:port][path]` (기본 포트는 생략) |
| `rdp` | `mstsc.exe /v:host:port` |

| 옵션 | 설명 |
|---|---|
| `--no-connect` | VPN이 연결되어 있지 않으면 연결을 시도하지 않고 종료 코드 1로 중단 (`autoConnect=false` 인 북마크도 동일) |
| `--dry-run` | 아무것도 연결/실행하지 않고 상태와 단계별 계획(실행될 명령 포함)만 출력 |
| `--no-check` | TCP 도달 가능성 점검 생략 |
| `--yes` | 단일 터널 전환 확인 생략 |

비밀번호는 북마크에 저장하지 않습니다. SSH는 키(`-Key`) 또는 ssh-agent, 웹/RDP는 브라우저와 Windows 자격 증명 관리자에 인증을 위임합니다.

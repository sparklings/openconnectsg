# System Architecture and Core Design

본 문서는 **OpenConnectSg** 의 시스템 아키텍처, 프로세스 생명주기(Lifecycle), Windows 서비스 데몬 오케스트레이션, 그리고 커널 수준의 네트워크 터널 형성 원리를 상세히 기술합니다.

---

## 1. System Overview and Design Philosophy

OpenConnectSg는 독립적인 VPN 클라이언트가 아니며, Windows 환경에서 공식 **`openconnect.exe` (MinGW64-GnuTLS)** CLI를 백그라운드 Windows 서비스로 오케스트레이션하는 **PowerShell 래퍼 및 관리 프레임워크** 입니다.

### Core Design Principles
* **Zero Console Window**: 콘솔 창을 상시 띄워두지 않고 Windows 백그라운드 서비스(NSSM)로 안전하게 격리 구동.
* **Single Tunnel Enforcement**: 전역 뮤텍스(`Global\openconnectsg_mutex`)를 활용하여 다중 프로필 간의 라우팅 충돌 및 게이트웨이 경합 방지.
* **Kernel-Level Networking**: 고성능 가상 네트워크 어댑터인 **Wintun** 드라이버를 통해 초고속 터널링 구현.
* **Unified Dispatcher**: 과거의 동적 스크립트 생성 방식을 폐기하고, 단일 진입점인 `src/openconnectsg.ps1` 내부의 `service-run` 디스패처로 모든 데몬 실행 통일.

---

## 2. Overall Architecture Diagram

```mermaid
flowchart TD
    subgraph OS ["Windows Operating System"]
        Trigger["사용자 명령 또는 OS 부팅<br/><code>openconnectsg connect</code> / 자동 시작"]
    end

    subgraph NSSM_Layer ["NSSM Service Daemon (SCM & Supervisor)"]
        Service["NSSM 2.24 Daemon<br/><code>openconnect_&lt;host&gt;_&lt;port&gt;_&lt;tag8&gt;</code>"]
    end

    subgraph Runner_Layer ["OpenConnectSg Unified Runner"]
        Dispatcher["powershell.exe -File openconnectsg.ps1 service-run"]
        Mutex["Global Mutex 획득<br/><code>Global\openconnect_&lt;host&gt;_&lt;port&gt;_&lt;tag8&gt;</code>"]
        DPAPI["DPAPI LocalMachine 복호화<br/><code>pw.bin ➔ 메모리 로드</code>"]
        Sanitize["openconnect.conf 검증 및 살균<br/><code>Wintun 충돌 방지 & no-dtls 자동 주입</code>"]
    end

    subgraph Core_Engine ["OpenConnect Core VPN Engine"]
        OC["openconnect.exe (GnuTLS v9.21+)"]
        SSL["SSL-VPN Handshake<br/>RFC 7469 <code>pin-sha256</code> 서버 인증서 검증"]
        Wintun["Wintun Driver 동적 로드<br/>가상 L3 터널 어댑터 생성"]
    end

    subgraph Network_Stack ["Windows Kernel Network Stack"]
        VPNC["Routing Script<br/><code>vpnc-script-win.js</code>"]
        Kernel["Windows Kernel Routing Table<br/>Tunnel IP 할당 & Split Routing 경로 주입"]
    end

    Trigger -->|"서비스 시작 요청"| Service
    Service -->|"프로세스 감시 및 실행"| Dispatcher
    Dispatcher --> Mutex --> DPAPI --> Sanitize
    DPAPI -.->|"stdin Stream Pipe (메모리 직결 암호 주입)"| OC
    Sanitize -->|"--config openconnect.conf"| OC
    OC --> SSL --> Wintun
    Wintun -->|"네트워크 인터페이스 설정"| VPNC
    VPNC -->|"사내망 대역 경로 주입"| Kernel
```

---

## 3. Core Component Analysis

### 3.1 Service Naming Convention and Identifier (`tag8`)
각 프로필은 호스트, 포트, 사용자 계정을 기반으로 충돌 없는 고유 서비스명을 부여받습니다:
* **포맷**: `openconnect_<host>_<port>_<tag8>`
* **해시 생성 알고리즘**:
  $$\text{tag8} = \text{SHA256}(\text{"<host>|<port>|<user>"})[0..7]$$
* **프로필 디렉터리 경로**: `C:\Program Files\OpenConnect\profiles\<서비스명>\`

### 3.2 Unified Daemon Runner (`service-run`)
기존 버전에서 각 서비스마다 별도의 `.ps1` 배치 스크립트를 생성하던 레거시 구조를 완전히 제거했습니다.  
NSSM 서비스 등록 시 다음과 같이 표준 진입점을 등록합니다:

```powershell
nssm install $serviceName "powershell.exe" `
    "-ExecutionPolicy Bypass -NoProfile -File `"$binDir\openconnectsg.ps1`" service-run `"$serviceName`""
```

`service-run` 실행 시:
1. 전역 뮤텍스를 생성하여 동일 서비스의 중복 인스턴스 실행 방지.
2. `pw.bin`을 DPAPI로 복호화.
3. `.NET` `System.Diagnostics.Process`를 생성하여 UTF-8 `StreamWriter`로 암호를 프로세스 stdin에 주입.
4. 프로세스 종료 시 종료 코드(Exit Code)를 NSSM으로 정확히 전파하여 자동 재시작 수명주기 관리.

### 3.3 Wintun Virtual Network Interface
* **Wintun**: WireGuard 프로젝트에서 개발한 Windows 커널 전용 고성능 TUN 드라이버.
* **어댑터 생성 및 정리**:
  * 구버전에서 `interface=OpenConnectSg`로 인터페이스명을 고정했을 때 이전 어댑터 잠김으로 인해 `0x102` 타임아웃이 발생하던 문제를 해결.
  * 최신 버전(v0.1.2a+)에서는 `openconnect.conf` 내의 `interface` 지시어를 자동으로 제거(sanitize)하여 Wintun이 시스템 레벨에서 충돌 없이 동적으로 어댑터를 생성하도록 보장.

### 3.4 Split Routing
* `vpnc-script-win.js`가 VPN 연결 수립 후 방화벽 게이트웨이가 전달한 라우팅 대역만 시스템 라우팅 테이블에 주입합니다.
* 사용자의 일반 인터넷 트래픽(웹 브라우징, 유튜브, 외부 API)은 로컬 게이트웨이로 전송되고, 사내망 IP 대역만 Wintun 가상 터널로 통과합니다.

---

## 4. Directory & Deployment Layout

```
C:\Program Files\OpenConnect\
├── bin\                                  # 바이너리 및 실행 스크립트
│   ├── openconnectsg.ps1                # 메인 CLI 디스패처 및 데몬 러너 (v1.2.0)
│   ├── openconnectsg-bookmarks.ps1      # 호스트 북마크 모듈 (데이터 레이어, CLI, 실행 엔진; bookmarks.json 은 별도 위치)
│   ├── openconnectsg-tray.ps1           # WinForms 시스템 트레이 GUI 및 라우트 뷰어
│   ├── icons\                           # 트레이/창 상태 아이콘 (ocsg-<state>.ico, 멀티 해상도)
│   ├── openconnectsg.cmd                # PATH 연동용 셔틀
│   ├── init-openconnectsg.ps1           # 프로필 생성 및 검증 마법사
│   └── .installed                       # 설치 메타데이터 마커
├── profiles\                             # 등록된 VPN 프로필 저장소
│   └── openconnect_<host>_<port>_<tag8>\
│       ├── openconnect.conf             # openconnect CLI 설정 파일
│       ├── user.txt                     # 사용자 계정명
│       ├── pin.txt                      # RFC 7469 서버 인증서 SHA-256 핀
│       ├── label.txt                    # 프로필 단축 별칭(alias)
│       ├── pw.bin                       # DPAPI 암호화된 비밀번호 바이너리
│       └── heartbeat.status             # Keepalive 상태 스냅샷 (텍스트 로그는 생성하지 않음)
├── openconnect.exe                       # 공식 OpenConnect 바이너리 (v9.21)
├── wintun.dll                            # Wintun 가상 TUN 드라이버
├── vpnc-script-win.js                    # Windows 라우팅 구성 스크립트
└── ... (의존성 DLLs)
```

---

## 5. Logging Architecture (Windows Event Log)

v1.0.5부터 텍스트 로그 파일(`out.log`, `err.log`)은 생성되지 않으며, **Windows Event Log(`Application` 채널, 소스 `OpenConnectSg`)** 가 유일한 로그 원천입니다. 상세 설계는 [EVTX 기술 가이드](evtx-technical-guide.md)를 참조하십시오.

```mermaid
flowchart LR
    OC["openconnect.exe<br/>stdout / stderr"] -->|"리다이렉트 (파이프)"| Drainer["C# StreamDrainer<br/>인메모리 즉시 소비 (Drain)"]
    Drainer -->|"Heartbeat 집계"| HB["heartbeat.status"]
    Drainer -->|"패턴 분류 + 30초 스로틀"| EVT[("Windows Event Log<br/>Application / OpenConnectSg")]
    Runner["Do-ServiceRun / CLI / Setup"] -->|"Write-OcsEvent<br/>1000-1002, 2002, 3001, 4003, 5000-5001"| EVT
    EVT --> CLI["openconnectsg logs / status / connect"]
    EVT --> Viewer["eventvwr.msc<br/>사용자 지정 보기 ▸ OpenConnectSg"]
    EVT --> Tray["Tray GUI 이벤트 뷰어 버튼/메뉴"]
```

### EventID Taxonomy

| 범위 | EventID | 수준 | 의미 |
|---|---|---|---|
| 서비스 | 1000 / 1001 / 1002 | Info / Info / Error | 시작 / 정상 중지 / 비정상 종료 |
| 터널 | 2000 / 2001 / 2002 | Info | 연결 시도 / 터널 수립 / 해제 |
| 경고 | 3000 / 3001 / 3002 | Warning | DTLS→TLS 폴백 / 잔류 Wintun 소독 / Keepalive 지연 |
| 오류 | 4000 / 4001 / 4002 / 4003 | Error | 인증 거부 / Wintun 타임아웃 / 계정 잠금 / DPAPI 복호화 실패 |
| 관리 | 5000 / 5001 | Info | 프로필 생성·변경 / 업그레이드 완료 |

### Message Envelope
모든 이벤트 본문은 첫 줄이 `Profile: <서비스명>` 이며, 이어서 `Server:`, 요약 문장, `Detail:` (원시 라인) 순서로 기록됩니다. CLI는 이 `Profile:` 줄로 프로필별 필터링을 수행합니다.

### Legacy Migration
기존 설치의 NSSM `AppStdout` / `AppStderr` / `AppRotateFiles` / `AppRotateBytes` 레지스트리 값과 `logs` 디렉터리는 `connect`, `service-run`, `upgrade` 시 `Invoke-LogMigration` 이 자동 제거합니다.

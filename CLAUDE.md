# OpenConnectSg — AI Agent & Development Policy

이 문서는 이 저장소에서 작업하는 AI 에이전트(Claude Code 등)와 개발자가 따라야 할 **개발·운영 정책**입니다.
작업 전에 반드시 읽고 따릅니다.

- 코딩 규칙(명명, 인코딩, 암호화, 서비스 구조, 의존성 무결성, 단일 터널, 로깅)은 [.github/copilot-instructions.md](.github/copilot-instructions.md)가 **유일한 기준**입니다. 이 문서에 중복 기재하지 않습니다.
- 프로젝트 개요와 파일 구조는 [llms.txt](llms.txt), 구조 설계는 [docs/architecture.md](docs/architecture.md)를 참고합니다.

---

## 1. 브랜치 전략

| 브랜치 | 용도 |
|---|---|
| `main` | **릴리스 전용**. 버전 업그레이드·태그 시에만 사용. 직접 개발하지 않음 |
| `develop` | **기본 브랜치**. 기능 개발, 수정, 패치, 문서 작업 등 **모든 작업** |

- 위 2개 브랜치만 운영합니다. `hotfix/*`, `docs`, `wiki`, 기능 브랜치를 만들지 않습니다.
- 모든 변경은 `develop`에서 커밋하고 push합니다. 문서(`CHANGELOG.md`, `docs/`, `README.md`)는 코드와 같은 커밋에서 함께 수정합니다.
- 위키 성격의 문서는 `docs/wiki/`에 둡니다.
- 긴급 수정도 예외 없이 `develop`에서 작업한 뒤 릴리스 절차(§4)로 `main`에 반영합니다.

## 2. 이슈 운영

- **모든 작업은 GitHub 이슈를 먼저 등록한 뒤 수행합니다.** 이슈 없이 코드·문서를 변경하지 않습니다.
- 이슈 제목 접두사: `[FEAT]`, `[BUG]`, `[DOCS]`, `[CHORE]` (양식: `.github/ISSUE_TEMPLATE/`).
- 작업 완료 시 이슈 본문의 체크박스를 `[x]`로 갱신하고 이슈를 종료합니다.
- 종료 사유
  - `completed`: 코드로 실제 구현·반영된 경우
  - `not planned`: 구현하지 않기로 했거나 다른 이슈로 대체된 경우
  - 구현되지 않은 항목을 `completed`로 닫지 않습니다.
- 기본 브랜치가 `develop`이므로 `develop`에 반영된 커밋 메시지의 `Closes #N`은 이슈를 자동 종료합니다.
- 로드맵과 진행 현황은 GitHub 이슈로만 관리합니다. 별도 `todo.md`를 두지 않습니다.

## 3. 커밋 규칙

- [Conventional Commits](https://www.conventionalcommits.org/) 형식: `type(scope): 요약 (refs #N)`
  - 주요 type: `feat`, `fix`, `docs`, `chore`, `refactor`, `test`
  - 이슈를 닫는 마지막 커밋에는 본문에 `Closes #N`을 넣습니다.
- 본문에는 변경 내용을 항목별로 요약합니다.
- 비밀 정보(토큰, 비밀번호, 인증서 개인키 등)를 커밋·이슈·로그에 남기지 않습니다.

## 4. 테스트 (push 전 필수)

- 테스트는 `tests/`의 Pester 3.4(Windows PowerShell 5.1)이며, CI 없이 **로컬에서 실행**합니다. 상세는 [tests/README.md](tests/README.md).
- **`develop`(및 `main`)에 push하기 전에 전체 테스트를 반드시 실행**하고 모두 통과해야 합니다.
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-AllTests.ps1
  ```
- clone 후 한 번 `tests\Install-GitHooks.ps1`을 실행하면 `.githooks/pre-push`가 push 전에 자동으로 테스트를 실행하고, 실패하면 push를 막습니다. 훅을 우회(`--no-verify`)하지 않습니다.
- 새 기능을 추가할 때는 해당 기능의 단위·통합 테스트를 같은 커밋에 추가합니다. `src\`에 새 파일을 추가하면 설치(`install-openconnectsg.ps1`)와 `upgrade` 복사 목록에도 반드시 추가합니다(`Distribution.Tests.ps1`이 검사).

## 5. 릴리스 절차

버전은 [Semantic Versioning](https://semver.org/lang/ko/), 변경 이력은 [Keep a Changelog](https://keepachangelog.com/ko/1.1.0/) 형식입니다.

1. `develop`에서 버전 번호와 `CHANGELOG.md`, 관련 문서(`README.md` 등)를 갱신하고 검증합니다.
2. `develop` → `main`은 **squash 병합**으로 반영하며, **PR 없이 로컬 명령으로 수행**합니다. 병합 커밋 메시지는 해당 릴리스의 변경 요약으로 작성합니다.
3. `main`의 병합 커밋에 `v<MAJOR>.<MINOR>.<PATCH>` 형식 태그(예: `v1.0.5`)를 붙이고 릴리스를 생성합니다.
4. **squash 병합 후 `develop`을 동기화합니다.** squash는 원본 커밋을 `main`에 가져오지 않으므로, `main`을 `develop`에 병합(`git merge main`)해 두 브랜치의 기준점을 맞춥니다. 강제 푸시(`--force`)는 하지 않습니다.
5. 릴리스에 포함된 이슈가 열려 있으면 종료 사유를 확인해 정리합니다.

### 로컬 명령 절차

```bash
git fetch origin
git checkout develop && git pull            # develop 최신화 확인
git checkout main && git pull
git merge --squash develop                  # develop 변경을 하나로 스테이징
git commit -m "release: vX.Y.Z — <변경 요약>"
git tag vX.Y.Z
git push origin main vX.Y.Z                 # main 과 태그 push
git checkout develop
git merge main                              # squash 후 기준점 동기화 (병합 커밋 생성)
git push origin develop
```

- `git merge --squash`는 커밋을 만들지 않으므로 직접 `git commit` 합니다. 충돌이 나면 중단하고 보고합니다.
- 태그 형식은 `v1.0.5`처럼 `v` + SemVer 입니다.

## 6. 에이전트 작업 원칙

- **지시받은 범위와 순서만** 수행하고, 완료 후 결과를 보고하고 멈춥니다.
- 예상치 못한 상황(인증 오류 403, 원격이 앞서 있음, 충돌 등)이 생기면 **작업을 멈추고 보고**합니다. 임의의 우회책을 쓰지 않습니다.
- 저장소 상태를 판단하기 전에 `git fetch`로 원격과 비교합니다.
- 코드는 사용자 허락 없이 작성·변경하지 않습니다. 파괴적 작업(브랜치·파일 삭제, 강제 푸시, 설정 변경)은 대상과 롤백 방법을 먼저 밝힙니다.
- 사용자가 제공한 토큰은 **명령 단위로만** 사용하며, 환경변수·파일·저장소에 영구 저장하지 않습니다. 출력에는 마스킹합니다.
- 이 문서와 `.github/copilot-instructions.md`가 충돌하면 코딩 규칙은 후자를, 운영 정책은 이 문서를 따릅니다.

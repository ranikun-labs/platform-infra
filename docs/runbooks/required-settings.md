# 필수 GitHub 설정 선언과 배포 전 누락 검사 (RPL-393)

## 무엇을 막는가

배포에 필요한 GitHub 변수(`vars`)·Secret(`secrets`)의 **이름**을 한 파일에 선언하고, 두 곳에서 막는다.

- CI: 워크플로가 참조하는 이름과 선언이 다르면 실패한다(선언 없는 참조, 참조 없는 선언, kind 불일치, environment 범위 불일치, 잘못된 `uses`, 이름 오타, `value` 같은 금지 키).
- 배포 job: 재사용 워크플로(`dev-ecs-release.yml` publish·deploy, `dev-lambda-release.yml` release·rollback)가 AWS 로그인 **앞에서** 필수 이름이 비어 있으면 멈춘다. 값은 읽지 않고 `!= ''` 불리언만 넘긴다. 출력은 이름만 낸다.

값·계정 번호·ARN·식별자는 선언 파일과 로그 어디에도 적지 않는다.

## 파일과 도구

- 선언: `config/required-settings.json`
  - `reusable_workflows`: 재사용 워크플로의 파일 → job → 항목. 여기서 필수 여부를 정한다.
  - `repositories.<저장소>.dev`: `repository`(저장소 수준)와 `environments.<이름>`(environment 수준). 호출 저장소가 재사용 job을 부르면 `{"uses": "<파일>#<job>"}`로 연결한다.
  - `prod`: 비워 둔다. 비어 있지 않으면 `validate`와 `scan`이 "PROD는 아직 지원하지 않는다"로 실패한다. DEV 선언만 검사한다.
- 도구: `scripts/required-settings` (Python 3 + PyYAML. 저장소 시험과 CI가 이미 쓰는 의존성이다. PyYAML이 없으면 `scan`은 명확한 FAIL로 멈춘다)
  - `validate [--root PATH]`: 스키마, 이름 형식, 중복, 알 수 없는 키, 존재하지 않는 `uses`, kind 충돌, `GITHUB_` 접두사, environment 등록 대조
  - `scan --repo NAME --root PATH`: `PATH/.github/workflows`의 참조와 선언을 **job 단위**로 대조
- 시험: `scripts/tests/test_required_settings.py` (`terraform-validate.yml`의 `scripts/tests` discover로 실행)

## scan 규칙 (job 단위 scope)

- job에 리터럴 `environment: <이름>`이 있으면 그 job의 참조는 같은 environment 선언 또는 repository 선언에 있어야 한다.
- environment가 없는 job과 파일 최상위 참조는 repository 선언만 인정한다.
- `environment: ${{ ... }}` 동적 표현은 파일의 어느 선언이든 있으면 통과하고 "확인 필요"로 낸다.
- 선언도 scope별로 참조가 있어야 한다. 참조 없는 선언은 실패다.
- 재사용 워크플로의 검사 step은 다음을 모두 만족해야 한다. 어기면 실패다.
  - 워크플로는 PyYAML로 구조를 읽는다. 중복 키, merge 키(`<<`), 문서 여러 개, 형식 이상, 빈 파일은 FAIL이다. 따옴표 키(`'if'`)와 들여쓰기 차이는 같은 구조로 읽는다.
  - 허용 키는 `name`, `env`, `run`뿐이다(따옴표 키도 같다). `if`, `continue-on-error`는 금지다.
  - `run` 본문은 필수 이름 목록으로 만든 표준 본문과 정확히 같아야 한다. 본문은 bash 내장 `for`·`[[`만 쓴다(외부 명령 없음). 그래서 PATH가 비어도 판정이 같다.
  - 필수 목록, 검사 step의 env 키, `reusable_workflows`의 필수 집합이 모두 같아야 한다.
  - 검사 job에서는 job 수준 `continue-on-error`·`defaults`·`BASH_ENV`와 `secrets: inherit`를 막는다. 재사용 워크플로에서는 워크플로 수준 `defaults`·`BASH_ENV`도 막는다.
  - 검사 step은 AWS 로그인 step보다 앞에 있다.
  - 여러 줄에 걸친 `${{`는 판정 불가로 실패한다(다른 저장소는 "확인 필요").
  - `secrets: inherit`와 `vars`/`secrets` 동적 색인은 platform-infra에서 실패, 다른 저장소에서는 "확인 필요"다.

## 새 설정 이름을 추가하는 법

1. 워크플로에 `vars.X` 또는 `secrets.X`를 추가한다.
2. `config/required-settings.json`에 같은 `kind`로 항목을 넣는다. 재사용 워크플로라면 해당 파일·job 목록에 넣고, 호출 저장소라면 그 저장소의 environment 또는 repository 범위에 넣는다.
3. 필수면 `required: true`. 빈 값이 정상 꺼짐이면 `false`. 근거는 워크플로와 스크립트를 읽고 `purpose`에 적는다.
4. 재사용 워크플로의 필수 이름이 바뀌면 검사 step의 `REQUIRED_SETTING_<이름>: ${{ vars.<이름> != '' }}` 줄을 같은 PR에서 맞춘다. 검사 step이 빠지면 `scan`이 실패한다.
5. `python3 -B scripts/required-settings validate --root .`와 `python3 -B scripts/required-settings scan --repo platform-infra --root .`를 실행한다.

## 신규 저장소 추가법

1. 그 저장소의 `origin/dev` 워크플로에서 `vars`·`secrets` 참조와 호출하는 재사용 워크플로를 읽는다(읽기 전용).
2. `repositories.<저장소>`를 만들고 `observed_sha`에 읽은 커밋을 적는다.
3. environment마다 `items`를 넣는다. `variables.tf`의 `repositories` 맵에 없는 environment는 `terraform_managed: false`와 `terraform_reason`을 적는다.
4. `scan --repo <저장소> --root <그 저장소 체크아웃>`으로 대조한다. 이 scan은 현재 CI에 연결되어 있지 않다. 실행 결과를 PR 본문에 적는다.

## 한계

- 실제 등록 여부(repository인지 environment인지)는 코드로 알 수 없다. 배포 job 안의 검사에서만 확인된다. 등록 위치는 UNKNOWN이다.
- 호출 저장소는 고정 SHA(`uses: ...@<sha>`)를 올려야 새 검사가 적용된다. 고정 SHA가 옛 버전이면 검사는 없다.
- carelog `pr-required.yml`의 `secrets: inherit`는 판정 불가라서 "확인 필요"로만 남긴다.
- 재사용 워크플로 밖의 job(예: carelog 직접 배포 job)에는 실행 시 검사가 없다. 선언 대조만 한다.
- 다른 저장소의 scan은 CI에 연결하지 않았다. 이 PR은 배포 워크플로 두 개와 선언·도구만 바꾼다.
- deploy environment 값은 publish 뒤에야 확인된다. 호출 측 입력(`migration_path_regex` 등)은 reusable 안의 기존 가드가 막고, 이 선언은 문서 역할이다.
- 검사 step은 이름이 있는 값만 비교한다. 값이 맞는지(예: ARN 형식)는 보지 않는다. 기존 job의 검사가 그대로 맡는다.

## 되돌리기

- 워크플로: 두 파일에서 `Check required settings are present` step과 그 env 줄을 지우면 이전 동작과 같다(검사 step 앞의 다른 step은 그대로다).
- 선언과 도구: `config/required-settings.json`, `scripts/required-settings`, `scripts/tests/test_required_settings.py`, 이 문서를 지운다.
- 호출 저장소는 이 PR과 무관하다. 호출 측 설정은 바꾸지 않는다.

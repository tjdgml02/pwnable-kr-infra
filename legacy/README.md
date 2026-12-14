# legacy/ — 비교용 레거시 런타임 (실행용 아님)

`challenge-runtime/`은 레거시 fd 문제의 실제 런타임 스크립트 원본이에요. `challenges/fd/`의 현대화 버전과 비교하려고 남겨 뒀어요.

| 파일 | 레거시 동작 | 문제점 | 현대화 (`challenges/fd/`, `docker-compose.yml`) |
|---|---|---|---|
| `run.sh` | `docker run --privileged` | 컨테이너 root가 사실상 호스트 root에 가까움. `chaos/escape_attempts.sh` 기준 탈출 프리미티브 9개 중 8개 ALLOWED | `cap_drop: ALL` + `SETUID`/`SETGID`만 허용, `read_only`, `/tmp` noexec, `pids_limit`, 내부 전용 네트워크. 9개 중 0개 ALLOWED |
| `loader.sh` | 접속마다 `unshare -m` + tmpfs `mount` | 이 두 동작 때문에 `CAP_SYS_ADMIN`(privileged)이 필요 | 컨테이너 자체가 격리 경계라서 접속별 mount가 필요 없음. `setpriv`로 uid만 내림 |
| `super.pl` | `fork \|\| do { ... }` | `pids_limit`에 걸려 fork가 실패하면 **PID 1 자신이 플레이어 셸로 exec되고**, 셸이 끝나면 서비스가 죽음(로컬 재현에서 exit 125로 확인) | `defined $pid`를 검사해서 fork가 실패하면 해당 접속만 끊음 |

웹 계층 레거시(Apache + PHP)는 DB 접속 정보와 사용자 데이터가 얽혀 있어서 공개 레포에 넣지 않았어요. 비교는 루트 README의 표로 대신해요.

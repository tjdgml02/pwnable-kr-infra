# pwnable.kr 인프라 현대화 — 하이브리드 워게임 플랫폼 운영 포트폴리오

국내 대표 워게임 플랫폼 **pwnable.kr**의 인프라를 운영하고 고도화한 기록이에요.
단일 서버(Apache + PHP + MySQL, 문제별 리눅스 계정)를 **웹 계층은 AWS, 59개 문제 환경은 교내 고사양 서버의 Docker 컨테이너**로 나눴어요.
그 과정에서 겪은 장애 대응, 격리, 자가 복구, 관측 체계를 코드로 정리했어요.

> **이 레포에서 보여주는 것과 안 보여주는 것**
> - 🟦 **[운영]**: 실제 운영 서버에서 측정한 수치와 조치예요. 운영 서버 주소, 계정, 실제 플래그는 공개하지 않아요.
> - 🟩 **[로컬 재현]**: 운영 서버를 공개할 수 없어서, 같은 구조를 노트북에서 `docker compose`로 재현했어요. 장애를 주입하고 복구되는 과정을 실제로 실행해 측정했어요. 스크린샷은 모두 이 환경에서 찍었어요.
> - 플래그는 전부 `TOSS{dummy_flag_*}` 더미예요. 문제 풀이(익스플로잇) 코드는 **의도적으로 넣지 않았어요.**

---

## 1. 레거시 vs 현대화

| 영역 | 레거시 | 현대화 |
|---|---|---|
| 웹 | 단일 서버 Apache + PHP + MySQL | React + Spring Boot (AWS EC2) + **RDS for MySQL** |
| 문제 격리 | 한 호스트에서 문제별 리눅스 계정 운영. Perl/Shell + mshare로 cgroup과 namespace를 수동 제어 | 문제마다 Docker 컨테이너 1개. 유형별(Shell / Binary / Python / QEMU 커널)로 하드닝 프로파일을 다르게 적용 |
| 권한 | `docker run --privileged`, 접속마다 `unshare -m` + `mount` | `cap_drop: ALL`, `no-new-privileges`, `read_only`, `tmpfs /tmp:noexec`, `pids_limit: 100`, `cpus: 1.0`, `memory: 1G`, 외부 통신이 막힌 내부 네트워크 |
| 공격 표면 | 웹과 문제가 커널·파일시스템을 공유. PHP/Apache 취약점이 문제 호스트까지 영향 | 웹(AWS)과 문제(교내)를 **물리적으로 분리**. 관리 포트는 루프백에만 바인딩하고 SSH 터널로 접근 |
| L4 프록시 | 포트마다 socat systemd 유닛 59개(`pluto-port-proxy@.service`), 연결마다 fork | **nginx stream 1개**(이벤트 기반), IP당 동시 연결 10개 제한, JSON L4 로그 |
| 장애 탐지 | 사람이 직접 확인. `failed` 상태 유닛이 방치되기도 함 | E2E 배너 헬스체크 + 자동 재시작 + 서킷 브레이커 + Discord 알림 |
| 관측 | 없음 | 별도 서버(Saturn)에 Prometheus + Loki + Grafana |
| 커널 장애 | 패닉이 나면 사람이 재부팅할 때까지 멈춤 | `kernel.panic=10`, `panic_on_oops=1`로 자동 재부팅. `vm.panic_on_oom=0` |
| 변경 관리 | 수작업 | Ansible(IaC) + GitHub Actions(CI: lint, 시크릿·플래그 게이트, E2E 장애 주입) |

## 2. 하이브리드 인프라 구성 🟦[운영]

```
                     Players (nc <GATEWAY_HOST> 10001~10059, 31337)
                                     │
             ┌───────────────────────▼────────────────────────┐
  AWS        │ Gateway  EC2 t4g.small (arm64 Graviton2)       │
             │ 2 vCPU · 1.8 GiB RAM + 2 GiB swap · Ubuntu      │
             │ nginx(SPA + /api) · Spring Boot · nginx L4 stream│──── RDS for MySQL (managed)
             └───────────────────────┬────────────────────────┘
                                     │ 교내 보안 지침상 허용된 경로만 (인바운드 제한 개방)
  KHU        ┌───────────────────────▼────────────────────────┐
             │ Compute  "Pluto"  x86_64 · 112 Core · 188 GiB   │
             │ 879 GB NVMe · Ubuntu 22.04  — 문제 컨테이너 59개  │
             │ (Docker Compose + QEMU)                         │
             └───────────────────────┬────────────────────────┘
                                     │ metrics / logs
             ┌───────────────────────▼────────────────────────┐
             │ Observability & Backup  "Saturn"  x86_64        │
             │ Prometheus + Loki + Grafana · 정기 백업과 격리 복구 검증(DR) │
             │ 관리 포트 127.0.0.1 바인딩 → SSH 터널로만 접근     │
             └────────────────────────────────────────────────┘
```
모든 주소는 `<GATEWAY_HOST>`, `<COMPUTE_HOST>`, `<OBSERVABILITY_HOST>`로 가렸어요(`automation-ansible/inventory.ini`).

## 3. 트러블슈팅

### #1 Gateway OOM 위험 → L4 프록시 통합 🟦[운영]
- **증상**
  - RAM 1.8 GiB, swap 0B인 EC2에서 socat 프로세스 59개가 연결마다 fork하며 떠 있었어요.
  - 접속이 불안정했고 OOM 위험이 있었어요.
- **조치**
  - 2 GiB swap을 추가했어요(`vm.swappiness=10`: swap은 평소에 쓰지 않고, OOM 직전에만 쓰는 완충 장치).
  - 이벤트 기반 **nginx L4 stream 하나로 무중단 전환**했어요. 포트 범위 하나를 단일 server 블록으로 처리해요.
  - `limit_conn per_ip 10`, JSON L4 로깅, logrotate를 적용했어요.
- **결과**: 프록시 데몬 **59개 → 1개**, 가용 메모리(available) **648 MiB → 822 MiB (+26.8%)**
- **코드**
  - [`gateway/nginx/stream-prod.conf.j2`](gateway/nginx/stream-prod.conf.j2)
  - [`gateway/host/99-pwnable-gateway.conf`](gateway/host/99-pwnable-gateway.conf)
  - [`gateway/host/logrotate-nginx-l4`](gateway/host/logrotate-nginx-l4)
  - [`automation-ansible/gateway.yml`](automation-ansible/gateway.yml): swap, sysctl, nginx, 레거시 socat 유닛 59개 폐기까지 멱등(idempotent) 플레이북으로 작성

### #2 조용한 장애 발굴 + 관측 평면 분리 🟦[운영]
- **발굴**
  - systemd 점검 중 `pluto-port-proxy@31337.service`가 **failed 상태로 방치**된 것을 찾았어요.
  - 아무도 알아채지 못한 사각지대 장애였고, 복구했어요.
- **조치 1: 관측 평면 분리**
  - 메인 연산 서버(Pluto)가 죽으면 관측 수단도 같이 죽는 구조였어요.
  - 그래서 **별도 서버 Saturn**에 PLG 스택을 구축했어요.
- **조치 2: 경량 로그 수집**
  - 1.8 GiB짜리 Gateway에는 에이전트 대신 **stdlib만 쓰는 Python 로그 전송기**를 `MemoryMax=32M` cgroup 제한으로 띄워서, L4 로그를 Loki로 모아요.
  - [`gateway/host/l4-log-shipper.py`](gateway/host/l4-log-shipper.py): logrotate 이후에도 이전 파일을 끝까지 읽고 새 파일로 넘어가요. 자체 테스트를 포함해요.
  - [`l4-log-shipper.service`](gateway/host/l4-log-shipper.service)
- **조치 3: 관리 포트 통제**: Grafana(3000)와 Prometheus(9091)는 `127.0.0.1`에만 바인딩하고 SSH 터널로만 접근해요.

### #3 컨테이너 격리 · 무중단 배포 · 자가 복구 🟦[운영] + 🟩[로컬 재현]
- **격리**
  - 리소스 제한(`cpus 1.0`, `memory 1G`, `pids_limit 100`)과 권한 최소화(`cap_drop ALL`, `no-new-privileges`, `read_only`, `tmpfs /tmp:noexec`)를 적용했어요.
  - 로그 로테이션은 `max-size 50m`이에요.
  - 설정 위치: [`docker-compose.yml`](docker-compose.yml)의 `x-chall` 앵커
- **무중단 배포** 🟦
  - 문제 서버는 연결이 오래 유지되는 TCP 셸 세션이에요.
  - 그래서 Blue(19001)/Green(29001) 포트를 두고, nginx upstream을 전환한 뒤 기존 연결이 자연스럽게 끝나기를 기다리는(connection draining) 방식으로 설계했어요.
  - *이 레포의 로컬 재현에는 포함하지 않았어요.*
- **자가 복구**: [`healer/healer.py`](healer/healer.py), 외부 라이브러리 없이 stdlib만 사용
  - L1: 컨테이너 상태 확인. 종료 원인이 OOMKilled인지, 어떤 exit code인지 구분해요.
  - L2: **E2E 배너 체크**. 실제로 접속해서 `\n`을 보내고 응답이 오는지 봐요. 그래서 "컨테이너는 running인데 서비스는 먹통"인 상황도 잡아요.
  - **서킷 브레이커**: 한 주기에 최대 3개까지만 재시작해요. 호스트 전체에 문제가 생겼을 때 재시작이 폭주하지 않게 막아요.
  - 모든 조치를 JSON 한 줄로 남겨요. 이 로그가 Loki와 Grafana로 이어지고, Discord 웹훅으로도 알려요.
- **커널 패닉 자동 재부팅** 🟦: `kernel.panic=10`, `kernel.panic_on_oops=1`, `vm.panic_on_oom=0`

## 4. 로컬 재현: 장애 주입과 복구 검증 🟩

```bash
cd toss
docker compose up -d --build                 # 문제 4개 + gateway + healer + PLG
pipx install --include-deps ansible           # 또는 brew install ansible
ansible-playbook automation-ansible/escape_test.yml
ansible-playbook automation-ansible/heal_test.yml
open http://127.0.0.1:3000                    # Grafana (로컬 전용 익명 Viewer)
```

| 시나리오 | 주입 방법 | 기대 동작 | 측정 결과 (Apple Silicon + colima x86_64) |
|---|---|---|---|
| **컨테이너 탈출 시도** | 가장 약한 fd 컨테이너 안에서 **root로** 9개 탈출 프리미티브 시도 ([`chaos/escape_attempts.sh`](chaos/escape_attempts.sh)) | mount, unshare, rootfs 쓰기, /tmp exec, sysrq, docker.sock, raw socket, 외부 통신, fork 폭주가 모두 차단돼야 함 | **하드닝: 0/9 ALLOWED**, 같은 스크립트를 레거시 방식(`--privileged`)으로 실행: **8/9 ALLOWED** |
| **OOM** | 메모리 256m 제한인 Python 문제에 개행 없이 600MB 전송 ([`chaos/oom.sh`](chaos/oom.sh)) | PID 1이 OOMKilled(exit 137)로 죽고 → healer 재시작 → 게이트웨이를 통해 배너 응답 | 탐지 **1~5초**, MTTR **6~11초** |
| **게스트 커널 패닉** | QEMU 커널 문제의 게스트 커널에 sysrq crash 발생 ([`chaos/kernel_panic.sh`](chaos/kernel_panic.sh)) | `Kernel panic - not syncing`이 기록되고 → QEMU 종료(`-no-reboot`) → 컨테이너 종료 → healer 재시작 | 탐지 **3~4초**, MTTR **40~55초** (대부분 중첩 TCG 에뮬레이션에서의 게스트 부팅 시간) |

- `heal_test.yml`은 **Loki API에서 healer 이벤트(heal_restart, heal_recovered)를 조회해서 원인과 MTTR을 assert**해요.
  - 즉 Grafana에 보이는 데이터 자체가 테스트의 근거예요.
- 커널 패닉은 **문제 VM의 게스트 커널**에서 일으켜요.
  - 호스트 커널을 패닉시키면 관측 스택까지 같이 죽어요.
  - 운영 호스트 쪽 대책은 위의 sysctl 자동 재부팅이에요.

### 재현하다가 발견한 레거시 버그
레거시 inetd 스타일 래퍼(`legacy/challenge-runtime/super.pl`)에는 아래 코드가 있어요.

```perl
fork || do { ...; exec @exec; }
```

- **문제**: `pids_limit`에 걸려 fork가 실패하면 undef가 반환돼요. 이 구문은 그 실패를 자식 프로세스로 착각해서 **PID 1(리스너) 자체를 플레이어 셸로 exec**해요.
- **결과**: 셸이 끝나면 서비스 전체가 죽어요(로컬에서 exit 125로 재현).
- **수정**: [`challenges/fd/super.pl`](challenges/fd/super.pl)에서 `defined $pid`를 검사하도록 바꿨어요. 이제 fork가 실패하면 해당 접속만 끊고 서비스는 유지돼요.
- 레거시 원본과의 비교는 [`legacy/README.md`](legacy/README.md)에 있어요.

### 스크린샷 (로컬 재현)
**Grafana 전체 대시보드**: 포트 UP, healer 조치, 원인별 재시작, 커널 패닉 로그, 탈출 차단 로그, L4 로그

![dashboard](docs/screenshots/grafana-dashboard.png)

**healer 이벤트**: OOMKilled / 커널 패닉 종료 → 재시작 → 복구 (탐지 시간 `detect_s`, 복구 시간 `mttr_s`)

![healer](docs/screenshots/healer-events.png)

**게스트 커널 패닉**: `Kernel panic - not syncing` → 컨테이너 종료 → 재시작 후 `guest kernel challenge up`

![kernel panic](docs/screenshots/kernel-panic-log.png)

**컨테이너 탈출 시도**: 컨테이너 안의 root가 시도한 9가지 모두 BLOCKED (같은 스크립트를 레거시 `--privileged`에서 돌리면 8/9 ALLOWED)

![escape](docs/screenshots/escape-blocked.png)

`heal_test.yml` 실행 결과(로컬, 콜드 스타트):
```
"msg": "PASS cause=OOMKilled oom_killed=True detected_in=1.2s MTTR=6.3s (container death -> first healthy E2E probe)"
"msg": "PASS cause=exited(code=0) oom_killed=False detected_in=4.0s MTTR=54.4s (container death -> first healthy E2E probe)"
localhost : ok=14  changed=2  unreachable=0  failed=0
```

## 5. 문제 유형별 하드닝 프로파일

| 유형 (대표) | 실행 방식 | 프로파일 | 예외와 이유 |
|---|---|---|---|
| Interactive Shell (`fd`) | perl 리스너가 접속마다 fork → `setpriv`로 플레이어 uid로 강등 | `cap_drop ALL` + `SETUID`/`SETGID` | **`no-new-privileges` 미적용**: 문제 자체가 setgid 바이너리로 flag를 읽는 구조인데, `no-new-privileges`를 켜면 setgid 비트가 무력화돼요. 대신 탈출 테스트는 이 가장 약한 프로파일을 기준으로 해요. |
| Pure Binary (`bof`) | socat fork, 처음부터 비특권 사용자로 실행 | 전체 적용 | 없음 |
| Python (`pyecho`) | Python 서비스가 PID 1 | 전체 적용, 메모리 256m | 없음 |
| QEMU 커널 (`kernel`) | QEMU가 PID 1 (TCG). 게스트 시리얼을 TCP로 노출 | 전체 적용 | 장애 주입용 시리얼은 컨테이너 내부 unix 소켓으로만 접근 가능 |

모든 문제 컨테이너는 `internal: true` 네트워크에 있어요. 인터넷과 호스트 LAN으로 나가는 통신이 없고, 플레이어 트래픽은 gateway(nginx L4)를 통해서만 들어와요.

## 6. 데이터 보호: 백업과 시점 복구 검증

"백업이 있다"가 아니라 **"원하는 시점의 데이터를 실제로 되살릴 수 있다"**를 확인하는 게 목표예요.

### 🟦[운영] RDS for MySQL
- 운영 DB는 RDS 자동 백업(스냅샷 + 트랜잭션 로그)으로 시점 복구(PITR)를 해요.
- 복구 훈련 절차를 스크립트로 정리했어요: [`backup/rds/rds_restore_drill.sh`](backup/rds/rds_restore_drill.sh)
  1. 원본은 건드리지 않고 **새 인스턴스로** 지정 시점 복구
  2. 복구 인스턴스는 격리: private 서브넷, 드릴 실행 호스트만 허용하는 보안그룹, 퍼블릭 접근 없음
  3. available이 될 때까지의 시간(RTO)을 재고, 테이블별 행 수를 확인
  4. 훈련용 인스턴스 삭제
- 비밀번호는 SSM Parameter Store에서 읽고, 파일에 두지 않아요.
- *AWS 리소스가 필요해서 이 레포의 CI에서는 실행하지 않아요.*

### 🟦[운영 적용용] RDS 일일 dump → Saturn 보관
RDS 자동 백업은 같은 AWS 계정 안에 있어서, 계정 자체가 사고 나면 함께 잃어요. 그래서 매일 04:30에 RDS 전체를 **교내 Saturn으로 dump**해 두 번째 사본을 만들어요: [`backup/rds/rds_dump.sh`](backup/rds/rds_dump.sh) + [`systemd/rds-dump.*`](backup/systemd)

| 처리 | 이유 |
|---|---|
| `--single-transaction` | 쓰기를 막지 않고 일관된 스냅샷 |
| 읽기 전용 백업 계정(`SELECT, SHOW VIEW, TRIGGER, EVENT`) + root만 읽는 옵션 파일 | 백업 계정이 새도 데이터를 바꿀 수 없음. 비밀번호는 명령줄·환경변수·이미지에 남지 않음 |
| `.part`에 쓰고 `-- Dump completed`가 있을 때만 확정 | 중간에 끊긴 파일이 정상 백업처럼 남지 않음 |
| sha256 + 최근 14개 보관 | 아래 복구 검증이 체크섬을 먼저 확인 |
| 26시간 동안 성공이 없으면 Grafana 알람 | dump 작업이 조용히 멈춘 것을 감지 |

```bash
sudo install -m 600 /dev/null /etc/toss/rds-backup.cnf   # [client] host/port/user/password/ssl-mode=REQUIRED
sudo install -m 755 -D backup/rds/rds_dump.sh -t /opt/toss/backup/rds/
sudo cp backup/systemd/rds-dump.* /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now rds-dump.timer
```

로컬 테스트: 데모 MySQL을 RDS 대신 쓰고 같은 읽기 전용 계정으로 3회 실행 → 3회 성공, 보관 개수 정리 동작, sha256 일치. 이어서 아래 복구 검증이 그 dump를 체크섬 확인 후 격리 복구해 통과(64,360행, RTO 51초).

### 🟦[운영 적용용] Saturn 일일 복구 검증
Saturn에 쌓인 dump가 **실제로 쓸 수 있는지**를 매일 05:30에 확인해요: [`backup/saturn_drill.sh`](backup/saturn_drill.sh) + [`systemd/`](backup/systemd)

| 검사 | 잡아내는 문제 | 실패 사유 |
|---|---|---|
| 최신 dump가 8일 이내 | dump 작업이 조용히 멈춤 | `dump_too_old` |
| 끝에 `-- Dump completed` 표시 | 전송 중 잘린 dump | `dump_truncated` |
| 네트워크 없는 컨테이너에 실제 복구 | 복구 자체가 안 되는 dump | `load_error` |
| 필수 테이블(users·tasks·solved_logs)에 행이 있음 | 빈 dump, 잘못된 스키마 | `required_table_empty` |
| 지난 성공 대비 행 수가 1% 넘게 줄지 않음 | 일부 테이블만 들어간 dump | `table_shrank` |
| 마지막 풀이 기록이 dump 시각과 48시간 이내 | 오래된 데이터·엉뚱한 DB를 dump | `data_stale` |

결과는 Loki(`{service="backup"}`)로 가고, 복구 검증용 Grafana 알람 두 개가 걸려 있어요([`alerting/backup.yml`](observability/grafana/provisioning/alerting/backup.yml)): 36시간 동안 성공이 없을 때, 실패 이벤트가 있을 때.

```bash
sudo install -m 755 -D backup/*.sh -t /opt/toss/backup/
sudo cp backup/systemd/restore-drill.* /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now restore-drill.timer
sudo systemctl start restore-drill.service && journalctl -u restore-drill -n 20   # 첫 실행 확인
```

로컬 테스트(합성 데이터, RDS 형식 dump: `.sql`, sha256 없음, CREATE DATABASE 없음): 정상 dump 통과, 잘린 dump·오래된 dump·2020년 데이터만 있는 dump·행 수가 줄어든 dump 모두 해당 사유로 실패했어요.

### 🟩[로컬 재현] 백업 → 사고 → 시점 복구 → 검증
같은 원리를 MySQL 컨테이너(합성 데이터만 사용)로 재현해서 Ansible로 검증해요.

| 단계 | 내용 | 코드 |
|---|---|---|
| 전체 백업 | `--single-transaction`으로 일관된 스냅샷 + 해당 binlog 위치 기록, sha256, 보관 개수(7개) 정리 | [`backup.sh`](backup/backup.sh) |
| binlog 보관 | 닫힌 binlog를 DB 호스트 밖으로 복사. 이 주기가 호스트 전체 손실 시 RPO 상한 | [`archive_binlogs.sh`](backup/archive_binlogs.sh) |
| 복구 검증 | 체크섬 확인 → **네트워크 없는 격리 컨테이너**에 복구 → binlog를 지정 시각까지 재생 → 테이블별 행 수 + `CHECKSUM TABLE` 비교 | [`restore_verify.sh`](backup/restore_verify.sh) |

```bash
docker compose up -d db loki
ansible-playbook automation-ansible/restore_test.yml
```

[`restore_test.yml`](automation-ansible/restore_test.yml) 시나리오:
1. 전체 백업 → 백업 **이후** 쓰기 100건 (binlog로만 되살릴 수 있는 데이터)
2. 사고 직전 DB 지문(테이블별 행 수 + 체크섬) 기록 → **`DROP TABLE`** 사고
3. **손상된 백업은 복구 전에 거부**되는지 확인 (`checksum_mismatch`)
4. 사고 1초 전 시점으로 격리 복구 → 지문이 **완전히 일치**해야 통과
5. 검증된 복구본으로 운영 DB를 복원 → 운영 DB 지문도 사고 전과 일치
6. 결과 이벤트가 Loki에 기록됐는지 확인 (Grafana "Backup / restore drills" 패널)

```
PASS restored to 2026-12-14 07:34:42 UTC (1s before DROP TABLE): 4 tables / 64159 rows identical
incl. 100 post-backup writes; corrupted backup rejected; primary repaired
```

만들면서 테스트가 잡아낸 실패도 기록해 둬요:
- **binlog 재생이 조용히 실패**: 공식 `mysql:8.4` 이미지에는 `mysqlbinlog`가 없어서 재생 단계가 아무것도 적용하지 않았어요. 명령 자체는 성공으로 끝났지만, 지문 비교에서 `logs` 테이블이 100행 → 0행으로 불일치해 **복구 실패로 잡혔어요.** → 디코딩만 Percona 8.4 이미지(네트워크 없음, 읽기 전용 마운트)로 하고, 파이프 실패도 복구 실패로 처리하게 고쳤어요.
- **준비 완료 오판**: `docker logs | grep -q`는 grep이 먼저 끝나면 pipefail 때문에 "준비 안 됨"으로 판정돼요(shellcheck SC2337). → 파이프 없이 비교하도록 수정.

## 7. CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml))
- **secrets-and-flags**
  - gitleaks(전체 커밋 이력)
  - 더미가 아닌 flag 파일이 있거나 실제 플래그 형식이 보이면 빌드 실패
- **config**
  - `docker compose config`
  - promtool, `nginx -t`
  - healer 컴파일, 로그 전송기 자체 테스트
  - shellcheck
  - ansible-lint(production 프로필), syntax-check
- **e2e** (수동 실행 `workflow_dispatch`): GitHub runner에서 스택 전체를 띄우고 `escape_test.yml`과 `heal_test.yml` 실행. QEMU TCG 부팅과 600MB OOM 주입 때문에 오래 걸려서, push마다 돌리지 않아요.

## 8. 디렉터리

```
challenges/        유형별 대표 문제 4개 (공개 배포용 바이너리 + 더미 플래그)
gateway/           nginx L4 (로컬/운영 템플릿), sysctl, logrotate, L4 로그 전송기 + systemd 유닛
healer/            자가 복구 데몬
observability/     Loki, Promtail, Prometheus(blackbox), Grafana 대시보드
chaos/             장애 주입: OOM, 게스트 커널 패닉, 탈출 시도
automation-ansible/ heal_test.yml, escape_test.yml, restore_test.yml (로컬 검증), gateway.yml (운영 IaC), inventory.ini
backup/            백업·binlog 보관·격리 복구 검증, saturn_drill.sh 운영 dump 일일 검증, rds/ RDS 일일 dump·복구 훈련 절차
legacy/            비교용 레거시 런타임 원본
```

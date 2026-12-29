# Operations and incident response / 운영 및 장애 대응

이 매뉴얼은 위 교육용 서비스 이름과 구성에서 작성했다. 상태 확인 명령은 먼저 읽기 전용으로 실행한다. 파일 삭제, DB 승격, OS 재설치, VM 강제 종료는 아래 절차에 포함되지 않는다.

## 1. 정상 상태 확인

Rocky 각 서버의 콘솔 또는 관리망 SSH에서:

```bash
hostname
uptime
free -h
df -hT
ip -br addr
ip route
nmcli device status
cat /proc/net/bonding/bond0
systemctl --failed
getenforce
```

기대: 관리 NIC 기본 경로, bond0의 .11~.14 IP, active-backup, 주 NIC 활성 상태, 예비 NIC link up. Bonding 출력의 실제 NIC·MAC·link failure count는 환경별로 다르다.

## 2. VRRP 및 HTTP

Rocky 1/2:

```bash
sudo systemctl status oxygen-ha-vrrp --no-pager
sudo systemctl status oxygen-ha-http --no-pager
ip -4 addr show dev bond0
sudo journalctl -u oxygen-ha-vrrp -n 50 --no-pager
```

Rocky 3/4 같은 별도 서비스망 노드에서:

```bash
curl -fsS --max-time 3 http://192.168.10.100:18080/
```

정상 소유자는 rocky1. VRRP 시험 동안 rocky2 응답으로 바뀐 뒤 rocky1 응답으로 복귀하는지 확인한다. VIP가 두 대에 나타나거나 아무 노드에도 없으면 Keepalived 상태, VRRP 통신, 방화벽, SELinux를 조사한다. 서비스 중단 및 승격을 무조건 재시도하지 않는다.

## 3. DB 상태

Rocky 1/2:

```bash
sudo systemctl status oxygen-ha-db --no-pager
sudo podman ps
sudo journalctl -u oxygen-ha-db -n 50 --no-pager
sudo podman exec --user 0 oxygen-ha-db mariadb \
  --defaults-extra-file=/run/secrets/oxygen-ha-db-client \
  -e 'SELECT @@server_id, @@global.read_only;'
```

Rocky 2:

```bash
sudo podman exec --user 0 oxygen-ha-db mariadb \
  --defaults-extra-file=/run/secrets/oxygen-ha-db-client \
  -e 'SHOW SLAVE STATUS\G' | grep -E 'Slave_IO_Running:|Slave_SQL_Running:|Seconds_Behind_Master:|Last_IO_Error:|Last_SQL_Error:'
```

정상 기대: Replica의 I/O 및 SQL 모두 Yes, read_only=1. 복제 중단 원인은 통신·계정·binlog·쿼리 오류 등으로 구분한다. Seconds_Behind_Master 값만으로 모든 지연·데이터 일관성을 증명할 수 없다.

사용자가 작성한 테스트 테이블 조회:

```sql
USE oxygen_ha_lab;
SHOW TABLES;
DESCRIBE events;
SELECT token, created_at FROM events ORDER BY created_at DESC LIMIT 10;
```

새 테스트 행의 복제 여부는 관리 스크립트 verify 또는 db-drill이 token으로 검사한다. 실습 코드는 DB 자동 승격/기존 데이터 재시드/reset을 구현하지 않는다. Replica에서 쓰기를 허용하거나 Primary 데이터를 삭제하지 않는다.

## 4. 백업 상태

Rocky 3/4:

```bash
sudo systemctl status oxygen-ha-backup.timer --no-pager
systemctl list-timers oxygen-ha-backup.timer
sudo journalctl -u oxygen-ha-backup.service -n 30 --no-pager
sudo ls -lh /var/lib/oxygen-ha-lab/backups
```

백업은 systemd로 매일 로컬 VM 시간 02:00에 예약되어 있다. 수동 restore 테스트는 관리 스크립트 backup 모드에서 독립 network-none 컨테이너로 이루어진다. 실제 DB에 덮어쓰지 않는다. 검증된 SQL dump와 SHA-256 파일을 함께 보관한다. 코드가 자동 retention을 수행하지 않으므로 디스크 여유 공간과 세대별 보관 정책을 직접 관리한다.

## 5. 모니터링과 경보

Rocky 4:

```bash
sudo systemctl status oxygen-ha-prometheus oxygen-ha-grafana --no-pager
sudo ss -lntp
curl -fsS http://127.0.0.1:3000/api/health
curl -fsSG http://127.0.0.1:19090/api/v1/query --data-urlencode 'query=up{job="oxygen-rocky"}'
```

| 지표 | 정상 기대 | 해석 |
|---|---|---|
| up | 4개 대상 1 | 수집 가능; 서버 전체의 정상 보장은 아님 |
| oxygen_bond_primary_active | 1 | Primary NIC 활성. 0은 예비 전환 또는 이상 |
| oxygen_vip_owner | 합계 1 | VIP 소유자는 한 대 |
| oxygen_db_alive | Rocky 1/2 각각 1 | 테스트 SQL 응답 성공 |
| oxygen_replica_io | Rocky 2에서 1 | 복제 I/O 스레드 Yes |
| oxygen_replica_sql | Rocky 2에서 1 | 복제 SQL 스레드 Yes |
| oxygen_backup_age_seconds | 0 이상, 93600 이하 | 최신 백업 나이; 정상 복원 여부는 별도로 검증 |
| oxygen_mem_available_percent | 관찰 | 가용 메모리 비율 |
| oxygen_load1 | 관찰 | 1분 load average |

경보 설정의 NoData 및 Error도 조사한다. 특정 노드에서 지표 일부만 사라지는 경우 모든 경보가 항상 이를 포착하는 것은 아니다. 백업 나이는 파일 생성 시점 지표이며 해시/복원 성공을 직접 대변하지 않는다.

## 6. 실제 해결한 장애 3건

| 증상 | 로그로 확인한 원인 | 수정 |
|---|---|---|
| VIP 연결 실패 | Keepalived HTTP 상태 점검 관련 SELinux 정책; boolean 적용 후 VIP 응답 확인 | 실습 승인 범위에서 keepalived_connect_any 활성화 및 서비스 재시작 |
| Prometheus 설치 실패 | port 9090 occupied (Cockpit 사용 확인) | 19090으로 대체하고 Grafana 데이터 소스와 SSH 터널 함께 정정 |
| Grafana 재시작 루프 | alert rule interval (15s) should be ... divided exactly by scheduler interval: 10 | 경보 평가 간격 10s로 수정, health API 확인, 7개 규칙과 상태 복구 확인 |

위 SELinux 변경은 보안 영향이 있으므로 실제 운영에서 동일하게 적용하기 전에 세밀한 최소 권한 정책을 검토한다. Grafana 정상 포트는 3000이고 Prometheus 정상 포트는 19090이다. 기존 Cockpit을 중단하지 않았다.

## 7. 장애 대응 체크리스트

1. 장애 감지: Grafana에서 rule과 instance, 발생 시각, 관련 그래프를 확인한다.
2. 영향 범위: SSH/관리망, bond0, VIP, SQL, 복제, 백업 중 영향을 받은 계층을 구분한다.
3. 원인 분석: systemctl, journalctl, ss, curl, ip 및 DB 상태를 확인한다.
4. 복구: 의도적 시험으로 멈춘 서비스만 다시 시작한다. 자동 복구 타이머 상태를 확인한다.
5. 검증: HTTP 응답, DB 신규 token 복제, 별도 백업 hash/restore, 경보 Firing → Normal을 확인한다.
6. 기록: 작업 시작/종료, 증상, 원인, 조치, 검증 및 남은 리스크를 티켓/로그에 기록한다. 민감정보는 공유 전 제외한다.

복구 가드가 실패하면 관리망/VM 콘솔에서 해당 서비스만 수동 복구한다. 예: 원래 시험의 DB는 rocky1에서 sudo systemctl start oxygen-ha-db. VRRP는 rocky1에서 sudo systemctl start oxygen-ha-vrrp. 백업 A는 rocky3에서 sudo systemctl start oxygen-ha-backup.timer. 호스트/서비스 자체가 정상이어야 복구가 가능하다.

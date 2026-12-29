# Reproduction guide / 구축 가이드

이 코드는 개인 교육 실습용 참조 구현이다. 기존 운영 시스템에 실행하지 말고, 4대의 별도 복제본 또는 신규 VM과 독립 백업으로 검증한다. 기본 관리망은 예시이며, 실제 IP·VMX 경로를 확인해 입력한다. 원본 가상 디스크, 스냅샷 및 파일은 이 패키지에 포함되지 않는다.

## 1. VMware와 게스트 준비

1. Rocky Linux 10-series 4대, 각 최소 2 vCPU, 4 GiB RAM을 실습용 기준으로 설정한다. 호스트 여유 RAM·SSD 용량을 확보한다 (백업 및 이미지 다운로드를 위한 공간도 필요).
2. hostname을 정확히 rocky1, rocky2, rocky3, rocky4로 지정한다.
3. 각각 NIC 1(NAT, VMnet8: 192.168.119.0/24), NIC 2 및 3(Custom VMnet2 Host-only: 192.168.10.0/24)를 구성한다. VMnet2의 호스트 IP는 192.168.10.1/24이며, DHCP 풀에서 .11~.14 및 VIP .100을 제외하고 다른 장치가 사용하지 않는지 확인한다. 세 NIC는 전원 켤 때 연결한다.
4. SSH 서버, NetworkManager, open-vm-tools, python3, ethtool, iputils, OpenSSH, sudo 및 systemd를 준비한다. 패키지 설치 가능 여부는 각 Rocky 버전에 따라 확인한다. 이 참조 HA 코드의 관리 NIC는 ens160, 서비스 Primary NIC는 ens224로 가정한다. 인터페이스명이 다르면 먼저 코드를 검토하고 조정한다.
5. 네 개의 SSH 호스트 키 지문을 VM 콘솔 또는 신뢰할 수 있는 방법으로 확인하고 WSL의 known_hosts에 등록한다. 스크립트는 strict host-key checking을 요구한다. 공유 SSH/sudo 비밀번호를 사용하는 일회 입력 방식은 교육용 편의이며, 운영에서는 계정별 키 및 승인된 비밀 관리 체계를 사용한다.
6. 데이터/VM 백업 및 콘솔 접근 수단을 확보한다. 실제 원본 실습은 클라우드 파일 스트리밍 환경에서 지연이 있었으므로 재현 시에는 로컬 직접 스토리지를 권장한다.

## 2. Bonding

저장소 루트에서:

```bash
cp config/vmware.example.json config/vmware.local.json
# vmware.local.json을 자신의 4대 VMX 경로(Windows 절대 경로)로 수정
bash automation/bonding/run.sh --config "$PWD/config/vmware.local.json" --mode plan
bash automation/bonding/run.sh --config "$PWD/config/vmware.local.json" --mode inspect
bash automation/bonding/run.sh --config "$PWD/config/vmware.local.json" --mode configure
```

- plan: VMX와 VMnet2 호스트 설정만 조회한다.
- inspect: VM을 부팅할 수 있지만 게스트 본딩을 변경하지 않는다.
- configure: 명시적으로 확인한 새 프로필만 구성한다. 기존 bond0은 기대값을 확인하며 자동 덮어쓰지 않는다.
- full: 설정 검사와 전체 4대 peer ping, NIC 장애 시험을 수행한다. NIC 장애 시험은 관리 NIC를 분리했음을 확인한 뒤 진행한다. 문제 발생 시 콘솔/관리망에서 주 NIC를 복구한다.

```bash
bash automation/bonding/run.sh --config "$PWD/config/vmware.local.json" --nodes 1,2,3,4 --mode full
```

VMware Tools가 준비되지 않거나 부팅에 시간이 오래 걸리면 중단해 콘솔과 게스트 상태를 확인한다. 실제 MAC은 각 VMX에서 읽는다. 이 스크립트는 VMX/스냅샷을 수정하거나 삭제하지 않는다.

## 3. VRRP, DB, 백업, 모니터링

### 네트워크 및 보안 preflight

HA 쪽 관리 주소 기본값은 **예시** 192.168.119.101~104이다. 아래에서는 각각 실제 관리망 주소로 바꿔서 명령을 실행한다. IP를 모른다면 게스트 콘솔에서 ip -br addr로 확인한다. 서비스망 IP는 변경하지 않는다.

```bash
HA_ARGS=(--user user --ip1 192.168.119.101 --ip2 192.168.119.102 --ip3 192.168.119.103 --ip4 192.168.119.104 --vip 192.168.10.100)
bash automation/ha/run.sh "${HA_ARGS[@]}" --mode plan
```

SELinux가 Enforcing이어도 Keepalived의 HTTP 검사 정책이 허용되지 않으면 스크립트가 중단된다. 원래 교육 환경에서는 Rocky 1 및 2에서 getsebool keepalived_connect_any 값을 확인한 결과 off였고, 해당 정책을 on으로 설정한 뒤 VRRP가 복구되었다. 이 변경은 Keepalived의 네트워크 연결 권한을 확장한다. **격리된 테스트 VM에서만** 기존 값을 기록하고 필요성을 검토한 뒤 관리자 권한으로 적용한다.

```bash
getenforce
getsebool keepalived_connect_any
# 원래 실습에서만 사용한 조치. 필요성 검토 후 실행:
sudo setsebool -P keepalived_connect_any on
```

기존 값이 off였고 실습을 철거하는 경우, 의존 서비스 영향을 확인한 후 원래 값으로 복원하는 계획을 세운다. SELinux 전체를 Permissive/Disabled로 바꾸지 않는다.

### 새 교육 VM에 배포

```bash
bash automation/ha/run.sh "${HA_ARGS[@]}" --mode all
```

OXYGEN-HA를 입력한 뒤 공유 SSH/sudo 비밀번호를 숨김 입력한다. 배포에는 패키지 설치, rootful Podman 컨테이너 생성, 서비스 및 방화벽 규칙, 테스트 행 삽입, 논리 백업 및 복원, VRRP 테스트가 포함된다. 기존 DB 데이터나 소유권이 확인되지 않은 이름과 충돌하면 중단될 수 있다. 운영 DB에 재실행하지 않는다.

생성된 서비스용 랜덤 비밀은 WSL의 ~/.local/state/oxygen-ha-lab/credentials.json(0600) 및 역할별 게스트 파일(0600)과 Podman Secret에 저장한다. 저장소에 복사하지 않는다. 기존 배포를 재확인할 때 원본 자격증명 상태를 보존해야 한다. 기존 정상 환경에는 전체 재설치 대신 verify를 권장한다.

```bash
bash automation/ha/run.sh "${HA_ARGS[@]}" --mode verify
```

### 포트 및 접속

| 포트 | 바인딩/용도 |
|---|---|
| TCP 22 | 관리망 SSH (기존) |
| VRRP IP protocol 112 | 서비스망의 Rocky 1/2 상호 통신 |
| TCP 18080 | HTTP 테스트 서비스, VIP |
| TCP 3307 | MariaDB 랩 DB (bond0 IP) |
| TCP 9109 | 각 노드의 bond0 metrics exporter |
| TCP 19090 | Rocky 4 loopback Prometheus |
| TCP 3000 | Rocky 4 loopback Grafana |

원래 실습에서 Cockpit의 9090이 사용 중이어서 Prometheus를 19090으로 변경했다. Grafana와 Prometheus는 인터넷으로 공개하지 않는다. 방화벽은 서비스망 범위만 허용하도록 조정하고 이미 열려 있는 다른 규칙 및 호스트 자체의 노출 여부도 확인한다.

WSL 별도 터미널에서 (실제 Rocky 4 관리 IP로 수정):

```bash
ssh -N -L 3000:127.0.0.1:3000 -L 19090:127.0.0.1:19090 user@192.168.119.104
```

Grafana: http://localhost:3000 ; Prometheus: http://localhost:19090. Grafana 초기 관리자 비밀번호 확인이 필요하면, 화면 로그·공유 폴더에 저장하지 않는 별도 터미널에서만 아래 명령을 실행한다. 기존 Grafana에서 비밀번호를 이미 바꿨다면 초기 생성 값과 다를 수 있다.

```bash
bash automation/ha/run.sh --mode password
```

### 경보와 검증

```bash
bash automation/ha/run.sh "${HA_ARGS[@]}" --mode alerts
```

ALERTS 확인 후 프로젝트 경보 JSON을 넣고 Grafana를 재시작한다. 웹 화면에서 Oxygen HA Alerts → Oxygen HA Rules, 10초 평가, 7개 경보의 상태 및 데이터 오류를 검증한다. 설정에 문제가 있으면 기존 파일을 복사한 경로로 복원 시도하지만, 이미 등록된 Grafana DB 리소스가 자동 삭제되는 것은 아니므로 UI와 로그를 별도로 확인한다.

## 4. 계획된 장애 시험

격리된 교육 환경에서만, 별도 콘솔 및 자동 복구 타이머를 준비한 상태로 실행한다. 각 모드는 DRILL 입력을 요구한다.

```bash
bash automation/ha/run.sh "${HA_ARGS[@]}" --mode vrrp-test
bash automation/ha/run.sh "${HA_ARGS[@]}" --mode backup-drill
bash automation/ha/run.sh "${HA_ARGS[@]}" --mode db-drill
```

db-drill은 180초 복구 안전장치를 먼저 설정한 후 Primary DB를 90초 중단하고 새 테스트 행의 복제를 확인한다. Grafana에서 Firing과 Normal을 직접 관찰한다. backup-drill은 A의 예약 타이머만 중단하고 B의 논리 백업 및 복원을 확인한다. 타이머가 시작되지 않았거나 시험 중 호스트가 정지하면 안전장치가 보장되지 않는다. 실패 시 [RUNBOOK.md](RUNBOOK.md)를 참고해 정상 상태를 확인한다.

## 5. 재현 한계

공개판은 원본 코드와 실습 중 확인한 포트·exporter·경보 패치를 정리하고 로컬 인벤토리, 명시적 승인 및 검사 기능을 추가한 것이다. 사용자 실환경에서 이미 검증된 것은 이전 실제 실습이며, 이 배포판 전체 새 설치를 다른 VMware 환경에서 실행하지 않았다. 라이브 테스트를 별도로 수행해야 한다. 이미지 버전 고정 및 패키지 호환성 검토, 인증 방식 개선, 백업 retention, 외부 알림, DB 승격·fencing 및 보안 강화는 별도 설계 범위이다.

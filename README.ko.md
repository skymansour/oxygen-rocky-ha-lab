# Oxygen Rocky Linux 이중화 및 장애 대응 프로젝트

[English README](README.md) · [구축 가이드](docs/SETUP.md) · [운영·장애 대응 매뉴얼](docs/RUNBOOK.md) · [검증 결과](evidence/RESULTS.md)

## 프로젝트 개요

Rocky Linux 가상머신 4대를 이용해 네트워크 이중화, DB 복제, 백업 이중화와 모니터링을 구축한 개인 교육 실습이다. 2026년 12월 28~29일(KST) VMware 환경에서 장애를 고의로 발생시키고 전환·감지·복구 여부를 확인했다.

목적은 단순 설치가 아니라 **구축 → 운영 → 장애 감지 → 원인 분석 → 복구 → 검증**의 전 과정을 경험하는 것이다.

| 노드 | 내부망 IP | 역할 |
|---|---|---|
| Rocky 1 | 192.168.10.11 | Keepalived VRRP MASTER, MariaDB Primary |
| Rocky 2 | 192.168.10.12 | VRRP BACKUP, MariaDB Replica |
| Rocky 3 | 192.168.10.13 | 독립 백업 A |
| Rocky 4 | 192.168.10.14 | 독립 백업 B, Prometheus, Grafana |
| VIP | 192.168.10.100 | HTTP 서비스 VIP (TCP 18080) |

각 서버는 별도 NAT 관리 NIC(ens160, 관리망)와 본딩용 두 NIC(원래 실습에서는 ens224·ens256)를 사용했다. 본딩은 active-backup, miimon=100ms, fail_over_mac=active 방식이다.

## 검증 결과

| 항목 | 실제 검증 |
|---|---|
| NIC 장애 전환 | 4대 모두 주 NIC 중단, 예비 NIC 활성화, 통신 및 주 NIC 복구 확인 |
| VRRP 전환 | HTTP VIP rocky1 → rocky2 → rocky1 |
| DB 복제 | Primary에 새로운 테스트 행 입력 후 Replica에서 조회 확인 |
| DB 장애 대응 | Primary DB 중단 후 경보 발생, 서비스 복구 및 새로운 행 복제 |
| 백업 이중화 | Rocky 3 예약 중단 중 Rocky 4 독립 백업·복원 성공 |
| 백업 무결성 | Rocky 3 및 4의 gzip·SHA-256 검증 |
| 모니터링 | Prometheus 4개 대상 정상 수집, Grafana 대시보드 |
| 경보 | DB, 복제 I/O 경보 발생 후 모든 경보 정상 복귀 |

NIC 전환 동안 각 100회 ping에서 Rocky 1, 4는 각각 1% 손실, Rocky 2, 3은 0% 손실을 관찰했다. 이 결과는 물리 스위치 이중화나 무중단 운영을 보장하지 않는다.

### Grafana 실습 화면

**DB 및 복제 I/O 장애 감지**

![실제 장애 시험 경보 발생](evidence/screenshots/grafana-firing.webp)

**복구 이후 7개 경보 정상**

![실제 복구 시험 정상 상태](evidence/screenshots/grafana-recovered.webp)

## 배운 내용

- 가상화 자원, Linux 인터페이스, 라우팅 및 본딩 관리
- Keepalived의 상태 전환과 VIP 인계
- MariaDB의 복제, read-only 정책, 논리 백업과 복원
- Prometheus의 수집 지표와 Grafana의 시각화·경보
- systemd 서비스 및 타이머 자동화
- 실제 에러 로그를 근거로 포트 충돌, SELinux 정책, 경보 평가 주기 오류를 수정하는 과정

## 공개 범위

실제 테스트에 사용한 원본 자동화 코드를 바탕으로 공개용으로 정리했다. 개인 로컬 경로, 실제 관리망 IP, MAC, 계정 비밀번호, 생성된 비밀값, 원본 VM과 DB, 전체 로그는 포함하지 않았다. 서비스망 IP는 실습 예제로 유지했다. 배포는 기본 계획 모드이며, 설치와 장애 시험은 확인이 필요하다.

기존 실습 검증 결과와 공개판 코드의 검증 범위를 구분한다. 공개판은 구문 검사·단위 테스트를 완료했지만 새 VMware 환경에서 전체 재배포하지는 않았다.

## 실전과의 차이

DB 자동 승격·fencing·split-brain 방지, 물리 호스트·스위치·백업 저장소 이중화, 모니터링 서버 이중화 및 외부 알림은 구현하지 않았다. 앞선 장애 실험 중 한 차례 read_only 조회값이 0으로 나온 불일치도 있어 장애 내내 Replica 쓰기 차단이 유지됐다고 단정할 수 없다. 비동기 복제는 백업을 대신할 수 없으며, 모든 장비가 한 VMware 호스트에 있는 실습은 실제 운영 HA 인증이 아니다.

## 실행 전 주의

본인이 소유하거나 관리 권한을 가진 격리된 실습 VM에서만 실행한다. 반드시 [구축 가이드](docs/SETUP.md)와 [운영 매뉴얼](docs/RUNBOOK.md)을 확인한다.

프로젝트 공개 시 자동화 코드와 증빙을 함께 제공하되, 실제 기업 운영 이력 또는 단독 개발로 과장하지 않는다.

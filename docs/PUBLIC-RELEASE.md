# 공개판 변경 이력 및 업로드 안내

## 원본 실습과 공개 코드의 관계

실제 사용자 환경에서 사용한 Bonding v1.0 및 HA v1.1.1 코드와 이후 수행한 수정·장애 드릴을 바탕으로 재구성한 공개용 참조판이다.

### 실습 중 확인한 수정
- Prometheus: 기존 9090 포트 충돌을 피해 19090 사용.
- Metrics exporter: Replica I/O/SQL 상태 조회에서 -N 옵션을 제외하도록 수정.
- Grafana alerting: 15초는 실제 스케줄러 10초 단위와 맞지 않아 실패했으므로 10초로 수정.
- 실제 시험에서 Keepalived HTTP 체크 관련 SELinux boolean 적용 후 VRRP를 복구.

### 공개판에서 추가·변경
- 기존 파일 시스템 개인 경로와 실제 관리 IP를 예시 인벤토리로 치환.
- 명시적인 로컬 VMX 목록과 plan 기본 모드, 안전 검증·호스트 키 검사를 적용.
- 새 Rocky 1에 기존 bond0을 요구하던 원본 제한을 제거하고 호스트명/대상 IP 확인을 추가.
- 실제 장애 드릴을 별도 명령으로 패키징하고 복구 가드를 추가.
- 7개 경보를 별도 JSON으로 관리. Grafana 설정 실패 시 파일 복원 시도.
- 한국어/영어 README, 재현 절차 및 운영 매뉴얼, 검증 근거, CI 구문/단위 테스트를 정리.
- 원본 및 공개판 검증의 범위를 구분. 공개판 변경 전체를 실제 VM에 재설치하지 않음.

### 제외한 정보
- 개인 Windows/WSL 경로, Google Drive/Dropbox 경로
- 원본 VMX/VMDK, MAC 주소, 원본 DB 및 백업
- 사용자 비밀번호, SSH 키, 토큰/생성 자격증명, 전체 원본 로그
- 스캔 로그의 내부 관리 주소 등 공개할 필요가 없는 식별자

서비스망 RFC1918 예시 주소, 프로젝트용 Rocky 노드명, 포트는 재현 목적상 유지했다. Grafana 스크린샷 2장은 실제 시험 화면이며 개인 계정명 및 인증정보가 보이지 않는 원본이다. 공개 전 소유자가 내용/정보 공개 범위를 다시 확인한다.

## GitHub 게시 방법

1. 압축을 풀고 oxygen-rocky-ha-lab 폴더 안에서 README.md가 보이는지 확인한다.
2. GitHub에 새 저장소를 만든다. 추천 이름은 oxygen-rocky-ha-lab이다. 기존 코드가 없는 빈 저장소가 편하다. 우선 Private으로 만들어 검토한 뒤 원하는 경우 Public으로 바꾼다.
3. README, 증빙 이미지, 소스 및 문서를 확인한다. 특히 개인 설정 파일이나 비밀번호를 추가한 상태에서 전체 업로드하지 않는다.
4. Git을 사용할 경우 아래 명령을 자신의 저장소 루트에서 실행한다. USERNAME을 본인 GitHub 계정명으로 바꾼다.

```bash
git init
git branch -M main
git add .
git status
git diff --cached --stat
# staged files, including hidden paths and evidence, reviewed by owner
git commit -m "Document Rocky Linux HA lab and failure recovery tests"
git remote add origin https://github.com/USERNAME/oxygen-rocky-ha-lab.git
git push -u origin main
```

5. GitHub에서 README 구성도, 스크린샷 및 Actions의 validation 결과를 확인한다. Git push는 본인 인증 및 실제 저장소 쓰기 권한을 요구한다. 이 패키지는 업로드 준비용이며 저장소 생성·push·공개 전환은 수행하지 않는다.

추천 설명: Four-node Rocky Linux HA lab using bonding, Keepalived VRRP, MariaDB replication, backup recovery, and Prometheus/Grafana monitoring.

추천 Topics: rocky-linux, high-availability, keepalived, vrrp, network-bonding, mariadb, prometheus, grafana, podman, systemd, incident-response, homelab

## 재사용 라이선스와 사실 표현

공개판 소스에 대해 어떤 라이선스를 채택할지는 사용자가 결정할 사항이므로 LICENSE 파일을 자동으로 추가하지 않았다. 라이선스 선택은 타인의 재사용 권리를 명시하므로 결정 후 별도로 추가한다. 기존 제3자 프로젝트는 각각의 라이선스를 따른다.

개인 학습 프로젝트라는 사실과 자동화 지원을 받아 구성했다는 점을 유지한다. 포트폴리오에는 본인이 실제로 수행하고 설명할 수 있는 부분(테스트 실행, 로그 판단, 복구 확인, 구조 이해)을 구분해서 기록한다. 버그바운티, CVE 발견, 실제 기업 운영 이력으로 표현하지 않는다.

## 참고 자료 (upstream project websites)

- Rocky Linux: https://rockylinux.org/
- NetworkManager: https://networkmanager.dev/
- Keepalived: https://keepalived.org/
- MariaDB: https://mariadb.com/
- Podman: https://podman.io/
- Prometheus: https://prometheus.io/
- Grafana: https://grafana.com/
- Grafana alert provisioning documentation: https://grafana.com/docs/grafana/latest/alerting/set-up/provision-alerting-resources/file-provisioning/

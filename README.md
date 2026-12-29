# Oxygen Rocky Linux HA Lab

**Four-node system engineering lab · high availability · database replication · backup recovery · observability**

[한국어 README](README.ko.md) · [Deployment guide](docs/SETUP.md) · [Incident response runbook](docs/RUNBOOK.md) · [Test evidence](evidence/RESULTS.md)

An isolated VMware-based learning project for designing, deploying, operating, and troubleshooting a highly available Linux service stack. The lab was exercised on four Rocky Linux VMs on December 28–29, 2026 (KST). The goal was to prove specific failure and recovery behaviors, not to claim production-grade availability.

## Architecture

```mermaid
flowchart TB
    WSL["Ubuntu WSL / VMware Workstation<br/>management LAN (NAT)"] 
    HOST["Host-only VMnet2<br/>192.168.10.0/24"]
    VIP["HTTP service VIP<br/>192.168.10.100:18080"]
    WSL -. SSH management .-> R1
    WSL -. SSH management .-> R2
    WSL -. SSH management .-> R3
    WSL -. SSH management .-> R4
    VIP -->|Normal owner| R1["Rocky 1 · .11<br/>Keepalived MASTER<br/>MariaDB primary"]
    VIP -. failover .-> R2["Rocky 2 · .12<br/>Keepalived BACKUP<br/>MariaDB read-only replica"]
    R1 -->|Async binlog replication · TCP 3307| R2
    R1 -->|Independent logical dump| R3["Rocky 3 · .13<br/>Backup A"]
    R1 -->|Independent logical dump| R4["Rocky 4 · .14<br/>Backup B · Prometheus · Grafana"]
    HOST --- R1
    HOST --- R2
    HOST --- R3
    HOST --- R4
    R4 -. scrape TCP 9109 .-> R1
    R4 -. scrape TCP 9109 .-> R2
    R4 -. scrape TCP 9109 .-> R3
```

Each guest has a dedicated management NIC and two service NICs in an **active-backup** bond. The two service NICs share the same virtual switch, so this is not physical-switch redundancy.

| Node | Service IPv4 | Function |
|---|---|---|
| rocky1 | 192.168.10.11 | VRRP normal owner, MariaDB primary, metrics exporter |
| rocky2 | 192.168.10.12 | VRRP standby, read-only MariaDB replica, metrics exporter |
| rocky3 | 192.168.10.13 | Independent backup repository A, metrics exporter |
| rocky4 | 192.168.10.14 | Independent backup repository B, Prometheus, Grafana, metrics exporter |

### Stack

- **Operating system:** Rocky Linux 10-series lab guests; NetworkManager, systemd, firewalld, SELinux.
- **Virtualization:** VMware Workstation and Ubuntu WSL management.
- **Network:** active-backup bonding, Keepalived unicast VRRP.
- **Database:** MariaDB 11.4 series in rootful Podman containers; asynchronous binlog replication.
- **Backup:** logical SQL dump, gzip, SHA-256, isolated restore container, systemd timers.
- **Monitoring:** Python metrics exporter, Prometheus, Grafana; seven provisioned alert rules.
- **Automation:** Python, Bash, OpenSSH, PowerShell interoperability, VMX read-only inventory.

## Demonstrated results

| Scenario | Observed result in the original lab |
|---|---|
| Bonding on four nodes | Primary-to-backup and failback succeeded on all four guests. |
| Concurrent ping during NIC switch | Rocky 1: 1% loss; Rocky 2: 0%; Rocky 3: 0%; Rocky 4: 1% (100 probes each). |
| VRRP / HTTP VIP | rocky1 → rocky2 → rocky1 (service response verified). |
| MariaDB replication | Test row inserted on primary and found on read-only replica. |
| Backup redundancy | Backup B succeeded and restored while backup A's schedule was disabled; backup A later restored; both hashes passed. |
| Monitoring | Prometheus collected all four targets; Grafana dashboard available. |
| DB incident and alerts | During 90-second planned primary DB stop, database and replication I/O alerts fired; after recovery, fresh data replicated and all seven alerts returned to Normal. |

**Evidence:** [selected log excerpts and limitations](evidence/RESULTS.md).

| Alert firing during DB outage | Recovery: seven rules normal |
|:---:|:---:|
| ![Grafana database and replication IO alerts firing](evidence/screenshots/grafana-firing.webp) | ![Grafana seven normal rules](evidence/screenshots/grafana-recovered.webp) |

Screenshots are from the actual lab. The log excerpts are selected and sanitized, not complete logs or an independently audited benchmark.

## Reproduce the reference lab

**Only run on VMs you own or are authorized to administer; not on production systems.** Read the [setup guide](docs/SETUP.md) before executing any code. The public release uses sample management addresses and a local inventory instead of the original machine paths. It is not a clone of the original VMs.

From the extracted repository root, after provisioning the four guests, configuring NICs and verifying SSH identities:

```bash
cp config/vmware.example.json config/vmware.local.json
# Edit vmware.local.json with your OWN VMX paths (not tracked by Git).
bash automation/bonding/run.sh --config "$PWD/config/vmware.local.json" --mode plan
```

The default mode is a plan/check, not deployment. The full reference sequence is described in [docs/SETUP.md](docs/SETUP.md), including explicit confirmation for installation and failure injection.

### Repository layout

```text
automation/
  bonding/         VMware inventory, NIC setup and failover checks
  ha/              VRRP, database, backup, monitoring, and fault drills
config/            Sample VM inventory and seven Grafana alert rules
docs/              Setup, operations runbook, design limits, public release notes
evidence/          Selected redacted logs, observed test results, screenshots
tests/             Offline syntax and unit checks
.github/workflows/  CI validation (no connection to remote servers)
```

Run offline validation (does not contact VMs):

```bash
bash tests/validate.sh
```

## Engineering limitations

- **VRRP is for the HTTP demo VIP**, not DB writer selection or load balancing.
- MariaDB primary/replica is asynchronous; no automatic writer promotion, fencing, or split-brain protection. No RPO/RTO guarantee. An earlier outage query returned read_only=0 unexpectedly despite pre/post checks requiring read_only=1; continuous write protection during outage is unverified (see evidence).
- Independent backups are two logical copies, not two physical failure domains. The test stopped the backup schedule, not the entire backup VM. Restore verification checks a lab row; it is not exhaustive.
- A single VMware host, a shared virtual service switch, and one monitoring server remain single points of failure.
- The lab was exercised with SELinux enforcing, but allowed the Keepalived HTTP health-check connection using a broader lab-specific boolean. Do not blindly replicate this policy in production.
- Seven Grafana rules were provisioned; the DB and replication I/O alerts were individually shown firing and recovering. External notifications and independent Grafana HA were not implemented.
- Earlier packet loss and boot delays were investigated; no zero-loss or five-nines availability claim is made.
- Some software images in the reference scripts use mutable tags. Pin reviewed digests and perform integration testing before any broader use.
- This public adaptation passed offline syntax/unit checks only. The original lab results do **not** certify every modified public script on a fresh environment.

## Attribution and publication

Portfolio project owner: **Oxygen**. This is a learning project built with automated assistance and verified on the operator's own virtual machines. Third-party software remains under its respective licenses. A redistribution license for the new repository has not been selected; the owner should choose one before granting reuse rights.

See [public release notes](docs/PUBLIC-RELEASE.md) for what was removed and the exact verification boundary.

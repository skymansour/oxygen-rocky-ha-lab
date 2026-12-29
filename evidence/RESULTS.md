# Verified lab results / 실제 검증 근거

**Original lab session:** 2026-12-28 ~ 2026-12-29 (KST).  
**Evidence type:** selected excerpts from the operator's actual synchronized lab logs and two supplied Grafana screenshots. The raw logs are not published. The excerpts remove machine paths, identifiers and random test tokens; they retain observed outcomes. No invented timing, throughput, uptime, or availability figures are presented.

## 1. NIC Bonding and peer connectivity (Dec 28)

4대 모두 peer 통신 검증 후 primary link down, backup active, primary restored를 확인했다.

| Node | Continuous ping count | Received | Observed aggregate packet loss | Result |
|---|---:|---:|---:|---|
| Rocky 1 | 100 | 99 | 1% | Failover / failback OK |
| Rocky 2 | 100 | 100 | 0% | Failover / failback OK |
| Rocky 3 | 100 | 100 | 0% | Failover / failback OK |
| Rocky 4 | 100 | 99 | 1% | Failover / failback OK |

The continuous probe covered the primary-to-backup and back-to-primary transition. These are observed totals from one run, not a guaranteed outage duration or sustained benchmark.

```text
PEERS_OK Rocky 1
PEERS_OK Rocky 2
PEERS_OK Rocky 3
PEERS_OK Rocky 4
100 packets transmitted, 99 received, 1% packet loss, time 20084ms
FAILOVER_OK Rocky 1 (review packet loss separately)
100 packets transmitted, 100 received, 0% packet loss, time 20586ms
FAILOVER_OK Rocky 2 (review packet loss separately)
100 packets transmitted, 100 received, 0% packet loss, time 20580ms
FAILOVER_OK Rocky 3 (review packet loss separately)
100 packets transmitted, 99 received, 1% packet loss, time 20402ms
FAILOVER_OK Rocky 4 (review packet loss separately)
RUN_COMPLETE: review aggregate ping loss; not proof of physical switch HA.
```

## 2. Keepalived VRRP (Dec 28)

```text
===== VRRP FAILOVER TEST =====
VIP_OK 192.168.10.100 -> rocky1
VIP_OK 192.168.10.100 -> rocky1
VIP_OK 192.168.10.100 -> rocky2
VIP_OK 192.168.10.100 -> rocky1
VRRP_FAILOVER_OK
VIP_OK 192.168.10.100 -> rocky1
```

The HTTP endpoint identified the responding host. This is not automatic DB writer selection. This multi-stage original run later stopped at the occupied 9090 port; the preceding VIP test succeeded, and monitoring was corrected separately.

## 3. Monitoring and drift checks (Dec 28–29)

```text
MONITOR_CONFIG_OK
MONITOR_4_TARGETS_OK
OXYGEN_HA_RUN_COMPLETE
```

Later verify run:
```text
DB_REPLICA_TOKEN_OK [TEST_TOKEN_REDACTED]
VIP_OK 192.168.10.100 -> rocky1
MONITOR_4_TARGETS_OK
OXYGEN_HA_RUN_COMPLETE
```

## 4. Independent backup and restore (Dec 29)

Original procedure: stop only Rocky 3 backup timer with a 300-second recovery timer prearmed; perform fresh logical backup + isolated restore on Rocky 4; verify Rocky 3 timer still inactive; re-enable Rocky 3 and run a new backup + restore; verify hashes of both. The preceding post-recovery DB token also replicated successfully.

```text
DB_REPLICA_TOKEN_OK [PREVIOUS_TEST_TOKEN_REDACTED]
SEED_OK [TEST_TOKEN_A]
DB_REPLICA_TOKEN_OK [TEST_TOKEN_A]
===== BACKUP A FAILURE TEST =====
===== Rocky 4: backup =====
BACKUP_COMPLETE [BACKUP_PATH_REDACTED]
BACKUP_RESTORE_OK
BACKUP_B_INDEPENDENT_RESTORE_OK
===== Rocky 3: backup =====
BACKUP_COMPLETE [BACKUP_PATH_REDACTED]
BACKUP_RESTORE_OK
===== Rocky 3: backup-check =====
active
BACKUP_HASH_OK
===== Rocky 4: backup-check =====
active
BACKUP_HASH_OK
BACKUP_REDUNDANCY_TEST_COMPLETE
```

A backup timer test does not prove full-host survival, offsite backup, automatic failover or that every record is restorable.

## 5. Grafana provisioning incident (Dec 29)

```text
Failed to provision alerting
alert rules: invalid alert rule: interval (15s) should be non-zero and divided exactly by scheduler interval: 10
```

Correction: change evaluation interval to 10 seconds, preserve the old configuration, restart Grafana and check readiness.

```text
GRAFANA_RECOVERY_OK
```

Seven configured rules were then displayed as Normal.

## 6. Planned DB outage and automatic warning (Dec 29)

**Unresolved observation from an earlier DB outage drill:** the direct Rocky 2 query `SELECT @@global.read_only, COUNT(*) ...` returned `0  1` while the primary was down. Before/after checks required read_only=1 and verified a test row. The discrepancy was not independently diagnosed; continuous enforcement of replica read-only mode during an outage is therefore **not** claimed. This is a follow-up test item, not evidence of automatic promotion.


Procedure: stop Primary DB on Rocky 1 for 90 seconds (automatic recovery guard set for 180 seconds); check Grafana while the failure is active; restore DB and confirm a newly written token on the replica. No VM shutdown or replica promotion was performed.

```text
DB_FAILURE_INJECTED
CHECK_GRAFANA: 15 seconds
CHECK_GRAFANA: 30 seconds
CHECK_GRAFANA: 45 seconds
CHECK_GRAFANA: 60 seconds
CHECK_GRAFANA: 75 seconds
CHECK_GRAFANA: 90 seconds
DB_RECOVERED
SEED_OK [TEST_TOKEN_B]
DB_REPLICA_TOKEN_OK [TEST_TOKEN_B]
ALERT_DRILL_COMPLETE
```

### During the outage

Database failure and Replication IO failure had a firing instance; five other rules were Normal. Actual screenshot:

![Database and replication IO firing](screenshots/grafana-firing.webp)

### After recovery

Seven rules displayed Normal again. Actual screenshot:

![Seven restored rules](screenshots/grafana-recovered.webp)

This proves the **simulated DB outage alert and recovery path** was observed. It does not prove that all seven rules were individually fault-injected, that external notifications were delivered, or that the replica accepted writes. Database promotion remains manual and outside this implementation.

## 7. Public code test boundary

The historical results above came from the original user lab, not this reconstructed public ZIP. The public release was statically checked and tested with offline Python unit fixtures; the exact public revision was not re-run in a new live VMware environment. CI is provided to repeat those offline checks. See [validation output](VALIDATION.txt).

"""Explicitly authorized, lab-only recovery drills. No password in argv."""
import json
import secrets
import time
from pathlib import Path

ALERTS = Path(__file__).resolve().parents[2] / "config/grafana-alerts.json"

def remote(a, n, script, sshbase, quote):
    cmd = "sudo -k -S -p " + quote("") + " -- bash -c " + quote(
        "exec </dev/null\nset -Eeuo pipefail\n" + script)
    a.auth.run(sshbase(a, n) + [cmd], sudo=True, check=True)

def install_alerts(a, sshbase, quote):
    """Install only the lab's file; keep old bytes outside provisioning."""
    cfg = json.loads(ALERTS.read_text(encoding="utf-8"))
    assert len(cfg["groups"]) == 1 and cfg["groups"][0]["interval"] == "10s"
    assert len(cfg["groups"][0]["rules"]) == 7
    payload = quote(json.dumps(cfg))
    script = r"""
[[ $(hostname -s) == rocky4 ]]
[[ $(cat /etc/oxygen-ha-lab/owner) == oxygen-ha-v1 ]]
systemctl is-active --quiet oxygen-ha-grafana
base=/var/lib/oxygen-ha-lab
dir=$base/grafana/alerting
file=$dir/oxygen-ha-alerts.json
install -d -m 755 "$dir"
history=$base/alert-config-history
install -d -m 700 "$history"
backup=$(mktemp "$history/rules.XXXXXXXX")
had=0
if [[ -f "$file" ]]; then cp -a "$file" "$backup"; had=1; fi
ready(){
  for i in {1..30}; do
    if curl -fsS --max-time 2 http://127.0.0.1:3000/api/health 2>/dev/null; then return 0; fi
    sleep 2
  done
  return 1
}
rollback(){
  rc=$?
  if (( rc != 0 )); then
    echo "ALERT_PROVISION_FAILED; attempting configuration rollback" >&2
    if (( had == 1 )); then cp -a "$backup" "$file"; elif [[ -f "$file" ]]; then mv -- "$file" "$backup"; fi
    systemctl restart oxygen-ha-grafana || true
    ready || true
  fi
}
trap rollback EXIT
printf '%s\n' PAYLOAD > "$file"
chmod 644 "$file"
systemctl restart oxygen-ha-grafana
ready
trap - EXIT
printf '\nGRAFANA_ALERT_CONFIG_WRITTEN; verify seven rules and their state in the UI\n'
"""
    remote(a, 4, script.replace("PAYLOAD", payload), sshbase, quote)

def db_drill(a, sshbase, quote, stage):
    """Reproduce the 90-second MariaDB outage, then check fresh replication."""
    before = secrets.token_hex(8)
    stage(a, 1, "seed", before)
    stage(a, 2, "replica-check", before)
    recovery = "oxygen-alert-recovery-" + secrets.token_hex(8)
    call = lambda n, s: remote(a, n, s, sshbase, quote)
    call(1, "systemctl is-active --quiet oxygen-ha-db")
    try:
        call(1, f"systemd-run --unit={recovery} --on-active=180s "
             "/usr/bin/systemctl start oxygen-ha-db.service && systemctl stop oxygen-ha-db")
        print("DB_FAILURE_INJECTED", flush=True)
        for elapsed in range(15, 91, 15):
            time.sleep(15)
            print("CHECK_GRAFANA:", elapsed, "seconds", flush=True)
    finally:
        # If this SSH connection fails, the pre-armed recovery timer remains.
        call(1, f"systemctl start oxygen-ha-db && systemctl stop {recovery}.timer")
        print("DB_RECOVERED", flush=True)
    time.sleep(30)
    after = secrets.token_hex(8)
    stage(a, 1, "seed", after)
    stage(a, 2, "replica-check", after)
    print("ALERT_DRILL_COMPLETE (confirm Firing and Normal in Grafana)", flush=True)

def backup_drill(a, sshbase, quote, stage):
    """Disable only backup A's timer, verify independent backup B and restore A."""
    token = secrets.token_hex(8)
    stage(a, 1, "seed", token)
    stage(a, 2, "replica-check", token)
    recovery = "oxygen-ha-backup-recovery-" + secrets.token_hex(8)
    call = lambda n, s: remote(a, n, s, sshbase, quote)
    call(3, "systemctl is-active --quiet oxygen-ha-backup.timer")
    try:
        call(3, f"systemd-run --unit={recovery} --on-active=300s "
             "/usr/bin/systemctl start oxygen-ha-backup.timer && systemctl stop oxygen-ha-backup.timer")
        stage(a, 4, "backup", token)
        call(3, 'test "$(systemctl is-active oxygen-ha-backup.timer || true)" = inactive')
        print("BACKUP_B_INDEPENDENT_RESTORE_OK", flush=True)
    finally:
        call(3, f"systemctl start oxygen-ha-backup.timer && systemctl stop {recovery}.timer")
    stage(a, 3, "backup", token)
    stage(a, 3, "backup-check")
    stage(a, 4, "backup-check")
    print("BACKUP_REDUNDANCY_TEST_COMPLETE", flush=True)

set -Eeuo pipefail
export LC_ALL=C
n=$1 action=$2 vip=$3 token=$4 sf=$5 sshinfo=$6
ip=192.168.10.$((10+n))
root=/etc/oxygen-ha-lab
data=/var/lib/oxygen-ha-lab
image=docker.io/library/mariadb:11.4
die(){ echo "STOP: $*" >&2; exit 1; }
[[ $n =~ ^[1-4]$ && $vip =~ ^192\.168\.10\.[0-9]+$ ]] || die "invalid node/VIP"
[[ $(hostname -s) == rocky$n ]] || die "hostname mismatch: $(hostname -s)"
ip -o -4 addr show dev bond0 | grep -Fq " $ip/24 " || die "bond0 IP mismatch"
[[ $(cat /sys/class/net/bond0/bonding/mode) == "active-backup 1" ]] || die "bond mode mismatch"
read -r client cport server sport <<< "$sshinfo"
ip -o -4 addr show dev ens160 | grep -Fq " $server/" || die "SSH must use ens160"
if [[ $action == preflight ]]; then
  echo "PREFLIGHT_OK rocky$n $ip"; ip -br addr; cat /sys/class/net/bond0/bonding/active_slave
  df -h /; free -h; exit 0
fi
if [[ $action == prepare ]]; then
  [[ ! -e $root || $(cat "$root/owner" 2>/dev/null) == oxygen-ha-v1 ]] || die "existing unowned namespace"
  if [[ ! -e $root ]]; then
    [[ ! -e $data ]] || die "existing data directory"
    if compgen -G '/etc/systemd/system/oxygen-ha-*' >/dev/null || [[ -e /usr/local/libexec/oxygen-ha-backup ]]; then die "existing service/script namespace"; fi
    install -d -m 700 "$root"; echo oxygen-ha-v1 > "$root/owner"
  fi
  install -d -m 700 "$data"
  [[ $sf =~ ^/tmp/oxygen-ha\.[a-zA-Z0-9]+$ && -f $sf && ! -L $sf ]] || die "invalid staging file"
  [[ $(stat -c %U "$sf") == "$SUDO_USER" && $(stat -c %a "$sf") == 600 ]] || die "unsafe staging"
  [[ $(grep -Ec '^(DB1|DB2|REPL|BACKUP3|BACKUP4|GRAFANA)=[0-9a-f]{48}$' "$sf") == $(wc -l < "$sf") ]] || die "invalid credentials format"
  if [[ -e $root/credentials ]]; then cmp -s "$sf" "$root/credentials" || die "credentials changed; preserve original WSL state"; else install -m 600 "$sf" "$root/credentials"; fi
  rm -f -- "$sf"
  if (( n <= 2 )); then dnf -y install podman curl keepalived iputils; else dnf -y install podman curl iputils; fi
  podman pull "$image"
  echo "PREPARE_OK rocky$n"; exit 0
fi
[[ $(cat "$root/owner" 2>/dev/null) == oxygen-ha-v1 ]] || die "run prepare first"
get(){ local v; v=$(sed -n "s/^$1=//p" "$root/credentials"); [[ $v =~ ^[0-9a-f]{48}$ ]] || die "missing secret $1"; printf '%s' "$v"; }
secret(){ if ! podman secret inspect "$1" >/dev/null 2>&1; then podman secret create "$1" - >/dev/null; else cat >/dev/null; fi; }
fw(){
 if systemctl is-active --quiet firewalld; then
   local z; z=$(firewall-cmd --get-zone-of-interface=bond0 2>/dev/null || true)
   [[ -n $z && $z != "no zone" ]] || z=$(firewall-cmd --get-default-zone)
   local rule="rule family=\"ipv4\" source address=\"192.168.10.0/24\" $1 accept"
   firewall-cmd --zone="$z" --add-rich-rule="$rule" >/dev/null
   firewall-cmd --permanent --zone="$z" --add-rich-rule="$rule" >/dev/null
 else echo "NOTICE: firewalld inactive; isolated lab only"; fi
}
unit(){ systemctl daemon-reload; systemctl enable --now "$1"; }
container_unit(){
 local svc=$1 name=$2
 cat > "/etc/systemd/system/$svc.service" <<UNIT
[Unit]
Description=Oxygen HA $name
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
ExecStart=/usr/bin/podman start -a $name
ExecStop=/usr/bin/podman stop -t 30 $name
Restart=on-failure
TimeoutStopSec=60
[Install]
WantedBy=multi-user.target
UNIT
 unit "$svc.service"
}
owned(){ [[ $(podman inspect --format '{{index .Config.Labels "org.oxygen.lab"}}' "$1") == oxygen-ha-v1 ]] || die "container collision $1"; }
sql(){ podman exec -i --user 0 oxygen-ha-db mariadb --defaults-extra-file=/run/secrets/oxygen-ha-db-client "$@"; }
waitdb(){ for i in {1..90}; do [[ $(sql -N -e 'SELECT @@skip_networking' 2>/dev/null || true) == 0 ]] && return; sleep 2; done; die "DB startup timeout"; }
replica_ok(){
 local s
 for i in {1..40}; do
   s=$(sql -e 'SHOW SLAVE STATUS\G' 2>/dev/null || true)
   if grep -Eq 'Slave_IO_Running: Yes' <<< "$s" && grep -Eq 'Slave_SQL_Running: Yes' <<< "$s" && grep -Eq 'Master_Host: 192\.168\.10\.11$' <<< "$s"; then return; fi
   sleep 2
 done
 die "replication unhealthy; inspect SHOW SLAVE STATUS"
}
vipwait(){
 local expect=$1 x
 for i in {1..30}; do
   x=$(curl -fsS --max-time 2 "http://$vip:18080/" 2>/dev/null || true)
   if [[ $x == "$expect" ]]; then echo "VIP_OK $vip -> $x"; return; fi
   sleep 1
 done
 die "VIP did not reach $expect (last: $x)"
}
case "$action" in
vrrp)
 (( n <= 2 )) || die role
 if systemctl is-active --quiet keepalived; then die "existing keepalived active"; fi
 if [[ $(getenforce 2>/dev/null || true) == Enforcing ]] && [[ $(getsebool keepalived_connect_any 2>/dev/null || true) != *"--> on" ]]; then die "review lab SELinux HTTP-check policy (docs/SETUP.md)"; fi
 if [[ $n == 1 && ! -e $root/keepalived.conf ]]; then
   arping -D -I bond0 -c 2 -w 4 "$vip" >/dev/null || die "VIP conflict or ARP test failed"
 fi
 if [[ -e $root/keepalived.conf ]] && ! grep -Fq "$vip/24" "$root/keepalived.conf"; then die "VIP differs from installed config"; fi
 install -d -m 755 "$data/www"
 echo rocky$n > "$data/www/index.html"
 cat > /etc/systemd/system/oxygen-ha-http.service <<UNIT
[Unit]
Description=Oxygen HA test HTTP
After=network-online.target
Wants=network-online.target
[Service]
ExecStart=/usr/bin/python3 -m http.server 18080 --bind 0.0.0.0 --directory $data/www
Restart=on-failure
[Install]
WantedBy=multi-user.target
UNIT
 cat > "$root/check-http.sh" <<SCRIPT
#!/bin/bash
exec /usr/bin/curl -fsS --max-time 1 http://$ip:18080/ >/dev/null
SCRIPT
 chmod 755 "$root/check-http.sh"
 # Keepalived security checks require root-owned path; no guest-user write access.
 peer=192.168.10.$((13-n)); priority=$((160-20*n))
 cat > "$root/keepalived.conf" <<CONF
global_defs {
 router_id OXYGEN_$n
 enable_script_security
 script_user root
}
vrrp_script chk_http {
 script "$root/check-http.sh"
 interval 2
 fall 2
 rise 2
}
vrrp_instance OXYGEN_VI {
 state BACKUP
 interface bond0
 virtual_router_id 51
 priority $priority
 advert_int 1
 unicast_src_ip $ip
 unicast_peer {
  $peer
 }
 virtual_ipaddress {
  $vip/24 dev bond0
 }
 track_script {
  chk_http
 }
}
CONF
 fw 'port port="18080" protocol="tcp"'
 fw 'protocol value="112"'
 unit oxygen-ha-http.service
 /usr/sbin/keepalived -t -f "$root/keepalived.conf"
 cat > /etc/systemd/system/oxygen-ha-vrrp.service <<UNIT
[Unit]
Description=Oxygen HA VRRP
After=network-online.target oxygen-ha-http.service
Wants=network-online.target
[Service]
Type=simple
ExecStart=/usr/sbin/keepalived -n -l -f $root/keepalived.conf
Restart=on-failure
[Install]
WantedBy=multi-user.target
UNIT
 unit oxygen-ha-vrrp.service
 echo VRRP_CONFIG_OK
 ;;
vip-check|vrrp-test-peer) vipwait rocky1 ;;
vrrp-test)
 [[ $n == 1 ]] || die role
 vipwait rocky1
 recovery="oxygen-ha-vrrp-recovery-$$"
 systemd-run --unit="$recovery" --on-active=180s /usr/bin/systemctl start oxygen-ha-vrrp.service
 trap 'systemctl start oxygen-ha-vrrp.service || true' EXIT
 systemctl stop oxygen-ha-vrrp.service
 vipwait rocky2
 systemctl start oxygen-ha-vrrp.service
 vipwait rocky1
 systemctl stop "$recovery.timer"
 trap - EXIT
 echo VRRP_FAILOVER_OK
 ;;
db)
 (( n <= 2 )) || die role
 get DB$n | secret oxygen-ha-db-root
 printf '[client]\nuser=root\npassword=%s\n' "$(get DB$n)" | secret oxygen-ha-db-client
 if ! podman container exists oxygen-ha-db; then
   [[ ! $(ss -lntH 'sport = :3307') ]] || die "port 3307 occupied"
   if podman volume exists oxygen-ha-db-data; then die "existing DB volume without container; review manually"; fi
   podman volume create oxygen-ha-db-data >/dev/null
   opts=(); [[ $n != 2 ]] || opts+=(--read-only=1)
   podman create --name oxygen-ha-db --label org.oxygen.lab=oxygen-ha-v1 --network host \
    --secret oxygen-ha-db-root --secret oxygen-ha-db-client \
    -e MARIADB_ROOT_PASSWORD_FILE=/run/secrets/oxygen-ha-db-root -e MARIADB_ROOT_HOST=localhost \
    -v oxygen-ha-db-data:/var/lib/mysql "$image" --bind-address="$ip" --port=3307 --server-id="$n" \
    --log-bin=oxygen-bin --binlog-format=ROW --innodb-buffer-pool-size=128M --max-connections=50 "${opts[@]}" >/dev/null
 else owned oxygen-ha-db; fi
 fw 'port port="3307" protocol="tcp"'
 container_unit oxygen-ha-db oxygen-ha-db
 waitdb
 if [[ $n == 1 ]]; then
   if ! sql >/dev/null 2>&1 <<SQL
SET SESSION sql_log_bin=0;
CREATE USER IF NOT EXISTS 'oxygen_repl'@'192.168.10.12' IDENTIFIED BY '$(get REPL)';
GRANT REPLICATION SLAVE, REPLICATION CLIENT ON *.* TO 'oxygen_repl'@'192.168.10.12';
GRANT SELECT ON oxygen_ha_lab.* TO 'oxygen_repl'@'192.168.10.12';
CREATE USER IF NOT EXISTS 'oxygen_backup'@'192.168.10.13' IDENTIFIED BY '$(get BACKUP3)';
CREATE USER IF NOT EXISTS 'oxygen_backup'@'192.168.10.14' IDENTIFIED BY '$(get BACKUP4)';
GRANT SELECT, SHOW VIEW, TRIGGER, EVENT ON oxygen_ha_lab.* TO 'oxygen_backup'@'192.168.10.13';
GRANT SELECT, SHOW VIEW, TRIGGER, EVENT ON oxygen_ha_lab.* TO 'oxygen_backup'@'192.168.10.14';
SQL
   then die "DB account setup failed (secret output suppressed)"; fi
 fi
 echo DB_OK
 ;;
replicate)
 [[ $n == 2 ]] || die role
 waitdb
 if [[ -z $(sql -e 'SHOW SLAVE STATUS\G') ]]; then
   printf '[client]\nuser=oxygen_repl\npassword=%s\nhost=192.168.10.11\nport=3307\nprotocol=tcp\n' "$(get REPL)" | secret oxygen-ha-repl-client
   primary(){ podman run --rm --network host --secret oxygen-ha-repl-client "$image" mariadb --defaults-extra-file=/run/secrets/oxygen-ha-repl-client -N -B "$@"; }
   [[ -z $(primary -e "SHOW DATABASES LIKE 'oxygen_ha_lab'") ]] || die "primary already has data; manual reseed required"
   read -r file pos rest <<< "$(primary -e 'SHOW MASTER STATUS')"
   [[ $file =~ ^oxygen-bin\.[0-9]+$ && $pos =~ ^[0-9]+$ ]] || die "invalid binlog position"
   if ! sql >/dev/null 2>&1 <<SQL
CHANGE MASTER TO MASTER_HOST='192.168.10.11', MASTER_PORT=3307, MASTER_USER='oxygen_repl', MASTER_PASSWORD='$(get REPL)', MASTER_LOG_FILE='$file', MASTER_LOG_POS=$pos;
START SLAVE;
SQL
   then die "replication setup failed (secret output suppressed)"; fi
 fi
 replica_ok
 echo REPLICATION_OK
 ;;
seed)
 [[ $n == 1 && $token =~ ^[0-9a-f]{16}$ ]] || die role/token
 sql <<SQL
CREATE DATABASE IF NOT EXISTS oxygen_ha_lab;
CREATE TABLE IF NOT EXISTS oxygen_ha_lab.events (token VARCHAR(32) PRIMARY KEY, created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP);
INSERT IGNORE INTO oxygen_ha_lab.events(token) VALUES('$token');
SQL
 echo SEED_OK "$token"
 ;;
replica-check)
 [[ $n == 2 && $token =~ ^[0-9a-f]{16}$ ]] || die role/token
 replica_ok
 [[ $(sql -N -e 'SELECT @@global.read_only') == 1 ]] || die "replica not read-only"
 for i in {1..30}; do
   if [[ $(sql -N -e "SELECT COUNT(*) FROM oxygen_ha_lab.events WHERE token='$token'" 2>/dev/null || true) == 1 ]]; then echo DB_REPLICA_TOKEN_OK "$token"; exit 0; fi
   sleep 2
 done
 die "replication token missing"
 ;;
backup)
 (( n >= 3 )) || die role
 printf '[client]\nuser=oxygen_backup\npassword=%s\nhost=192.168.10.11\nport=3307\nprotocol=tcp\n' "$(get BACKUP$n)" | secret oxygen-ha-backup-client
 install -d -m 700 "$data/backups"
 install -d /usr/local/libexec
 cat > /usr/local/libexec/oxygen-ha-backup <<'BACKUP'
@@BACKUP@@
BACKUP
 chmod 700 /usr/local/libexec/oxygen-ha-backup
 cat > /etc/systemd/system/oxygen-ha-backup.service <<UNIT
[Unit]
Description=Oxygen HA logical backup
After=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/libexec/oxygen-ha-backup
UNIT
 cat > /etc/systemd/system/oxygen-ha-backup.timer <<UNIT
[Unit]
Description=Oxygen HA daily logical backup
[Timer]
OnCalendar=*-*-* 02:00:00
Persistent=true
[Install]
WantedBy=timers.target
UNIT
 systemctl daemon-reload
 # Run a fresh backup and restore before timer activation.
 file=$(/usr/local/libexec/oxygen-ha-backup)
 [[ -f $file ]] || die "backup missing"
 echo "BACKUP_COMPLETE $file"
 name=oxygen-ha-restore-$$
 trap 'podman stop -t 10 "$name" >/dev/null 2>&1 || true' EXIT
 podman run -d --rm --network none --name "$name" --label org.oxygen.lab=oxygen-ha-v1 -e MARIADB_ALLOW_EMPTY_ROOT_PASSWORD=1 "$image" --innodb-buffer-pool-size=64M >/dev/null
 ready=0
 for i in {1..90}; do
   if [[ $(podman exec "$name" mariadb -uroot -N -e 'SELECT @@skip_networking' 2>/dev/null || true) == 0 ]]; then ready=1; break; fi
   sleep 2
 done
 [[ $ready == 1 ]] || die "restore DB startup timeout"
 gzip -dc "$file" | podman exec -i "$name" mariadb -uroot
 if [[ $token =~ ^[0-9a-f]{16}$ ]]; then q="SELECT COUNT(*) FROM oxygen_ha_lab.events WHERE token='$token'"; else q="SELECT COUNT(*) FROM oxygen_ha_lab.events"; fi
 cnt=$(podman exec "$name" mariadb -uroot -N -e "$q")
 [[ $cnt =~ ^[0-9]+$ && $cnt -gt 0 ]] || die "restored data missing"
 podman stop -t 10 "$name" >/dev/null
 trap - EXIT
 unit oxygen-ha-backup.timer
 echo BACKUP_RESTORE_OK
 ;;
backup-check)
 file=$(find "$data/backups" -maxdepth 1 -type f -name '*.sql.gz' -printf '%T@ %p\n' | sort -rn | sed -n '1s/^[^ ]* //p')
 [[ -n $file ]] || die no-backup
 sha256sum -c "$file.sha256"
 gzip -t "$file"
 systemctl is-active oxygen-ha-backup.timer
 echo BACKUP_HASH_OK
 ;;
exporter)
 cat > "$root/exporter.py" <<'EXPORTER'
@@EXPORTER@@
EXPORTER
 cat > /etc/systemd/system/oxygen-ha-exporter.service <<UNIT
[Unit]
Description=Oxygen HA monitoring exporter
After=network-online.target
Wants=network-online.target
[Service]
ExecStart=/usr/bin/python3 $root/exporter.py $n $vip
Restart=on-failure
[Install]
WantedBy=multi-user.target
UNIT
 fw 'port port="9109" protocol="tcp"'
 unit oxygen-ha-exporter.service
 systemctl restart oxygen-ha-exporter.service
 sleep 2
 curl -fsS --max-time 5 "http://$ip:9109/metrics"
 ;;
monitor)
 [[ $n == 4 ]] || die role
 install -d -m 755 "$data/prom" "$data/grafana/datasources" "$data/grafana/dashboards" "$data/dashboards"
 cat > "$data/prom/prometheus.yml" <<CONF
global:
  scrape_interval: 15s
  scrape_timeout: 10s
scrape_configs:
  - job_name: oxygen-rocky
    static_configs:
      - targets: ['192.168.10.11:9109','192.168.10.12:9109','192.168.10.13:9109','192.168.10.14:9109']
CONF
 cat > "$data/grafana/datasources/oxygen.yml" <<CONF
apiVersion: 1
datasources:
  - name: Oxygen Prometheus
    type: prometheus
    access: proxy
    url: http://127.0.0.1:19090
    uid: oxygen-prom
    isDefault: true
CONF
 cat > "$data/grafana/dashboards/oxygen.yml" <<CONF
apiVersion: 1
providers:
  - name: Oxygen
    type: file
    options:
      path: /var/lib/oxygen-dashboards
CONF
 python3 - "$data/dashboards/oxygen.json" <<'PY'
import json,sys
panels=[]
for i,(title,expr) in enumerate([
 ("Node reachability","up"),("Memory available %","oxygen_mem_available_percent"),("Load average","oxygen_load1"),
 ("Primary NIC active","oxygen_bond_primary_active"),("VIP owner","oxygen_vip_owner"),
 ("Database alive","oxygen_db_alive"),("Replica IO thread","oxygen_replica_io"),("Replica SQL thread","oxygen_replica_sql"),
 ("Backup age seconds","oxygen_backup_age_seconds")]):
 panels.append({"id":i+1,"title":title,"type":"timeseries","datasource":{"type":"prometheus","uid":"oxygen-prom"},"targets":[{"expr":expr,"refId":"A"}],"gridPos":{"x":(i%2)*12,"y":(i//2)*8,"w":12,"h":8}})
json.dump({"uid":"oxygen-ha","title":"Oxygen HA Lab","schemaVersion":39,"version":1,"refresh":"15s","panels":panels,"time":{"from":"now-30m","to":"now"}},open(sys.argv[1],"w"))
PY
 chmod -R a+rX "$data/prom" "$data/grafana" "$data/dashboards"
 if ! podman container exists oxygen-ha-prometheus; then
   [[ ! $(ss -lntH 'sport = :19090') ]] || die "port 19090 occupied"
   podman pull quay.io/prometheus/prometheus:latest
   podman create --name oxygen-ha-prometheus --label org.oxygen.lab=oxygen-ha-v1 --network host \
    -v "$data/prom/prometheus.yml:/etc/prometheus/prometheus.yml:ro,Z" -v oxygen-ha-prom-data:/prometheus \
    quay.io/prometheus/prometheus:latest --config.file=/etc/prometheus/prometheus.yml --storage.tsdb.path=/prometheus --storage.tsdb.retention.time=7d --web.listen-address=127.0.0.1:19090 >/dev/null
 else owned oxygen-ha-prometheus; fi
 get GRAFANA | secret oxygen-ha-grafana
 if ! podman container exists oxygen-ha-grafana; then
   [[ ! $(ss -lntH 'sport = :3000') ]] || die "port 3000 occupied"
   podman pull docker.io/grafana/grafana:latest
   podman create --name oxygen-ha-grafana --label org.oxygen.lab=oxygen-ha-v1 --network host \
    --secret oxygen-ha-grafana,uid=472,gid=472,mode=0400 -e GF_SECURITY_ADMIN_PASSWORD__FILE=/run/secrets/oxygen-ha-grafana \
    -e GF_SERVER_HTTP_ADDR=127.0.0.1 -v oxygen-ha-grafana-data:/var/lib/grafana \
    -v "$data/grafana:/etc/grafana/provisioning:ro,Z" -v "$data/dashboards:/var/lib/oxygen-dashboards:ro,Z" docker.io/grafana/grafana:latest >/dev/null
 else owned oxygen-ha-grafana; fi
 container_unit oxygen-ha-prometheus oxygen-ha-prometheus
 container_unit oxygen-ha-grafana oxygen-ha-grafana
 echo MONITOR_CONFIG_OK
 ;;
monitor-check)
 for i in {1..30}; do
   if curl -fsS --max-time 5 'http://127.0.0.1:19090/api/v1/query?query=up%7Bjob%3D%22oxygen-rocky%22%7D' 2>/dev/null | python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; assert len(r)==4 and all(float(x["value"][1])==1 for x in r)' 2>/dev/null && curl -fsS --max-time 5 http://127.0.0.1:3000/api/health; then echo MONITOR_4_TARGETS_OK; exit 0; fi
   sleep 5
 done
 die "Prometheus/Grafana readiness timeout"
 ;;
*) die "unknown action" ;;
esac

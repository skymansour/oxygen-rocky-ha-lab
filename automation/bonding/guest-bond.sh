#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
node=$1 target=$2 mac0=$3 mac1=$4 mac2=$5 action=$6 sshinfo=$7
die(){ echo "ERROR: $*" >&2; exit 1; }
[[ $EUID == 0 ]] || die "root required"
[[ $node =~ ^[1-4]$ && $(hostname -s) == rocky$node ]] || die "node/hostname mismatch"
[[ $target == 192.168.10.$((10+node)) ]] || die "unexpected target address"
read -r client cport server sport <<< "$sshinfo"
[[ $server == 192.168.119.* ]] || die "SSH must use NAT management address"

# Match VMware hardware MACs, not guessed Linux interface names.
find_nic(){
  local wanted=${1,,} d real cur found=()
  for d in /sys/class/net/*; do
    [[ -e "$d/device" ]] || continue
    cur=$(cat "$d/address")
    real=$cur
    if command -v ethtool >/dev/null; then
      real=$(ethtool -P "${d##*/}" 2>/dev/null | awk '{print tolower($NF)}') || true
    fi
    if [[ "$real" == "$wanted" || "$cur" == "$wanted" ]]; then found+=("${d##*/}"); fi
  done
  [[ ${#found[@]} == 1 ]] || die "MAC $wanted matched ${#found[@]} NICs"
  printf '%s\n' "${found[0]}"
}
mgmt=$(find_nic "$mac0"); p1=$(find_nic "$mac1"); p2=$(find_nic "$mac2")
[[ $mgmt != "$p1" && $mgmt != "$p2" && $p1 != "$p2" ]] || die "NIC roles overlap"
ip -o -4 addr show dev "$mgmt" | grep -Fq " $server/" || die "SSH address does not belong to management NIC"
ip route get "$client" | grep -Eq "dev $mgmt( |$)" || die "SSH route not on management NIC"
ip route show default | grep -Eq "dev $mgmt( |$)" || die "NAT default gateway missing"
echo "===== Rocky $node | hostname=$(hostname) | MGMT=$mgmt PRIMARY=$p1 BACKUP=$p2 TARGET=$target ====="
nmcli device status
ip -br addr
if [[ $action == inspect ]]; then
  [[ ! -f /proc/net/bonding/bond0 ]] || cat /proc/net/bonding/bond0
  exit 0
fi

verify(){
  [[ -f /proc/net/bonding/bond0 ]] || die "bond0 missing"
  [[ $(cat /sys/class/net/bond0/bonding/mode) == "active-backup 1" ]] || die "unexpected bond mode"
  [[ $(cat /sys/class/net/bond0/bonding/fail_over_mac) == "active 1" ]] || die "unexpected MAC policy"
  [[ $(cat /sys/class/net/bond0/bonding/miimon) == 100 ]] || die "unexpected miimon"
  [[ $(cat /sys/class/net/bond0/bonding/primary) == "$p1" ]] || die "unexpected primary"
  [[ $(tr ' ' '\n' < /sys/class/net/bond0/bonding/slaves | sed '/^$/d' | sort) == "$(printf '%s\n' "$p1" "$p2" | sort)" ]] || die "unexpected bond members"
  ip -o -4 addr show dev bond0 | grep -Fq " $target/24 " || die "bond IP mismatch"
  [[ -z $(ip route show default dev bond0) ]] || die "bond has default route"
}
if [[ $action == configure ]]; then
  if [[ -e /sys/class/net/bond0 ]] || nmcli -g NAME connection show | grep -Fxq bond0; then
    echo "Existing bond0: verify only; no overwrite"
    verify
  else
    for p in "$p1" "$p2"; do
      [[ ! -e /sys/class/net/"$p"/master ]] || die "$p already has a controller"
    done
    for n in bond0 oxygen-bond-port1 oxygen-bond-port2; do
      if nmcli -g NAME connection show | grep -Fxq "$n"; then die "existing profile $n; manual review"; fi
    done
    command -v arping >/dev/null || die "arping missing (install iputils in guest)"
    ip link set dev "$p1" up
    arping -D -I "$p1" -c 2 -w 4 "$target" || die "duplicate IP or ARP probe failed"
    old1=$(nmcli -t -f UUID,DEVICE connection show --active | awk -F: -v d="$p1" '$2==d{print $1; exit}')
    old2=$(nmcli -t -f UUID,DEVICE connection show --active | awk -F: -v d="$p2" '$2==d{print $1; exit}')
    created=()
    rollback(){
      rc=$?
      if (( rc != 0 )); then
        echo "CONFIG_FAILED: rolling back newly created profiles"
        for ((i=${#created[@]}-1;i>=0;i--)); do nmcli connection delete "${created[i]}" || true; done
        [[ -z $old1 ]] || nmcli connection up uuid "$old1" || true
        [[ -z $old2 ]] || nmcli connection up uuid "$old2" || true
      fi
    }
    trap rollback EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    nmcli connection add type bond con-name bond0 ifname bond0 connection.autoconnect no \
      bond.options "mode=active-backup,miimon=100,primary=$p1,fail_over_mac=active" \
      ipv4.method manual ipv4.addresses "$target/24" ipv4.never-default yes ipv6.method disabled
    created+=(bond0)
    nmcli connection add type ethernet con-name oxygen-bond-port1 ifname "$p1" port-type bond controller bond0 connection.autoconnect no connection.autoconnect-priority 100
    created+=(oxygen-bond-port1)
    nmcli connection add type ethernet con-name oxygen-bond-port2 ifname "$p2" port-type bond controller bond0 connection.autoconnect no connection.autoconnect-priority 100
    created+=(oxygen-bond-port2)
    nmcli connection up bond0
    nmcli connection up oxygen-bond-port1
    nmcli connection up oxygen-bond-port2
    sleep 3
    verify
    ping -n -I bond0 -c 3 -W 2 192.168.10.1
    nmcli connection modify bond0 connection.autoconnect yes connection.autoconnect-ports 1
    nmcli connection modify oxygen-bond-port1 connection.autoconnect yes
    nmcli connection modify oxygen-bond-port2 connection.autoconnect yes
    trap - EXIT INT TERM HUP
  fi
  verify
  ping -n -I bond0 -c 5 -W 2 192.168.10.1
  echo "CONFIG_OK Rocky $node"
elif [[ $action == peers ]]; then
  verify
  for n in 1 2 3 4; do
    [[ $node == "$n" ]] && continue
    echo "PEER 192.168.10.$((10+n))"
    ping -n -I bond0 -c 3 -W 2 "192.168.10.$((10+n))"
  done
  echo "PEERS_OK Rocky $node"
elif [[ $action == failover ]]; then
  verify
  active(){ cat /sys/class/net/bond0/bonding/active_slave; }
  wait_active(){ for ((i=0;i<20;i++)); do [[ $(active) == "$1" ]] && return 0; sleep .25; done; return 1; }
  [[ $(active) == "$p1" ]] || die "primary not active before test"
  # Always restore primary and stop background measurement when shell exits.
  pid=
  restore(){ ip link set dev "$p1" up || true; [[ -z $pid ]] || kill "$pid" 2>/dev/null || true; }
  trap restore EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  echo "BASELINE"
  ping -n -I bond0 -c 5 -W 2 192.168.10.1
  ping -n -D -I bond0 -c 100 -i .2 -W 1 192.168.10.1 & pid=$!
  sleep 3
  echo "FAILOVER_BEGIN $(date -Ins)"
  ip link set dev "$p1" down
  wait_active "$p2" || die "backup did not become active"
  echo "BACKUP_ACTIVE $(date -Ins) MAC=$(cat /sys/class/net/bond0/address)"
  cat /proc/net/bonding/bond0
  # Measure actual traffic while primary is still down.
  ping -n -I bond0 -c 7 -i .5 -W 1 192.168.10.1
  echo "FAILBACK_BEGIN $(date -Ins)"
  ip link set dev "$p1" up
  wait_active "$p1" || die "primary did not resume"
  echo "PRIMARY_ACTIVE $(date -Ins)"
  wait "$pid"; pid=
  ping -n -I bond0 -c 5 -W 2 192.168.10.1
  echo "FAILOVER_OK Rocky $node (review packet loss separately)"
else
  die "unknown action"
fi

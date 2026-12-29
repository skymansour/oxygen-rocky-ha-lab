#!/usr/bin/env python3
"""Oxygen Rocky VMware lab orchestrator. Python 3 on Ubuntu WSL."""
import argparse
import base64
import ipaddress
import json
import re
import shlex
import subprocess
import sys
import time
from pathlib import Path

# VM paths are supplied by the operator, never hard-coded to a personal account.
VMRUN = r"C:\Program Files\VMware\VMware Workstation\vmrun.exe"
VMS = {}

def load_config(path):
    global VMRUN, VMS
    cfg = json.loads(Path(path).read_text(encoding="utf-8"))
    vmrun_path = cfg.get("vmrun", VMRUN)
    paths = cfg.get("vms", {})
    if not isinstance(vmrun_path, str) or not vmrun_path.lower().endswith("vmrun.exe"):
        raise ValueError("invalid vmrun path")
    if set(paths) != {"1", "2", "3", "4"}:
        raise ValueError("vms must contain node keys 1, 2, 3, 4")
    if any(not isinstance(p, str) or not re.fullmatch(r"[A-Za-z]:\\.+\.vmx", p, re.I) for p in paths.values()):
        raise ValueError("each VMX needs an absolute Windows drive path")
    if len({p.casefold() for p in paths.values()}) != 4:
        raise ValueError("duplicate VMX path")
    VMRUN = vmrun_path
    VMS = {int(k): v for k, v in paths.items()}

GUEST = Path(__file__).with_name("guest-bond.sh")
NET = ipaddress.ip_network("192.168.119.0/24")
MAC = re.compile(r"^(?:[0-9a-f]{2}:){5}[0-9a-f]{2}$", re.I)


def ps_string(s):
    return "'" + s.replace("'", "''") + "'"


def ps(code, timeout=60):
    header = "$ErrorActionPreference='Stop'; [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false);\n"
    encoded = base64.b64encode((header + code).encode("utf-16le")).decode("ascii")
    r = subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded],
                       capture_output=True, timeout=timeout)
    out = r.stdout.decode("utf-8", errors="replace").strip()
    if r.returncode:
        raise RuntimeError(f"PowerShell failed ({r.returncode}): {out}\n{r.stderr.decode(errors='replace')}")
    return out


def valid_ip(value):
    try:
        ip = ipaddress.ip_address(value)
        return ip in NET and ip not in (NET.network_address, NET.broadcast_address,
                                        ipaddress.ip_address("192.168.119.1"),
                                        ipaddress.ip_address("192.168.119.2"))
    except ValueError:
        return False


def parse_vmx(content, require_mac=True):
    data = dict((k.lower(), v) for k, v in re.findall(r'^\s*([\w.]+)\s*=\s*"([^"]*)"\s*$', content, re.M))
    expected = {"ethernet0.connectiontype": "nat", "ethernet1.connectiontype": "custom",
                "ethernet2.connectiontype": "custom", "ethernet1.vnet": "vmnet2",
                "ethernet2.vnet": "vmnet2"}
    for k, v in expected.items():
        if data.get(k, "").lower() != v:
            raise RuntimeError(f"VMX mismatch {k}: expected {v}, got {data.get(k)}")
    macs = []
    for n in range(3):
        prefix = f"ethernet{n}."
        if data.get(prefix+"present", "").lower() != "true" or data.get(prefix+"startconnected", "true").lower() == "false":
            raise RuntimeError(f"ethernet{n} is absent or disconnected at boot")
        mac = data.get(prefix+"generatedaddress", data.get(prefix+"address", "")).lower()
        if not MAC.fullmatch(mac):
            if require_mac:
                raise RuntimeError(f"ethernet{n}: valid MAC missing after boot")
            mac = None
        macs.append(mac)
    known = [m for m in macs if m is not None]
    if len(set(known)) != len(known):
        raise RuntimeError("duplicate MACs inside VM")
    return macs


def inventory(nodes):
    host = ps("$a=Get-NetIPAddress -AddressFamily IPv4 | Where-Object {$_.InterfaceAlias -like '*VMnet2*' -and $_.IPAddress -eq '192.168.10.1' -and $_.PrefixLength -eq 24}; if(!$a){throw 'VMnet2 host subnet is not 192.168.10.1/24'}; 'VMNET2_OK'")
    print(host, flush=True)
    result = {}
    for n in nodes:
        path = VMS[n]
        content = ps("Get-Content -LiteralPath " + ps_string(path) + " -Raw")
        result[n] = (path, parse_vmx(content, require_mac=False))
        print(f"Rocky {n}: MAC management/primary/backup = {result[n][1]}", flush=True)
    all_macs = [m for _, ms in result.values() for m in ms if m is not None]
    if len(all_macs) != len(set(all_macs)):
        raise RuntimeError("duplicate MACs between selected VMs")
    return result


def vmrun(args, timeout=90):
    cmd = "& " + ps_string(VMRUN) + " " + " ".join(ps_string(a) for a in args)
    return ps(cmd + "; if($LASTEXITCODE -ne 0){throw ('vmrun exit '+$LASTEXITCODE)}", timeout)


def boot(path, threshold):
    running = vmrun(["list"])
    if not any(line.strip().casefold() == path.casefold() for line in running.splitlines()):
        free = float(ps("[Console]::WriteLine(((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory/1MB).ToString([Globalization.CultureInfo]::InvariantCulture))"))
        print(f"Host free RAM: {free:.2f} GiB", flush=True)
        if free < threshold:
            raise RuntimeError(f"Free RAM below {threshold} GiB. Close unused programs; existing VMs are left running.")
        print(vmrun(["-T", "ws", "start", path, "nogui"], 180), flush=True)
    else:
        print("Already running; do not restart.", flush=True)
    deadline = time.monotonic() + 300
    while time.monotonic() < deadline:
        try:
            if vmrun(["-T", "ws", "checkToolsState", path], 20).strip().lower() == "running":
                break
        except (RuntimeError, subprocess.TimeoutExpired):
            pass
        time.sleep(5)
    else:
        raise RuntimeError("VMware Tools not ready after polling. VM is left running.")
    try:
        raw = vmrun(["-T", "ws", "getGuestIPAddress", path], 30)
    except (RuntimeError, subprocess.TimeoutExpired) as e:
        print(f"VMware IP discovery unavailable: {e}", flush=True)
        raw = ""
    candidates = [s for s in raw.split() if valid_ip(s)]
    if len(candidates) == 1:
        return candidates[0]
    print(f"Guest IP output: {raw}", flush=True)
    ip = input("Enter this VM's verified NAT IPv4 (192.168.119.x): ").strip()
    if not valid_ip(ip):
        raise RuntimeError("Invalid management IP")
    return ip


def guest(n, ip, macs, action, user):
    if not valid_ip(ip):
        raise RuntimeError("Unsafe SSH IP")
    code = GUEST.read_text(encoding="utf-8")
    args = [str(n), f"192.168.10.{10+n}", *macs, action]
    command = "sudo -- bash -c " + shlex.quote(code) + " -- " + " ".join(map(shlex.quote, args)) + ' "$SSH_CONNECTION"'
    print(f"===== Rocky {n}: {action} via {ip} =====", flush=True)
    subprocess.run(["ssh", "-tt", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=15", "-o", "ServerAliveInterval=15",
                    "-o", "ServerAliveCountMax=3", f"{user}@{ip}", command], check=True)


def main():
    p = argparse.ArgumentParser(description="Rocky 1-4 VMware Bonding setup and validation")
    p.add_argument("--config", required=True, help="local VMX inventory JSON (copy config/vmware.example.json)")
    p.add_argument("--nodes", default="1,2,3,4", help="comma-separated node numbers")
    p.add_argument("--mode", choices=["plan", "inspect", "configure", "full"], default="plan")
    p.add_argument("--user", default="user", help="existing guest SSH account")
    p.add_argument("--min-free-gib", type=float, default=5.0, help="host RAM threshold before new boot")
    a = p.parse_args()
    load_config(a.config)
    nodes = sorted(set(map(int, a.nodes.split(","))))
    if not nodes or any(n not in VMS for n in nodes) or not 4.5 <= a.min_free_gib <= 32:
        p.error("nodes must be 1-4; RAM threshold must be 4.5-32 GiB")
    if not re.fullmatch(r"[a-zA-Z_][a-zA-Z0-9_.-]*", a.user):
        p.error("invalid SSH username")
    print("No VMX modifications, no backup deletion, no stored credentials.", flush=True)
    data = inventory(nodes)
    if a.mode == "plan":
        print("PLAN_OK: VMX and VMnet2 configuration read-only check.")
        return
    if a.mode in ("configure", "full"):
        print("Verify VMnet2 DHCP excludes 192.168.10.11-14, and the VMs and backups are healthy.", flush=True)
        if input("Type BONDING to configure or test these authorized VMs: ").strip() != "BONDING":
            raise RuntimeError("Cancelled before boot/configuration")
    ips = {}
    seen_macs = set()
    for n in nodes:
        path, macs = data[n]
        ips[n] = boot(path, a.min_free_gib)
        macs = parse_vmx(ps("Get-Content -LiteralPath " + ps_string(path) + " -Raw"))
        if seen_macs.intersection(macs):
            raise RuntimeError("Duplicate MAC among booted nodes")
        seen_macs.update(macs)
        data[n] = (path, macs)
        if ips[n] in [ip for key, ip in ips.items() if key != n]:
            raise RuntimeError("Duplicate discovered management IP")
        # Inspect before any changes on this node, guest command also rechecks MAC/route.
        guest(n, ips[n], macs, "inspect" if a.mode == "inspect" else "configure", a.user)
    if a.mode == "full":
        if nodes == [1,2,3,4]:
            for n in nodes:
                guest(n, ips[n], data[n][1], "peers", a.user)
        else:
            print("Subset selected: full four-node peer matrix skipped.", flush=True)
        for n in nodes:
            guest(n, ips[n], data[n][1], "failover", a.user)
        print("RUN_COMPLETE: review aggregate ping loss; not proof of physical switch HA.", flush=True)
    else:
        print("RUN_COMPLETE: " + a.mode, flush=True)
    print("VMs left running. Shut down normally after practice.", flush=True)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, subprocess.SubprocessError, OSError, ValueError) as e:
        print(f"STOP: {e}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        print("STOP: interrupted. Check VM state and restore primary NIC if needed.", file=sys.stderr)
        sys.exit(130)

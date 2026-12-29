import pathlib, subprocess, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
n=int(sys.argv[1]); vip=sys.argv[2]
ip=f"192.168.10.{10+n}"
def cmd(*args):
    return subprocess.check_output(args,text=True,stderr=subprocess.DEVNULL,timeout=4)
def metrics():
    m={}
    try:
        mem={k.split(":")[0]:int(k.split()[1]) for k in pathlib.Path("/proc/meminfo").read_text().splitlines() if len(k.split())>1}
        m["oxygen_mem_available_percent"]=100*mem["MemAvailable"]/mem["MemTotal"]
        m["oxygen_load1"]=float(pathlib.Path("/proc/loadavg").read_text().split()[0])
        active=pathlib.Path("/sys/class/net/bond0/bonding/active_slave").read_text().strip()
        m["oxygen_bond_primary_active"]=int(active=="ens224")
        m["oxygen_vip_owner"]=int(any(f" {vip}/" in l for l in cmd("ip","-o","-4","addr","show","dev","bond0").splitlines()))
    except Exception: pass
    if n<=2:
        try:
            sql=["podman","exec","--user","0","oxygen-ha-db","mariadb","--defaults-extra-file=/run/secrets/oxygen-ha-db-client","-N","-e"]
            m["oxygen_db_alive"]=int(cmd(*sql,"SELECT 1").strip()=="1")
            if n==2:
                s=cmd(*sql[:-2],"-e","SHOW SLAVE STATUS\\G")
                m["oxygen_replica_io"]=int("Slave_IO_Running: Yes" in s)
                m["oxygen_replica_sql"]=int("Slave_SQL_Running: Yes" in s)
        except Exception:
            m["oxygen_db_alive"]=0
            if n==2: m.update(oxygen_replica_io=0,oxygen_replica_sql=0)
    if n>=3:
        files=list(pathlib.Path("/var/lib/oxygen-ha-lab/backups").glob("*.sql.gz"))
        m["oxygen_backup_age_seconds"]=int(time.time()-max(f.stat().st_mtime for f in files)) if files else -1
    return "".join(f'{k}{{node="rocky{n}"}} {v}\n' for k,v in m.items()).encode()
class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path!="/metrics": self.send_error(404); return
        b=metrics()
        self.send_response(200); self.send_header("Content-Type","text/plain; version=0.0.4"); self.send_header("Content-Length",str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self,*args): pass
ThreadingHTTPServer((ip,9109),Handler).serve_forever()

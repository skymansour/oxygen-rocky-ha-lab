"""WSL/Linux only: one password prompt, ephemeral in-memory FIFO for SSH askpass."""
import getpass
import os
import subprocess
import tempfile
import warnings
from pathlib import Path

HELPER = r'''#!/usr/bin/env python3
import os, sys
# Refuse passphrase, OTP, host-key and other prompts.
if len(sys.argv) != 2 or not sys.argv[1].rstrip().endswith("'s password:"):
    sys.exit(1)
fd = os.open(os.environ["OXYGEN_AUTH_FIFO"], os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
try:
    secret = os.read(fd, 4096)
finally:
    os.close(fd)
if not secret.endswith(b"\n") or len(secret) < 2:
    sys.exit(1)
sys.stdout.buffer.write(secret)
'''

class AuthOnce:
    def __init__(self, password):
        if not password or any(c in password for c in ("\r", "\n", "\0")):
            raise RuntimeError("A nonempty single-line password is required")
        self.secret = bytearray(password.encode("utf-8") + b"\n")
        if len(self.secret) > 1024:
            raise RuntimeError("Password exceeds supported length")
        self.tmp = None
        self.helper = None

    @classmethod
    def prompt(cls):
        # Never fall back to echoed input (for example when run without a terminal).
        # /dev/tty is a character device, not a seekable text file.
        # Check with a raw descriptor; getpass handles terminal IO and echo.
        # getpass uses a raw tty descriptor, or a terminal stdin if available.
        # GetPassWarning becomes an error so echoed fallback is never accepted.
        with warnings.catch_warnings():
            warnings.simplefilter("error", getpass.GetPassWarning)
            try:
                return cls(getpass.getpass("Shared Rocky 1-4 SSH/sudo password (once, hidden): "))
            except (getpass.GetPassWarning, EOFError):
                raise RuntimeError("An interactive terminal with hidden input is required") from None

    def __enter__(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="oxygen-ha-auth-", dir="/tmp")
        path = Path(self.tmp.name)
        os.chmod(path, 0o700)
        self.helper = path / "askpass"
        self.helper.write_text(HELPER, encoding="utf-8")
        self.helper.chmod(0o700)
        return self

    def run(self, argv, *, sudo=False, payload=None, **kwargs):
        if sudo and payload is not None:
            raise ValueError("sudo and upload payload must be separate")
        if "input" in kwargs or "env" in kwargs:
            raise ValueError("reserved arguments")
        # A FIFO has no on-disk contents. Open RDWR under Linux so the kernel
        # can buffer one password until the askpass child reads it. Unique
        # per-call FIFO; if no prompt occurs, close discards unread bytes.
        with tempfile.TemporaryDirectory(prefix="call-", dir=self.tmp.name) as d:
            fifo = str(Path(d)/"fifo")
            os.mkfifo(fifo, 0o600)
            fd = os.open(fifo, os.O_RDWR | os.O_NONBLOCK | os.O_NOFOLLOW)
            try:
                if os.write(fd, self.secret) != len(self.secret):
                    raise RuntimeError("Incomplete FIFO write")
                env = dict(os.environ, SSH_ASKPASS=str(self.helper),
                           SSH_ASKPASS_REQUIRE="force", DISPLAY=os.environ.get("DISPLAY") or ":0",
                           OXYGEN_AUTH_FIFO=fifo)
                inp = bytes(self.secret) if sudo else (payload if payload is not None else b"")
                return subprocess.run(argv, input=inp, env=env, start_new_session=True, **kwargs)
            finally:
                os.close(fd)

    def __exit__(self, exc_type, exc, tb):
        try:
            for i in range(len(self.secret)):
                self.secret[i] = 0
        finally:
            if self.tmp:
                self.tmp.cleanup()
        return False

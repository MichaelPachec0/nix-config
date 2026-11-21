"""Turn the WiFi radio off while wired ethernet is usable, and on again when
it is not.

Three modes, one word in the mode file:
  link      WiFi off while an ethernet port has carrier and an IPv4 address
  internet  WiFi off while an ethernet port passes an HTTP probe (default)
  off       never touch the radio

The daemon acts on changes only. It remembers if it was the one that turned
WiFi off, and only then turns it on again, so a manual toggle is left alone.
"""

MODES = ("link", "internet", "off")
DEFAULT_MODE = "internet"

# Ordered worst to best; aggregate_state picks the best port.
STATES = ("no-carrier", "link", "internet")


def parse_mode(text):
    if text is None:
        return DEFAULT_MODE
    mode = text.strip().lower()
    return mode if mode in MODES else DEFAULT_MODE


def port_state(carrier, has_ipv4, internet):
    # Carrier without an address (DHCP not done, dead switch) is not usable.
    if not (carrier and has_ipv4):
        return "no-carrier"
    return "internet" if internet else "link"


def aggregate_state(states):
    return max(states, key=STATES.index, default="no-carrier")


def wants_wifi_off(mode, state):
    if mode == "link":
        return state in ("link", "internet")
    if mode == "internet":
        return state == "internet"
    return False


def decide(prev_want, new_want, we_disabled):
    """Edge-triggered: return "off", "on" or None."""
    if new_want and not prev_want:
        return "off"
    if prev_want and not new_want and we_disabled:
        return "on"
    return None


class Debounce:
    """Boolean that flips only after `up` (to True) or `down` (to False)
    consecutive disagreeing results."""

    def __init__(self, up=3, down=2):
        self.up = up
        self.down = down
        self.value = False
        self._run = 0

    def feed(self, ok):
        if ok == self.value:
            self._run = 0
            return self.value
        self._run += 1
        if self._run >= (self.up if ok else self.down):
            self.value = ok
            self._run = 0
        return self.value

    def reset(self):
        self.value = False
        self._run = 0


# --- IO shell ---------------------------------------------------------------

import argparse  # noqa: E402
import ctypes  # noqa: E402
import os  # noqa: E402
import select  # noqa: E402
import subprocess  # noqa: E402
import sys  # noqa: E402
import time  # noqa: E402

PROBE_PERIOD_S = 10
PROBE_TIMEOUT_S = 4
TOOL_TIMEOUT_S = 8
EVENT_BATCH_S = 0.5


def log(msg):
    print("wifi-ethernet-auto: " + msg, file=sys.stderr, flush=True)


def parse_eth_ifaces(nmcli_out):
    """`nmcli -t -f DEVICE,TYPE device` rows whose type is exactly ethernet.
    This leaves out bridges, ZeroTier and other virtual links."""
    out = []
    for line in nmcli_out.splitlines():
        dev, _, typ = line.rpartition(":")
        if dev and typ == "ethernet":
            out.append(dev.replace("\\:", ":"))
    return out


def probe_ok(returncode, body, expect):
    """A captive portal answers 200 with its own page, so the body must match
    what NetworkManager's connectivity check expects."""
    if returncode != 0:
        return False
    expect = expect.strip()
    return not expect or body.strip() == expect


def format_status(state, we_disabled, mode):
    return "state=%s\nwe_disabled=%d\nmode=%s\n" % (state, 1 if we_disabled else 0, mode)


def read_text(path):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return None


def write_atomic(path, text):
    """Replace by rename so a reader never sees a half-written file. Skips the
    write when nothing changed, so file watchers stay quiet."""
    if read_text(path) == text:
        return
    try:
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
            f.write(text)
        os.replace(tmp, path)
    except OSError as e:
        log("cannot write %s: %s" % (path, e))


def load_mark(path):
    return (read_text(path) or "").strip() == "1"


def save_mark(path, value):
    write_atomic(path, "1\n" if value else "0\n")


class Io:
    """nmcli / ip / curl. Every method returns the safe value on failure:
    a tool that is missing, hangs or errors must not stop the daemon."""

    def __init__(self, uri, expect):
        self.uri = uri
        self.expect = expect

    def run(self, argv):
        p = subprocess.run(
            argv,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            stdin=subprocess.DEVNULL,
            timeout=TOOL_TIMEOUT_S,
            text=True,
            errors="replace",
        )
        return p.returncode, p.stdout

    def _try(self, argv):
        try:
            return self.run(argv)
        except (OSError, subprocess.SubprocessError) as e:
            log("%s failed: %s" % (argv[0], e))
            return None, ""

    def eth_ifaces(self):
        rc, out = self._try(["nmcli", "-t", "-f", "DEVICE,TYPE", "device"])
        return parse_eth_ifaces(out) if rc == 0 else []

    def carrier(self, iface):
        # Reading carrier on an interface that is administratively down gives
        # EINVAL; that is "no carrier" too.
        return (read_text("/sys/class/net/%s/carrier" % iface) or "").strip() == "1"

    def has_ipv4(self, iface):
        rc, out = self._try(["ip", "-4", "-o", "addr", "show", "dev", iface, "scope", "global"])
        return rc == 0 and bool(out.strip())

    def probe(self, iface):
        # --interface binds the socket to the wired port (SO_BINDTODEVICE, needs
        # root), so the answer is about this port even while WiFi holds the
        # default route. No -L: a portal redirect must count as a failure.
        rc, out = self._try(
            ["curl", "-4", "-s", "-m", str(PROBE_TIMEOUT_S), "--interface", iface, self.uri]
        )
        return rc is not None and probe_ok(rc, out, self.expect)

    def wifi_enabled(self):
        rc, out = self._try(["nmcli", "-t", "-f", "WIFI", "radio"])
        return rc == 0 and out.strip() == "enabled"

    def set_wifi(self, on):
        rc, _ = self._try(["nmcli", "radio", "wifi", "on" if on else "off"])
        if rc != 0:
            log("nmcli radio wifi %s did not succeed" % ("on" if on else "off"))
        return rc == 0


class Watcher:
    def __init__(self, io, mode_path, mark_path, status_path):
        self.io = io
        self.mode_path = mode_path
        self.mark_path = mark_path
        self.status_path = status_path
        self.we_disabled = load_mark(mark_path)
        # Start as if the want was already there when we hold the mark: a
        # restart while still wired then does nothing, and a restart after the
        # cable was pulled gets the "on" edge.
        self.prev_want = self.we_disabled
        self.has_carrier = False
        self._deb = {}
        self._last = None

    def step(self, run_probe):
        """One evaluation. run_probe is False for steps woken by a link or
        mode event, so a burst of events cannot speed up the debounce."""
        mode = parse_mode(read_text(self.mode_path))
        ifaces = self.io.eth_ifaces()
        for gone in set(self._deb) - set(ifaces):
            del self._deb[gone]
        states = []
        any_carrier = False
        for iface in ifaces:
            deb = self._deb.setdefault(iface, Debounce())
            carrier = self.io.carrier(iface)
            any_carrier = any_carrier or carrier
            addr = carrier and self.io.has_ipv4(iface)
            if not addr:
                deb.reset()
            elif run_probe:
                # Probed in every mode, so the status file (and the bar hint)
                # tells the truth about the wired port even in link/off mode.
                deb.feed(self.io.probe(iface))
            states.append(port_state(carrier, addr, deb.value))
        self.has_carrier = any_carrier
        state = aggregate_state(states)
        new_want = wants_wifi_off(mode, state)
        action = decide(self.prev_want, new_want, self.we_disabled)
        if action == "off":
            # Only take the mark if the radio was on and we turned it off; a
            # radio the owner already turned off stays theirs.
            if self.io.wifi_enabled() and self.io.set_wifi(False):
                self.we_disabled = True
        elif action == "on":
            self.io.set_wifi(True)
            self.we_disabled = False
        self.prev_want = new_want
        save_mark(self.mark_path, self.we_disabled)
        write_atomic(self.status_path, format_status(state, self.we_disabled, mode))
        now = (mode, state, self.we_disabled)
        if now != self._last:
            log("mode=%s state=%s we_disabled=%d" % (mode, state, self.we_disabled))
            self._last = now


IN_CLOSE_WRITE = 0x008
IN_MOVED_TO = 0x080
IN_CREATE = 0x100
IN_DELETE = 0x200


def inotify_dir(path):
    """Watch the directory, not the file: the bar replaces the file by rename."""
    libc = ctypes.CDLL(None, use_errno=True)
    fd = libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
    if fd < 0:
        raise OSError(ctypes.get_errno(), "inotify_init1")
    mask = IN_CLOSE_WRITE | IN_MOVED_TO | IN_CREATE | IN_DELETE
    if libc.inotify_add_watch(fd, os.fsencode(path), mask) < 0:
        raise OSError(ctypes.get_errno(), "inotify_add_watch " + path)
    return fd


def drain(fd):
    """Read what is pending. Returns False on end of file."""
    try:
        return bool(os.read(fd, 65536))
    except BlockingIOError:
        return True


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--uri", required=True, help="connectivity check URL")
    ap.add_argument("--response", default="", help="expected body")
    ap.add_argument("--state-dir", default="/var/lib/wifi-ethernet-auto")
    ap.add_argument("--run-dir", default="/run/wifi-ethernet-auto")
    a = ap.parse_args(argv)

    os.makedirs(a.state_dir, exist_ok=True)
    os.makedirs(a.run_dir, exist_ok=True)
    watcher = Watcher(
        Io(a.uri, a.response),
        os.path.join(a.state_dir, "mode"),
        os.path.join(a.run_dir, "we-disabled"),
        os.path.join(a.run_dir, "status"),
    )
    ino = inotify_dir(a.state_dir)
    mon = subprocess.Popen(
        ["ip", "monitor", "link", "address"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        stdin=subprocess.DEVNULL,
        bufsize=0,
    )
    monfd = mon.stdout.fileno()
    os.set_blocking(monfd, False)
    try:
        watcher.step(True)
        next_probe = time.monotonic() + PROBE_PERIOD_S
        while True:
            # No timeout without carrier: the daemon then sleeps until the
            # kernel reports a link change or the mode file changes.
            timeout = max(0.0, next_probe - time.monotonic()) if watcher.has_carrier else None
            ready, _, _ = select.select([monfd, ino], [], [], timeout)
            if ready:
                time.sleep(EVENT_BATCH_S)
                drain(ino)
                if not drain(monfd):
                    log("ip monitor exited")
                    return 1
                had_carrier = watcher.has_carrier
                watcher.step(False)
                if watcher.has_carrier and not had_carrier:
                    next_probe = time.monotonic()
            if watcher.has_carrier and time.monotonic() >= next_probe:
                watcher.step(True)
                next_probe = time.monotonic() + PROBE_PERIOD_S
    finally:
        mon.terminate()


if __name__ == "__main__":
    sys.exit(main())

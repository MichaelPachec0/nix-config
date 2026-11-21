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

#!/usr/bin/env -S python3 -S -E
# Claude Code status line, single-process version of statusline.sh.
#
# The shell version spawned about 45 processes per refresh (one jq per field,
# date, awk, git, python). With many sessions and refreshInterval 2 that was
# several hundred forks per second. This file does the same work in one
# interpreter: no jq, no date, no awk, no git.
#
# Reads the status-line JSON payload on stdin and prints:
#   <model> | <repo|dir> <branch> | ctx <%> (<in>/<size>)
#     | plan <win> <%>(<reset>) ... | took <last-msg> | idle <since> | $cost
#
# Toggle icons: CCSTATUS_EMOJI=0 -> text labels, 1 (default) -> emoji.
# -S skips site-packages (stdlib only, faster start); -E ignores PYTHON* vars.

import os
import sys
import time
import unicodedata


class _ScanContext:
    """Settings object that the C JSON scanner reads its options from."""
    strict = True
    object_hook = None
    object_pairs_hook = None
    parse_float = float
    parse_int = int
    parse_constant = None


def parse_json(raw):
    """Decode the payload with the C scanner directly.

    'import json' pulls in re, enum and functools, about 12 ms of the 40 ms
    this script takes. The scanner behind it is in the _json C module and
    needs none of them. Any failure falls back to the json module.
    """
    try:
        text = raw.decode("utf-8").strip()
        import _json
        value, end = _json.make_scanner(_ScanContext())(text, 0)
        if end != len(text):
            raise ValueError("trailing data")
        return value
    except Exception:
        import json
        try:
            return json.loads(raw)
        except ValueError:
            return {}

HOME = os.environ.get("HOME") or os.path.expanduser("~")
CLAUDE = os.path.join(HOME, ".claude")

RESET = "\033[0m"; DIM = "\033[2m"
CYAN = "\033[36m"; MAGENTA = "\033[35m"
GREEN = "\033[32m"; YELLOW = "\033[33m"; RED = "\033[31m"

EMOJI = os.environ.get("CCSTATUS_EMOJI", "1") == "1"
if EMOJI:
    L_MODEL = "🤖 "; L_DIR = "📁 "; L_GIT = "🌳 "; L_BR = "🌿 "; L_CTX = "🧠 "; L_PLAN = "📊 "
    L_TOOK = "⏱️  "; L_SINCE = "💤 "; L_COST = "💰 "
    L_EFFORT = "🎚️  "; L_THINK = "💭"; L_FAST = "⚡"; L_STYLE = "🎨 "; L_ADD = "➕ "
    L_DIFF = "📝 "; L_TOTAL = "🕒 "
else:
    L_MODEL = ""; L_DIR = ""; L_GIT = ""; L_BR = ""; L_CTX = "ctx "; L_PLAN = "plan "
    L_TOOK = "took "; L_SINCE = "idle "; L_COST = ""
    L_EFFORT = "effort "; L_THINK = "think"; L_FAST = "fast"; L_STYLE = "style:"; L_ADD = "+dirs "
    L_DIFF = "diff "; L_TOTAL = "total "


def get(obj, *path):
    """Walk a key path. Missing, null and false all give None (jq '// empty')."""
    for key in path:
        if not isinstance(obj, dict):
            return None
        obj = obj.get(key)
    if obj is None or obj is False:
        return None
    return obj


def to_int(value):
    """Non-negative integer from a number or a string; 0 when unusable."""
    if isinstance(value, bool) or value is None:
        return 0
    if isinstance(value, (int, float)):
        return max(int(value), 0)
    digits = "".join(ch for ch in str(value).split(".")[0] if ch.isdigit())
    return int(digits) if digits else 0


def pct_color(pct):
    if pct < 50:
        return GREEN
    if pct < 80:
        return YELLOW
    return RED


def human(value):
    """Token counts: 50000 -> 50k, 1000000 -> 1.0M."""
    n = to_int(value)
    if n >= 1000000:
        return "%.1fM" % (n / 1000000)
    if n >= 1000:
        return "%dk" % (n // 1000)
    return "%d" % n


def fmt_ms(value):
    """Milliseconds -> 843ms / 12.3s / 1m04s / 1h02m."""
    ms = to_int(value)
    s = ms // 1000
    if ms < 1000:
        return "%dms" % ms
    if s < 60:
        return "%.1fs" % (ms / 1000)
    if s < 3600:
        return "%dm%02ds" % (s // 60, s % 60)
    return "%dh%02dm" % (s // 3600, (s % 3600) // 60)


def until_ts(value, now_s):
    """Time left until an epoch timestamp: 3d4h / 2h13m / 45m."""
    diff = max(to_int(value) - now_s, 0)
    d = diff // 86400; h = (diff % 86400) // 3600; m = (diff % 3600) // 60
    if d > 0:
        return "%dd%dh" % (d, h)
    if h > 0:
        return "%dh%dm" % (h, m)
    return "%dm" % m


def limit_label(key):
    if key in ("hour", "one_hour", "1h"):
        return "1h"
    if key in ("five_hour", "5h"):
        return "5h"
    if key in ("seven_day", "7d", "week", "weekly"):
        return "7d"
    if "opus" in key:
        return "opus"
    return key.replace("_", " ")


def git_branch(path):
    """(in_repo, branch) read from the .git metadata, without running git.

    Walks up to the first .git entry. A .git file (worktree, submodule) holds
    a 'gitdir:' pointer. HEAD is 'ref: refs/heads/<name>' on a branch and a
    bare hash when detached, which gives an empty branch name.
    """
    cur = os.path.abspath(path)
    while True:
        dot = os.path.join(cur, ".git")
        if os.path.isdir(dot):
            gitdir = dot
            break
        if os.path.isfile(dot):
            try:
                with open(dot, encoding="utf-8", errors="replace") as fh:
                    line = fh.readline().strip()
            except OSError:
                return False, ""
            if not line.startswith("gitdir:"):
                return False, ""
            gitdir = os.path.normpath(os.path.join(cur, line[7:].strip()))
            break
        parent = os.path.dirname(cur)
        if parent == cur:
            return False, ""
        cur = parent
    try:
        with open(os.path.join(gitdir, "HEAD"), encoding="utf-8", errors="replace") as fh:
            head = fh.readline().strip()
    except OSError:
        return False, ""
    prefix = "ref: refs/heads/"
    return True, head[len(prefix):] if head.startswith(prefix) else ""


def billing_segment():
    """Next renewal date from ~/.claude/.statusline-billing (KEY=VALUE lines).

    BILLING_DATE is a YYYY-MM-DD anchor, rolled forward by BILLING_CYCLE
    (monthly or yearly) to the first date that is not in the past. A day that
    does not exist in the target month spills into the next one, as GNU date
    does.
    """
    conf = {}
    try:
        with open(os.path.join(CLAUDE, ".statusline-billing"), encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if line.startswith("export "):
                    line = line[7:].lstrip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, val = line.split("=", 1)
                conf[key.strip()] = val.split("#", 1)[0].strip().strip("'\"")
    except OSError:
        return None
    anchor = conf.get("BILLING_DATE") or ""
    if not anchor:
        return None
    import datetime
    try:
        y, m, d = (int(part) for part in anchor.split("-"))
        datetime.date(y, m, d)
    except ValueError:
        return None
    yearly = conf.get("BILLING_CYCLE", "monthly") in ("yearly", "annual", "year")
    today = datetime.date.today()
    for n in range(600):
        months = (m - 1) + n * (12 if yearly else 1)
        try:
            first = datetime.date(y + months // 12, months % 12 + 1, 1)
            cand = first + datetime.timedelta(days=d - 1)
        except (ValueError, OverflowError):
            return None
        if cand >= today:
            pretty = "%s %d" % (cand.strftime("%b"), cand.day)
            days = (cand - today).days
            if EMOJI:
                return "%s📅 %s (%dd)%s" % (DIM, pretty, days, RESET)
            return "%sbills %s (%dd)%s" % (DIM, pretty, days, RESET)
    return None


def vwidth(text):
    """Display width, ignoring ANSI SGR sequences and counting emoji as 2."""
    w = 0; i = 0; n = len(text)
    while i < n:
        ch = text[i]; o = ord(ch)
        if o == 0x1b and i + 1 < n and text[i + 1] == "[":
            j = i + 2
            while j < n and text[j] in "0123456789;":
                j += 1
            if j < n and text[j] == "m":
                i = j + 1
                continue
        if o in (0x200d, 0xfe0f, 0xfe0e) or unicodedata.combining(ch) or 0x1f3fb <= o <= 0x1f3ff:
            i += 1          # ZWJ, variation selector, combining mark, skin tone
            continue
        if i + 1 < n and ord(text[i + 1]) == 0xfe0f:
            w += 2; i += 1  # emoji presentation -> wide
            continue
        ea = unicodedata.east_asian_width(ch)
        w += 2 if (ea in ("W", "F") or o >= 0x1f000 or 0x2600 <= o <= 0x27bf) else 1
        i += 1
    return w


def main():
    raw = sys.stdin.buffer.read()
    data = parse_json(raw)
    if not isinstance(data, dict):
        data = {}

    now_ms = time.time_ns() // 1000000
    now_s = now_ms // 1000

    # --- per-session timing state -----------------------------------------
    # A change in cumulative API duration marks a new assistant message: store
    # the delta (last message duration) and reset the idle anchor.
    cur_api = to_int(get(data, "cost", "total_api_duration_ms"))
    sid = "".join(ch for ch in str(get(data, "session_id") or "")
                  if ch.isascii() and (ch.isalnum() or ch in "_-"))
    state = os.path.join(CLAUDE, ".statusline-state-" + (sid or "default"))

    prev_api = 0; anchor = now_ms; took = 0; have_msg = False
    try:
        with open(state, encoding="utf-8", errors="replace") as fh:
            parts = (fh.readline().strip().split("|") + ["", "", ""])[:3]
        prev_api, anchor, took = (to_int(part) for part in parts)
        have_msg = True
    except OSError:
        pass

    if cur_api != prev_api:
        took = max(cur_api - prev_api, 0)
        anchor = now_ms; have_msg = True
        try:
            with open(state, "w", encoding="utf-8") as fh:
                fh.write("%d|%d|%d" % (cur_api, anchor, took))
        except OSError:
            pass
        # Keep the last real payload, for schema checks.
        try:
            with open(os.path.join(CLAUDE, "statusline-last-input.json"), "wb") as fh:
                fh.write(raw)
        except OSError:
            pass
    since = max(now_ms - anchor, 0)

    # --- build segments ---------------------------------------------------
    segs = []

    model = get(data, "model", "display_name")
    if model:
        segs.append("%s%s%s%s" % (MAGENTA, L_MODEL, model, RESET))

    effort = get(data, "effort", "level")
    if effort:
        segs.append("%s%s%s%s" % (DIM, L_EFFORT, effort, RESET))

    flags = []
    if get(data, "thinking", "enabled") is True:
        flags.append(L_THINK)
    if get(data, "fast_mode") is True:
        flags.append(L_FAST)
    style = get(data, "output_style", "name")
    if style and style != "default":
        flags.append("%s%s" % (L_STYLE, style))
    if flags:
        segs.append("%s%s%s" % (DIM, " ".join(flags), RESET))

    cur_dir = get(data, "workspace", "current_dir")
    if cur_dir:
        cur_dir = str(cur_dir)
        base = os.path.basename(cur_dir.rstrip("/")) or cur_dir
        in_git, branch = git_branch(cur_dir)
        if in_git:
            seg = "%s%s%s%s" % (CYAN, L_GIT, base, RESET)
            if branch:
                if EMOJI:
                    seg += " %s%s%s%s" % (DIM, L_BR, branch, RESET)
                else:
                    seg += " %s(%s)%s" % (DIM, branch, RESET)
            segs.append(seg)
        else:
            segs.append("%s%s%s%s" % (CYAN, L_DIR, base, RESET))

    added = get(data, "workspace", "added_dirs")
    if isinstance(added, list) and added:
        names = ",".join(os.path.basename(str(p).rstrip("/")) for p in added[:2])
        if len(added) > 2:
            names += " +%d" % (len(added) - 2)
        segs.append("%s%s%s%s" % (DIM, L_ADD, names, RESET))

    cw_pct = get(data, "context_window", "used_percentage")
    if cw_pct is not None:
        pct = to_int(cw_pct)
        seg = "%s%s%d%%%s" % (L_CTX, pct_color(pct), pct, RESET)
        cw_in = get(data, "context_window", "total_input_tokens")
        cw_size = get(data, "context_window", "context_window_size")
        if cw_in is not None and cw_size is not None:
            seg += " %s(%s/%s)%s" % (DIM, human(cw_in), human(cw_size), RESET)
        segs.append(seg)

    # Plan and rate-limit usage: every window present in the payload.
    limits = get(data, "rate_limits")
    plan = []
    if isinstance(limits, dict):
        for key, win in limits.items():
            used = get(win, "used_percentage")
            if not key or used is None:
                continue
            pct = to_int(used)
            item = "%s %s%d%%%s" % (limit_label(key), pct_color(pct), pct, RESET)
            resets = get(win, "resets_at")
            if resets is not None:
                item += " %s(%s)%s" % (DIM, until_ts(resets, now_s), RESET)
            plan.append(item)
    if plan:
        segs.append(L_PLAN + (" %s·%s " % (DIM, RESET)).join(plan))

    bill = billing_segment()
    if bill:
        segs.append(bill)

    added_lines = to_int(get(data, "cost", "total_lines_added"))
    removed_lines = to_int(get(data, "cost", "total_lines_removed"))
    if added_lines > 0 or removed_lines > 0:
        segs.append("%s%s%s%s+%d%s%s/%s%s-%d%s" % (
            DIM, L_DIFF, RESET, GREEN, added_lines, RESET, DIM, RESET, RED, removed_lines, RESET))

    if have_msg:
        if took > 0:
            segs.append("%s%s%s%s" % (DIM, L_TOOK, fmt_ms(took), RESET))
        segs.append("%s%s%s%s" % (DIM, L_SINCE, fmt_ms(since), RESET))

    total = to_int(get(data, "cost", "total_duration_ms"))
    if total > 0:
        segs.append("%s%s%s%s" % (DIM, L_TOTAL, fmt_ms(total), RESET))

    cost = get(data, "cost", "total_cost_usd")
    if cost is not None:
        try:
            segs.append("%s%s$%.2f%s" % (DIM, L_COST, float(cost), RESET))
        except (TypeError, ValueError):
            pass

    # --- join and emit ----------------------------------------------------
    # Pack whole segments into rows that fit $COLUMNS, so a narrow terminal
    # wraps between segments. Unknown width gives one line.
    sep = " %s│%s " % (DIM, RESET)
    try:
        cols = int(os.environ.get("COLUMNS") or 0)
    except ValueError:
        cols = 0

    if cols > 0:
        sepw = vwidth(sep)
        budget = cols - 2
        rows = []; cur = []; curw = 0
        for seg in segs:
            sw = vwidth(seg)
            if not cur:
                cur = [seg]; curw = sw
            elif curw + sepw + sw <= budget:
                cur.append(seg); curw += sepw + sw
            else:
                rows.append(cur); cur = [seg]; curw = sw
        if cur:
            rows.append(cur)
        out = "\n".join(sep.join(row) for row in rows)
    else:
        out = sep.join(segs)
    sys.stdout.buffer.write(out.encode("utf-8"))


if __name__ == "__main__":
    main()

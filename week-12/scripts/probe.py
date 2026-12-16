#!/usr/bin/env python3
"""Hit <url>/health every INTERVAL seconds and log epoch,http_status,version.

    probe.py <base-url> <out.csv> [interval=0.25]      (Ctrl-C / SIGTERM to stop)
    probe.py --summary <out.csv> [from_epoch] [to_epoch]

Used to measure blue/green cutovers and AZ-failure drills from the client side:
any non-200 is a request a real user would have seen fail.
"""
import json
import signal
import sys
import time
import urllib.error
import urllib.request


def probe(base, out, interval):
    running = True

    def stop(*_):
        nonlocal running
        running = False

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    with open(out, "a", buffering=1) as f:
        while running:
            t = time.time()
            status, version = 0, ""
            try:
                with urllib.request.urlopen(base + "/health", timeout=3) as r:
                    status = r.status
                    version = json.load(r).get("version", "")
            except urllib.error.HTTPError as e:
                status = e.code
            except Exception:
                status = 0  # timeout / connection refused
            f.write(f"{t:.2f},{status},{version}\n")
            time.sleep(max(0, interval - (time.time() - t)))


def summary(out, t_from=0.0, t_to=float("inf")):
    rows = []
    for line in open(out):
        t, s, v = line.strip().split(",")
        if t_from <= float(t) <= t_to:
            rows.append((float(t), int(s), v))
    fails = [r for r in rows if r[1] != 200]
    # longest run of consecutive failures, in seconds
    longest, start, prev_bad = 0.0, None, False
    for t, s, _ in rows:
        if s != 200 and not prev_bad:
            start = t
        if s == 200 and prev_bad:
            longest = max(longest, t - start)
        prev_bad = s != 200
    if prev_bad and rows:
        longest = max(longest, rows[-1][0] - start)
    versions = []
    for t, s, v in rows:
        if v and (not versions or versions[-1][1] != v):
            versions.append((t, v))
    print(f"requests={len(rows)} non_200={len(fails)} "
          f"success_rate={100 * (len(rows) - len(fails)) / max(1, len(rows)):.2f}% "
          f"longest_error_window={longest:.1f}s")
    for t, v in versions:
        print(f"  {time.strftime('%H:%M:%S', time.gmtime(t))}Z response from version {v}")
    if len({v for _, v in versions}) > 1:
        a, b = versions[0][1], versions[-1][1]
        last_a = max(t for t, s, v in rows if v == a)
        first_b = min(t for t, s, v in rows if v == b)
        print(f"  mixed-version (canary) window: {max(0, last_a - first_b):.1f}s")
    for t, s, v in fails[:20]:
        print(f"  FAIL {time.strftime('%H:%M:%S', time.gmtime(t))}Z status={s}")


if __name__ == "__main__":
    if sys.argv[1] == "--summary":
        summary(sys.argv[2], *(float(x) for x in sys.argv[3:5]))
    else:
        probe(sys.argv[1], sys.argv[2], float(sys.argv[3]) if len(sys.argv) > 3 else 0.25)

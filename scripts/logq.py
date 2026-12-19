#!/usr/bin/env python3
"""Filter JSON log lines from stdin (Session 12)."""
import argparse
import json
import sys


def matches(event, args):
    if args.id and event.get("correlationId") != args.id:
        return False
    if args.level and str(event.get("level", "")).lower() != args.level.lower():
        return False
    if args.endpoint and event.get("endpoint") != args.endpoint:
        return False
    if args.status:
        code = event.get("statusCode")
        if code is None:
            return False
        want = args.status.lower()
        if want.endswith("xx"):
            if str(code)[:1] != want[:1]:
                return False
        elif str(code) != want:
            return False
    return True


def short(text, width):
    text = "" if text is None else str(text).replace("\n", " ")
    return text if len(text) <= width else text[: width - 1] + "…"


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--id", help="correlation id: every line of ONE request")
    p.add_argument("--status", help="exact status code (500) or class (5xx)")
    p.add_argument("--level", help="Information, Warning, Error, ...")
    p.add_argument("--endpoint", help='route template, e.g. "/api/products/{id:guid}"')
    p.add_argument("--json", action="store_true", help="print matching lines as JSON")
    p.add_argument("--raw", action="store_true", help="print every line untouched, no filtering")
    args = p.parse_args()

    if args.raw:
        for line in sys.stdin:
            sys.stdout.write(line)
        return 0

    events, unstructured = [], 0
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            event = json.loads(line)
        except ValueError:
            unstructured += 1
            continue
        if isinstance(event, dict) and matches(event, args):
            events.append(event)

    events.sort(key=lambda e: str(e.get("timestamp", "")))

    if args.json:
        for e in events:
            print(json.dumps(e, ensure_ascii=False))
    else:
        print("%-12s %-11s %-6s %-4s %-7s %-34s %s" % ("TIME", "LEVEL", "COLOUR", "CODE", "MS", "CORRELATION ID", "MESSAGE"))
        for e in events:
            ts = str(e.get("timestamp", ""))
            time = ts[11:23] if len(ts) >= 23 else ts
            ms = e.get("durationMs")
            print("%-12s %-11s %-6s %-4s %-7s %-34s %s" % (
                time,
                short(e.get("level"), 11),
                short(e.get("colour"), 6),
                short(e.get("statusCode", ""), 4),
                "" if ms is None else "%.1f" % float(ms),
                short(e.get("correlationId", ""), 34),
                short(e.get("message"), 90),
            ))
            if e.get("exception"):
                print("%12s %s" % ("", short(e["exception"], 140)))

    print("\n%d matching line(s)." % len(events), file=sys.stderr)
    if unstructured:
        print("%d line(s) were not JSON - nobody can query those." % unstructured, file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
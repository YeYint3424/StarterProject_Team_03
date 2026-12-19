#!/usr/bin/env python3
"""Average versus percentiles (Session 12).
    python3 scripts/latency-stats.py observability/reference/latency-sample.csv
"""
import sys


def percentile(sorted_values, p):
    k = max(1, -(-len(sorted_values) * p // 100))  # ceil
    return sorted_values[int(k) - 1]


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    values = []
    with open(sys.argv[1], encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or not line.replace(".", "", 1).isdigit():
                continue
            values.append(float(line))
    if not values:
        print("no numbers found")
        return 1
    values.sort()
    n = len(values)
    avg = sum(values) / n
    p50, p95, p99 = (percentile(values, p) for p in (50, 95, 99))
    slow = sum(1 for v in values if v >= 1000)

    print("requests            %6d" % n)
    print("average             %8.1f ms" % avg)
    print("median (p50)        %8.1f ms" % p50)
    print("p95                 %8.1f ms" % p95)
    print("p99                 %8.1f ms" % p99)
    print("slowest             %8.1f ms" % values[-1])
    print("slower than 1 s     %6d   (%.1f%%)" % (slow, 100.0 * slow / n))
    share = slow / n
    page = 1 - (1 - share) ** 20
    print()
    print("A page that makes 20 such requests waits more than 1 s %.0f%% of the time." % (100 * page))
    return 0


if __name__ == "__main__":
    sys.exit(main())
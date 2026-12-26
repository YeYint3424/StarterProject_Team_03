#!/usr/bin/env python3
"""Error budget arithmetic (Session 13).

  python3 scripts/error-budget.py 99                          # what 99% allows
  python3 scripts/error-budget.py 99 --days 7                 # over 7 days
  python3 scripts/error-budget.py 99 --total 40000 --failed 120
                                                              # how much is spent
"""
import argparse
import sys


def human(minutes: float) -> str:
    if minutes < 1:
        return f"{minutes * 60:.0f} s"
    if minutes < 60:
        return f"{minutes:.1f} min"
    hours, rest = divmod(round(minutes), 60)
    return f"{hours} h {rest:02d} min"


def main() -> int:
    parser = argparse.ArgumentParser(description="Error budget arithmetic")
    parser.add_argument("slo", type=float, help="the objective in percent, e.g. 99 or 99.5")
    parser.add_argument("--days", type=float, default=30, help="length of the window (default 30)")
    parser.add_argument("--total", type=float, help="requests in the window")
    parser.add_argument("--failed", type=float, help="failed requests in the window")
    args = parser.parse_args()

    if not 0 < args.slo < 100:
        print("The SLO must be between 0 and 100. 100% has no error budget:", file=sys.stderr)
        print("no release, no change, no mistake - ever.", file=sys.stderr)
        return 2
    if (args.total is None) != (args.failed is None):
        parser.error("--total and --failed go together")

    budget = (100 - args.slo) / 100
    print(f"SLO {args.slo:g}% over {args.days:g} days")
    print(f"  error budget      {budget * 100:g}% of requests may fail")
    print(f"  as total outage   {human(args.days * 24 * 60 * budget)}")

    if args.total is not None:
        if args.total <= 0 or not 0 <= args.failed <= args.total:
            parser.error("need total > 0 and 0 <= failed <= total")
        allowed = args.total * budget
        spent = args.failed / allowed
        print()
        print(f"  measured SLI      {(1 - args.failed / args.total) * 100:.3f}%")
        print(f"  allowed failures  {allowed:.0f} of {args.total:.0f}")
        print(f"  spent             {args.failed:.0f}  =  {spent * 100:.0f}% of the budget")
        if spent >= 1:
            print("  decision          EXHAUSTED - no feature releases; reliability work only")
        elif spent >= 0.5:
            print("  decision          CAREFUL - small releases, one at a time, watched")
        else:
            print("  decision          RELEASE - the budget is there to be used")
    return 0


if __name__ == "__main__":
    sys.exit(main())

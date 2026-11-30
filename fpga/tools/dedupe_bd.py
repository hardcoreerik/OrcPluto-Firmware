"""Remove duplicate ad_connect lines from the vendor board tcl.

Why this exists (round 44): a stock rebuild failed with

    ERROR: [BD 5-4] Error: running connect_bd_net.

because the axi_ad9361 -> rx_fir_decimator enable connections appeared twice in
system_bd.tcl. `apply_farrow.py --revert` had restored a snapshot taken at first-apply
time, and that snapshot still contained patch leftovers. So revert does not guarantee a
clean tree, and "no rx_farrow references" is not sufficient evidence that the tree is
stock -- that check passed while the duplicates were present.

A block design with duplicate ad_connect calls only fails when it is elaborated, which
means the corruption survived a revert, a directory clean and a vendored-tree inspection.

Run this after any apply/revert cycle:

    python tools/dedupe_bd.py                 # report and fix
    python tools/dedupe_bd.py --check         # report only, exit 1 if duplicates exist

The same logic belongs inside apply_farrow.py on both paths; this script is the safe
standalone form until that file is next edited carefully.
"""

import argparse
import os
import sys

DEFAULT_BD = r"F:\Ai\OrcSDR-FPGA\vendor-fw\hdl\projects\pluto\system_bd.tcl"


def dedupe(path):
    lines = open(path).read().splitlines()
    seen, out, removed = set(), [], []
    for ln in lines:
        t = ln.strip()
        if t.startswith("ad_connect ") or t.startswith("ad_connect\t"):
            if t in seen:
                removed.append(t)
                continue
            seen.add(t)
        out.append(ln)
    return out, removed


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bd", default=DEFAULT_BD)
    ap.add_argument("--check", action="store_true", help="report only, do not rewrite")
    args = ap.parse_args()

    if not os.path.exists(args.bd):
        sys.exit("no such file: " + args.bd)

    out, removed = dedupe(args.bd)
    if not removed:
        print("clean: no duplicate ad_connect lines")
        return 0

    for t in removed:
        print("duplicate: " + t)

    if args.check:
        print("%d duplicate line(s) present" % len(removed))
        return 1

    with open(args.bd, "w") as fh:
        fh.write("\n".join(out) + "\n")
    print("removed %d duplicate line(s)" % len(removed))
    return 0


if __name__ == "__main__":
    sys.exit(main())

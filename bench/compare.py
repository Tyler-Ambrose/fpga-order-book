"""
Compare the RTL's results with the Python reference, order by order.

  python bench/compare.py N   (reads bench/data/expected_N.txt and fpga_N.txt)

Prints agreement on every field and the distribution of FPGA cycles per order.
"""
import collections
import os
import sys

n = int(sys.argv[1]) if len(sys.argv) > 1 else 100000
d = os.path.join(os.path.dirname(__file__), "data")
exp = open(os.path.join(d, f"expected_{n}.txt")).read().split("\n")
fpg = open(os.path.join(d, f"fpga_{n}.txt")).read().split("\n")
orders = open(os.path.join(d, f"orders_{n}.hex")).read().split("\n")

fields = ("status", "best_bid", "best_ask", "rejected")
mism = collections.Counter()
first_bad = None
cycles = []
by_type = collections.defaultdict(list)
for i in range(n):
    e = exp[i].split()
    f = fpg[i].split()
    cycles.append(int(f[4]))
    o = orders[i].split()
    kind = "reject" if e[3] == "1" else {"0": "NEW", "1": "CANCEL"}.get(o[1], "EXEC")
    if kind == "NEW" and e[0] in ("1", "2"):
        kind = "NEW (matched)"
    by_type[kind].append(int(f[4]))
    for k, name in enumerate(fields):
        if int(e[k], 16) != int(f[k], 16):
            mism[name] += 1
            if first_bad is None:
                first_bad = (i, orders[i], exp[i], fpg[i])

agree = sum(1 for i in range(n) if [int(x, 16) for x in exp[i].split()] == [int(x, 16) for x in fpg[i].split()[:4]])
print(f"orders compared       : {n}")
print(f"fully identical       : {agree} ({100.0 * agree / n:.4f} %)")
for name in fields:
    print(f"  {name:<10} mismatches: {mism[name]}")
if first_bad:
    print("first mismatch:", first_bad)

cycles.sort()
mean = sum(cycles) / n
pct = lambda p: cycles[min(n - 1, int(p / 100 * n))]
print(f"\nFPGA cycles per order : mean {mean:.2f}, p50 {pct(50)}, p99 {pct(99)}, p99.9 {pct(99.9)}, max {cycles[-1]}")
for k, v in sorted(by_type.items()):
    print(f"  {k:<14} n={len(v):6d}  mean {sum(v) / len(v):6.2f}  max {max(v)}")
hist = collections.Counter(cycles)
print("  histogram:", ", ".join(f"{c}:{hist[c]}" for c in sorted(hist)))

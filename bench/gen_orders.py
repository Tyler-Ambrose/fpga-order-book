"""
Seeded random order stream + the Python reference's expected results.

  python bench/gen_orders.py N [seed]  ->  bench/data/orders_<N>.hex, bench/data/expected_<N>.txt

orders_*.hex  : one order per line: "side otype price qty" (hex, as the RTL takes them)
expected_*.txt: one result per line: "status best_bid best_ask rejected" (hex)

The stream is shaped like a busy book: prices random-walk around a mid near $220,
most orders rest near the touch, some cross (a few sweep several levels),
cancels hit live and empty levels, and a few orders are out of range or EXEC.
"""
import os
import random
import sys

sys.path.insert(0, os.path.dirname(__file__))
from order_book import OrderBook, BASE_PRICE, BOOK_DEPTH, NEW, CANCEL, BID, ASK  # noqa: E402


def generate(n, seed=1):
    rng = random.Random(seed)
    mid = 22000
    orders = []
    for _ in range(n):
        mid = min(max(mid + rng.choice((-1, 0, 0, 1)), 18500), 28500)
        r = rng.random()
        side = rng.randrange(2)
        if r < 0.03:                                    # out of range
            price = rng.choice((rng.randrange(0, BASE_PRICE), rng.randrange(BASE_PRICE + BOOK_DEPTH, 40000)))
            orders.append((side, NEW, price, rng.randrange(1, 100)))
        elif r < 0.05:                                  # EXEC (no-op in this design)
            orders.append((side, 2, mid + rng.randrange(-50, 50), rng.randrange(1, 100)))
        elif r < 0.33:                                  # CANCEL near the touch
            off = int(rng.expovariate(1 / 8))
            price = mid - 1 - off if side == BID else mid + 1 + off
            orders.append((side, CANCEL, price, rng.randrange(1, 300)))
        else:                                           # NEW
            if rng.random() < 0.15:                     # aggressive: crosses the spread
                off = rng.randrange(0, 40)
                price = mid + off if side == BID else mid - off
                qty = rng.randrange(2000, 6000) if rng.random() < 0.1 else rng.randrange(1, 500)
            else:                                       # passive: rests away from the mid
                off = int(rng.expovariate(1 / 10))
                price = mid - 1 - off if side == BID else mid + 1 + off
                qty = rng.randrange(1, 500)
            orders.append((side, NEW, price, qty))
    return orders


def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 100000
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    out = os.path.join(os.path.dirname(__file__), "data")
    os.makedirs(out, exist_ok=True)
    orders = generate(n, seed)
    book = OrderBook()
    with open(os.path.join(out, f"orders_{n}.hex"), "w") as fo, \
         open(os.path.join(out, f"expected_{n}.txt"), "w") as fe:
        for side, otype, price, qty in orders:
            st, bb, ba, rej = book.process(side, otype, price, qty)
            fo.write(f"{side:x} {otype:x} {price:08x} {qty:08x}\n")
            fe.write(f"{st:x} {bb:08x} {ba:08x} {int(rej):x}\n")
    print(f"wrote {n} orders (seed {seed}) to {out}")


if __name__ == "__main__":
    main()

"""
Time the Python reference on this PC.

  python bench/bench_python.py [N]

1. book only     : OrderBook.process() per order (the FPGA's order_book_fsm)
2. frame path    : Ethernet FCS check + header parse + decode + book (the whole FPGA pipeline)
3. UDP socket    : a receiving process on loopback doing recv + decode + book, fed by a
                   sender process as fast as it can; measures sustained orders/s and loss

Per-order latency uses perf_counter_ns around each call, minus the timer's own
cost (measured). Throughput runs time the whole loop with no per-order timer.
"""
import gc
import multiprocessing as mp
import os
import platform
import socket
import struct
import sys
import time

sys.path.insert(0, os.path.dirname(__file__))
from order_book import OrderBook, decode_frame, build_frame  # noqa: E402
from gen_orders import generate  # noqa: E402

PAYLOAD = struct.Struct(">BBII")


def pct(sorted_vals, p):
    return sorted_vals[min(len(sorted_vals) - 1, int(p / 100 * len(sorted_vals)))]


def timer_overhead(n=200000):
    t = time.perf_counter_ns
    s = []
    for _ in range(n):
        a = t(); b = t(); s.append(b - a)
    s.sort()
    return pct(s, 50)


def bench_book(orders):
    # throughput: whole loop, no per-order timer
    book = OrderBook()
    p = book.process
    gc.disable()
    t0 = time.perf_counter_ns()
    for o in orders:
        p(*o)
    t1 = time.perf_counter_ns()
    gc.enable()
    thr_ns = (t1 - t0) / len(orders)
    # latency distribution
    ovh = timer_overhead()
    book = OrderBook()
    p = book.process
    t = time.perf_counter_ns
    lat = []
    gc.disable()
    for o in orders:
        a = t(); p(*o); b = t()
        lat.append(b - a - ovh)
    gc.enable()
    lat.sort()
    return thr_ns, lat, ovh


def bench_frames(orders):
    frames = [build_frame(*o) for o in orders]
    book = OrderBook()
    p = book.process
    gc.disable()
    t0 = time.perf_counter_ns()
    for f in frames:
        o = decode_frame(f)
        if o is not None:
            p(*o)
    t1 = time.perf_counter_ns()
    gc.enable()
    return (t1 - t0) / len(frames)


def _sender(port, orders, ready):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    msgs = [PAYLOAD.pack(*o) for o in orders]
    ready.wait()
    dst = ("127.0.0.1", port)
    send = s.sendto
    for m in msgs:
        send(m, dst)
    for _ in range(50):                       # end markers (side = 0xFF)
        send(b"\xff" * 10, dst)
        time.sleep(0.001)


def bench_socket(orders):
    r = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    r.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 * 1024 * 1024)
    r.bind(("127.0.0.1", 0))
    port = r.getsockname()[1]
    ready = mp.Event()
    sp = mp.Process(target=_sender, args=(port, orders, ready))
    sp.start()
    book = OrderBook()
    p = book.process
    buf = bytearray(64)
    recv = r.recv_into
    unpack = PAYLOAD.unpack_from
    got = 0
    r.settimeout(5)
    ready.set()
    recv(buf)                                 # first datagram starts the clock
    t0 = time.perf_counter_ns()
    side, ot, price, q = unpack(buf)
    p(side & 1, ot & 3, price, q)
    got = 1
    gc.disable()
    while True:
        try:
            recv(buf)
        except socket.timeout:
            break
        if buf[0] == 0xFF:
            break
        side, ot, price, q = unpack(buf)
        p(side & 1, ot & 3, price, q)
        got += 1
    t1 = time.perf_counter_ns()
    gc.enable()
    sp.join()
    r.close()
    return got, (t1 - t0) / 1e9


def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 1000000
    print(f"python {platform.python_version()} on {platform.processor() or platform.machine()}")
    orders = generate(n, seed=1)

    thr_ns, lat, ovh = bench_book(orders)
    print(f"\n[1] book only, {n} orders")
    print(f"    throughput : {thr_ns:.0f} ns/order  ->  {1e9 / thr_ns:,.0f} orders/s on one core")
    print(f"    latency    : p50 {pct(lat, 50)} ns, p99 {pct(lat, 99)} ns, p99.9 {pct(lat, 99.9)} ns, max {lat[-1]} ns  (timer cost {ovh} ns removed)")

    m = min(n, 300000)
    fr_ns = bench_frames(orders[:m])
    print(f"\n[2] frame path (FCS + headers + decode + book), {m} frames")
    print(f"    throughput : {fr_ns:.0f} ns/order  ->  {1e9 / fr_ns:,.0f} orders/s on one core")

    k = min(n, 300000)
    got, secs = bench_socket(orders[:k])
    print(f"\n[3] UDP socket on loopback (recv + decode + book), {k} sent")
    print(f"    received   : {got} ({100.0 * got / k:.2f} %), {got / secs:,.0f} orders/s sustained, {secs * 1e9 / got:.0f} ns/order")


if __name__ == "__main__":
    mp.freeze_support()
    main()

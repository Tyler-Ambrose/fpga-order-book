# FPGA vs Python order processing

December 2026. Live version with comments: the Claude doc "FPGA vs Python order processing".

## Summary

The FPGA and Python give identical answers. The FPGA wins on how fast and how predictably it answers, and that matters only during market bursts.

- **Accuracy:** 300,000 random orders, 0 mismatches between the FPGA design and the Python reference; 24 of 24 order cases passed on the Arty A7 over real Ethernet.
- **Time per order:** FPGA 233 ns at the board's 25 MHz (78 ns at 75 MHz, which the logic reaches), with a worst case of 2.6 µs. Python takes 290 ns for the book alone, 1.1 µs with frame checks, and 6.2 µs through a UDP socket, with stalls up to 57 µs.
- **An average NYSE day:** about 1.5 billion consolidated quote messages, an average of 64,000 a second, bursting to 1.41 million a second and 8.6 million a second in the busiest millisecond.
- **Compute to keep up:** the average day needs under half a Python core. The busiest millisecond needs 53 Python cores on the network path, against one FPGA book engine at 67% load. The Arty's 100 Mb/s port is its real limit: it handles the average rate but not the peaks.

## What was compared

Both sides implement the same pipeline and the same order-book rules, so every result can be checked one against the other.

| | FPGA | Python |
| --- | --- | --- |
| Hardware | Digilent Arty A7-100T (Artix-7 xc7a100t) | AMD Ryzen 7 7700X, 8 cores, Windows 11 |
| Implementation | SystemVerilog: `eth_mac` → `ipv4_parser` → `udp_parser` → `order_decoder` → 16-deep FIFO → `order_book_fsm` → `quote_engine` | `bench/order_book.py`, Python 3.14.3: `zlib.crc32`, `struct`, list-indexed book with heaps for the next-best level |
| Input | Ethernet frames over MII from the 100 Mb/s PHY | Pre-built frames in memory, or UDP datagrams on loopback |
| Clock | 25 MHz RX clock on the board | 4.5+ GHz boost |
| Book | 11,000 price levels per side ($180.00–$289.99), bitmap scan for the next level | Same price range, same rules |

The order rules on both sides: NEW orders rest or cross the spread and sweep as many levels as their quantity covers; CANCEL removes quantity and moves the best price to the next live level; out-of-range prices are rejected; EXEC/MULTI are no-ops. Each order produces a status, best bid, best ask and a reject flag.

## Accuracy

The FPGA and Python agreed on every field of every order: 300,000 of 300,000 random orders matched exactly, with zero mismatches.

| Test | Orders | Identical results | Mismatches |
| --- | --- | --- | --- |
| RTL book vs Python, seed 1 | 100,000 | 100,000 (100%) | 0 |
| RTL book vs Python, seed 2 | 100,000 | 100,000 (100%) | 0 |
| RTL book vs Python, seed 3 | 100,000 | 100,000 (100%) | 0 |
| Full pipeline, RTL simulation (230 checks across 9 testbenches) | — | 230 passed | 0 |
| Arty A7 hardware, Ethernet in, UART out | 24 | 24 passed | 0 |

Each random stream mixes resting orders (about 44%), cancels (28%), orders that cross and sweep up to 14 levels (23%), out-of-range rejects (3%) and EXEC no-ops (2%). The comparison checks status, best bid, best ask and the reject flag after every order (`bench/compare.py`).

On hardware, 98 of 98 frames passed the Ethernet FCS check, and every order case came back with the expected book state. Both sides use integer cents, so there is no rounding to drift. Agreement shows the two follow the same rules, not that the rules are a complete exchange model (see Method and caveats).

## Time per order

The FPGA book takes 5.83 clock cycles per order on average. That is 233 ns at the board's 25 MHz and 78 ns at 75 MHz, which the logic can reach. Python's book alone takes 290 ns, but its full path from network to result takes 6.2 µs, and its slowest orders take 20 times longer than the FPGA's.

| Path | Mean | p50 | p99 | p99.9 | Max |
| --- | --- | --- | --- | --- | --- |
| FPGA book, 25 MHz (as built) | 233 ns | 200 ns | 480 ns | 1.44 µs | 2.64 µs |
| FPGA book, 75 MHz (projected) | 78 ns | 67 ns | 160 ns | 480 ns | 880 ns |
| FPGA, end of frame on the wire → result, 25 MHz | 400 ns resting, 280–880 ns matched | | | | |
| Python book only | 290 ns | 300 ns | 1.0 µs | 3.0 µs | 57.1 µs |
| Python frame path: FCS + headers + decode + book | 1.09 µs | | | | |
| Python UDP socket on loopback: recv + decode + book | 6.18 µs | | | | |

FPGA cycles per order across 100,000 orders: resting NEW 5, CANCEL 5–7, reject 2, and matched orders 8 plus about 4 per extra level swept (mean 9.0, max 66 for a 14-level sweep). The cycle counts are exact and repeat on every run.

The FPGA checks the Ethernet frame, IP and UDP headers while the bytes arrive, so the frame path adds no time once the last byte is in: the result is ready 10 RX clocks (400 ns) later for a resting order. In Python those checks cost another 0.8 µs, and receiving through the operating system costs about 5 µs more.

Python was timed with `perf_counter_ns` on a Ryzen 7 7700X, garbage collector paused. Its 57 µs worst case is an operating-system or interpreter stall, which an FPGA does not have.

The 75 MHz row scales the measured cycle counts. Out-of-context implementation of the pipeline meets timing at 78.4 MHz (−2.75 ns slack at 100 MHz); the limiting path is the bitmap scan that finds the next best price (17 logic levels). Pipelining that scan would raise the clock further.

## An average NYSE trading day

A typical 2025 day put roughly 1.5 billion quote messages on the consolidated tape for NYSE-listed (Tape A) and other exchange-listed (Tape B) stocks. The average rate was about 64,000 per second, but bursts reached 1.41 million per second, and 8.6 million per second in the busiest millisecond.

| Measure (CTA SIP, Tape A&B, 2025) | Quotes (CQS) | Trades (CTS) |
| --- | --- | --- |
| Busiest day of the year | 3,698 million (Apr 2025) | 135.7 million (Apr 2025) |
| Busiest day, quietest month | 1,344 million (Jul 2025) | 87.4 million (Jan 2025) |
| Peak 1-second rate | 1,409,000 /s (Dec 2025) | 165,300 /s (Mar 2025) |
| Peak 100 ms | 287,600 (Mar 2025) = 2.9 M/s | 76,200 (Dec 2025) = 0.76 M/s |
| Peak 1 ms | 8,600 (4Q 2025) = 8.6 M/s | 4,900 (4Q 2025) = 4.9 M/s |
| SIP processing latency, median | 17.6 µs (4Q 2025) | 18.5 µs (4Q 2025) |

The CTA publishes only each month's busiest day, not the average. In 2025 the busiest day in each month ranged from 1.34 to 3.70 billion quote messages, so this report uses **1.5 billion messages** as a typical day. Spread over the 6.5-hour regular session (23,400 s), that is about 64,000 messages per second. Volume is concentrated near the open and close, and in news bursts, so the peak rates matter more than the average.

For scale, NYSE Group traded a record 3.35 billion shares a day on average in 2025, up 40% on 2024 ([ICE full-year 2025 statistics](https://ir.theice.com/press/news-details/2026/Intercontinental-Exchange-Reports-December-Fourth-Quarter-and-Full-Year-2025-Statistics/default.aspx)).

The SIP carries only the best quote from each exchange. A full-depth order book feed such as the NYSE Integrated Feed carries every add, modify and cancel, so it carries more messages than these figures. No public daily count for it was found, so the SIP figures are a lower bound on what a full book must absorb.

Source: [CTA Plan Processor Metrics 4Q 2025](https://www.ctaplan.com/publicdocs/ctaplan/CTAPLAN_Processor_Metrics_4Q2025.pdf), tables for CQS and CTS (Tape A&B).

## Compute needed to keep up

An average NYSE day is easy for both: Python's full network path needs under half a core. Bursts decide it: at the busiest millisecond Python needs 53 cores, while one FPGA book engine at 75 MHz runs at 67% load.

![Cores or FPGA engines needed at the busiest millisecond](cores_at_peak_ms.png)

| Load (CTA quotes, Tape A&B) | Messages/s | Python cores, socket path | Python cores, frame path | FPGA engines, 25 MHz | FPGA engines, 75 MHz |
| --- | --- | --- | --- | --- | --- |
| Typical day, averaged over 6.5 h | 64,000 | 0.40 | 0.07 | 0.015 | 0.005 |
| Busiest second, Dec 2025 | 1,409,000 | 8.7 | 1.5 | 0.33 | 0.11 |

Cores and engines = message rate × measured time per order. The busy time for a whole day is small on both sides. A typical day (1.5 billion messages) keeps Python busy for 2.6 core-hours on the socket path and the FPGA engine for 5.8 minutes at 25 MHz. The busiest day (3.7 billion) takes 6.4 core-hours and 14 minutes.

Python can spread the load only across processes, because the interpreter runs one thread at a time. Splitting by symbol works, since each symbol has its own book. Without enough cores, a burst queues up: the busiest millisecond's 8,600 messages would take one Python process 53 ms to clear, so quotes would be about 50 ms stale.

The FPGA's limit on this board is the network, not the logic. The 100 Mb/s link carries at most 148,810 minimum-size frames a second, enough for the average day (43% load) but a tenth of the busiest second. On a 10 Gb/s link (14.9 million frames a second) one book engine at 75 MHz keeps up with every rate in the table, with a fixed result time of under 1 µs.

## Method and caveats

1. `bench/gen_orders.py N seed` generates a seeded random order stream and the Python reference's result for each order.
2. `tb_book_random.sv` feeds the same stream into `order_book_fsm` in xsim, one order at a time, and logs the result and the cycle count for each order. `bench/compare.py` compares the two logs field by field.
3. Wire-to-result latency comes from `tb_hft_top.sv`: RX_CLK cycles from the last MII nibble of a frame to `order_done`.
4. `bench/bench_python.py` times the Python side three ways: book only, full frame path, and a UDP socket on loopback fed by a second process.
5. `scripts/fmax_hft_top.tcl` implements the pipeline without the board I/O at a 10 ns clock to find how fast the logic can run.

Caveats:

- **One instrument, one book.** The design keeps one book over a $110 price range. A real NYSE feed covers thousands of symbols, so a deployment needs one book per symbol (or a hashed table of books). Python scales that across processes; the FPGA needs more on-chip memory or external RAM.
- **Message format.** The design takes a custom 10-byte order in one UDP packet. Real feeds (NYSE Pillar/XDP) pack many variable-length binary messages per packet and identify orders by ID, which needs an order-ID table on both sides.
- **Link speed.** The Arty's PHY is 100 Mb/s. Exchange feeds arrive on 10 Gb/s links, so the FPGA figures for keeping up assume a 10G MAC on a larger part; the order-book logic itself is unchanged.
- **Python is single-threaded and unoptimised.** Numbers are CPython 3.14 on one core, with the garbage collector paused during timed loops. PyPy, Cython or C++ would be many times faster; they are not "Python" in the sense this report compares.
- **Typical-day volume is an estimate.** The CTA reports each month's busiest day, not the average; 1.5 billion is chosen from that range. The full-depth feed carries more messages than the SIP.

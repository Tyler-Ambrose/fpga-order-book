# FPGA Order Book — Ethernet to Quote

A SystemVerilog market-data pipeline for the Digilent **Arty A7-100T**: it receives
order messages as UDP datagrams over Ethernet, keeps a price-level order book in
block RAM, matches crossing orders, and computes a two-sided quote around the mid.

```
 PC / feed ──Ethernet──► DP83848 PHY ──MII──► eth_mac ─► ipv4_parser ─► udp_parser ─► order_decoder
                                                                                          │ new_order
                                                     requote_trigger ◄─┬─ order_book_fsm ◄┘
                                                     quote_engine    ◄─┘   (BRAM bid/ask books)
```

Status: **complete and verified in simulation (230 checks) and on hardware (24/24).**

## Modules (`Finite State Machine.srcs/sources_1/new`)

| Module | Role |
|---|---|
| `eth_mac` | MII receiver. Nibble-level preamble/SFD sync (tolerates short or odd-length preambles), byte assembly, CRC-32 check, strips the FCS. `rx_last` and `rx_crc_valid` are single-cycle pulses aligned with the last payload byte. |
| `ipv4_parser` | Checks EtherType 0x0800 and protocol 17 (UDP), assumes a 20-byte IPv4 header, forwards the IP payload. `frame_error` pulses once per rejected frame. |
| `udp_parser` | Drops datagrams not addressed to `DST_PORT` (default **12346**), strips the 8-byte UDP header. |
| `order_decoder` | Decodes the 10-byte order message and pulses `new_order` once the frame has ended with a good FCS. Tolerates Ethernet minimum-size padding. |
| `order_book_fsm` | Price-indexed bid/ask books ($180.00–$289.99, 1¢ ticks, BRAM with registered reads), NEW/CANCEL, multi-level matching sweeps, and best bid/ask tracking. Per-side occupancy bitmaps plus a 172-bit summary find the next resting level in 1–2 cycles when the best level empties. Out-of-range prices are rejected. |
| `quote_engine` | Mid price and bid/ask quotes at ±`SPREAD_CENTS` (default 10). `quote_valid` only with a two-sided book. |
| `requote_trigger` | One-cycle pulse whenever the best bid or best ask changes. |
| `hft_top` | Connects the pipeline, with a 16-deep order queue in front of the book (`order_dropped` flags an overflow). Single clock domain (the MII RX_CLK). |
| `arty_top` | Board wrapper: MMCM (25 MHz PHY reference clock, 100 MHz system clock), PHY reset sequencing, IOB input registers, status counters, UART reporting, LEDs. |
| `status_uart`, `uart_tx` | Clock-domain-crossing snapshot FIFO and status-line formatter; 921600 8N1 UART. |

## Order message (UDP payload, big-endian)

| Byte | Field | Values |
|---|---|---|
| 0 | side | 0 = BID, 1 = ASK |
| 1 | order_type | 0 = NEW, 1 = CANCEL (2 = EXEC and 3 = MULTI are accepted but ignored) |
| 2–5 | price | cents, $180.00–$289.99 (18000–28999) |
| 6–9 | quantity | shares |

`status_output`: 0 = rested untouched, 1 = partially filled (remainder rests), 2 = fully filled, 3 = cancel processed.

## Simulation

```powershell
powershell -ExecutionPolicy Bypass -File scripts\run_sims.ps1
```

| Testbench | Checks | Covers |
|---|---|---|
| `tb_eth_mac` | 20 | CRC, FCS strip, pulse alignment, bad preamble/SFD, RX_ER, short and odd-nibble preambles, recovery after junk bursts |
| `tb_ipv4_parser` | 37 | EtherType/protocol filtering, truncation, one error per frame, back-to-back frames |
| `tb_udp_parser` | 24 | Header strip, port filter, recovery after a rejected datagram |
| `tb_order_decoder` | 13 | Field decode, bad CRC, truncated and padded payloads |
| `tb_order_book_fsm` | 57 | Rest, exact/improving cross, partial fills, cancels, EXEC no-op, multi-level sweeps, next-level scans across bitmap words, top and bottom of the book, range rejects |
| `tb_quote_engine` | 20 | Mid/quotes, rounding, empty and one-sided books |
| `tb_requote_trigger` | 7 | Change detection, steady state, reset |
| `tb_hft_top` | 48 | Real Ethernet/IPv4/UDP frames over MII through the whole pipeline, including sweeps and rejects |
| `tb_arty_top` | 4 | Board wrapper incl. MMCM (UNISIM), clock-domain crossing, decoded UART lines |

## Hardware (Arty A7-100T)

Build the bitstream (about 6 minutes; output goes to `build/`):

```powershell
D:\AMD\2025.2.1\Vivado\bin\vivado.bat -mode batch -nojournal -nolog -source scripts/build_arty.tcl
```

Post-route results: all timing constraints met (setup slack +3.7 ns, hold +0.04 ns).
Uses about 8 % of LUTs (mostly the occupancy bitmaps), 1.3 % of registers and 32 of 135 BRAM tiles.

### Hardware test

1. Connect the Arty's micro-USB port (JTAG + UART) to the PC.
2. Connect the Arty's Ethernet port **directly** to a PC Ethernet port. No IP setup is
   needed: Windows assigns a 169.254.x.x link-local address, and the test sends UDP
   broadcasts, so the FPGA never has to answer ARP.
3. Run:

```powershell
powershell -ExecutionPolicy Bypass -File hw_test\hw_test.ps1 -ComPort COM4 -Adapter Ethernet
```

The script programs `hw_test/arty_top.bit`, waits for the link, checks that the MAC
frames Windows' own background traffic with good FCS, and sends a scripted order sequence
plus a 12-order burst, a 7-level sweep, next-level scans after a cancel and a fill, and an
out-of-range reject, checking every status line. Last run: **24 passed, 0 failed**
(100 Mb/s link; 98 of 98 received frames had a good FCS).

### UART status lines (COM port, 921600 8N1, hex)

```
T NNNN S BBBBBBBB AAAAAAAA MMMMMMMM Q DDDD FFFF CCCC EEEE
O 0002 0 000055F0 00005654 00005622 1 0025 0025 0025 0018
```

`T` = **B**oot / **O**rder processed / **H**eartbeat (~1.3 s); `N` orders processed (including rejects); `S` status;
`B`/`A` best bid/ask (`FFFFFFFF` = no ask); `M` mid; `Q` quote valid; `D` RX_DV bursts;
`F` frames framed by the MAC; `C` frames with good FCS; `E` frames rejected by the IPv4/UDP
check (IPv6, ARP, IGMP and similar traffic).

### LEDs

LD4 system clock alive · LD5 PHY RX_CLK alive · LD6 toggles on every order · LD7 quote valid.

## Known limitations

- The IPv4 parser assumes IHL = 5 (no IP options) and does not check the IP header
  checksum or total length.
- The RESET button clears the pipeline and best prices but not the book RAM or occupancy
  bitmaps; reprogram the FPGA for an empty book.
- Rejected orders (price out of range) leave `status_output` unchanged; they are visible
  as the `order_rejected` pulse and in the processed-order count.
- Receive path only: there is no order acknowledgement or quote transmission back onto
  the network. Quotes are reported over the UART.

## FPGA vs Python benchmark (`bench/`)

`bench/order_book.py` is a Python reference with the same frame checks and book rules.
The full report is in [docs/fpga_vs_python.md](docs/fpga_vs_python.md).

```powershell
python bench\gen_orders.py 100000 1      # random orders + Python results -> bench/data/
python bench\bench_python.py 1000000     # Python time per order
```

Run `tb_book_random` in xsim from a directory that holds the stream as `orders.hex`
to write the RTL results to `fpga.txt`, then copy it to `bench/data/fpga_100000.txt`
and run `python bench\compare.py 100000`.

## Project layout

- `Finite State Machine.xpr` — Vivado 2025.2 project. Synthesis top `arty_top`
  (constraint set `constrs_arty`); simulation top `tb_hft_top`.
- `Finite State Machine.srcs/constrs_1/new/TimingClosure.xdc` — 100 MHz constraint on
  `clk`, kept for out-of-context timing runs of `hft_top` / `order_book_fsm`.
- `Finite State Machine.srcs/constrs_arty/new/arty_a7_100.xdc` — Arty A7-100T pins and
  timing constraints.
- `scripts/` — simulation regression, bitstream build and the out-of-context Fmax run.
- `bench/` — Python reference, order-stream generator, comparison and timing scripts.
- `docs/` — the FPGA vs Python report.
- `hw_test/` — hardware test script, programming script and the tested bitstream.

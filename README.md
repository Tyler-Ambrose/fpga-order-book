# FPGA Order Book

A low-latency trading pipeline built from scratch in SystemVerilog and running
on real hardware (Digilent Arty A7-100T). Orders arrive as UDP packets over
Ethernet. The FPGA parses the raw frames itself, with no CPU or IP cores,
then matches the orders against a bid/ask book in block RAM and updates a
quote. **It has a result 400 ns after the last bit of the packet arrives.**

## Results

| | |
|---|---|
| Wire-to-result latency | **400 ns** after the end of the frame (resting order, 25 MHz) |
| Order book time | 5.8 clock cycles per order on average, the same on every run |
| vs. Python | **15x faster** network-to-result than the same logic in Python on a Ryzen 7 7700X (400 ns vs 6.2 µs), with a 20x smaller worst case |
| Accuracy | **0 mismatches** against a Python reference across 300,000 random orders |
| Verification | 230 self-checking simulation checks across 9 testbenches, plus 24/24 tests on the physical board |
| Fits in | 8% of the LUTs and 32 of 135 BRAM tiles; all timing constraints met (+3.7 ns slack) |

![Cores needed to keep up with the busiest millisecond of US equity quotes](docs/cores_at_peak_ms.png)

At the busiest millisecond of 2025 US quote traffic (8.6 million messages a
second), the Python version would need 53 CPU cores to keep up. One FPGA
pipeline handles it at 67% load, given a 10G link and the 75 MHz clock the logic can reach. The full analysis, which uses NYSE/CTA market data, is in
**[docs/fpga_vs_python.md](docs/fpga_vs_python.md)**.

## What's in it

- **Ethernet from the wire up:** an MII receiver with preamble/SFD sync and CRC-32 check, then IPv4 and UDP filters, all done in the logic.
- **A matching engine in hardware:** 11,000 price levels per side, orders that sweep multiple levels, and cancels. An occupancy bitmap finds the next best price in 1–2 cycles, however far away it is.
- **Board bring-up:** an MMCM for the clocks, PHY reset sequencing, I/O timing constraints, a clean crossing between clock domains, and a UART that reports status.
- **Verification:** unit testbenches for every module, an end-to-end test that drives real Ethernet frames, randomized checks against a Python model, and a hardware test script that drives the board over a real network link.

```mermaid
flowchart LR
    PC[PC / feed] -- Ethernet --> PHY[DP83848 PHY]
    PHY -- MII --> MAC[eth_mac<br/>CRC check]
    MAC --> IP[ipv4_parser] --> UDP[udp_parser] --> DEC[order_decoder]
    DEC --> Q[16-deep<br/>order queue] --> BOOK[order_book_fsm<br/>BRAM bid/ask books]
    BOOK --> QE[quote_engine]
    BOOK --> RT[requote_trigger]
    BOOK -. status .-> UART[status_uart] -- USB serial --> PC
```

**Tools:** SystemVerilog, Vivado 2025.2, xsim, Artix-7 FPGA, Python, PowerShell

## Sending an order

The UDP payload is 10 bytes, big-endian, sent to port 12346:

| Byte | Field | Values |
|---|---|---|
| 0 | side | 0 = bid, 1 = ask |
| 1 | type | 0 = new, 1 = cancel (2 and 3 are accepted but do nothing) |
| 2–5 | price | in cents, 18000–28999 ($180.00–$289.99) |
| 6–9 | quantity | shares |

Prices outside that range get rejected. After each order the book reports a
status: 0 = it rested, 1 = partly filled, 2 = fully filled, 3 = cancel done.

## How it's put together

Source is in `Finite State Machine.srcs/sources_1/new`.

- **eth_mac** receives MII nibbles, finds the start of frame, assembles bytes and checks the CRC.
- **ipv4_parser** keeps only IPv4/UDP and drops the rest.
- **udp_parser** keeps only packets for port 12346.
- **order_decoder** pulls the four fields out of the payload. It only passes the order on if the frame's CRC was good.
- **hft_top** connects everything, with a 16-deep queue in front of the book so big sweeps don't lose orders.
- **order_book_fsm** is the book itself. Each side has 11,000 price levels in BRAM. An order that crosses can sweep through as many levels as it needs. When the best level empties, an occupancy bitmap finds the next one in a cycle or two.
- **quote_engine** gives the mid and a bid/ask quote 10 cents either side. **requote_trigger** pulses when the top of book moves.
- **arty_top** is the board wrapper: clocks, PHY reset, the status counters and LEDs.
- **status_uart** and **uart_tx** print the status lines.

## Simulating

```powershell
powershell -ExecutionPolicy Bypass -File scripts\run_sims.ps1
```

This runs all nine testbenches in xsim (about 230 checks total). The ones
worth knowing about:

- `tb_order_book_fsm` covers resting, crossing, partial fills, cancels, multi-level sweeps and the edges of the price range.
- `tb_hft_top` pushes real Ethernet frames through the whole pipeline over MII.
- `tb_arty_top` simulates the board wrapper, MMCM included, and decodes the UART output.

## Running it on the board

Build the bitstream (takes about 6 minutes, ends up in `build/`):

```powershell
D:\AMD\2025.2.1\Vivado\bin\vivado.bat -mode batch -nojournal -nolog -source scripts/build_arty.tcl
```

It meets timing with room to spare (+3.7 ns setup slack). It uses about 8% of
the LUTs, mostly for the bitmaps, and 32 of the 135 BRAM tiles.

To test it:

1. Plug the Arty's micro-USB into the PC.
2. Plug its Ethernet port straight into the PC's Ethernet port. You don't need to set up any IPs. Windows picks a 169.254.x.x address on its own, and the test sends broadcasts, so the FPGA never has to answer ARP.
3. Run:

```powershell
powershell -ExecutionPolicy Bypass -File hw_test\hw_test.ps1 -ComPort COM4 -Adapter Ethernet
```

The test script programs the board with `hw_test/arty_top.bit` and waits for
the link. It sends a set of orders (including a burst, a 7-level sweep and a
reject) and checks the status line that comes back for each. The last run was
24/24.

### Reading the serial output

The serial port runs at 921600 baud. Every line looks like this, with all
numbers in hex:

```
T NNNN S BBBBBBBB AAAAAAAA MMMMMMMM Q DDDD FFFF CCCC EEEE
O 0002 0 000055F0 00005654 00005622 1 0025 0025 0025 0018
```

- `T`: B on boot, O after an order, H for the heartbeat about every 1.3 s
- `N`: orders processed so far
- `S`: status of the last order
- `B` / `A`: best bid and ask (`FFFFFFFF` means no asks)
- `M`: mid price
- `Q`: 1 if there's a valid quote
- `D`, `F`, `C`: Ethernet bursts seen, frames received, and frames with a good CRC
- `E`: frames that weren't IPv4/UDP (Windows sends plenty of those)

The LEDs: LD4 blinks with the system clock, LD5 blinks with the PHY's RX clock,
LD6 flips on every order, and LD7 is on when there's a quote.

## Python comparison

```powershell
python bench\gen_orders.py 100000 1     # random orders + what Python says should happen
python bench\bench_python.py 1000000    # how long Python takes per order
```

To check the FPGA against it, run `tb_book_random` in xsim from a folder with
the order file saved as `orders.hex`. It writes `fpga.txt`; copy that to
`bench/data/fpga_100000.txt` and run `python bench\compare.py 100000`.

## Limitations

- The IPv4 parser assumes a plain 20-byte header and doesn't check the IP checksum.
- The RESET button doesn't clear the book RAM. Reprogram the board if you want an empty book.
- Rejected orders don't change the status output. They only show up in the order count and the `order_rejected` pulse.
- It only receives. Quotes go out over the serial port, not back onto the network.
- It's one book for one instrument with a $110 price range.

## Files

- `Finite State Machine.xpr`: the Vivado 2025.2 project (top is `arty_top`)
- `Finite State Machine.srcs/`: sources, testbenches, and constraints (`constrs_arty` for the board, `constrs_1` for a 100 MHz timing check)
- `scripts/`: sim regression, bitstream build, and a script that finds the max clock speed
- `hw_test/`: the board test and the bitstream it was run with
- `bench/`: the Python version and benchmark scripts
- `docs/`: the FPGA vs Python write-up

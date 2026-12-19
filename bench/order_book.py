"""
Python reference implementation of the FPGA pipeline, for comparison.

Same semantics as the RTL:
  * Frame path: Ethernet FCS (CRC-32) check, EtherType 0x0800, IPv4 protocol 17
    (UDP, IHL = 5), UDP destination port filter, 10-byte order decode
    (side, order_type, price, quantity; big-endian).
  * Book: price levels in integer cents, $180.00-$289.99 (index = price - 18000),
    NEW / CANCEL, multi-level matching sweeps, next-best level after a level
    empties, out-of-range rejects, EXEC/MULTI as no-ops.
  * Results per order: (status, best_bid, best_ask, rejected), where
    status 0 = rested untouched, 1 = partially filled, 2 = fully filled,
    3 = cancel processed; best_bid 0 / best_ask 0xFFFFFFFF = empty side.

Next-best levels use heaps with lazy deletion (idiomatic Python; O(log n)).
"""
import heapq
import struct
import zlib

BASE_PRICE = 18000
BOOK_DEPTH = 11000
NO_BID = 0
NO_ASK = 0xFFFFFFFF
NEW, CANCEL = 0, 1
BID, ASK = 0, 1
UDP_PORT = 12346


class OrderBook:
    __slots__ = ("bid", "ask", "bid_heap", "ask_heap", "best_bid", "best_ask", "status")

    def __init__(self):
        self.bid = [0] * BOOK_DEPTH
        self.ask = [0] * BOOK_DEPTH
        self.bid_heap = []          # max-heap of bid indices (stored negated)
        self.ask_heap = []          # min-heap of ask indices
        self.best_bid = NO_BID
        self.best_ask = NO_ASK
        self.status = 0

    # next non-empty level after the best one emptied
    def _next_bid(self):
        h, book = self.bid_heap, self.bid
        while h and book[-h[0]] == 0:
            heapq.heappop(h)
        return BASE_PRICE - h[0] if h else NO_BID

    def _next_ask(self):
        h, book = self.ask_heap, self.ask
        while h and book[h[0]] == 0:
            heapq.heappop(h)
        return BASE_PRICE + h[0] if h else NO_ASK

    def process(self, side, otype, price, qty):
        """Apply one order; returns (status, best_bid, best_ask, rejected)."""
        if price < BASE_PRICE or price >= BASE_PRICE + BOOK_DEPTH:
            return self.status, self.best_bid, self.best_ask, True
        idx = price - BASE_PRICE
        if otype == NEW:
            matched = False
            if side == BID:
                book = self.ask
                while qty and price >= self.best_ask:
                    j = self.best_ask - BASE_PRICE
                    level = book[j]
                    matched = True
                    if qty >= level:
                        book[j] = 0
                        qty -= level
                        self.best_ask = self._next_ask()
                    else:
                        book[j] = level - qty
                        qty = 0
                if qty:
                    if self.bid[idx] == 0:
                        heapq.heappush(self.bid_heap, -idx)
                    self.bid[idx] += qty
                    if price > self.best_bid:
                        self.best_bid = price
            else:
                book = self.bid
                while qty and price <= self.best_bid:
                    j = self.best_bid - BASE_PRICE
                    level = book[j]
                    matched = True
                    if qty >= level:
                        book[j] = 0
                        qty -= level
                        self.best_bid = self._next_bid()
                    else:
                        book[j] = level - qty
                        qty = 0
                if qty:
                    if self.ask[idx] == 0:
                        heapq.heappush(self.ask_heap, idx)
                    self.ask[idx] += qty
                    if price < self.best_ask:
                        self.best_ask = price
            self.status = 0 if not matched else (1 if qty else 2)
        elif otype == CANCEL:
            book = self.bid if side == BID else self.ask
            level = book[idx]
            if qty >= level:
                book[idx] = 0
                if side == BID and price == self.best_bid:
                    self.best_bid = self._next_bid()
                elif side == ASK and price == self.best_ask:
                    self.best_ask = self._next_ask()
            else:
                book[idx] = level - qty
            self.status = 3
        else:                       # EXEC / MULTI: not implemented, no-op
            self.status = 0
        return self.status, self.best_bid, self.best_ask, False


_HDR = struct.Struct(">BBII")


def decode_frame(frame):
    """Parse a full Ethernet frame (incl. 4-byte FCS) exactly like the RTL front end.
    Returns (side, otype, price, qty) or None if the frame is dropped."""
    if len(frame) < 14 + 20 + 8 + 10 + 4:
        return None
    body, fcs = frame[:-4], frame[-4:]
    if zlib.crc32(body) != int.from_bytes(fcs, "little"):
        return None
    if body[12] != 0x08 or body[13] != 0x00 or body[23] != 0x11:
        return None
    if (body[36] << 8 | body[37]) != UDP_PORT:
        return None
    if len(body) < 42 + 10:
        return None
    side, otype, price, qty = _HDR.unpack_from(body, 42)
    return side & 1, otype & 3, price, qty


def build_frame(side, otype, price, qty, dst_port=UDP_PORT):
    """Minimum-size Ethernet/IPv4/UDP frame carrying one order, with FCS."""
    payload = _HDR.pack(side, otype, price, qty)
    eth = b"\xff" * 6 + b"\x02\x11\x11\x11\x11\x11" + b"\x08\x00"
    ip = bytes([0x45, 0, 0, 38, 0, 1, 0x40, 0, 64, 17, 0, 0, 169, 254, 1, 1, 169, 254, 1, 2])
    udp = struct.pack(">HHHH", 12345, dst_port, 18, 0)
    body = eth + ip + udp + payload
    body += b"\x00" * (60 - len(body))
    return body + zlib.crc32(body).to_bytes(4, "little")

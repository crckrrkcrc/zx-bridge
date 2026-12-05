"""Rebuild the redistributable 48K Spectrum input fixture and its two 16x16 PNGs."""
from pathlib import Path
import struct
import zlib

here = Path(__file__).resolve().parent
golden = here.parent / "golden"
golden.mkdir(exist_ok=True)

# The SNA loader pops the entry point off the guest stack.
header = bytearray(27)
struct.pack_into("<H", header, 23, 0xFF00)
header[25] = 1  # IM 1
ram = bytearray(49152)
# Start with blue paper. Only executing the guest program can turn it green.
ram[0x1800:0x1B00] = bytes([0x48]) * 768
struct.pack_into("<H", ram, 0xFF00 - 0x4000, 0x8000)
code = bytes.fromhex(
    "F3 21 00 58 11 01 58 01 FF 02 36 60 ED B0 " # DI, fill bright green
    "01 FE BF "          # LD BC,$BFFE (keyboard row containing ENTER)
    "ED 78 CB 47 20 FA " # IN A,(C), BIT 0,A, JR NZ back to IN
    "21 00 58 11 01 58 01 FF 02 36 50 ED B0 " # fill attributes with bright red
    "18 FE"              # loop forever
)
ram[0x4000:0x4000 + len(code)] = code
(here / "keyboard.sna").write_bytes(header + ram)


def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))


for name, rgb in [("before-enter", (0, 255, 0)), ("after-enter", (255, 0, 0))]:
    scanlines = (b"\x00" + bytes(rgb) * 16) * 16
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 16, 16, 8, 2, 0, 0, 0))
    (golden / (name + ".png")).write_bytes(png + chunk(b"IDAT", zlib.compress(scanlines)) + chunk(b"IEND", b""))

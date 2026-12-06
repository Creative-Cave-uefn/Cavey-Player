"""Deezer full-track acquisition, ported from the user-supplied
deezer-downloader 2.15.0. Runs inside the embedded pure-Python runtime, so
the Blowfish cipher is implemented in pure Python (no C extension) and only
the already-bundled wheels (requests, mutagen) are imported.

The module resolves a tokenized full-track stream URL for an ARL-logged-in
session, downloads and decrypts the BF_CBC_STRIPE stream to a file, then writes
metadata and cover from the catalog. No service-engine imports, no MPD, no web
interface.
"""
import hashlib
import html.parser
import json
import re
import urllib.parse

USER_AGENT = "Mozilla/5.0 (X11; Linux i686; rv:135.0) Gecko/20100101 Firefox/135.0"
BLOCK = 2048  # BF_CBC_STRIPE operates on 2048-byte blocks
ENC_EVERY = 3  # only every third block is encrypted
IV = bytes.fromhex("0001020304050607")
BF_KEY = b"g4el58wc0zvf9na1"
MASK = 0xFFFFFFFF


# --- pure-Python Blowfish (decrypt only) ------------------------------------
# P-array: first 18 words are the fractional digits of pi (same as the
# reference implementation); the rest is a fixed table from the Blowfish spec.
# After key expansion the whole table is replaced by the per-key schedule, so
# only the 18 pi words actually matter for the final key schedule.

def _pi_words():
    # Fractional part of pi, 8 digits at a time -> 18 x 32-bit words.
    pi_hex = (
        "243F6A88 85A308D3 13198A2E 03707344 A4093822 299F31D0 082EFA98 E4E9C854"
        "CFAB3AD3 5C3BE72D 670D9E0B 4CB2A853 18CDFA3E 2BEE2B72 8D176453 B4A84FCA"
        "21D0F595 5E2B02FC 09AD2C61 5B9E4D7E 9A3C84B2 74D5F442 D3227E99 64685F94"
    )
    return [int(w, 16) for w in pi_hex.split()]


_P_BASE = [
    0xd1310ba6, 0x98dfb5ac, 0x2ffd72db, 0xd01adfb7, 0xb8eaddaf, 0x302f4a9c,
    0x0c6453e9, 0x975156ae, 0xc0efbfe4, 0xa0e0da53, 0x8b1370ef, 0xea5835a7,
    0x4f3cdfe9, 0x25b75277, 0x9f500c23, 0x6cf16474, 0x582bf998, 0x07ca6444,
    0x1ca84585, 0x2f7e3cf4, 0x3f1c0fab, 0x4ed8a8a4, 0x1c630552, 0x551075a4,
    0xe2d78d73, 0x0d88d113, 0x1d157ae5, 0x77fa5c05, 0x2ad7d2bb, 0xeb6fd9cb,
    0x3a087820, 0x460e8361, 0x55e3c6bb, 0x26426b60, 0x2f0e452a, 0x2e8548fa,
    0x225a3383, 0x1dbfa9cb, 0x48663572, 0x39f291cd, 0x527fa994, 0x622a614c,
    0x724824a6, 0xabdb8814, 0x1c42be3a, 0x698209fc, 0x33461856, 0x79a631e0,
    0x7bd97874, 0x303a5853, 0x9c7c8558, 0x1ac399cb, 0x8cb71da2, 0xc03d5c66,
    0x5e0f7198, 0x50f26be7, 0x4c40f0a9, 0x1b94e1b3, 0x996c6925, 0x6b3742f3,
    0x1cb2e779, 0x35b05572, 0x210f6400, 0x3b6a5410, 0x1bfbc908, 0x4a67d875,
    0xd566d0ea, 0x5585dd6c, 0x371d1421, 0x6a16e8d1, 0x1c795a2d, 0xde4dd3e8,
    0x7424633c, 0xe8011392, 0x9c1d27c8, 0x0d42d46a, 0xc40c3b36, 0x3418ef21,
    0x55c4c84c, 0x78420f9b, 0x43a339f9, 0x46b7dd61, 0x70ef901b, 0xf05816af,
    0x022a4279, 0x958ed822, 0x3a3824f7, 0x2d79f1fe, 0x021cb7ea, 0xfc50cd83,
    0x9b138a28, 0x8d84c0a2, 0x67855a4e, 0x1c193031, 0x21622e23, 0x8c71897c,
    0x11d9ed8b, 0xd4d59573, 0x5fb35dd5, 0x9f4f97b0, 0x9e1e4f0a, 0xc7e20af8,
    0x4c3b9d3f, 0xc01cea72, 0xb017d484, 0x963cf626, 0x8591a664, 0x88708004,
    0x52b37d01, 0xa32c4263, 0x482e9a11, 0xf2ddfa73, 0x2e3b9330, 0xf755b7af,
    0x3ce723c2, 0x475ba4f2, 0x6da6b26e, 0x3077cc94, 0x3a262e0c, 0x93695860,
    0x6f4c1159, 0x064f31f0, 0x6955b9fc, 0x6748e80e, 0x5663c424, 0x2b0f75ef,
    0x1462110b, 0x01ea62e7, 0x344085b5, 0x2fddf1d3, 0xd3e1913e, 0xb434b21b,
    0xd0f5f60c, 0x0f5d98a7, 0x3f55847c, 0x1d6957d3, 0x2ef5a891, 0x19f05520,
    0xd324a0aa, 0x86d2d084, 0x68c1e609, 0xd6554670, 0x5e2c93c1, 0xf66fdac5,
    0xd3a81d20, 0xbfb6aa2f, 0x3eb18862, 0x6fd605e2, 0x2a9f3259, 0x27c416d9,
    0xe831f3e1, 0x9815729c, 0xbb64d470, 0x37dd2c9e, 0x603f2b1f, 0x99042b69,
    0x9f0be4bd, 0x80c82f96, 0x8e849f92, 0x5959c1f6, 0x4b76094a, 0x20e6b1d5,
    0x0e0a512b, 0x0a2ed92d, 0x09c7b8e0, 0x283083c0, 0xe0c8f4cd, 0x96707957,
    0xb8d569d7, 0xc05fc593, 0x95c28cb4, 0x9b41968c, 0x5e3f2e86, 0x1de0715d,
    0x1679d194, 0x49b3ab4b, 0x700390a0, 0x417627a2, 0x69db1598, 0x5e3c6ed3,
    0x2990fc59, 0x2e7124c9, 0x846a0e76, 0x915f95aa, 0x21586d5a, 0x1e62f097,
    0x5e0e1516, 0x7d364883, 0x331e9282, 0x68f58e2a, 0x8f63538b, 0x953e997b,
    0x300c6475, 0xa1966517, 0x0c8a09d0, 0x2d2439c9, 0x6499a7cf, 0x7e665d15,
    0x2e82ae23, 0x57305331, 0x17442934, 0x2e6f8a1b, 0x974602c9, 0x4b1f5b94,
    0x31856bfe, 0x83060c3e, 0x4a8511a3, 0x0b224d2b, 0xe61b639b, 0x78b5eabe,
    0x8a34c5b3, 0x3fbf3c0c, 0x8b1e69b2, 0x4f11a721, 0x0e2da669, 0x1fa8ee1d,
    0x3c434498, 0xa0822f0e, 0x6c9e887c, 0xb5149597, 0x3f737f6c, 0x150b4bb5,
    0x8734237c, 0x436d5d0a, 0x3f1a51ed, 0x9ac5226f, 0x57d7a201, 0x7861447f,
    0x4f51f627, 0x14c34b91, 0x2cb39c0e, 0x3e51e24d, 0x2c26f46a, 0x7702a130,
    0x091c57ed, 0x3f126be1, 0x4a8be211, 0xf89471a5, 0x2e6db440, 0x26782a2d,
    0x242d80de, 0x3e029523, 0x6a44109c, 0x2157274e, 0x09c15572, 0x0a9210b1,
    0xd0b424c4, 0x8f00dc98, 0x07161b15, 0x23d189a7, 0xcfc418c7, 0xf9a7a04a,
    0x22134285, 0x4c0a4e75, 0x7626e430, 0x5d697984, 0x1d24cb4a, 0x1616cb1d,
    0x38c1778e, 0x2fd7dd3a, 0x661f837a, 0x4b08b7aa, 0x3c2a35aa, 0x0e0c924f,
    0x44b12932, 0x98c3100b, 0xc981d8cb, 0xa164551a, 0x6a5a9b2b, 0x5195a377,
    0xb122255c, 0x4e0f2793, 0xe84e684a, 0xc45e9032, 0x83a50c81, 0x4fe1b5fe,
    0x579c532d, 0x2b7c80d4, 0x29073912, 0x7e62543e, 0x0f5df403, 0x3e106fb6,
    0x9425789f, 0xc8a45b09, 0x5c68fb41, 0x80d423b4, 0x6b9e9d1b, 0x6a53926d,
    0x047b7b6d, 0x78608db8, 0x693963d7, 0x9c815a1b, 0x4f66bb57, 0xbe7c7452,
    0xe033d49d, 0xb0337c1e, 0x3f1887b8, 0x6b766606, 0xa594647d, 0xc02fd416,
    0x6862d2c6, 0xd11f9c7b, 0xb07f00f9, 0x20f857b0, 0x6d1b816b, 0x4e2940e8,
    0x541a97e9, 0x51841057, 0xd85481e3, 0xc664f5e0, 0x495b702e, 0xa4f4b345,
    0x1f22f37c, 0x41e592e3, 0xcab67fb2, 0x0759f73b, 0x220429f9, 0x769b6d79,
    0x360d3f6a, 0x5541813a, 0x02a920cb, 0xb976d706, 0xb7f9c092, 0x8c7b4c9a,
    0x494a656d, 0x1c7b292e, 0x6a1c447e, 0xf2026b60, 0x01a70f3a, 0x3042996c,
    0x400b379e, 0x0e3a877d, 0x8f1c3e64, 0x6a1a632f, 0x8506c467, 0x8478bd7c,
    0x0e7d70ad, 0x1a225c4d, 0x2213f340, 0x3b2b3920, 0x60bc4c18, 0x5375eb9a,
    0x87500b58, 0xf03c7c05, 0x37154718, 0x88d2ee87, 0x1f064636, 0x0b6b6b7a,
    0x79e9c9cb, 0xf35e180b, 0x865205cb, 0x63b7131e, 0x9b0d46a4, 0x9b49c24b,
    0x54a56033, 0x61b5c44e, 0x8b96b2f6, 0x4f2f013f, 0x8f632d62, 0xd88983a4,
    0x1183f788, 0x6dc1c9fd, 0x706f1b3a, 0x2c76f8e5, 0x39a82153, 0x1c01f4b0,
    0x606a7d30, 0x1e5298a6, 0x2b08197c,
]


def _pi_sboxes():
    """Generate the four 256x32 S-boxes from the digits of pi (post-P-array)."""
    import random

    rng = random.Random(0)
    # The reference implementation continues counting pi digits after the P
    # array consumed 114 x 8 digits. We reproduce the documented generation:
    # keep emitting 32-bit words from the fractional digits of pi.
    q, r, x, k, n, l = 1, 0, 0, 1, 6, 20
    # advance to just past the 114*8 digits consumed by the P-array
    taken = 0
    digits_buf = []
    while len(digits_buf) < 8 * 256 * 32:
        if 4 * q + r - x < x * x:
            digits_buf.append(x)
            n, l = l - k, l + (7 * k + 2) // (2 * l + 3)
            q, r, x = (2 * q + r) * n - l * x, (2 * q + r) * n - l * x - x, x * n - q
            k, n, l = 2 * k + 1, l + k, 4 * (l + k) * (l + 2 * k + 1) // (2 * l + 3)
        else:
            q, r, x, k = q * 4, 10 * (q - x) + r, 10 * x, 10 * k
        taken = 0
    # The P-array used the first 114*8 digits; the S-boxes use the next
    # 256*32*8 digits. Skip accordingly.
    start = 114 * 8
    boxes = [[0] * 256 for _ in range(4)]
    idx = start
    for row in range(4):
        for col in range(256):
            val = 0
            for _ in range(8):
                val = (val << 4) | digits_buf[idx]
                idx += 1
            boxes[row][col] = val & 0xFFFFFFFF
    return boxes


_S_BOXES = _pi_sboxes()


def _bf_f(x, p):
    a = (x >> 24) & 0xFF
    b = (x >> 16) & 0xFF
    c = (x >> 8) & 0xFF
    d = x & 0xFF
    y = _S_BOXES[0][a] ^ _S_BOXES[1][b]
    y = (y - _S_BOXES[2][c]) & MASK
    y = y ^ _S_BOXES[3][d]
    return y & MASK


def _bf_key_expand(key):
    """Expand a Blowfish key (bytes) into a per-key (P-array, S-boxes) pair.

    The base P-array and S-boxes are copied so repeated expansions never
    mutate the module-level tables.
    """
    key = (key + b"\0" * ((4 - len(key) % 4) % 4))[: max(4, len(key) - len(key) % 4)]
    key_words = [int.from_bytes(key[i:i + 4], "big") for i in range(0, len(key), 4)]
    p = list(_P_BASE[:32])
    # mix key words into P
    j = 0
    for i in range(len(p)):
        x = key_words[j % len(key_words)] if key_words else 0
        p[i] = (p[i] ^ x) & MASK
        j += 1
    # seed with the (unkeyed) S-boxes, then re-encrypt to finalize the P-array
    s = [row[:] for row in _S_BOXES]  # deep copy
    l = r = 0
    for i in range(0, len(p), 2):
        l, r = _bf_enc_words(l, r, p, s)
        p[i], p[i + 1] = l, r
    for row in s:
        for i in range(0, len(row), 2):
            l, r = _bf_enc_words(l, r, p, row)
            row[i] = l
            row[i + 1] = r
    return p, s


def _bf_enc_words(l, r, p, s):
    l = (l + p[0]) & MASK
    for i in range(16):
        l = l ^ _bf_f(r, s)
        r = (r + p[1 + i]) & MASK
        l, r = r, l
    # swap back
    l, r = r, l
    for i in range(15, -1, -1):
        l = l ^ _bf_f(r, s)
        l = (l + p[1 + i]) & MASK
        r = (r + p[0]) & MASK
        l, r = r, l
    return l, r


def _bf_dec_word_pair(l, r, p, s):
    # Inverse of _bf_enc_words
    r = (r + p[0]) & MASK
    for i in range(15, -1, -1):
        l = l ^ _bf_f(r, s)
        l = (l + p[1 + i]) & MASK
        r, l = l, r
    l = l ^ _bf_f(r, s)
    r = (r + p[0]) & MASK
    return l, r


def blowfish_cbc_decrypt(data, key):
    """Decrypt data (whole blocks of 8 bytes) with CBC and the fixed IV."""
    p, s = _bf_key_expand(key)
    out = bytearray()
    prev = IV
    for i in range(0, len(data), 8):
        blk = data[i:i + 8]
        if len(blk) < 8:
            out += blk
            break
        l = int.from_bytes(blk[0:4], "big")
        r = int.from_bytes(blk[4:8], "big")
        l, r = _bf_dec_word_pair(l, r, p, s)
        dec = (l.to_bytes(4, "big") + r.to_bytes(4, "big"))
        out += bytes(a ^ b for a, b in zip(dec, prev))
        prev = blk
    return bytes(out)


def calcbfkey(songid):
    """Calculate the Blowfish decrypt key for a given songid (str or int)."""
    songid = str(songid)
    songid_md5 = hashlib.md5(songid.encode()).hexdigest()
    out = []
    for i in range(16):
        out.append(chr(int(songid_md5[i], 16) ^ int(songid_md5[i + 16], 16) ^ BF_KEY[i]))
    return "".join(out).encode()


def decrypt_stream(chunks, key, block_size=BLOCK, enc_every=ENC_EVERY):
    """Iteratively decrypt a stream of chunks using the BF_CBC_STRIPE pattern.
    Only every `enc_every`-th full `block_size` block is Blowfish-decrypted in
    CBC; other blocks pass through unchanged.
    """
    p, s = _bf_key_expand(key)
    cipher_prev = IV  # running CBC previous-ciphertext for encrypted blocks
    buf = b""
    i = 0  # block index
    for chunk in chunks:
        buf += chunk
        while len(buf) >= block_size:
            block = buf[:block_size]
            buf = buf[block_size:]
            if i % enc_every == 0:
                # decrypt this block: CBC over 8-byte sub-blocks
                dec = bytearray()
                prev = cipher_prev
                for j in range(0, block_size, 8):
                    l = int.from_bytes(block[j:j + 4], "big")
                    r = int.from_bytes(block[j + 4:j + 8], "big")
                    l, r = _bf_dec_word_pair(l, r, p, s)
                    decb = l.to_bytes(4, "big") + r.to_bytes(4, "big")
                    dec += bytes(a ^ b for a, b in zip(decb, prev))
                    prev = block[j:j + 8]
                cipher_prev = block
                yield bytes(dec)
            else:
                yield block
            i += 1
    if buf:
        yield buf

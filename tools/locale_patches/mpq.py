"""Minimal MPQ v1 reader/writer for the plain patch MPQs our scripts build (same layout as
patch_custom_spells.ps1: files stored uncompressed, block flag EXISTS only). Blizzard's
compressed archives are rejected, not read -- use Ladik's MPQ Editor for those."""
import struct

def _crypt_table():
    t, seed = [0] * 0x500, 0x00100001
    for i in range(0x100):
        idx = i
        for _ in range(5):
            seed = (seed * 125 + 3) % 0x2AAAAB; a = (seed & 0xFFFF) << 16
            seed = (seed * 125 + 3) % 0x2AAAAB; t[idx] = a | (seed & 0xFFFF)
            idx += 0x100
    return t
CT = _crypt_table()

def hash_str(s, ht):
    s1, s2 = 0x7FED7FED, 0xEEEEEEEE
    for ch in s.upper().replace('/', '\\'):
        c = ord(ch)
        s1 = (CT[(ht << 8) + c] ^ (s1 + s2)) & 0xFFFFFFFF
        s2 = (c + s1 + s2 + (s2 << 5) + 3) & 0xFFFFFFFF
    return s1

def decrypt(data, key):
    out, s2 = bytearray(), 0xEEEEEEEE
    for (v,) in struct.iter_unpack('<I', data):
        s2 = (s2 + CT[0x400 + (key & 0xFF)]) & 0xFFFFFFFF
        d = v ^ ((key + s2) & 0xFFFFFFFF)
        key = (((~key << 0x15) + 0x11111111) | (key >> 0x0B)) & 0xFFFFFFFF
        s2 = (d + s2 + (s2 << 5) + 3) & 0xFFFFFFFF
        out += struct.pack('<I', d)
    return bytes(out)

def encrypt(data, key):
    out, s2 = bytearray(), 0xEEEEEEEE
    for (d,) in struct.iter_unpack('<I', data):
        s2 = (s2 + CT[0x400 + (key & 0xFF)]) & 0xFFFFFFFF
        out += struct.pack('<I', d ^ ((key + s2) & 0xFFFFFFFF))
        key = (((~key << 0x15) + 0x11111111) | (key >> 0x0B)) & 0xFFFFFFFF
        s2 = (d + s2 + (s2 << 5) + 3) & 0xFFFFFFFF
    return bytes(out)

def read(path, names):
    """{name: bytes} for the given internal names present in the archive. Raises ValueError
    for anything that is not one of our plain archives."""
    with open(path, 'rb') as fh:
        head = fh.read(32)
        if len(head) < 32 or head[:4] != b'MPQ\x1a':
            raise ValueError('%s: not an MPQ archive' % path)
        magic, hsz, asz, ver, sh, hto, bto, hts, bts = struct.unpack_from('<4sIIHHIIII', head, 0)
        if ver != 0 or hts > 1 << 20 or bts > 1 << 20:
            raise ValueError('%s: not one of our plain archives' % path)
        fh.seek(hto); ht = decrypt(fh.read(hts * 16), hash_str('(hash table)', 3))
        fh.seek(bto); bt = decrypt(fh.read(bts * 16), hash_str('(block table)', 3))
        out = {}
        for n in names:
            a, bb = hash_str(n, 1), hash_str(n, 2)
            i = hash_str(n, 0) % hts
            for _ in range(hts):
                ha, hb, loc, plat, blk = struct.unpack_from('<IIHHI', ht, i * 16)
                if blk == 0xFFFFFFFF:
                    break
                if ha == a and hb == bb:
                    off, csz, fsz, flags = struct.unpack_from('<IIII', bt, blk * 16)
                    # EXISTS, optionally SINGLE_UNIT (0x01000000); anything else (compressed,
                    # imploded, encrypted, sector CRC) is not a plain archive.
                    if flags & ~0x01000000 != 0x80000000 or csz != fsz:
                        raise ValueError('%s: %s is compressed (flags %#x) -- not ours' % (path, n, flags))
                    fh.seek(off); out[n] = fh.read(fsz)
                    break
                i = (i + 1) % hts
        return out


def is_plain(path):
    """True for a plain archive like ours (any tool's): every file stored uncompressed.
    Blizzard's archives (compressed, MPQ format 1+) are False."""
    try:
        with open(path, 'rb') as fh:
            head = fh.read(32)
            if len(head) < 32 or head[:4] != b'MPQ\x1a':
                return False
            magic, hsz, asz, ver, sh, hto, bto, hts, bts = struct.unpack_from('<4sIIHHIIII', head, 0)
            if ver != 0 or bts > 1 << 20:
                return False
            fh.seek(bto); bt = decrypt(fh.read(bts * 16), hash_str('(block table)', 3))
    except OSError:
        return False
    for off, csz, fsz, flags in struct.iter_unpack('<IIII', bt):
        if flags == 0:
            continue                                    # free block
        if flags & ~0x01000000 != 0x80000000 or csz != fsz:
            return False
    return True


def read_all(path, candidates):
    """Every file of a plain archive as {name: bytes}. MPQs store hashes, not names, so names
    come from the archive's (listfile) plus `candidates`. Raises ValueError when a file
    cannot be named -- rewriting the archive would lose it."""
    names = set(candidates) | {'(listfile)', '(attributes)'}
    listfile = read(path, ['(listfile)']).get('(listfile)')
    if listfile:
        names |= {n.strip() for n in listfile.decode('utf-8', 'replace').splitlines() if n.strip()}
    files = read(path, sorted(names))
    with open(path, 'rb') as fh:
        head = fh.read(32)
        bts = struct.unpack_from('<I', head, 28)[0]
        bto = struct.unpack_from('<I', head, 20)[0]
        fh.seek(bto)
        bt = decrypt(fh.read(bts * 16), hash_str('(block table)', 3))
    used = sum(1 for (_, _, _, flags) in struct.iter_unpack('<IIII', bt) if flags)
    if used != len(files):
        raise ValueError('%s: %d of its %d files have unknown names' % (path, used - len(files), used))
    return files


def write(path, files):
    """files: {internal name: bytes}. Raw (uncompressed) storage, like our PS builders."""
    hts = 16
    while hts < len(files) * 2: hts *= 2
    data, blocks, off = bytearray(), [], 32
    for n, d in files.items():
        blocks.append((n, off + len(data), len(d))); data += d
    hto = 32 + len(data); bto = hto + hts * 16
    ht = bytearray(b'\xff' * (hts * 16))
    for bi, (n, _, _) in enumerate(blocks):
        i = hash_str(n, 0) % hts
        while struct.unpack_from('<I', ht, i * 16 + 12)[0] != 0xFFFFFFFF: i = (i + 1) % hts
        struct.pack_into('<IIHHI', ht, i * 16, hash_str(n, 1), hash_str(n, 2), 0, 0, bi)
    bt = b''.join(struct.pack('<IIII', o, s, s, 0x80000000) for _, o, s in blocks)
    total = bto + len(bt)
    hdr = struct.pack('<4sIIHHIIII', b'MPQ\x1a', 32, total, 0, 3, hto, bto, hts, len(blocks))
    open(path, 'wb').write(hdr + data + encrypt(bytes(ht), hash_str('(hash table)', 3))
                           + encrypt(bt, hash_str('(block table)', 3)))

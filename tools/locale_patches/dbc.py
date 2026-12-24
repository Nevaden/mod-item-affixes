"""WDBC (3.3.5a client database) reader: fixed-size records + a string block."""
import struct


class DBC:
    def __init__(self, b):
        self.magic, self.n, self.nf, self.rs, self.ss = struct.unpack_from('<4sIIII', b, 0)
        if self.magic != b'WDBC':
            raise ValueError('not a WDBC file')
        self.recs = [bytes(b[20 + i * self.rs: 20 + (i + 1) * self.rs]) for i in range(self.n)]
        self.strs = b[20 + self.n * self.rs:]

    def u32(self, rec, f):
        return struct.unpack_from('<I', rec, f * 4)[0]

    def raw(self, rec, f):
        """Bytes of the string field f (no terminator)."""
        o = self.u32(rec, f)
        return self.strs[o:self.strs.index(b'\0', o)]

    def s(self, rec, f):
        return self.raw(rec, f).decode('utf-8', 'replace')

    def ids(self):
        return {self.u32(r, 0): r for r in self.recs}

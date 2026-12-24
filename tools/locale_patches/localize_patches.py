"""Give every client language the text of our DBC patches (i18n issue #1, phase 5).

A DBC string field has one column per client language (enUS, koKR, frFR, deDE, zhCN, zhTW,
esES, esMX, ruRU, ...). Our patch scripts (patch_custom_spells.ps1, patch_dbc.ps1) and other
modules' DBC builders copy the server's DBCs into plain client patches (Data\\patch-X.mpq,
Data\\enUS\\patch-enUS-X.mpq) whose DBCs were extracted from an English client: only the
English column is filled. Those patches outrank the client's own language archives, so a
German, French, ... client reads an empty name for every spell in them.

This fills the other language columns of those patches in place, so one patch serves every
client language:
  * a row the stock client also has gets that language's stock text, read from the client's
    own Data\\<lang>\\ archives (our scripts add rows and change numbers, never the text of a
    stock row);
  * a row that is new (custom) gets imprints/custom_spell_locales/<lang>.json, "Rank N" in
    the language's wording, or English;
  * a language with no folder in this client gets English instead of an empty string, so
    no client ever shows blank names.
The English text and every number stay exactly as they were (checked before writing).
Only plain (uncompressed) archives are touched -- ours, or another tool's DBC patch; Blizzard's
compressed archives are only read. Running it again is harmless.

usage:
  python tools/locale_patches/localize_patches.py [--data DIR] [--server-dbc DIR] [--mpqeditor EXE] [--check]
Defaults come from scripts/config.bat's environment (CLIENT_DATA_DIR, SERVER_DBC_DIR,
MPQEDITOR). The server DBC folder only supplies file names. Stock text is read with Ladik's
MPQ Editor (http://www.zezula.net/en/mpq/download.html), needed only when the client has
language folders besides enUS; what it extracts is cached in .stock_cache/ next to this file
(Blizzard data: never commit or share it). --check builds and verifies without writing.
Standard library only, Python 3.8+.
"""
import sys
sys.dont_write_bytecode = True

import argparse  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
import re  # noqa: E402
import shutil  # noqa: E402
import struct  # noqa: E402
import subprocess  # noqa: E402
import tempfile  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import mpq  # noqa: E402
from dbc import DBC  # noqa: E402

MODULE = os.path.dirname(os.path.dirname(HERE))
TRANSLATIONS = os.path.join(MODULE, 'imprints', 'custom_spell_locales')
CACHE = os.path.join(HERE, '.stock_cache')

# DBC string column per client language (3.3.5a: 16 columns + a flags field per text field).
# Column 0 is English (enUS and enGB) and is never changed.
COLUMNS = {1: 'koKR', 2: 'frFR', 3: 'deDE', 4: 'zhCN', 5: 'zhTW', 6: 'esES', 7: 'esMX', 8: 'ruRU'}
FALLBACK = {'esMX': 'esES', 'esES': 'esMX'}    # same language, other region
# Localized DBCs and the first field of each text field (3.3.5a layouts, see
# src/server/shared/DataStores/DBCStructure.h + DBCfmt.h). To cover another DBC, add it here.
TEXT_FIELDS = {
    'Spell': {'name': 136, 'rank': 153, 'description': 170, 'aura_description': 187},
    'SpellItemEnchantment': {'name': 14},
    'AreaTable': {'name': 11},
}


# ---------------------------------------------------------------- client folders and archives
def language_folders(data):
    """{language code: folder} for the client's language folders (enUS/enGB excluded)."""
    codes = {c.lower(): c for c in COLUMNS.values()}
    return {codes[e.lower()]: os.path.join(data, e) for e in os.listdir(data)
            if e.lower() in codes and os.path.isdir(os.path.join(data, e))}


def patch_archives(data):
    """Plain patch archives in the Data folder and every language folder (ours and other tools')."""
    out = []
    for folder in [data] + [os.path.join(data, e) for e in sorted(os.listdir(data))
                            if os.path.isdir(os.path.join(data, e))]:
        for name in sorted(os.listdir(folder)):
            if re.match(r'^patch-([a-z]{4}-)?[0-9a-z]\.mpq$', name, re.I):
                path = os.path.join(folder, name)
                if mpq.is_plain(path):
                    out.append(path)
    return out


def stock_archives(folder, code):
    """The language folder's Blizzard archives, highest priority first."""
    c = code.lower()
    order = ['locale-%s.mpq' % c, 'expansion-locale-%s.mpq' % c, 'lichking-locale-%s.mpq' % c,
             'patch-%s.mpq' % c]

    def rank(name):
        low = name.lower()
        m = re.match(r'^patch-%s-([0-9a-z])\.mpq$' % c, low)
        if m:
            return (5, m.group(1))
        return (order.index(low) + 1, '') if low in order else None
    ranked = [(rank(n), os.path.join(folder, n)) for n in os.listdir(folder)]
    return [p for r, p in sorted([x for x in ranked if x[0]], reverse=True) if not mpq.is_plain(p)]


def extract(mpqeditor, archive, dbc_name):
    """DBC bytes from a Blizzard archive (cached), or None if it does not carry that DBC."""
    st = os.stat(archive)
    key = '%s_%d_%d_%s.dbc' % (os.path.basename(archive), st.st_size, int(st.st_mtime), dbc_name)
    cached = os.path.join(CACHE, key)
    if os.path.exists(cached):
        return open(cached, 'rb').read()
    if os.path.exists(cached + '.none'):
        return None
    os.makedirs(CACHE, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run([mpqeditor, 'extract', archive, 'DBFilesClient\\%s.dbc' % dbc_name, tmp],
                       capture_output=True, timeout=600)
        got = os.path.join(tmp, dbc_name + '.dbc')
        if os.path.exists(got):
            shutil.copyfile(got, cached)
            return open(cached, 'rb').read()
    open(cached + '.none', 'w').close()
    return None


class Stock:
    """Lazily loaded stock DBCs per language: {(code, dbc name): DBC}."""

    def __init__(self, folders, mpqeditor):
        self.folders, self.mpqeditor, self.loaded = folders, mpqeditor, {}

    def get(self, code, name):
        if code not in self.folders or not self.mpqeditor:
            return None
        if (code, name) not in self.loaded:
            got = None
            for archive in stock_archives(self.folders[code], code):
                got = extract(self.mpqeditor, archive, name)
                if got:
                    break
            if not got:
                raise SystemExit('no stock %s.dbc in %s -- is this a complete %s client?'
                                 % (name, self.folders[code], code))
            self.loaded[(code, name)] = DBC(got)
        return self.loaded[(code, name)]


# ---------------------------------------------------------------- localizing
def load_translations():
    out = {}
    if os.path.isdir(TRANSLATIONS):
        for f in os.listdir(TRANSLATIONS):
            if f.endswith('.json'):
                data = json.load(open(os.path.join(TRANSLATIONS, f), encoding='utf-8-sig'))
                out[f[:-5]] = {int(k): v for k, v in data.items() if not k.startswith('_')}
    return out


def rank_template(S, L, col):
    """How a language writes "Rank N", learned from stock rows (e.g. "Rang %s")."""
    rank = TEXT_FIELDS['Spell']['rank']
    li = L.ids()
    for rec in S.recs:
        l = li.get(S.u32(rec, 0))
        if l is not None and S.raw(rec, rank) == b'Rank 1':
            text = L.s(l, rank + col)
            if '1' in text:
                return text.replace('1', '%s', 1)
    return None


def localize(name, S, stock, translations):
    """New DBC bytes with every language column filled, and per-language stats."""
    fields = TEXT_FIELDS[name]
    sources = {}                                    # column -> (code, stock DBC, its column)
    for col, code in COLUMNS.items():
        for src in (code, FALLBACK.get(code)):
            L = stock.get(src, name) if src else None
            if L is not None:
                if L.nf != S.nf or L.rs != S.rs:
                    raise SystemExit('%s.dbc: patch and %s client layouts differ -- not both 3.3.5a 12340?'
                                     % (name, src))
                src_col = [c for c, k in COLUMNS.items() if k == src][0]
                sources[col] = (src, L, L.ids(), src_col)
                break
    rank_tpl = {col: rank_template(S, L, src_col) for col, (_, L, _, src_col) in sources.items()} \
        if name == 'Spell' else {}

    strs, offsets = bytearray(b'\0'), {b'': 0}

    def put(s):
        if s not in offsets:
            offsets[s] = len(strs)
            strs.extend(s + b'\0')
        return offsets[s]

    stats = {COLUMNS[c]: {'stock': 0, 'translated': 0, 'english': 0} for c in COLUMNS}
    records = []
    for rec in S.recs:
        rec = bytearray(rec)
        rid = S.u32(rec, 0)
        for key, first in fields.items():
            english = S.raw(rec, first)
            texts = [S.raw(rec, first + i) for i in range(16)]
            for col, code in COLUMNS.items():
                st = stats[code]
                src = sources.get(col)
                l = src[2].get(rid) if src else None
                own = translations.get(code, {}).get(rid, {}).get(key) if name == 'Spell' else None
                if l is not None:                   # stock row: the client's own text
                    texts[col] = src[1].raw(l, first + src[3])
                    st['stock'] += 1
                elif not english:
                    texts[col] = b''
                elif own:
                    texts[col] = own.encode('utf-8')
                    st['translated'] += 1
                elif key == 'rank' and rank_tpl.get(col) and re.fullmatch(rb'Rank \d+', english):
                    texts[col] = (rank_tpl[col] % english.split()[1].decode()).encode('utf-8')
                    st['translated'] += 1
                else:
                    texts[col] = english
                    st['english'] += 1
            for i, s in enumerate(texts):
                struct.pack_into('<I', rec, (first + i) * 4, put(s))
        records.append(bytes(rec))
    out = struct.pack('<4sIIII', b'WDBC', len(records), S.nf, S.rs, len(strs)) + b''.join(records) + bytes(strs)
    check(name, S, DBC(out), fields)
    return out, stats


def check(name, S, out, fields):
    """Every number and the English text must be exactly as before."""
    langs = {first + col for first in fields.values() for col in COLUMNS}
    strings = {first + i for first in fields.values() for i in range(16)}
    if (S.n, S.nf, S.rs) != (out.n, out.nf, out.rs):
        raise SystemExit('%s.dbc: shape changed -- refusing to write' % name)
    for a, b in zip(S.recs, out.recs):
        for f in range(S.nf):
            if f in langs:
                continue
            same = S.raw(a, f) == out.raw(b, f) if f in strings else S.u32(a, f) == out.u32(b, f)
            if not same:
                raise SystemExit('%s.dbc row %d field %d changed -- refusing to write' % (name, S.u32(a, 0), f))


# ---------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--data', default=os.environ.get('CLIENT_DATA_DIR'), help='client Data folder')
    ap.add_argument('--server-dbc', default=os.environ.get('SERVER_DBC_DIR'),
                    help="server's DBC folder (supplies DBC file names)")
    ap.add_argument('--mpqeditor', default=os.environ.get('MPQEDITOR'), help="Ladik's MPQEditor.exe")
    ap.add_argument('--check', action='store_true', help='build and verify, write nothing')
    args = ap.parse_args()
    if not args.data or not os.path.isdir(args.data):
        raise SystemExit('client Data folder not found (--data or CLIENT_DATA_DIR): %r' % args.data)
    candidates = ['DBFilesClient\\%s.dbc' % n for n in TEXT_FIELDS]
    if args.server_dbc and os.path.isdir(args.server_dbc):
        candidates += ['DBFilesClient\\' + f for f in os.listdir(args.server_dbc) if f.lower().endswith('.dbc')]

    folders = language_folders(args.data)
    if folders and not (args.mpqeditor and os.path.isfile(args.mpqeditor)):
        print("MPQEDITOR not set: %s get English text instead of their own (set MPQEDITOR to Ladik's "
              "MPQEditor.exe for the real thing)." % ', '.join(sorted(folders)))
        args.mpqeditor = None
    print('Client languages with stock text: %s' % (', '.join(sorted(folders)) if args.mpqeditor and folders
                                                   else 'none (English for every language)'))
    stock, translations = Stock(folders, args.mpqeditor), load_translations()
    built = {}                                      # DBC bytes -> localized bytes (copies share work)

    for path in patch_archives(args.data):
        wanted = ['DBFilesClient\\%s.dbc' % n for n in TEXT_FIELDS]
        if not mpq.read(path, wanted):
            continue
        try:
            files = mpq.read_all(path, candidates)
        except ValueError as e:
            print('  skipped %s: %s' % (path, e))
            continue
        changed = False
        for inner in wanted:
            if inner not in files:
                continue
            name = inner[len('DBFilesClient\\'):-4]
            before = files[inner]
            if before not in built:
                out, stats = localize(name, DBC(before), stock, translations)
                built[before] = out
                summary = ', '.join('%s %s' % (code, '/'.join(str(s[k]) for k in ('stock', 'translated', 'english')))
                                    for code, s in stats.items() if any(s.values()))
                print('  %-22s %s  (stock/translated/English)' % (name, summary))
            if built[before] != before:
                files[inner] = built[before]
                changed = True
        if not changed:
            print('  -> %s already up to date' % path)
            continue
        if args.check:
            print('  -> %s would be updated' % path)
            continue
        mpq.write(path + '.tmp', files)
        back = mpq.read(path + '.tmp', list(files))
        if any(back.get(k) != v for k, v in files.items()):
            os.remove(path + '.tmp')
            raise SystemExit('MPQ round-trip failed for %s' % path)
        os.replace(path + '.tmp', path)
        print('  -> %s updated' % path)
    print('Done.' + ('' if args.check else ' Restart the client (and republish the game in LanCommander if you use it).'))


if __name__ == '__main__':
    main()

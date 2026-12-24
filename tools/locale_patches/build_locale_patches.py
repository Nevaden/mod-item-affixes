"""Build the client DBC patch for every non-English language folder (i18n issue #1, phase 5).

Our patch scripts (patch_custom_spells.ps1, patch_dbc.ps1) and other modules' DBC builders
write the server's changed DBCs into an English client patch (Data\\enUS\\patch-enUS-<X>.mpq).
A client in another language reads its DBCs from its own folder, Data\\<locale>\\, and every
archive there outranks the root Data\\patch-<X>.mpq -- so without this it sees no custom
spells, no custom enchants and none of the other modules' DBC changes.

Assumes nothing about the client beyond a stock 3.3.5a (12340) language folder:
  * Source = the server's own DBC folder (SERVER_DBC_DIR). Whatever the server runs with is
    what the client gets, whichever module changed it. No English folder or patch is needed.
  * A DBC goes into the patch only when it differs from that client's own stock copy.
  * Text, by row id: a row the stock client also has keeps the client's own stock translation
    (our scripts add rows and change numbers, never the text of a stock row); a row that is
    new gets imprints/custom_spell_locales/<locale>.json, "Rank N" in the locale's wording, or
    else the server's English.
  * Stock data is read only from Blizzard archives (compressed); plain archives -- ours, or
    any other tool's -- are never taken for stock.
  * One file per language folder, Data\\<locale>\\patch-<locale>-<letter>.MPQ, with a letter
    no file in any language folder uses (saved as PATCH_SUFFIX_LOCALE in
    scripts\\local_config.bat so later runs reuse it). An existing file is only ever replaced
    if it is a plain archive; a Blizzard or other compressed archive is never touched.
  * Warns when a higher-priority archive in the folder carries one of these DBCs too (it
    would hide ours).
  * Every number and every other language's text is checked equal to the server file before
    anything is written.

usage:
  python tools/locale_patches/build_locale_patches.py [--server-dbc DIR] [--data DIR]
         [--mpqeditor EXE] [--letter X] [--out DIR]
Defaults come from scripts/config.bat's environment (SERVER_DBC_DIR, CLIENT_DATA_DIR,
MPQEDITOR, PATCH_SUFFIX_LOCALE). Blizzard's archives are read with Ladik's MPQ Editor
(http://www.zezula.net/en/mpq/download.html); what it extracts is cached in .stock_cache/
next to this file. Standard library only, Python 3.8+.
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
LOCAL_CONFIG = os.path.join(MODULE, 'scripts', 'local_config.bat')
CACHE = os.path.join(HERE, '.stock_cache')

# DBC text column per client language (3.3.5a: 16 columns + a flags field per text field).
# enUS is left out: the English patch scripts already write Data\enUS.
LOCALE_COLUMN = {'enGB': 0, 'koKR': 1, 'frFR': 2, 'deDE': 3, 'zhCN': 4, 'zhTW': 5,
                 'esES': 6, 'esMX': 7, 'ruRU': 8}
# The DBCs carried over, with the first field of each text field (3.3.5a layouts, see
# src/server/shared/DataStores/DBCStructure.h + DBCfmt.h). To carry another DBC, add it here.
TEXT_FIELDS = {
    'Spell': {'name': 136, 'rank': 153, 'description': 170, 'aura_description': 187},
    'SpellItemEnchantment': {'name': 14},
    'SkillLineAbility': {},
    'AreaTable': {'name': 11},
}


def string_fields(fields):
    """Field indexes holding string offsets (16 per text field; the 17th is a flags number)."""
    return {first + i for first in fields.values() for i in range(16)}


def flag_fields(fields):
    return {first + 16 for first in fields.values()}


# ---------------------------------------------------------------- client folders and archives
def find_locales(data):
    """{locale code: folder} for every non-English language folder in the client Data dir."""
    out = {}
    for entry in os.listdir(data):
        for code in LOCALE_COLUMN:
            if entry.lower() == code.lower() and os.path.isdir(os.path.join(data, entry)):
                out[code] = os.path.join(data, entry)
    return out


def archive_rank(name, code):
    """Load priority of a language-folder archive (higher wins), None if the client skips it."""
    low, c = name.lower(), code.lower()
    m = re.match(r'^patch-%s-([0-9a-z])\.mpq$' % c, low)
    if m:
        return (5, m.group(1))
    order = ['locale-%s.mpq' % c, 'expansion-locale-%s.mpq' % c, 'lichking-locale-%s.mpq' % c,
             'patch-%s.mpq' % c]
    if low in order:
        return (order.index(low) + 1, '')
    return None


def archives(folder, code):
    """[(rank, path)] of the archives the client loads from the folder, highest priority first."""
    out = [(archive_rank(n, code), os.path.join(folder, n)) for n in os.listdir(folder)]
    return sorted([a for a in out if a[0]], reverse=True)


def extract(mpqeditor, archive, dbc_name):
    """DBC bytes from a Blizzard archive, or None if it does not carry that DBC."""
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


def stock(mpqeditor, folder, code, dbc_name):
    """The client's stock DBC: from the highest-priority Blizzard archive that has it."""
    for _, archive in archives(folder, code):
        if mpq.is_plain(archive):
            continue                                # ours or another tool's, not stock
        got = extract(mpqeditor, archive, dbc_name)
        if got:
            return got
    raise SystemExit('no stock %s.dbc in %s -- is this a complete %s client?' % (dbc_name, folder, code))


def carries(mpqeditor, archive, dbc_name):
    if mpq.is_plain(archive):
        return bool(mpq.read(archive, ['DBFilesClient\\%s.dbc' % dbc_name]))
    return extract(mpqeditor, archive, dbc_name) is not None


# ---------------------------------------------------------------- patch letter
def saved_letter():
    if os.path.exists(LOCAL_CONFIG):
        for line in open(LOCAL_CONFIG, encoding='utf-8', errors='replace'):
            m = re.match(r'^set PATCH_SUFFIX_LOCALE=([A-Za-z])\s*$', line)
            if m:
                return m.group(1).upper()
    return None


def save_letter(letter):
    lines = open(LOCAL_CONFIG, encoding='utf-8', errors='replace').read().splitlines() \
        if os.path.exists(LOCAL_CONFIG) else []
    lines = [l for l in lines if not l.startswith('set PATCH_SUFFIX_LOCALE=')]
    lines.append('set PATCH_SUFFIX_LOCALE=%s' % letter)
    open(LOCAL_CONFIG, 'w', encoding='utf-8', newline='\r\n').write('\n'.join(lines) + '\n')


def existing(folder, code, letter):
    """Files in the folder with that patch letter, .disabled copies included."""
    want = 'patch-%s-%s.mpq' % (code.lower(), letter.lower())
    return [os.path.join(folder, n) for n in os.listdir(folder)
            if n.lower() == want or n.lower().startswith(want + '.')]


def pick_letter(locales, asked):
    """(letter, newly picked). A given letter must not belong to anyone else's archive."""
    if asked:
        letter = asked.upper()
        for code, folder in locales.items():
            for f in existing(folder, code, letter):
                if not f.lower().endswith('.mpq') or not mpq.is_plain(f):
                    raise SystemExit('%s is not ours -- choose another PATCH_SUFFIX_LOCALE' % f)
        return letter, False
    for code in range(ord('Z'), ord('A') - 1, -1):
        letter = chr(code)
        if not any(existing(f, c, letter) for c, f in locales.items()):
            return letter, True
    raise SystemExit('no patch letter is free in every language folder')


# ---------------------------------------------------------------- localizing
def load_translations(code):
    path = os.path.join(TRANSLATIONS, code + '.json')
    if not os.path.exists(path):
        return {}
    data = json.load(open(path, encoding='utf-8-sig'))
    return {int(k): v for k, v in data.items() if not k.startswith('_')}


def changes(S, L, fields):
    """(new rows, changed stock rows, stock rows the server dropped); text is not compared."""
    skip = string_fields(fields)
    numeric = [f for f in range(S.nf) if f not in skip]
    li = L.ids()
    new = changed = 0
    for rec in S.recs:
        l = li.pop(S.u32(rec, 0), None)
        if l is None:
            new += 1
        elif any(S.u32(rec, f) != L.u32(l, f) for f in numeric if f not in flag_fields(fields)):
            changed += 1
    return new, changed, len(li)


def rank_template(S, L, col):
    """How the locale writes "Rank N", learned from stock rows (e.g. "Rang %s")."""
    rank = TEXT_FIELDS['Spell']['rank']
    li = L.ids()
    for rec in S.recs:
        l = li.get(S.u32(rec, 0))
        if l is not None and S.raw(rec, rank) == b'Rank 1':
            text = L.s(l, rank + col)
            if '1' in text:
                return text.replace('1', '%s', 1)
    return None


def localize(dbc_name, S, L, col, translations):
    fields = TEXT_FIELDS[dbc_name]
    li = L.ids()
    rank_tpl = rank_template(S, L, col) if dbc_name == 'Spell' else None
    strs, offsets = bytearray(b'\0'), {b'': 0}

    def put(s):
        if s not in offsets:
            offsets[s] = len(strs)
            strs.extend(s + b'\0')
        return offsets[s]

    stats = {'stock': 0, 'translated': 0, 'english': 0}
    records = []
    for rec in S.recs:
        rec = bytearray(rec)
        rid = S.u32(rec, 0)
        text = {f: S.raw(rec, f) for f in string_fields(fields)}
        for key, first in fields.items():
            english = S.raw(rec, first)
            l = li.get(rid)
            if l is not None:                       # stock row: the client's own text
                text[first + col] = L.raw(l, first + col)
                stats['stock'] += 1
            elif not english:
                continue
            elif translations.get(rid, {}).get(key):
                text[first + col] = translations[rid][key].encode('utf-8')
                stats['translated'] += 1
            elif key == 'rank' and rank_tpl and re.fullmatch(rb'Rank \d+', english):
                text[first + col] = (rank_tpl % english.split()[1].decode()).encode('utf-8')
                stats['translated'] += 1
            else:
                text[first + col] = english
                stats['english'] += 1
        for f, s in text.items():
            struct.pack_into('<I', rec, f * 4, put(s))
        records.append(bytes(rec))
    out = struct.pack('<4sIIII', b'WDBC', len(records), S.nf, S.rs, len(strs)) + b''.join(records) + bytes(strs)
    check(dbc_name, S, DBC(out), fields, col)
    return out, stats


def check(dbc_name, S, out, fields, col):
    """Everything but this locale's text column must be exactly the server's."""
    strings = string_fields(fields)
    target = {first + col for first in fields.values()}
    if S.n != out.n or S.nf != out.nf or S.rs != out.rs:
        raise SystemExit('%s.dbc: shape changed -- refusing to write' % dbc_name)
    for a, b in zip(S.recs, out.recs):
        for f in range(S.nf):
            if f in target:
                continue
            same = S.raw(a, f) == out.raw(b, f) if f in strings else S.u32(a, f) == out.u32(b, f)
            if not same:
                raise SystemExit('%s.dbc row %d field %d changed -- refusing to write' % (dbc_name, S.u32(a, 0), f))


# ---------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--server-dbc', default=os.environ.get('SERVER_DBC_DIR'), help="server's DBC folder")
    ap.add_argument('--data', default=os.environ.get('CLIENT_DATA_DIR'), help='client Data folder')
    ap.add_argument('--mpqeditor', default=os.environ.get('MPQEDITOR'), help="Ladik's MPQEditor.exe")
    ap.add_argument('--letter', default=os.environ.get('PATCH_SUFFIX_LOCALE') or saved_letter(),
                    help='patch letter (default: the saved one, else the highest free)')
    ap.add_argument('--out', help='write to <out>/<locale>/ instead of into the client (check run)')
    args = ap.parse_args()
    if not args.server_dbc or not os.path.isdir(args.server_dbc):
        raise SystemExit('server DBC folder not found (--server-dbc or SERVER_DBC_DIR): %r' % args.server_dbc)
    if not args.data or not os.path.isdir(args.data):
        raise SystemExit('client Data folder not found (--data or CLIENT_DATA_DIR): %r' % args.data)
    locales = find_locales(args.data)
    if not locales:
        print('No other language folders in %s -- nothing to do.' % args.data)
        return
    if not args.mpqeditor or not os.path.isfile(args.mpqeditor):
        raise SystemExit("Ladik's MPQEditor.exe not found (--mpqeditor or MPQEDITOR): %r" % args.mpqeditor)

    letter, is_new = pick_letter(locales, args.letter)
    print('Language folders: %s; patch letter %s' % (', '.join(sorted(locales)), letter))
    server = {}
    for name in TEXT_FIELDS:
        path = os.path.join(args.server_dbc, name + '.dbc')
        if os.path.exists(path):
            server[name] = DBC(open(path, 'rb').read())

    for code, folder in sorted(locales.items()):
        col, translations, files = LOCALE_COLUMN[code], load_translations(code), {}
        for name, S in server.items():
            L = DBC(stock(args.mpqeditor, folder, code, name))
            if L.nf != S.nf or L.rs != S.rs:
                raise SystemExit('%s.dbc: server and %s client layouts differ -- not both 3.3.5a 12340?'
                                 % (name, code))
            new, changed, dropped = changes(S, L, TEXT_FIELDS[name])
            if not (new or changed or dropped):
                continue                            # the server runs it unchanged: nothing to ship
            out, stats = localize(name, S, L, col, translations if name == 'Spell' else {})
            files['DBFilesClient\\%s.dbc' % name] = out
            print('  %s %-21s new %d, changed %d, dropped %d; text %s'
                  % (code, name, new, changed, dropped, stats))
        if not files:
            print('  %s: the server changes none of %s' % (code, ', '.join(server)))
            continue

        own = 'patch-%s-%s.MPQ' % (code, letter)
        for rank, archive in archives(folder, code):
            if rank > (5, letter.lower()) and os.path.basename(archive).lower() != own.lower():
                hit = [n[len('DBFilesClient\\'):] for n in files
                       if carries(args.mpqeditor, archive, n[len('DBFilesClient\\'):-4])]
                if hit:
                    print('  WARNING: %s loads after ours and also has %s -- it hides our changes.'
                          % (archive, ', '.join(hit)))
        dest = os.path.join(args.out, code) if args.out else folder
        os.makedirs(dest, exist_ok=True)
        target = next((f for f in existing(dest, code, letter) if f.lower().endswith('.mpq')),
                      os.path.join(dest, own))
        if os.path.exists(target) and not mpq.is_plain(target):
            raise SystemExit('%s is not ours -- refusing to overwrite it' % target)
        mpq.write(target + '.tmp', files)
        back = mpq.read(target + '.tmp', list(files))
        if any(back.get(k) != v for k, v in files.items()):
            os.remove(target + '.tmp')
            raise SystemExit('MPQ round-trip failed for %s' % target)
        os.replace(target + '.tmp', target)
        print('  -> %s' % target)

    if is_new and not args.out:
        save_letter(letter)
        print('Patch letter %s saved to scripts\\local_config.bat (PATCH_SUFFIX_LOCALE).' % letter)
    print('Done. Restart the client (and republish the game in LanCommander if you use it).')


if __name__ == '__main__':
    main()

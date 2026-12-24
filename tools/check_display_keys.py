"""Check the i18n display data of class and talent affixes (issue #1).

The server sends class affixes to the addon as tokens built from display_spell /
display_label / display_keys, and talent affixes from talent_spell_id /
qualifier_spell_id / display_label. The addon renders them per locale. This script
renders every affix in English exactly as the addon does (templates read from
addon/ItemAffixes/Locales/enUS.lua, spell names from Spell.dbc) and fails if the
result differs from the affix's "name" -- so enUS players see the same text as before,
and a new affix without (or with wrong) display data is caught before it ships.

usage: python tools/check_display_keys.py <path to Spell.dbc>
Stdlib only. Run from anywhere; paths are relative to this file.
"""
import glob
import json
import os
import re
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EFFECTS = ('effect', 'effect2', 'effect3')
# Same divisors as FX_DIVISOR in addon/ItemAffixes/AffixText.lua
DIVISOR = {'CAST_S': 1000, 'COOLDOWN_S': 1000, 'COOLDOWN_MIN': 60000, 'DURATION_S': 1000, 'CHANNEL_S': 1000}


def spell_names(path):
    data = open(path, 'rb').read()
    _, n, nf, rs, _ = struct.unpack('<4s4I', data[:20])
    recs, strs = data[20:20 + n * rs], data[20 + n * rs:]
    names = {}
    for i in range(n):
        sid, off = struct.unpack_from('<I', recs, i * rs)[0], struct.unpack_from('<I', recs, i * rs + 136 * 4)[0]
        names[sid] = strs[off:strs.index(b'\0', off)].decode('utf-8', 'replace')
    return names


def enus():
    text = open(os.path.join(ROOT, 'addon', 'ItemAffixes', 'Locales', 'enUS.lua'), encoding='utf-8').read()
    return {k: v.replace('\\"', '"') for k, v in re.findall(r'^\s*([A-Z0-9_]+)\s*=\s*"((?:[^"\\]|\\.)*)",', text, re.M)}


def fmt(template, *args):
    """Lua string.format with %s only (all our templates)."""
    return template.replace('%%', '\0') % args if args else template.replace('%%', '\0')


def num(n):
    """AffixText.lua Num(): integers plain, else one decimal without a trailing .0"""
    if n == int(n):
        return str(int(n))
    return ('%.1f' % n).removesuffix('.0')


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    spells, L = spell_names(sys.argv[1]), enus()
    def label(key):
        if 'LABEL_' + key not in L:
            raise KeyError(f'LABEL_{key} missing from enUS.lua')
        return L['LABEL_' + key]

    errors, checked = [], 0
    for path in sorted(glob.glob(os.path.join(ROOT, 'class_affixes', '*.json'))):
        for a in json.load(open(path, encoding='utf-8-sig'))['affixes']:
            if a.get('affix_type') == 1:
                continue                                 # stat affixes render through #S/#R
            try:
                if 'display_label' in a:
                    head = label(a['display_label'])
                else:
                    head = spells[a.get('display_spell') or a['target']['carrier_spell_id']]
                if 'display_keys' in a:
                    pairs = [(k, 0) for k in a['display_keys'].split(',')]
                else:
                    pairs = [(a[e]['display'], a[e]['value']) for e in EFFECTS if e in a]
                parts = []
                for key, value in pairs:
                    if key == '-':
                        continue
                    tpl = L['FX_' + key]
                    parts.append(fmt(tpl, num(abs(value) / DIVISOR.get(key, 1))) if '%s' in tpl else fmt(tpl))
                text = (fmt(L['AFFIX_LINE'], head, L['LIST_SEP'].join(parts)) if parts else head).replace('\0', '%')
            except KeyError as e:
                text = f'<missing {e}>'
            checked += 1
            if text != a['name']:
                errors.append(f"class {a['id']}: {text!r} != {a['name']!r}")

    for path in sorted(glob.glob(os.path.join(ROOT, 'talent_affixes', '*', '*.json'))):
        for t in json.load(open(path, encoding='utf-8-sig')).get('talent_affixes', []):
            if 'id' not in t:
                continue
            try:
                if 'display_label' in t:
                    text = label(t['display_label'])
                else:
                    text = spells[t['talent_spell_id']]
                    if t.get('qualifier_spell_id'):
                        text = fmt(L['TALENT_QUALIFIED'], text, spells[t['qualifier_spell_id']])
            except KeyError as e:
                text = f'<missing {e}>'
            checked += 1
            if text != t['name']:
                errors.append(f"talent {t['id']}: {text!r} != {t['name']!r}")

    for e in errors:
        print('FAIL', e)
    print(f'{checked} affixes checked, {len(errors)} differ')
    sys.exit(1 if errors else 0)


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""Parse Akai's MPC SDK scripting reference (api-reference.md) into a path index (JSON on stdout).

Path keys use `<dev>` for the device namespace and `[]` for an index, e.g. `mpc.tracks.normalTracks[]`.
Each path maps to {member: {"kind": "function"|"property"|"accessor", "args": [names], "access": str}}.
Every property also gets its implicit Get<Name>() and, if read/write, Set<Name>(value), as the reference says.
"""
import json, re, sys

def norm(p):
    p = p.strip().strip('`')
    p = p.replace('<deviceName>', '<dev>')
    p = re.sub(r'\[[^\]]*\]', '[]', p)
    return p

def main(path):
    idx, cur = {}, []
    for line in open(path, encoding='utf-8'):
        m = re.match(r'^## (.*)', line)
        if m:
            cur = [norm(x) for x in re.findall(r'`([^`]+)`', m.group(1)) if '.' in x or x.startswith('<') or x == 'mpc']
            for c in cur:
                idx.setdefault(c, {})
            continue
        m = re.match(r'^`(\w+)\[index\]` / `(\w+)\[index\]` \(zero-based\) each have', line)
        if m and cur:
            cur = [c + '[]' for c in cur]
            for c in cur:
                idx.setdefault(c, {})
            continue
        m = re.match(r'^`(mpc\.\w+)` button names: (.*)', line)
        if m:                                      # button objects: mpc.controlSurface.<name> / mpc.force.<name>
            for bn in re.findall(r'`(\w+)`', m.group(2)):
                idx.setdefault(m.group(1) + '.' + bn, {})
            continue
        m = re.match(r'^Child objects?: (.*)', line)
        if m and cur:
            for ch in re.findall(r'`([^`]+)`', m.group(1)):
                for c in cur:
                    for part in [norm(ch)]:
                        idx.setdefault(c + '.' + part, {})
            continue
        if not line.startswith('| `') or not cur:
            continue
        cells = [x.strip() for x in line.strip().strip('|').split('|')]
        names = re.findall(r'`([^`]+)`', cells[0])
        for nm in names:
            fm = re.match(r'(\w+)\((.*)\)$', nm)
            if fm:
                args = [a.split(':')[0].strip() for a in fm.group(2).split(',') if a.strip()]
                ent = {'kind': 'function', 'args': args}
                key = fm.group(1)
            elif re.match(r'^\w+$', nm) and len(cells) >= 4:
                kind = cells[1]
                access = cells[3] if len(cells) > 3 else ''
                ent = {'kind': 'accessor' if 'accessor' in kind else 'property', 'access': access}
                key = nm
            else:
                continue
            for c in cur:
                idx[c][key] = ent
                if ent['kind'] == 'property':
                    idx[c].setdefault('Get' + key, {'kind': 'function', 'args': [], 'implicit': True})
                    if 'write' in ent.get('access', '') or 'see note' in ent.get('access', ''):
                        idx[c].setdefault('Set' + key, {'kind': 'function', 'args': ['value'], 'implicit': True})
    for btn in ('mpc.controlSurface', 'mpc.force'):
        for k in list(idx):
            if k.startswith(btn + '.') and k.count('.') == btn.count('.') + 1 and not idx[k]:
                idx[k] = dict(idx.get(btn + '.<button>', {}))
    json.dump(idx, sys.stdout, indent=1, sort_keys=True)

if __name__ == '__main__':
    main(sys.argv[1])

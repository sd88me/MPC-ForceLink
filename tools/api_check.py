#!/usr/bin/env python3
"""Compare an api_trace.lua trace with the index from akai_api_index.py.

Prints each traced API path as OK / NOT IN AKAI / ARGS (argument count differs), skipping the script's own callbacks.
Property sub-members (.value, :listen, :listenOldNew, :stopListening) are checked against the property's existence.
Usage: api_check.py akai_api.json trace.txt
"""
import json, re, sys

PROP_MEMBERS = {'value', 'listen', 'listenOldNew', 'stopListening'}
MOCK_ONLY = {'set', 'fns'}   # members the test's mock adds (prop:set drives a listener)
CALLBACKS = {'OnLoad', 'OnUnload', 'HandleMIDINoteOn', 'HandleMIDINoteOff', 'HandleMIDICC', 'HandleMIDISysex', 'HandleTimer'}

def split(path):
    m = re.match(r'^(.*?)(\.(\w+)|\[\])$', path)
    return (m.group(1), m.group(3) or '[]') if m else (None, path)

def main(idxf, tracef):
    idx = json.load(open(idxf))
    # mpc.force.<button> / mpc.controlSurface.<button>: any button name resolves to the <button> object
    res = {}
    for line in open(tracef):
        parts = line.split()
        if len(parts) < 2: continue
        op, path = parts[0], parts[1]
        missing = 'NIL' in parts
        argc = int(parts[2]) if op == 'call' and parts[2].isdigit() else None
        parent, name = split(path)
        if path.startswith('<dev>.') and name in CALLBACKS and parent == '<dev>':
            continue
        verdict = None
        if parent in idx and name in idx[parent]:
            ent = idx[parent][name]
            verdict = 'OK'
            if op == 'call' and ent['kind'] != 'function':
                verdict = 'OK (property object called?)'
            if op == 'call' and ent['kind'] == 'function' and argc is not None and argc != len(ent['args']):
                verdict = 'ARGS %d, Akai %d (%s)' % (argc, len(ent['args']), ', '.join(ent['args']))
        elif path in idx or any(k.startswith(path + '[') or k.startswith(path + '.') for k in idx):
            verdict = 'OK (object)'
        elif name in MOCK_ONLY:
            verdict = 'TEST MOCK HELPER'
        elif name in PROP_MEMBERS:
            gp, pn = split(parent)
            verdict = 'OK' if gp in idx and pn in idx[gp] and idx[gp][pn]['kind'] == 'property' else 'NOT IN AKAI (parent)'
        else:
            for btn in ('mpc.force', 'mpc.controlSurface'):
                if parent == btn and name[:1].isupper() and name not in idx.get(btn, {}):
                    if op == 'get':
                        verdict = 'BUTTON? (mpc.<x>.<button>)'
                if parent and parent.startswith(btn + '.') and parent.count('.') == btn.count('.') + 1:
                    b = idx.get(btn + '.<button>', {})
                    if name in b or name in PROP_MEMBERS:
                        verdict = 'OK (button)'
            if verdict is None:
                verdict = 'NOT IN AKAI'
        if missing:
            verdict += ' [mock nil]'
        res.setdefault(verdict.split(' (')[0].split(' [')[0].split(',')[0], []).append('%-5s %s  -> %s' % (op, path + (' (%s args)' % argc if argc is not None else ''), verdict))
    for k in sorted(res, key=lambda k: (k.startswith('OK'), k)):
        print('==', k, len(res[k]))
        for l in res[k]: print('  ', l)

if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])

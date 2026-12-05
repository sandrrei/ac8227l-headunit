#!/usr/bin/env python3
"""Make an Android 10 GSI split SELinux policy compile under the AC8227L's
Android 8.1 init (which runs: secilc plat.cil -M true -G -N -c 30 mapping/27.0.cil
vendor/nonplat_sepolicy.cil, WITHOUT -m, so duplicate declarations are fatal).

1. Comment out every "(type X)" in the GSI mapping/27.0.cil and plat_sepolicy.cil
   that is also declared later in the chain (plat -> mapping -> vendor).
2. Append the XYAuto platform types the stock vendor policy expects
   (hal_dvr, hal_iap, hal_metalogo; XYAuto put them in the stock *system* policy).

usage: fix-sepolicy.py plat_sepolicy.cil mapping_27.0.cil vendor_nonplat_sepolicy.cil OUT_PLAT OUT_MAPPING
"""
import re, sys

TYPE = re.compile(r'^\((type|typeattribute) ([^\s()]+)\)\s*$')

def decls(lines):
    return {m.group(2) for m in (TYPE.match(l) for l in lines) if m and m.group(1) == 'type'}

def strip_dups(lines, later):
    out, n = [], 0
    for l in lines:
        m = TYPE.match(l)
        if m and m.group(1) == 'type' and m.group(2) in later:
            out.append(';' + l); n += 1
        else:
            out.append(l)
    return out, n

XYAUTO = """
; --- AC8227L: XYAuto platform types expected by the stock 8.1 vendor policy ---
(type hal_dvr)
(roletype object_r hal_dvr)
(type hal_iap)
(roletype object_r hal_iap)
(type hal_metalogo)
(roletype object_r hal_metalogo)
(typeattributeset domain (hal_dvr hal_iap hal_metalogo))
(allow hal_dvr hal_allocator_default (binder (call)))
(allow hal_dvr hal_allocator_default (fd (use)))
(allow hal_iap hal_allocator_default (binder (call)))
(allow hal_iap hal_allocator_default (fd (use)))
(allow hal_metalogo hal_allocator_default (binder (call)))
(allow hal_metalogo hal_allocator_default (fd (use)))
"""

def main(plat, mapping, vendor, out_plat, out_mapping):
    P = open(plat).read().splitlines(True)
    M = open(mapping).read().splitlines(True)
    V = open(vendor).read().splitlines(True)
    v = decls(V)
    M2, nm = strip_dups(M, v | decls(P))
    P2, np_ = strip_dups(P, v)
    text = ''.join(P2)
    if '(type hal_dvr)' not in text and 'hal_dvr' in ''.join(V):
        text += XYAUTO
    open(out_plat, 'w').write(text)
    open(out_mapping, 'w').write(''.join(M2))
    print(f'mapping: {nm} duplicate type(s) removed; plat: {np_} removed; XYAuto types added')

if __name__ == '__main__':
    if len(sys.argv) != 6:
        sys.exit(__doc__)
    main(*sys.argv[1:])

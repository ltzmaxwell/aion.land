#!/usr/bin/env python3
"""Count proved functions that nothing outside tests calls: their proofs guard no running code.

usage: proof_use.py <package cert.json>... [--list]
"""
import glob, json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
certs = [a for a in sys.argv[1:] if a != "--list"]

called = set()
for d in ("packages", "apps"):
    for path in glob.glob(os.path.join(ROOT, d, "**", "*.ao"), recursive=True):
        if path.endswith("_test.ao"):
            continue
        with open(path, errors="ignore") as f:
            src = f.read()
        src = re.sub(r'"(?:[^"\\\n]|\\.)*"', '""', src)
        src = re.sub(r"//[^\n]*", "", src)
        src = re.sub(r"\bfunc\s+\w+\s*\(", "(", src)
        called.update(re.findall(r"\b(\w+)\s*\(", src))

for cert in certs:
    with open(cert) as f:
        c = json.load(f)
    fns = sorted(c["trust_summary"]["proven_fns"])
    idle = {fn for fn in fns if fn.split(".")[-1] not in called}
    obls = c["obligations"]
    n_idle = sum(1 for o in obls if o["fn"] in idle)
    print(f"{os.path.basename(cert)}: {len(fns) - len(idle)} of {len(fns)} proved functions are called "
          f"({len(obls) - n_idle} of {len(obls)} obligations)")
    if "--list" in sys.argv:
        print("\n".join("  uncalled: " + fn for fn in sorted(idle)))

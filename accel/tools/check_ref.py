"""Prove the NumPy model reproduces the instructors' golden files bit-for-bit."""
import glob, os, sys
import numpy as np
sys.path.insert(0, os.path.dirname(__file__))
import cnn_ref as R

root = sys.argv[1] if len(sys.argv) > 1 else "OoOFinalProject-Files/tb/vectors"
bad = 0
for d in sorted(glob.glob(f"{root}/v*")):
    img, wgt, par = R.load_vector(d)
    # v5_offset puts the image at 0x400
    off = 0x400 if d.endswith("offset") else 0
    r = R.forward(img[off:off + 784], wgt, par)
    ok = True
    for k in ("a1", "p1", "a2", "p2"):
        g = R.read_hex(f"{d}/golden_{k}.hex", 8)
        ok &= bool((g == r[k]).all())
    e = R.read_hex(f"{d}/expected.hex", 32)
    lg = np.where(e[:10] >= 2**31, e[:10] - 2**32, e[:10])
    ok &= bool((lg == r["logits"]).all()) and int(e[10]) == r["digit"]
    print(("ok   " if ok else "FAIL ") + os.path.basename(d))
    bad += (not ok)
print("REFERENCE MATCHES ALL VECTORS" if bad == 0 else f"{bad} MISMATCHES")

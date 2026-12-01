"""Directed vectors, including the all-weights-equal-to-1 case.
Run from the repo root:  python3 accel/tools/gen_directed.py
Writes accel/vectors_extra/<name>/ and accel/vectors_extra/list.txt
"""
import os, sys
import numpy as np
sys.path.insert(0, os.path.dirname(__file__))
import cnn_ref as R

OUT = "accel/vectors_extra"
rng = np.random.default_rng(1234)

def ones_w():
    w = np.zeros(0x180 + 480, dtype=np.int64)
    w[0x000:0x000 + 75] = 1
    w[0x080:0x080 + 225] = 1
    w[0x180:0x180 + 480] = 1
    return w

def digit_like(kind):
    img = np.zeros((28, 28), dtype=np.int64)
    if kind == "vbar":   img[4:24, 12:16] = 255
    if kind == "ring":
        yy, xx = np.mgrid[0:28, 0:28]; d = np.hypot(yy - 14, xx - 14)
        img[(d > 6) & (d < 10)] = 255
    if kind == "diag":
        for i in range(4, 24): img[i, i - 1:i + 2] = 255
    return img.reshape(-1)

cases = {}
bz = [0, 0, 0]; bf0 = [0] * 10
# all-ones weights: conv sums are window sums; shifts chosen to avoid saturating everything
cases["ones_vbar"]   = (digit_like("vbar"), ones_w(), R.make_params(6, 6, bz, bz, bf0))
cases["ones_ring"]   = (digit_like("ring"), ones_w(), R.make_params(6, 6, bz, bz, bf0))
cases["ones_diag"]   = (digit_like("diag"), ones_w(), R.make_params(6, 6, bz, bz, bf0))
cases["ones_white"]  = (np.full(784, 255), ones_w(), R.make_params(6, 6, bz, bz, bf0))   # heavy saturation
cases["ones_biases"] = (digit_like("ring"), ones_w(),
                        R.make_params(5, 5, [100, -100, 7], [50, -3000, 12], list(range(-5, 5))))

# signed random weights, max magnitude, and negative-heavy cases
rw = rng.integers(-128, 128, 0x180 + 480)
cases["rand_w_rand_img"] = (rng.integers(0, 256, 784), rw, R.make_params(9, 9, [3, -4, 5], [6, -7, 8], list(rng.integers(-500, 500, 10))))
cases["neg_weights"]     = (rng.integers(0, 256, 784), np.full(0x180 + 480, -128), R.make_params(4, 4, [20000, 20000, 20000], [60000, 60000, 60000], list(range(10))))
cases["max_pos_weights"] = (np.full(784, 255), np.full(0x180 + 480, 127), R.make_params(12, 12, bz, bz, bf0))
cases["sparse_img"]      = ((rng.random(784) < 0.03) * 255, rw, R.make_params(8, 8, [0, 0, 0], [0, 0, 0], bf0))

os.makedirs(OUT, exist_ok=True)
names = []
for name, (img, w, par) in cases.items():
    r = R.write_vector(f"{OUT}/{name}", img, w, par)
    sat1 = int((r["a1"] == 255).sum()); sat2 = int((r["a2"] == 255).sum())
    nz1 = int((r["a1"] > 0).sum()); nz2 = int((r["a2"] > 0).sum())
    print(f"{name:18s} conv1 nonzero {nz1:4d}/1728 sat {sat1:4d} | conv2 nonzero {nz2:3d}/192 sat {sat2:3d} | digit {r['digit']}")
    names.append(f"{OUT}/{name}")
open(f"{OUT}/list.txt", "w").write("\n".join(names) + "\n")
print(f"wrote {len(names)} vectors and {OUT}/list.txt")

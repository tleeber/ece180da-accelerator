"""Quantise the float network to the accelerator's integer format, measure accuracy with the bit-exact
reference model, and export vectors for the Verilator testbench.
Run from the repo root:  python3 accel/tools/quantize_export.py [npz] [num_vectors]
Needs only numpy. Writes accel/vectors_mnist/ (vector folders + list.txt + labels.txt) and prints accuracy.

Integer scheme (matches requant_unit): sum = sum(w_int8 * act_u8) ; act = clamp((sum + bias) >> shift, 0..255),
ReLU for free. Float pixel x = pix/255, so layer-1 sums are scaled by S_w1*255 relative to float; each later
layer is scaled by S_w * A_prev, and after the shift by A = S_w * A_prev / 2^shift. Shifts are picked from
calibration images so activations rarely saturate.
"""
import os, sys
import numpy as np
sys.path.insert(0, os.path.dirname(__file__))
import cnn_ref as R

path = sys.argv[1] if len(sys.argv) > 1 else "accel/tools/mnist_float.npz"
nvec = int(sys.argv[2]) if len(sys.argv) > 2 else 40
d = np.load(path)
test_x = d["test_x"].reshape(-1, 784).astype(np.int64); test_y = d["test_y"]
calib = d["calib_x"].reshape(-1, 784).astype(np.int64)

def to_hw(w):          # torch conv weight [oc][ic][ky][kx] -> [oc][ky][kx][ic]
    return np.transpose(w, (0, 2, 3, 1))

def qw(w):             # int8 weights + scale (int units per float unit)
    s = 127.0 / np.abs(w).max()
    return np.clip(np.round(w * s), -128, 127).astype(np.int64), s

w1, S1 = qw(to_hw(d["w1"])); w2, S2 = qw(to_hw(d["w2"]))
wf_t = d["wf"].reshape(10, 3, 4, 4).transpose(0, 2, 3, 1).reshape(10, 48)   # (c,y,x) -> (y,x,c)
wf, SF = qw(wf_t)

def pick_shift(sums_with_bias):
    top = np.percentile(np.maximum(sums_with_bias, 0), 99.9)
    for sh in range(0, 24):
        if (int(top) >> sh) <= 255: return sh
    return 23

A0 = 255.0
b1 = np.round(d["b1"] * S1 * A0).astype(np.int64)
s1 = R.conv_sums(calib, w1.reshape(-1), 28, 1, 24, 3) + b1
sh1 = pick_shift(s1); A1 = S1 * A0 / 2 ** sh1
a1 = R.requant(R.conv_sums(calib, w1.reshape(-1), 28, 1, 24, 3), b1, sh1).reshape(len(calib), -1)
p1 = R.pool(a1, 24, 3)
b2 = np.round(d["b2"] * S2 * A1).astype(np.int64)
s2 = R.conv_sums(p1, w2.reshape(-1), 12, 3, 8, 3) + b2
sh2 = pick_shift(s2); A2 = S2 * A1 / 2 ** sh2
bf = np.round(d["bf"] * SF * A2).astype(np.int64)
print(f"weight scales {S1:.1f} {S2:.1f} {SF:.1f} | shifts {sh1},{sh2} | biases fit int32: "
      f"{all(abs(int(v)) < 2**31 for v in np.concatenate([b1, b2, bf]))}")

wgt = np.zeros(0x180 + 480, dtype=np.int64)
wgt[0x000:0x000 + 75] = w1.reshape(-1); wgt[0x080:0x080 + 225] = w2.reshape(-1); wgt[0x180:0x180 + 480] = wf.reshape(-1)
par = R.make_params(sh1, sh2, list(b1), list(b2), list(bf))

def batch_predict(x):                    # exactly the hardware math, batched
    a1 = R.requant(R.conv_sums(x, w1.reshape(-1), 28, 1, 24, 3), b1, sh1).reshape(len(x), -1)
    p1 = R.pool(a1, 24, 3)
    a2 = R.requant(R.conv_sums(p1, w2.reshape(-1), 12, 3, 8, 3), b2, sh2).reshape(len(x), -1)
    p2 = R.pool(a2, 8, 3)
    return (p2 @ wf.T + bf).argmax(1), a1, a2

pred, a1, a2 = batch_predict(test_x)
acc = (pred == test_y).mean() * 100
sat1 = (a1 == 255).mean() * 100; sat2 = (a2 == 255).mean() * 100
print(f"INTEGER (hardware-exact) accuracy on {len(test_y)} MNIST test images: {acc:.2f}%")
print(f"saturated activations: conv1 {sat1:.3f}%  conv2 {sat2:.3f}%")

# spot-check the batched model against the single-image reference model
for i in range(20):
    r = R.forward(test_x[i], wgt, par)
    assert r["digit"] == pred[i], "batched model disagrees with reference"
print("batched model agrees with cnn_ref.forward on 20 images")

# export: a spread of images, a few per digit, plus every digit class at least once
out = "accel/vectors_mnist"; os.makedirs(out, exist_ok=True)
chosen = []
for dgt in range(10):
    chosen += list(np.where(test_y == dgt)[0][:max(1, nvec // 10)])
names, labels = [], []
for i in chosen:
    name = f"mnist_{i:05d}_d{test_y[i]}"
    R.write_vector(f"{out}/{name}", test_x[i], wgt, par)
    names.append(f"{out}/{name}"); labels.append(f"{name} {test_y[i]} {pred[i]}")
open(f"{out}/list.txt", "w").write("\n".join(names) + "\n")
open(f"{out}/labels.txt", "w").write("name label hw_pred\n" + "\n".join(labels) + "\n")
print(f"wrote {len(names)} vectors to {out}/ (list.txt, labels.txt). To simulate them:")
print(f"  cp {out}/list.txt accel/vectors_extra/list.txt   # tb_top reads this list")

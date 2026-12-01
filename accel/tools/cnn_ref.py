"""Bit-exact NumPy model of the accelerator (matches requant_unit / conv / pool / fc).

Layouts (checked against the instructors' vectors by check_ref.py):
  image   : 28x28 bytes, row-major, unsigned
  conv1 W : wgt[0x000 + ((oc*5+ky)*5+kx)]            (IN_C = 1)
  conv2 W : wgt[0x080 + (((oc*5+ky)*5+kx)*3+ic)]
  fc W    : wgt[0x180 + o*48 + i], i indexes pool2 output in (y,x,c) order
  activations are channel-last: index = (y*W + x)*C + c
  params  : word 2 = shift1, 3 = shift2, 4..6 conv1 bias, 7..9 conv2 bias, 10..19 fc bias
"""
import os
import numpy as np

MAGIC = 0x434E4E01

def requant(s, b, sh):
    t = s.astype(np.int64) + b
    out = np.where(t < 0, 0, np.minimum(t >> sh, 255))
    return out.astype(np.int64)

def conv_sums(x, w, in_w, in_c, out_w, out_c, k=5):
    """Raw integer window sums (no bias/shift). x: flat or batched (N, flat); w: flat [oc][ky][kx][ic]."""
    from numpy.lib.stride_tricks import sliding_window_view
    x = np.asarray(x, dtype=np.int64)
    single = x.ndim == 1
    x = x.reshape(-1, in_w, in_w, in_c)
    w = np.asarray(w, dtype=np.int64).reshape(out_c, k, k, in_c)
    win = sliding_window_view(x, (k, k), axis=(1, 2))        # (N, oy, ox, ic, ky, kx)
    out = np.einsum("noxcyz,eyzc->noxe", win, w)              # (N, oy, ox, oc)
    return out[0] if single else out

def conv(x, w, b, sh, in_w, in_c, out_w, out_c, k=5):
    s = conv_sums(x, w, in_w, in_c, out_w, out_c, k)
    return requant(s, np.array(b, dtype=np.int64), sh).reshape(-1)

def pool(x, w, c):
    x = np.asarray(x)
    if x.ndim > 1 or x.size != w * w * c:       # batched: (N, w*w*c)
        n = x.shape[0]
        return x.reshape(n, w // 2, 2, w // 2, 2, c).max(axis=(2, 4)).reshape(n, -1)
    x = x.reshape(w, w, c)
    return x.reshape(w // 2, 2, w // 2, 2, c).max(axis=(1, 3)).reshape(-1)

def forward(img, wgt, par):
    """img: 784 uint8; wgt: >=864 int8 (signed); par: 32 uint32 words. Returns dict of layers."""
    wgt = np.asarray(wgt, dtype=np.int64)
    sh1, sh2 = int(par[2]), int(par[3])
    sgn = lambda v: int(np.int32(np.uint32(v)))
    b1 = [sgn(par[4 + i]) for i in range(3)]
    b2 = [sgn(par[7 + i]) for i in range(3)]
    bf = [sgn(par[10 + i]) for i in range(10)]
    a1 = conv(np.asarray(img), wgt[0x000:0x000 + 75], b1, sh1, 28, 1, 24, 3)
    p1 = pool(a1, 24, 3)
    a2 = conv(p1, wgt[0x080:0x080 + 225], b2, sh2, 12, 3, 8, 3)
    p2 = pool(a2, 8, 3)
    fw = wgt[0x180:0x180 + 480].reshape(10, 48)
    logits = fw @ p2 + np.array(bf)
    return dict(a1=a1, p1=p1, a2=a2, p2=p2, logits=logits, digit=int(np.argmax(logits)))

# ------------------------------------------------------------------ file I/O
def read_hex(path, width):
    vals = [int(l.strip(), 16) for l in open(path) if l.strip()]
    return np.array(vals, dtype=np.int64)

def to_signed8(v):
    v = np.asarray(v, dtype=np.int64)
    return np.where(v >= 128, v - 256, v)

def load_vector(d):
    img = read_hex(f"{d}/img_mem.hex", 8)
    wgt = to_signed8(read_hex(f"{d}/wgt_mem.hex", 8))
    par = read_hex(f"{d}/param_mem.hex", 32)
    return img, wgt, par

def write_hex(path, vals, width):
    digits = width // 4
    with open(path, "w") as f:
        for v in vals:
            f.write(format(int(v) & ((1 << width) - 1), f"0{digits}x") + "\n")

def write_vector(d, img, wgt, par, off=0, ref=None):
    """Write a full vector folder in the instructors' format."""
    os.makedirs(d, exist_ok=True)
    img_mem = np.zeros(2048, dtype=np.int64)
    img_mem[off:off + 784] = img
    wgt_mem = np.zeros(1024, dtype=np.int64)
    wgt_mem[:len(wgt)] = wgt
    par_mem = np.zeros(32, dtype=np.int64)
    par_mem[:len(par)] = par
    r = ref or forward(img, wgt, par)
    write_hex(f"{d}/img_mem.hex", img_mem, 8)
    write_hex(f"{d}/wgt_mem.hex", wgt_mem, 8)
    write_hex(f"{d}/param_mem.hex", par_mem, 32)
    for k in ("a1", "p1", "a2", "p2"):
        write_hex(f"{d}/golden_{k}.hex", r[k], 8)
    exp = np.zeros(16, dtype=np.int64)
    exp[:10] = r["logits"]; exp[10] = r["digit"]; exp[11] = MAGIC
    write_hex(f"{d}/expected.hex", exp, 32)
    return r

def make_params(shift1, shift2, b1, b2, bf):
    par = np.zeros(32, dtype=np.int64)
    par[0] = MAGIC; par[1] = 1; par[2] = shift1; par[3] = shift2
    par[4:7] = b1; par[7:10] = b2; par[10:20] = bf
    return par

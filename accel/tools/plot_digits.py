"""Pictures of the real MNIST test digits that were run through the accelerator.
Run from the repo root:  python3 accel/tools/plot_digits.py   (needs matplotlib; run quantize_export.py first)
Writes build/wave/digits_montage.png and digits_one.png.
"""
import os, numpy as np
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
V = "accel/vectors_mnist"; OUT = "build/wave"; os.makedirs(OUT, exist_ok=True)
INK, SOFT, PAPER, TEAL, RED = "#14213D", "#4A5568", "#F6F4EF", "#0B7A73", "#C9695B"
rows = [l.split() for l in open(f"{V}/labels.txt").read().splitlines()[1:]]
def img(name): return np.array([int(x, 16) for x in open(f"{V}/{name}/img_mem.hex").read().split()[:784]]).reshape(28, 28)

fig, axs = plt.subplots(4, 10, figsize=(16.6, 7.4), dpi=100); fig.patch.set_facecolor(PAPER)
for ax, (name, lab, pred) in zip(axs.flat, rows):
    ax.imshow(img(name), cmap="gray_r", vmin=0, vmax=255); ax.set_xticks([]); ax.set_yticks([])
    ok = lab == pred; c = TEAL if ok else RED
    for s in ax.spines.values(): s.set_color(c); s.set_linewidth(3)
    ax.set_title(f"true {lab}  →  read {pred}", fontsize=14, color=c, fontweight="bold", pad=6)
fig.subplots_adjust(left=0.01, right=0.99, bottom=0.01, top=0.92, hspace=0.35, wspace=0.12)
fig.savefig(f"{OUT}/digits_montage.png", facecolor=PAPER); plt.close(fig)
n_ok = sum(r[1] == r[2] for r in rows); print(f"{n_ok} of {len(rows)} read correctly")

name = "mnist_00000_d7"                  # the digit used in the waveform run (tb_wave default)
exp = open(f"{V}/{name}/expected.hex").read().split()
sc = [int(x, 16) - (1 << 32) if int(x, 16) >= 1 << 31 else int(x, 16) for x in exp[:10]]
fig, (a, b) = plt.subplots(1, 2, figsize=(11, 4.6), dpi=100, gridspec_kw=dict(width_ratios=[1, 1.5])); fig.patch.set_facecolor(PAPER)
a.imshow(img(name), cmap="gray_r"); a.set_xticks([]); a.set_yticks([]); a.set_title("input: 28×28 pixels", fontsize=16, color=INK)
cols = [TEAL if i == int(np.argmax(sc)) else "#CFC9B8" for i in range(10)]
b.bar(range(10), sc, color=cols); b.set_xticks(range(10)); b.tick_params(labelsize=14, colors=SOFT)
b.set_title("output: 10 scores, highest wins", fontsize=16, color=INK); b.set_xlabel("digit", fontsize=14, color=SOFT)
for s in ("top", "right"): b.spines[s].set_visible(False)
b.set_facecolor(PAPER); b.set_yticks([])
fig.tight_layout(); fig.savefig(f"{OUT}/digits_one.png", facecolor=PAPER); plt.close(fig)
print("first vector", name, "scores", sc)

"""Draw readable waveform pictures from build/wave/wave.vcd (made by: sh accel/run_wave.sh).
Run from the repo root:  python3 accel/tools/plot_wave.py
Writes build/wave/wave_overview.png, wave_mac.png, wave_end.png  (needs matplotlib).
"""
import os, sys
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

VCD = sys.argv[1] if len(sys.argv) > 1 else "build/wave/wave.vcd"
OUT = os.path.dirname(VCD)
CLK_PERIOD = 10                      # tb_wave: #5 toggle, timescale units are the VCD's own

# ---------------------------------------------------------------- parse the VCD
scope, ids = [], {}
changes = {}                         # id -> [(time, value)]
with open(VCD) as f:
    t = 0; in_defs = True
    for line in f:
        line = line.strip()
        if in_defs:
            if line.startswith("$scope"): scope.append(line.split()[2])
            elif line.startswith("$upscope"): scope.pop()
            elif line.startswith("$var"):
                p = line.split(); ids[(".".join(scope), p[4])] = p[3]; changes.setdefault(p[3], [])
            elif line.startswith("$enddefinitions"): in_defs = False
            continue
        if not line: continue
        if line[0] == "#": t = int(line[1:])
        elif line[0] == "b":
            v, i = line[1:].split(); changes[i].append((t, v))
        elif line[0] in "01xz": changes[line[1:]].append((t, line[0]))
end_t = t

def series(path, name):
    i = ids[("TOP." + path, name)]
    ch = changes[i]; out = []; k = 0; cur = "0"
    n_cycles = end_t // CLK_PERIOD
    for c in range(n_cycles):
        ts = c * CLK_PERIOD + CLK_PERIOD - 1          # just before the next rising edge
        while k < len(ch) and ch[k][0] <= ts: cur = ch[k][1]; k += 1
        out.append(int(cur, 2) if all(ch_ in "01" for ch_ in cur) else -1)
    return out

D = "tb_wave.dut"; C = "tb_wave.csr_if"
activate = series(C, "activate"); done = series(C, "done"); busy = series("tb_wave", "dbg_busy")
state = series(D, "state")
STATES = ["IDLE", "CHECK", "CLEAR RES", "LOAD W", "CONV 1", "POOL 1", "LOAD W2", "CONV 2", "POOL 2", "LOAD WFC", "FC", "WRITE RES", "DONE", "ERR"]
COL = {"IDLE": "#E5E0D3", "CHECK": "#E5E0D3", "CLEAR RES": "#E5E0D3", "LOAD W": "#E9A23B", "LOAD W2": "#E9A23B", "LOAD WFC": "#E9A23B",
       "CONV 1": "#0B7A73", "CONV 2": "#0B7A73", "POOL 1": "#5BA8C4", "POOL 2": "#5BA8C4", "FC": "#7A5BA8", "WRITE RES": "#C9695B", "DONE": "#9AA5B5", "ERR": "#C9695B"}
INK, SOFT, PAPER, TEAL = "#14213D", "#4A5568", "#F6F4EF", "#0B7A73"

first = next(i for i, v in enumerate(activate) if v == 1)
last = max(i for i, v in enumerate(done) if v == 1)

def style(ax):
    ax.set_facecolor(PAPER)
    for s in ("top", "right"): ax.spines[s].set_visible(False)
    for s in ("left", "bottom"): ax.spines[s].set_color(SOFT)
    ax.tick_params(colors=SOFT, labelsize=13)

def digital(ax, y, sig, x0, x1, label, color=TEAL):
    xs = list(range(x0, x1)); ys = [y + 0.7 * (1 if sig[c] == 1 else 0) for c in xs]
    ax.step(xs, ys, where="post", color=color, lw=2.2)
    ax.text(x0 - (x1 - x0) * 0.012, y + 0.35, label, ha="right", va="center", fontsize=14, color=INK)

def bands(ax, y, sig, x0, x1, label, names=STATES, h=0.9, text=True):
    c = x0
    while c < x1:
        v = sig[c]; e = c
        while e < x1 and sig[e] == v: e += 1
        nm = names[v] if 0 <= v < len(names) else "?"
        ax.add_patch(plt.Rectangle((c, y), e - c, h, color=COL.get(nm, "#CCC"), lw=0))
        if text and (e - c) > (x1 - x0) * 0.035:
            ax.text((c + e) / 2, y + h / 2, nm, ha="center", va="center", fontsize=13, color="white" if COL.get(nm) in ("#0B7A73", "#7A5BA8", "#C9695B", "#9AA5B5") else INK, fontweight="bold")
        c = e
    ax.text(x0 - (x1 - x0) * 0.012, y + h / 2, label, ha="right", va="center", fontsize=14, color=INK)

def finish(fig, ax, x0, x1, ylim, title, xlabel):
    ax.set_xlim(x0, x1); ax.set_ylim(*ylim); ax.set_yticks([]); style(ax)
    ax.set_xlabel(xlabel, fontsize=14, color=SOFT)
    fig.patch.set_facecolor(PAPER)
    fig.suptitle(title, fontsize=17, color=INK, fontweight="bold", x=0.02, ha="left", y=0.98)

# ------------------------------------------------ 1. whole job overview
N = len(activate)
x0, x1 = max(0, first - 120), min(N, last + 140)
fig, ax = plt.subplots(figsize=(16.6, 3.9), dpi=100)
digital(ax, 3.1, activate, x0, x1, "activate (CPU)")
bands(ax, 1.75, state, x0, x1, "control state")
digital(ax, 0.55, done, x0, x1, "done (to CPU)", color="#C9695B")
finish(fig, ax, x0, x1, (0.3, 4.1), "One complete job (one digit): the controller steps through the layers", "clock cycles")
fig.subplots_adjust(left=0.12, right=0.985, bottom=0.2, top=0.88)
fig.savefig(f"{OUT}/wave_overview.png", facecolor=PAPER); plt.close(fig)

# ------------------------------------------------ 2. inside conv 1: multiply-accumulate
mv = series(D + ".u_conv1", "mac_valid"); mf = series(D + ".u_conv1", "mac_first"); ml = series(D + ".u_conv1", "mac_last")
sv = series(D + ".u_conv1", "mac_sum_valid"); wr = series(D, "c1_dst_we"); be = series(D, "c1_dst_be")
c1 = next(i for i, v in enumerate(state) if v == 4)
w0 = next(i for i in range(c1 + 200, len(wr)) if wr[i] == 1) - 28
w1 = w0 + 62
fig, ax = plt.subplots(figsize=(8.2, 4.6), dpi=100)
digital(ax, 4.0, mf, w0, w1, "first tap")
digital(ax, 3.0, ml, w0, w1, "last tap (25th)")
digital(ax, 2.0, [1 if v else 0 for v in sv], w0, w1, "sum ready (any filter)")
digital(ax, 1.0, wr, w0, w1, "write result", color="#C9695B")
finish(fig, ax, w0, w1, (0.8, 4.9), "Inside conv 1: 25 multiply-adds, then one write", "clock cycles")
fig.subplots_adjust(left=0.27, right=0.985, bottom=0.14, top=0.87)
fig.savefig(f"{OUT}/wave_mac.png", facecolor=PAPER); plt.close(fig)

# ------------------------------------------------ 3. the end: result written, done raised
fcd = series(D, "fc_done"); rwe = series(D, "res_we"); st0 = max(i for i, v in enumerate(state) if v == 10)
e0, e1 = st0 - 6, min(N, last + 16)
fig, ax = plt.subplots(figsize=(8.2, 4.6), dpi=100)
digital(ax, 4.6, fcd, e0, e1, "FC finished")
bands(ax, 3.2, state, e0, e1, "control state", h=0.9)
digital(ax, 2.2, rwe, e0, e1, "result word write")
digital(ax, 1.2, done, e0, e1, "done (to CPU)", color="#C9695B")
digital(ax, 0.2, busy, e0, e1, "accelerator busy", color=SOFT)
finish(fig, ax, e0, e1, (0.0, 5.5), "The end of a job: result block written, then done", "clock cycles")
fig.subplots_adjust(left=0.27, right=0.985, bottom=0.14, top=0.87)
fig.savefig(f"{OUT}/wave_end.png", facecolor=PAPER); plt.close(fig)
print("job starts at cycle", first, "and done at", last, "(", last - first, "cycles )")
print("wrote", [f"{OUT}/wave_{n}.png" for n in ("overview", "mac", "end")])

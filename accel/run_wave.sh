#!/bin/sh
# Run one job and write a waveform: build/wave/wave.vcd
# Run from the REPO ROOT:   sh accel/run_wave.sh [vector_folder]
# Then open build/wave/wave.vcd in GTKWave / Surfer, or run: python3 accel/tools/plot_wave.py
VEC=${1:-accel/vectors_mnist/mnist_00000_d7}
OUT=build/wave
mkdir -p "$OUT"
COMMON=OoOFinalProject-Files/common
PKGS="$COMMON/accelerator_pkg.sv accel/stubs/accelerator_cnn_pkg.sv accel/pkg/accel_cfg_pkg.sv accel/stubs/cnn_mem_if.sv $COMMON/csr_accelerator_if.sv $COMMON/cnn_ext_mem.sv"
RTL=$(ls accel/rtl/*.sv)
verilator --binary --timing --trace -j 0 -Wall \
  -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-VARHIDDEN \
  -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNDRIVEN -Wno-PINCONNECTEMPTY -Wno-fatal \
  --Mdir "$OUT/obj" -o sim --top-module tb_wave \
  $PKGS $RTL accel/tb/tb_wave.sv > "$OUT/compile.log" 2>&1 \
  || { echo "--- compile failed (see $OUT/compile.log) ---"; grep -E '%Error' "$OUT/compile.log" | head; exit 1; }
"./$OUT/obj/sim" +VEC="$VEC" | grep -v '\$finish'
ls -l "$OUT/wave.vcd"

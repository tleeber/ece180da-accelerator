#!/bin/sh
# Compile and run one testbench with Verilator.
# Run from the REPO ROOT:   sh accel/run.sh tb_hello
# The testbench file must be accel/tb/<name>.sv and its top module must have the same name.
TOP=${1:-tb_hello}
OUT=build/$TOP
mkdir -p "$OUT"

COMMON=OoOFinalProject-Files/common
PKGS="$COMMON/accelerator_pkg.sv accel/stubs/accelerator_cnn_pkg.sv accel/pkg/accel_cfg_pkg.sv accel/stubs/cnn_mem_if.sv $COMMON/csr_accelerator_if.sv $COMMON/cnn_ext_mem.sv"
RTL=$(ls accel/rtl/*.sv 2>/dev/null)

verilator --binary --timing -j 0 -Wall \
  -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-VARHIDDEN \
  -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNDRIVEN -Wno-fatal \
  -Werror-LATCH -Werror-MULTIDRIVEN -Werror-IMPLICIT -Werror-USERERROR \
  --Mdir "$OUT" -o sim --top-module "$TOP" \
  $PKGS $RTL "accel/tb/$TOP.sv" > "$OUT/compile.log" 2>&1 \
  || { echo "--- compile failed ---"; grep -E '%(Error|Warning)' "$OUT/compile.log" | head -30; echo "(full log: $OUT/compile.log)"; exit 1; }

grep -E '%Warning' "$OUT/compile.log" | grep -v 'accel/tb/' | head -10
"./$OUT/sim" | grep -v '\$finish'

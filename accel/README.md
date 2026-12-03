# Accelerator Team 1 (Yash, Trevor, Jorge)
Rules: do not edit OoOFinalProject-Files/ (instructor files). Edit only your own files.


sh accel/run_all.sh              # all 9 testbenches, one PASS/FAIL line each
sh accel/run_all.sh profiles     # also repeats at the other hardware settings (slower)
sh accel/run.sh tb_requant       # a single testbench

sh accel/run_wave.sh                      # runs one digit, writes build/wave/wave.vcd
python3 accel/tools/plot_wave.py          # waveform PNGs

python3 accel/tools/train_mnist.py        # trains, saves accel/tools/mnist_float.npz
python3 accel/tools/quantize_export.py    # integer accuracy, writes 40 test vectors
python3 accel/tools/gen_directed.py       # 9 hand-built edge-case vectors
python3 accel/tools/check_ref.py          # checks the Python model against the 6 course vectors
python3 accel/tools/plot_digits.py        # digit pictures
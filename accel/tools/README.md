# Test-vector tools (Python, numpy; torch only for training)

Run everything from the repo root.

1. `python3 accel/tools/check_ref.py`      -- proves the NumPy model (`cnn_ref.py`) matches the instructors' goldens bit-for-bit
2. `python3 accel/tools/gen_directed.py`   -- all-ones weights, saturation, negative weights, sparse images -> `accel/vectors_extra/`
3. `sh accel/run.sh tb_top`                -- `tb_top` also runs every folder listed in `accel/vectors_extra/list.txt`
4. Real digits (needs `pip install torch torchvision`):
   `python3 accel/tools/train_mnist.py` then `python3 accel/tools/quantize_export.py`
   -> prints hardware-exact MNIST accuracy and writes `accel/vectors_mnist/`;
   `cp accel/vectors_mnist/list.txt accel/vectors_extra/list.txt` and rerun `tb_top`.

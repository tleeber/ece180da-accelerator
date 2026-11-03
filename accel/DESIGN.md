# DESIGN.md: CNN Accelerator (ECE 180DA, Fall 2026)

This file describes the whole accelerator: what it does, how it is organized, which file depends on which, and the exact data layouts and arithmetic. Keep it current. Update the **status checklist (section 12)** as each module passes its test, and add to the **assumptions and open questions (section 13)** as they come up.

**Sources of truth, in order:** the instructors' accelerator spec PDF, `OoOFinalProject-Files/common/accelerator_pkg.sv`, `common/cnn_ext_mem.sv`, `common/csr_accelerator_if.sv`, `tb/tb_accelerator.sv`, and the vectors in `tb/vectors/`. Everything in this file that is not stated there is marked **(assumption)**.

---

## 1. What this is

A fixed-function accelerator for one small MNIST digit classifier. Software writes three CSRs (where the image is, how long it is, then "go"). The accelerator reads a 28x28 image plus all weights and parameters from external memories, runs two convolution layers, two pooling layers and one fully connected layer, and produces 10 logits and the predicted digit in a 16-word result block. It then raises `done`.

## 2. Quick facts

| Item | Value |
|---|---|
| Input | 28x28x1, unsigned 8-bit (784 bytes) |
| conv1 | 5x5x1, 3 filters, stride 1, no padding -> 24x24x3 (43,200 MACs) |
| pool1 | max 2x2, stride 2 -> 12x12x3 |
| conv2 | 5x5x3, 3 filters, stride 1, no padding -> 8x8x3 (14,400 MACs) |
| pool2 | max 2x2, stride 2 -> 4x4x3 (48 values) |
| fc | 48 -> 10 signed 32-bit logits (480 MACs) |
| Output | 10 logits, predicted digit 0..9 |
| Total | 58,080 MACs, 780 int8 weights, 16 int32 biases (844 bytes) |
| Data types | pixels and activations unsigned 0..255, weights signed int8, biases and sums signed 32-bit |
| External memories (read only) | `IMG` 2048x8 (two 1024-byte slots), `WGT` 1024x8, `PARAM` 32x32 |
| Internal memories (ours) | `ACT_A` 2048 bytes, `ACT_B` 512 bytes, `RES` 16 words |

## 3. System context

```mermaid
flowchart LR
    CSR["CSR unit<br/>(backend team)"]
    subgraph ACC["accelerator_top (this project)"]
        CORE["layer engines<br/>and buffers"]
    end
    MEM["External memories<br/>IMG, WGT, PARAM<br/>(read only)"]
    DBG["acc_debug_if<br/>(result read-out, TBD)"]
    CSR -- "activate, memory_location, length" --> ACC
    ACC -- "done, error" --> CSR
    ACC -- "addresses" --> MEM
    MEM -- "read data" --> ACC
    ACC -- "result block" --> DBG
```

| Interface | Direction (for us) | Defined in | Notes |
|---|---|---|---|
| `csr_accelerator_if` (`modport accelerator`) | in: `activate`, `memory_location[31:0]`, `length[31:0]`; out: `done`, `error` | `common/csr_accelerator_if.sv` | `done` stays high until `activate` clears |
| `cnn_mem_if` | out: `img_addr`, `wgt_addr`, `par_addr`; in: `img_rdata`, `wgt_rdata`, `par_rdata` | **not in the course repo yet**; our stand-in is `stubs/cnn_mem_if.sv`, inferred from `common/cnn_ext_mem.sv` | no handshake: address in, data out |
| `acc_debug_if` | result read-out | **not in the course repo yet** | details TBD |
| `clk_i`, `rst_ni` | in | convention from `elastic_buffer.sv`, `pe_top.sv` | active-low reset |

## 4. Architecture

### 4.1 Overview

```
        CSR unit (backend)                    External memories (read only)
   activate, location, length | done, error      IMG      WGT      PARAM
                 |                  ^             ^ addr   ^ addr   ^ addr
                 v                  |             | data   | data   | data
   +-------------+------------------+-------------+--------+--------+--------+
   |                           accelerator_top                                |
   |   handshake FSM + layer sequencer + ACT_A / ACT_B / RES memories         |
   |                                                                          |
   |    conv_engine (x2)         pool_engine (x2)          fc_engine          |
   |      mac_lane                 (comparators)             mac_lane         |
   |      requant_unit                                                        |
   +--------------------------------------------------------------------------+
                                        |
                                        v   result block (16 words)
                                    acc_debug_if (TBD)
```

The design is one engine at a time: the top-level FSM starts one layer engine, waits for its `done_o` pulse, and starts the next. Each engine has the same shape: `start_i` and `done_o` are one-cycle pulses, plus read ports for its source (and weights and parameters where needed) and a write port for its destination. The top level multiplexes the shared memory ports by layer.

### 4.2 Module hierarchy and dependencies

```mermaid
flowchart TD
    TOP["accelerator_top<br/>handshake FSM, layer sequencer,<br/>ACT_A / ACT_B / RES memories"]
    C1["conv_engine (conv1)"]
    C2["conv_engine (conv2)"]
    P1["pool_engine (pool1)"]
    P2["pool_engine (pool2)"]
    FC["fc_engine"]
    MAC["mac_lane"]
    RQ["requant_unit"]
    TOP --> C1
    TOP --> P1
    TOP --> C2
    TOP --> P2
    TOP --> FC
    C1 --> MAC
    C1 --> RQ
    C2 --> MAC
    C2 --> RQ
    FC --> MAC
```

| Module | Responsibility | Depends on |
|---|---|---|
| `accelerator_top` | CSR handshake, job checks, layer sequencing, ACT/RES memories, port muxing, result block, `dbg_busy_o`, `dbg_cycles_o` | all engines |
| `conv_engine` | one conv layer: taps -> MAC -> bias, shift, ReLU, clamp -> write byte | `mac_lane`, `requant_unit` |
| `pool_engine` | 2x2 max pooling | none |
| `fc_engine` | 10 logits (48 MACs each), bias, argmax | `mac_lane` |
| `mac_lane` | unsigned pixel x signed weight, 32-bit accumulate | none |
| `requant_unit` | `sum + bias`, shift right, ReLU, clamp 255 (combinational) | none |

### 4.3 Data flow through the layers

```mermaid
flowchart LR
    IMG[("IMG<br/>28x28x1")] --> CONV1["conv1"] --> A1[("ACT_A<br/>24x24x3")] --> POOL1["pool1"] --> B1[("ACT_B<br/>12x12x3")] --> CONV2["conv2"] --> A2[("ACT_A<br/>8x8x3")] --> POOL2["pool2"] --> B2[("ACT_B<br/>4x4x3")] --> FC["fc + argmax"] --> RES[("RES<br/>logits, digit, MAGIC")]
    WGT[("WGT")] -.-> CONV1
    WGT -.-> CONV2
    WGT -.-> FC
    PAR[("PARAM<br/>shifts, biases")] -.-> CONV1
    PAR -.-> CONV2
    PAR -.-> FC
```

`ACT_A` and `ACT_B` are reused (ping-pong). After a complete job, `ACT_A` holds conv2's output and `ACT_B` holds pool2's output. The instructors' testbench relies on this for its layer-by-layer check.

| Layer | Engine parameters | Source | Destination |
|---|---|---|---|
| conv1 | `IN_W=28, IN_C=1, OUT_W=24, OUT_C=3, K=5, WGT_BASE=0x00, BIAS_WORD=4, SHIFT_WORD=2` | `IMG` at byte offset `memory_location` | `ACT_A` |
| pool1 | `IN_W=24, OUT_W=12, C=3` | `ACT_A` | `ACT_B` |
| conv2 | `IN_W=12, IN_C=3, OUT_W=8, OUT_C=3, K=5, WGT_BASE=0x80, BIAS_WORD=7, SHIFT_WORD=3` | `ACT_B` | `ACT_A` |
| pool2 | `IN_W=8, OUT_W=4, C=3` | `ACT_A` | `ACT_B` |
| fc | 48 inputs, 10 outputs, weights at `0x180`, bias words 10..19 | `ACT_B` | `RES` words 0..9 |

## 5. Memories and data layouts

All activation data is **channel-last**: element (y, x, channel) is at index `(y * width + x) * channels + channel`. The flatten order for the fully connected layer is the same.

**WGT (bytes, signed int8):**

| Region | Byte offset | Size | Order |
|---|---|---|---|
| conv1 | `0x000` | 75 | `[filter][row][col]` |
| conv2 | `0x080` | 225 | `[filter][row][col][input channel]` |
| fc | `0x180` | 480 | `[output][input 0..47]` |

**PARAM (32-bit words):**

| Word | Contents |
|---|---|
| 0 | MAGIC `0x434E4E01` |
| 1 | version = 1 |
| 2 | conv1 shift |
| 3 | conv2 shift |
| 4-6 | conv1 biases (signed 32-bit) |
| 7-9 | conv2 biases |
| 10-19 | fc biases |
| 20-31 | reserved, zero |

**RES (32-bit words):** words 0-9 logits (signed), word 10 predicted digit, word 11 MAGIC (written **last**, so a finished result is recognizable), words 12-15 zero.

**Index formulas** (verified against all six test vectors):

| Step | Source address | Weight address | Destination index |
|---|---|---|---|
| conv1 | `src_base + (oy+ky)*28 + (ox+kx)` | `oc*25 + ky*5 + kx` | `(oy*24 + ox)*3 + oc` |
| pool1 | `((2y+dy)*24 + (2x+dx))*3 + c` | none | `(y*12 + x)*3 + c` |
| conv2 | `((oy+ky)*12 + (ox+kx))*3 + ic` | `0x80 + ((oc*5+ky)*5+kx)*3 + ic` | `(oy*8 + ox)*3 + oc` |
| pool2 | `((2y+dy)*8 + (2x+dx))*3 + c` | none | `(y*4 + x)*3 + c` |
| fc | `i` (0..47) | `0x180 + o*48 + i` | logit `o` |

General conv form: source `src_base + ((oy+ky)*IN_W + (ox+kx))*IN_C + ic`, weight `WGT_BASE + ((oc*K + ky)*K + kx)*IN_C + ic`, destination `(oy*OUT_W + ox)*OUT_C + oc`.

## 6. Arithmetic (exact)

- **Convolution output:** `sum = SUM(pixel * weight) + bias` (32-bit signed). Then `value = sum >> shift` (arithmetic shift, **no rounding**), set negative to 0 (ReLU), clamp to 255. The pixel is **unsigned**: zero-extend to 9 bits signed before multiplying by the signed weight.
- **Pooling:** the maximum of each non-overlapping 2x2 block.
- **Fully connected:** `logit = SUM(activation * weight) + bias`, **no shift and no clamp**.
- **Digit:** the index of the largest logit. On ties the lowest index wins **(assumption)**.
- A product fits in 16 bits (255 x -128 = -32,640). A 32-bit accumulator never overflows for this network.

## 7. Control

### 7.1 Top-level FSM

```mermaid
stateDiagram-v2
    [*] --> IDLE
    IDLE --> CHECK: activate high and not blocked
    CHECK --> ERR_DONE: bad length or offset
    CHECK --> CLEAR_RES: checks pass
    CLEAR_RES --> CONV1
    CONV1 --> POOL1
    POOL1 --> CONV2
    CONV2 --> POOL2
    POOL2 --> FC
    FC --> WRITE_RES
    WRITE_RES --> DONE
    DONE --> IDLE: activate low
    ERR_DONE --> IDLE: activate low
```

### 7.2 CSR handshake rules

1. `activate` rises. The accelerator starts **only from IDLE**, and copies `memory_location` and `length` at that moment.
2. When the work finishes it raises `done` (and `error` too in `ERR_DONE`).
3. The CSR unit sees `done` and drops `activate`.
4. The accelerator drops `done` (and `error`) and returns to IDLE.
5. `done` must stay high while `activate` is still high. It must clear after `activate` drops.
6. **Never start a new job just because `activate` is still high after `done`.**
7. Reset (`rst_ni` low) returns to IDLE with `done`, `error` and busy low, even in the middle of a job.
8. `dbg_busy_o` is high from start until `done`. `dbg_cycles_o` holds the cycle count of the last job.

### 7.3 Error policy

| Condition | Result |
|---|---|
| `length != 784` | `ERR_DONE`: raise `error` and `done`, do no compute (the instructors' testbench tests length 123) |
| `memory_location + 784 > 2048` | same **(assumption)** |
| bad MAGIC or version in `PARAM` | same, optional **(assumption)** |

## 8. Timing and performance

- **Memory reads return data in the same cycle** as the address (the default `cnn_ext_mem` behavior, `REGISTERED_READ=0`). `ACT_A`, `ACT_B` and `RES` behave the same way. Supporting a memory that returns data one cycle later is a planned extension, not v1.
- **`mac_lane` timing:** a tap presented in cycle `t` is registered at the end of `t`, multiplied and added in `t+1`, and visible in `acc_o` from `t+2`. `sum_valid_o` pulses in `t+2` if that tap had `last_i = 1`.
- **v1 does not overlap outputs:** after the last tap of an output, wait for the finished sum, write the byte, then start the next output (about 3 extra cycles per output).

| Layer | MACs | Estimated cycles (v1) |
|---|---|---|
| conv1 | 43,200 | about 48,000 (1,728 outputs x (25 taps + about 3)) |
| pool1 | 0 | about 1,700 (432 outputs x 4 reads) |
| conv2 | 14,400 | about 15,000 (192 outputs x (75 + about 3)) |
| pool2 | 0 | about 200 |
| fc | 480 | about 500 |
| **Total** | **58,080** | **about 65,000 to 70,000** |

The instructors' testbench allows 2,000,000 cycles per job, so v1 is well inside the limit.

**Upgrade path (only after everything else passes):** weight buffers plus 3 MAC lanes, one per filter (about 3x faster, roughly 21,000 cycles), overlapping the next output's taps with the drain, and support for registered-read memories.

## 9. File map and dependencies

| File | Role | Depends on | Tested by |
|---|---|---|---|
| `rtl/requant_unit.sv` | bias, shift, ReLU, clamp | none | `tb/tb_requant.sv` |
| `rtl/mac_lane.sv` | multiply-accumulate lane | none | `tb/tb_mac_lane.sv` |
| `rtl/conv_engine.sv` | convolution layer | `mac_lane`, `requant_unit` | `tb/tb_conv1.sv`, `tb/tb_conv2.sv` |
| `rtl/pool_engine.sv` | max pooling | none | `tb/tb_pool.sv` |
| `rtl/fc_engine.sv` | fully connected layer and argmax | `mac_lane` | `tb/tb_fc.sv` |
| `rtl/accelerator_top.sv` | top level | all engines | `tb/tb_handshake.sv`, `tb/tb_top.sv` |
| `stubs/cnn_mem_if.sv` | **temporary** stand-in for the missing interface | none | `tb/tb_hello.sv` |
| `stubs/accelerator_cnn_pkg.sv` | **temporary** re-export of `accelerator_pkg` (instructors' files import this name) | `accelerator_pkg` | `tb/tb_hello.sv` |
| `run.sh` | compile and run one testbench with Verilator | none | n/a |
| `notes/cdr_notes.md` | CDR status, bugs, cycle counts | none | n/a |

**Compile order** (handled by `run.sh`): `common/accelerator_pkg.sv`, `stubs/accelerator_cnn_pkg.sv`, `stubs/cnn_mem_if.sv`, `common/csr_accelerator_if.sv`, `common/cnn_ext_mem.sv`, all of `rtl/*.sv`, then the testbench.

**Do not edit anything in `OoOFinalProject-Files/`.** Put stand-ins in `stubs/`. When the instructors push the real `cnn_mem_if` and package, delete the matching stand-ins.

## 10. Building and running

From the **repository root**:

```
sh accel/run.sh tb_hello        # sanity check (should print "hello world OK")
sh accel/run.sh tb_requant      # unit test
sh accel/run.sh tb_mac_lane     # unit test
sh accel/run.sh tb_conv1        # conv1 against golden_a1.hex, all six vectors
```

The testbench file must be `accel/tb/<name>.sv` and its top module must have the same name. Fix any warnings the script prints for files in `rtl/`, especially latches and blocking assignments in clocked blocks.

## 11. Verification plan

| Test | What it proves | Compared against |
|---|---|---|
| `tb_requant` | negative, 255, 256, huge, shifts 4 to 8 | behavioral model in the testbench |
| `tb_mac_lane` | unsigned x signed, `first`/`last`, timing | behavioral sum |
| `tb_conv1` | conv1 output | `golden_a1.hex` (1728) |
| `tb_pool` | pool1, pool2 | `golden_p1.hex` (432), `golden_p2.hex` (48) |
| `tb_conv2` | conv2 output, using `golden_p1.hex` as input | `golden_a2.hex` (192) |
| `tb_fc` | logits and digit | `expected.hex` words 0-10 |
| `tb_handshake` | done held and cleared, repeat, bad length, reset mid-job, no restart | the rules in 7.2 |
| `tb_top` | whole job on all six vectors, result block | `expected.hex` (16 words) |
| later | the same tests with a memory that returns data one cycle late | all of the above |

The six vectors are `v0_box`, `v1_ramp`, `v2_random`, `v3_zeros`, `v4_ones`, `v5_offset` (image at offset `0x400`). `v3_zeros` and `v4_ones` exercise saturation and the zero cases.

**Common bugs:** signed pixels; a rounding offset before the shift; channel-first indexing; a wrong `first` flag carrying the previous sum into the next output; reading the shift or bias from the wrong `PARAM` word; restarting a job because `activate` is still high.

## 12. Status

- [x] Repo, simulator and hello-world test working
- [x] conv1 test harness ready (`tb_conv1.sv`)
- [ ] `requant_unit` passes `tb_requant`
- [ ] `mac_lane` passes `tb_mac_lane`
- [ ] `conv_engine` matches `golden_a1` (conv1) on all six vectors
- [ ] `accelerator_top` handshake passes `tb_handshake`
- [ ] `pool_engine` matches `golden_p1` and `golden_p2`
- [ ] `conv_engine` matches `golden_a2` (conv2)
- [ ] `fc_engine` matches `expected.hex`
- [ ] Whole job passes `tb_top` on all six vectors
- [ ] Instructors' `tb_accelerator.sv` runs against our design (needs the missing instructor files)

## 13. Assumptions and open questions

**Assumptions** (check each against the instructors' answers):

1. External and internal memory reads return data the same cycle.
2. `cnn_mem_if` has the signals and widths inferred from `cnn_ext_mem.sv`, and `accelerator_cnn_pkg` equals `accelerator_pkg`. Both are stand-ins.
3. `memory_location` is a byte offset into `IMG` (the instructors' testbench uses `0x000` and `0x400`), and `length` must equal 784.
4. `memory_location + 784 > 2048` is an error.
5. Argmax ties go to the lowest index.
6. `activate` may be a held level (the instructors' testbench) or a one-cycle pulse (a PDR note). The design starts once from IDLE and ignores `activate` while busy.
7. The `RES` memory is cleared at the start of a job so a stale MAGIC word never looks like a valid result.

**Open questions for the instructors:**

1. The repo lacks the files `tb_accelerator.sv` uses (`cnn_mem_if` (the PDF says `acc_load_if.sv`), `acc_debug_if`, `acc_check.svh`, `cnn_golden_model`, `build.sh`, `accelerator_ref`), and the package name differs (`accelerator_cnn_pkg` vs `accelerator_pkg`). When will they be pushed?
2. Is `activate` held until `done`, or a one-cycle pulse? If a pulse, how long must `done` stay high?
3. What does `acc_debug_if` look like, and when is the result block read?
4. Which errors must raise `error` (only length 123 is tested)?
5. Will final tests use same-cycle or registered memory reads? Is `IMG` one read port or two?
6. Is there a cycle-count target or an FPGA device to size for?

## 14. Glossary

| Term | Meaning |
|---|---|
| CSR | Control and Status Register: a numbered register software reads and writes with special instructions. Here, three of them (`0x7c0` to `0x7c2`) control the accelerator |
| MAC | Multiply-ACcumulate: `total = total + a * b` |
| ReLU | `max(x, 0)`: negatives become 0 |
| Requantize | Turn a wide sum back into an 8-bit activation: add bias, shift right, ReLU, clamp |
| Channel-last | Data layout where all channels of one (y, x) position are adjacent in memory |
| Golden file | A hex file with the correct expected output for a layer, from the instructors' reference model |
| Vector | One complete test case: image, weights, parameters, and expected outputs |
| Stand-in | A temporary file of ours that replaces an instructor file that has not been published yet |

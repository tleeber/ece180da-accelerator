# cdr_notes.md: CDR working notes

Purpose: one place to collect what we will say at CDR (Thursday). Update it as you work, so the talk writes itself. Keep every entry factual: the instructors value honesty about gaps.

## What changed since PDR
- Weights are read from the external weight memory (not hardcoded)
- Input is 28x28x1 unsigned, network is conv1 -> pool1 -> conv2 -> pool2 -> fc -> argmax
- Results are a 16-word block (10 logits, digit, MAGIC); `data_memory_if` is no longer used
- Post-processing is bias, shift, ReLU, clamp to 255 (not clamp to 127)
- PE count is now a speed and resource decision, not a "fill one memory word" decision

## Status (copy from DESIGN.md section 12)
| Module | State (not started / in progress / passing) | Test | Notes |
|---|---|---|---|
| requant_unit | | tb_requant | |
| mac_lane | | tb_mac_lane | |
| conv_engine (conv1) | | tb_conv1 | |
| accelerator_top (handshake) | | tb_handshake | |
| pool_engine | | tb_pool | |
| conv_engine (conv2) | | tb_conv2 | |
| fc_engine | | tb_fc | |
| full job | | tb_top | |

## Cycle counts (from the testbenches)
| Vector | Cycles |
|---|---|
| | |

## Bugs found and fixed
-

## Known issues and limitations
-

## Risks
- Instructor files still missing (`cnn_mem_if`, `acc_debug_if`, ...), so we use stand-ins
- Memory read latency in the final tests (v1 assumes same-cycle reads)
- Single MAC lane is slow (about 65,000 cycles per job)

## Questions for the instructors
- See DESIGN.md section 13

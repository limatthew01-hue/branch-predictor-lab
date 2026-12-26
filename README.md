# Branch Predictor Lab (Simulation & Zybo Z7-20 Hardware Accelerator)

Microarchitecture study AND **synthesizable Zybo Z7-20 FPGA hardware branch-predictor evaluator** comparing `Static Not-Taken`, `One-bit BHT`, `Two-bit BHT`, and `Gshare` predictors across identical synthetic traces — matching software simulation and physical `xc7z020clg400-1` silicon at **`125.14–125.28 MHz` (`124.4–125.3 Mpred/s`)**.

![Branch Predictor Physical Silicon Benchmarks on Zybo Z7-20](results/hardware_benchmarks.png)

## Verification Scope & Honesty Boundary

- **Software model (`src/predictors.py`):** Pure Python trace-driven predictor sweep over synthetic 4-byte-aligned branch streams (`example_trace.csv` + 80-case suite), `19/19` unit tests passed.
- **Physical Zybo Z7-20 FPGA validation (`openXC7` bitstream `bp_top.bit`):** Synthesizable RTL implementation ([`rtl/bp_core.v`](rtl/bp_core.v) + [`rtl/bp_top.v`](rtl/bp_top.v)) executes all 4 predictors in parallel on `RAMB36E1`-backed branch traces at **1 branch evaluation per clock cycle (`125 Mpred/s` peak)**. Verified across `12` hardware sweeps × `3` bitstream reloads (**`48/48` checks passed**), reproducing exact misprediction counts AND order-sensitive per-branch `CRC-32` (`pred_crc`) against `src/predictors.py`.
- **Scope limits:** Traces are uploaded from the host over JTAG (`USER1`) into on-chip `2048×32` trace BRAM (up to `4,096` packed branch events per batch). This does **not** run inside a RISC-V BOOM pipeline, predict branch target addresses (`BTB`), or measure CPU CPI/speedup.
- **Toolchain note:** `openXC7` (`yosys` + `nextpnr-xilinx` + `prjxray`) closed timing at **`148.61 MHz`** (`0` warnings/`0` errors) and built `bp_top.bit`. Batch Vivado Tcl (`scripts/build_vivado.tcl`) and Digilent constraints (`constraints/zybo-z7.xdc`) are provided for x86-64 Vivado hosts.

## Hardware Architecture

```mermaid
flowchart LR
    HOST["Host Python Validator\n(Upload 4096 packed events)"] -->|JTAG USER1 0x02| BR["jtag_reg_bridge.v\nCRC-8/SMBUS 0x07\nFW_ID = 0x5A425031"]
    BR -->|Write trace words| BRAM["2048x32 RAMB36E1\nTrace Memory\n(2 events/word, max 4096)"]
    BR -->|cfg: entries 4..256,\nwarm-up, clear, start| CTRL["Control FSM &\n256-Cycle BHT Clear"]
    CTRL -->|"1 branch / clock @ 125 MHz"| CORE["bp_core.v (4 Parallel Predictors\nLUTRAM 256-Entry Tables)"]
    BRAM -->|"{pc_word, taken}"| CORE
    CORE --> STAT["Static NT Miss Counter"]
    CORE --> B1["One-Bit BHT Miss Counter"]
    CORE --> B2["Two-Bit BHT Miss Counter"]
    CORE --> GS["Gshare (PC ^ GHR) Miss Counter"]
    CORE --> CRC["Order-Sensitive CRC-32\n(pred_crc)"]
    STAT & B1 & B2 & GS & CRC --> BR
```

## Software & Hardware Usage

### 1. Python Simulation & Unit Tests

```sh
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
python src/generate_trace.py
python src/benchmark.py --out results
python src/benchmark.py --suite --out results/suite
make test      # 19 Python unit tests
```

### 2. RTL Vector Verification (Icarus Verilog)

```sh
make sim
```

Runs [`scripts/gen_bp_vectors.py`](scripts/gen_bp_vectors.py) and [`sim/tb_bp.v`](sim/tb_bp.v) across all `12` hardware trace configurations (`4` sizes on `example_trace.csv` + `loop`, `alternating`, `correlated`, `aliasing`, `random` @ `64` entries + `aliasing_sweep` `4/16/256`), verifying exact miss counts and `CRC-32` against Python (`ALL BRANCH PREDICTOR HARDWARE RTL CHECKS PASSED (12 cases)`).

### 3. FPGA Bitstream Build & Live Hardware Validation

**openXC7 (macOS / Linux):**

```sh
python ../../scripts/build_openxc7.py \
  --top bp_top \
  --xdc constraints/zybo-z7-openxc7.xdc \
  --out-dir build/openxc7 \
  --sources rtl/bp_core.v rtl/jtag_reg_bridge.v rtl/bp_top.v
```

**AMD Vivado (x86-64 Vivado workstation):**

```sh
vivado -mode batch -source scripts/build_vivado.tcl -tclargs xc7z020clg400-1
```

**Physical Zybo Z7-20 Validation (`JP5 = JTAG`, `JP6 = USB`, Micro-USB on `J12`):**

From the lab root:

```sh
python hw_validate.py --projects branch-predictor-lab
```

## Resource Utilization & Static Timing (openXC7 `nextpnr-xilinx`)

Device: `xc7z020clg400-1` · Summary: [`results/openxc7_build_summary.json`](results/openxc7_build_summary.json) · Critical paths: [`results/openxc7_timing_report.txt`](results/openxc7_timing_report.txt)

| Resource | Used | Available | Utilization |
| --- | ---: | ---: | ---: |
| Slice LUTs (`SLICE_LUTX`, incl. distributed BHT RAM) | 1,187 | 53,200 | 2.23% |
| Slice Flip-Flops (`SLICE_FFX`) | 898 | 106,400 | 0.84% |
| Carry Chains (`CARRY4`) | 105 | 13,300 | 0.79% |
| Block RAMs (`RAMB36E1`, trace memory) | 2 | 140 | 1.43% |
| I/O Pads (`PAD`) | 12 | 125 | 9.60% |

| Clock Domain | Target | Achieved Fmax | Critical Path | WNS | Status |
| --- | ---: | ---: | --- | ---: | --- |
| `u_core.clk` (`sysclk` 125 MHz) | 125.00 MHz (8.00 ns) | **148.61 MHz** (6.73 ns) | 1.12 ns logic + 5.60 ns routing | **+1.271 ns** | **PASS** |
| `u_jtag.bscan_tck` (`USER1`) | 10.00 MHz (100.00 ns) | **566.25 MHz** (1.77 ns) | 0.57 ns logic + 1.19 ns routing | **+98.23 ns** | **PASS** |

## Physical Hardware Results vs. Python Model (`12` FPGA Sweeps × `3` Reloads = `48/48` Pass)

Raw hardware log: [`results/hardware_validation.txt`](results/hardware_validation.txt) · Benchmark CSV: [`results/hardware_benchmark.csv`](results/hardware_benchmark.csv) · Software suite report: [`results/suite/report.md`](results/suite/report.md)

| Workload | Entries | Measured Branches | Static Misses | One-bit Misses | Two-bit Misses | Gshare Misses | HW `pred_crc` | Throughput |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- | ---: |
| `example_trace` | 16 | 144 | 108 (25.0%) | 61 (57.6%) | 49 (66.0%) | 38 (73.6%) | `0x19d4475d` | 124.4 Mpred/s |
| `loop` | 64 | 3,840 | 3,720 (3.1%) | 240 (93.8%) | 120 (96.9%) | 120 (96.9%) | `0x0cc93b97` | 125.3 Mpred/s |
| `alternating` | 64 | 3,840 | 1,920 (50.0%) | 3,840 (0.0%) | 1,920 (50.0%) | **0 (100.0%)** | `0x68c54ee0` | 125.3 Mpred/s |
| `correlated` | 64 | 3,840 | 1,820 (52.6%) | 1,864 (51.5%) | 1,902 (50.5%) | **1,002 (73.9%)** | `0x698e26f3` | 125.3 Mpred/s |
| `aliasing` (`0x1000/0x1040`) | 4 / 16 | 3,840 | 1,920 (50.0%) | 3,840 (0.0%) | 3,840 (0.0%) | 0 (100.0%) | `0x2be2c540` | 125.3 Mpred/s |
| `aliasing` (`0x1000/0x1040`) | 64 / 256 | 3,840 | 1,920 (50.0%) | **0 (100.0%)** | **0 (100.0%)** | **0 (100.0%)** | `0x1e67dfe0` | 125.3 Mpred/s |
| `random` (control) | 64 | 3,840 | 1,879 (51.1%) | 1,874 (51.2%) | 1,918 (50.1%) | 1,975 (48.6%) | `0xc1224995` | 125.3 Mpred/s |

*(Every miss count AND 32-bit prediction stream `CRC-32` matched Python `src/predictors.py` 100% identically across all `12` sweeps and `3` independent Zybo Z7-20 bitstream reloads.)*

## Known Limitations

1. Evaluates direction prediction on uploaded synthetic traces (`<= 4,096` events/batch) rather than live instruction streams inside a softcore or RISC-V BOOM processor.
2. Uses LUTRAM (`(* ram_style = "distributed" *)`) for single-cycle 4-table BHT updates (`0`-cycle read latency); scaling beyond `256`–`1024` entries or multi-ported pipelined fetch requires synchronous BRAM banking and forwarding on read-after-write hazards.
3. Vivado `utilization.rpt`, `timing.rpt`, and `report_power` are scripted in [`scripts/build_vivado.tcl`](scripts/build_vivado.tcl) but remain unexecuted on macOS.

## Interview Preparation Questions & Answers

1. **How does `bp_core.v` achieve 1 branch prediction + update per clock cycle (`148.61 MHz` Fmax) for all 4 predictors simultaneously?**
   The `256`-entry tables (`one_bit_mem`, `two_bit_mem`, `gshare_mem`) use distributed LUTRAM (`(* ram_style = "distributed" *)`) so reads (`mem[idx]`) are combinational within the same cycle the next instruction arrives, and updates commit cleanly on `posedge clk` without BRAM read-after-write stall cycles. Clearing between runs takes a deterministic 256-cycle init state machine (`clear_req`) rather than an expensive 256-FF parallel reset fanout.
2. **In Gshare, why must training use the *pre-update* global history register (`GHR`) rather than shifting `taken` in first?**
   Prediction looks up `PHT[pc_idx ^ GHR_before]`. Training must strengthen or weaken that exact entry before updating `GHR_after = ((GHR_before << 1) | taken) & mask`, otherwise updates would corrupt an unrelated history index (`test_gshare_trains_pre_update_index`).
3. **Why did Two-Bit BHT miss 100% of branches on the synthetic `alternating` case at `4`/`16` entries in `aliasing_sweep`, while Gshare hit 100%?**
   When `0x1000` (always taken) and `0x1040` (always not-taken) collide in the lower PC bits (`bits [5:2]` at `N=4, 16`), 1-bit and 2-bit bimodal predictors share one counter and ping-pong or saturate opposite to the next interleaved outcome. Gshare XORs global history (`last=1` vs `last=0`) with the PC index, separating the two alternating execution contexts cleanly even inside tiny tables.
4. **Why verify an order-sensitive `CRC-32` over per-branch predictions in addition to total miss counts?**
   Two wrong transitions canceling out (one extra false-taken + one extra false-not-taken) can produce identical total misprediction counts. Accumulating every clock's prediction vector into a hardware `CRC-32` (`pred_crc`) proves cycle-for-cycle behavioral bit-exactness across all `4,096` branches between Verilog RTL, Zybo Z7-20 silicon, and the Python reference model.

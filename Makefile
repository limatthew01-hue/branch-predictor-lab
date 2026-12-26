PYTHON ?= python3
IVERILOG ?= iverilog
VVP ?= vvp

.PHONY: test run sim
test:
	$(PYTHON) -m unittest discover -s tests -v

run:
	$(PYTHON) src/generate_trace.py
	$(PYTHON) src/benchmark.py --out results
	$(PYTHON) src/benchmark.py --suite --out results/suite

sim:
	mkdir -p build
	$(PYTHON) scripts/gen_bp_vectors.py
	$(IVERILOG) -g2012 -Wall -s tb_bp -s tb_jtag_drv -o build/tb_bp rtl/*.v sim/sim_bscane2.v sim/tb_bp.v
	$(VVP) build/tb_bp

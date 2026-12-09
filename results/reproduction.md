# Branch predictor benchmark reproduction

December 8, 2026 · Python 3.12.16 · Input source revision
`73e0e53a62a8d7e0217d2cced30d3d782999aeb9`.

```sh
python -m pip install -r requirements.txt
make test run
```

The 19 unit tests passed. The original 144-event synthetic trace reproduced
49 misses for the two-bit BHT and 38 for gshare. The five-workload sweep
regenerated all 80 cases (four predictors × four table sizes × five
workloads). Across 3,840 scored branches on the correlated trace after a
256-branch warm-up, the 64-entry gshare predictor reached 73.91% accuracy
versus 50.47% for the 64-entry two-bit BHT, a 23.44 percentage-point
difference. On the independent random trace, gshare reached 48.57% and the
two-bit BHT reached 50.05%.

- [Original trace counts](summary.csv)
- [Workload sweep counts](suite/summary.csv)
- [Seed, warm-up, and methodology](suite/report.md)

Input traces are synthetic. Equal entry counts are not equal hardware bit
budgets. The runs measure predictor accuracy independently of any processor
implementation.

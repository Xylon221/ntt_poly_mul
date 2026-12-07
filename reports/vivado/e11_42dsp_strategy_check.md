# E11 Final 42-DSP Timing Robustness

Bounded implementation check for the paper's final N=8192, WIDTH=64, 42-DSP core on KC705 at a 5.000 ns constraint. Vivado 2019.2 implementation directives are used; this is not described as a random-seed experiment.

| Place strategy | WNS (ns) | Fmax estimate (MHz) | 200 MHz | LUT | FF | BRAM36 | DSP48 |
|:---|---:|---:|:---:|---:|---:|---:|---:|
| Explore | +0.132 | 205.42 | PASS | 5,405 | 7,020 | 32 | 42 |
| ExtraTimingOpt | +0.127 | 205.21 | PASS | 5,421 | 7,020 | 32 | 42 |
| EarlyBlockPlacement | +0.006 | 200.24 | PASS | 5,410 | 7,020 | 32 | 42 |

## Summary

- 200 MHz closures: 3/3
- WNS min/mean/max: +0.006 / +0.088 / +0.132 ns
- Fmax values are routed timing estimates, not measured board clocks.
- This three-strategy check is the planned stopping point; no broad strategy sweep is required.

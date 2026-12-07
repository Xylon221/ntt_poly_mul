# E9 42-DSP TFG-R2/4 Pareto Point

Both rows use N=8192, WIDTH=64, Vivado 2019.2, KC705
`xc7k325tffg900-2`, and a 5.000 ns clock constraint. The 42-DSP variant routes
online-TFG, butterfly, pointwise, and post-scale requests through one
Montgomery pipeline using request arbitration and two-bit result-owner tags.

| Architecture | LUT | FF | BRAM36 | DSP48 | WNS (ns) | Cycles | Latency (ms) | Vectorless total/dynamic (W) | Energy (mJ/op) |
|:---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| TFG-R2/4, dedicated TFG MM | 6,954 | 10,249 | 32 | 84 | +0.312 | 4,188,844 | 20.944 | 0.559/0.399 | 11.708 |
| TFG-R2/4, shared TFG MM | 5,405 | 7,020 | 32 | 42 | +0.132 | 4,188,844 | 20.944 | 0.476/0.316 | 9.968 |

Relative to the 84-DSP design, the shared-TFG variant reduces DSP48 by 50.0%,
LUT by 22.3%, FF by 31.5%, and the vectorless dynamic-power estimate by 20.8%.
BRAM and complete-operation cycles are unchanged, and routed timing still
passes 200 MHz.

Coefficient-checked RTL regression passes at N=16, N=1024, and N=8192. The
N=8192 run checks all 8,192 outputs and 330,410 accepted shared-pipeline
requests/returns with no owner or memory assertions failing.

Power and energy are post-route vectorless estimates, not SAIF-annotated or
board measurements. This result establishes implementation feasibility and a
resource Pareto point; activity-annotated comparison remains required.

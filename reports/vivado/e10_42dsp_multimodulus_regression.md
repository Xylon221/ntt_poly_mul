# E10 Final 42-DSP Multi-Modulus RTL Regression

All cases enable 2N storage, activity gating, R2/4 forward scheduling, data-MM sharing, and TFG-MM sharing. Thus TFG, butterfly, pointwise, and post-scale use the final single global Montgomery pipeline. Every output coefficient is compared with the independent Python model; N=1024 is also checked against naive negacyclic convolution.

| N | Width | Moduli | Seeds/modulus | Result | Cycles/case |
|---:|---:|---:|---:|:---|---:|
| 1024 | 16 | 3 | 3 | 9/9 PASS | 213,676 |
| 8192 | 64 | 3 | 2 | 6/6 PASS | 4,188,844 |

## Aggregate Coverage

- RTL cases: 15 (15 PASS)
- Output coefficients compared: 58,368
- Global shared-pipeline requests/outputs checked: 2,278,902/2,278,902
- Pointwise in-place overwrites checked: 58,368
- Owner routing, request/output balance, 2N write bounds, and overwrite assertions passed in every complete trace.

## Modulus Matrix

- N=1024: Q=12289, 40961, 59393
- N=8192: Q=1152921504606683137, 1152921504606748673, 1152921504606830593

These are bounded full-operation RTL regressions with dynamic assertions, not an unbounded formal proof. This closes the final 42-DSP architecture's multi-modulus evidence gap; it adds no new architecture or performance claim.

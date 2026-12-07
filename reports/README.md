# 综合、实现和仿真报告

| 目录 | 设计与设置 | 报告口径 |
|---|---|---|
| `vivado/final_rns/` | `rns_polymul_top`，N=8192，W=64，NUM_PRIMES=3，共享 TFG 乘法器 | 本次整理时用 Vivado 2019.2 在 XC7K325T 上重跑的 5 ns OOC 综合。综合资源 8,955 LUT、14,664 FF、224 BRAM36、42 DSP48。综合网表估计 WNS +0.575 ns。 |
| `vivado/vivado_e9_42dsp/`、`vivado/vivado_e11_42dsp/` | `mont_ntt_top_tfg_r24`，N=8192，W=64，`SHARE_TFG_MM=1` | 历史单模数核心，分别保留 Explore 和另外两种布局布线策略。Explore 的布线后报告为 5,405 LUT、7,020 FF、32 BRAM36、42 DSP48、WNS +0.132 ns。功耗使用无向量估计。 |
| `dc/raw/`、`dc/activity/` | `mont_ntt_top_tfg_r24_logic`，N=8192，W=64，`SHARE_TFG_MM=0`，SMIC40 RVT 最慢角，5 ns | 历史单模数逻辑综合。排除外部 1,048,576 bit 系数 RAM 和其读寄存器，RAM 边界使用 0.5 ns 接口预算。保留无向量与活动标注报告。 |

Vivado 和 DC 的历史数字对应不同顶层或参数。DC 的 setup slack 为 +0.0001 ns，hold slack 为 +0.1219 ns，报告另外记录 12 条最大转换时间违例。现有 DC 数据的范围是单模数逻辑综合和布局前估算，完整 RNS 顶层尚无 DC 结果。

`dc/source_manifest.json` 和 `dc/blackbox_source_manifest.json` 是归档实验的清单。当前仓库的 DC Tcl 调整了工艺库和源码路径，逻辑视图与 SDC 按归档保留。`SHA256SUMS` 对应本仓库交付文件。

`verification/` 保存三模数 Icarus 回归原始输出。N=16 验证 48 个系数和随后的一次单模数重启，N=8192 验证 24,576 个系数。

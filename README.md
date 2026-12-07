# NTT 多项式乘法器

面向 CKKS 等同态加密应用的**负循环多项式乘法 RTL**，以数论变换（NTT）实现。给定两个多项式的剩余数系统（RNS）残基，硬件逐模数计算 $C_i=A_iB_i\bmod (x^N+1,\ q_i)$，输出各模数下的结果系数。默认配置为 **8192 点、64 位数据通路、最多 3 个 RNS 模数**。工程包含可综合 RTL、向量生成器、自检仿真和综合报告。

## 架构概要

```text
主机写入 A、B 的 RNS 残基与各模数参数
  └─ RNS 调度器逐模数复用同一个 Montgomery 多项式乘法核
       └─ 输入预旋 → A、B 正向 NTT → 逐点乘 → 逆 NTT → 归一化与后旋
  └─ 主机读回各模数下的结果系数
```

| 设计 | 实现 |
|---|---|
| **前向 R2/4 层合并** | 正向 NTT 将相邻两个 radix-2 层合成一个宏阶段，四系数中间结果留在局部寄存器中，减少层间存储访问。逆 NTT 使用 radix-2 调度。 |
| **在线旋转因子生成（TFG）** | 依据每层种子和步进常量在 Montgomery 域递推旋转因子。最终 RNS 配置让 TFG、蝶形、逐点乘和缩放共用一条 Montgomery 乘法流水线，并对存储读口和乘法流水线使用活动门控。 |
| **3N → 2N 系数存储** | 逐点乘读完对应的频域系数后，将乘积写回 A 缓冲区，逆变换和后缩放原位执行。单模数核心只占用两个 N 系数缓冲区。RNS 顶层另有用于主机读写的操作数和结果缓存。 |
| **运行时多模数调度** | 主机为每个模数配置 Montgomery 常量和 TFG 参数，通过 `active_primes` 选择本次计算的模数个数。模数间串行处理并共享计算核心。 |

## 验证与综合结果

- **RTL 全系数回归**覆盖 8192 点、64 位通路和三个 60 位素数，逐项比对 **24,576 个结果系数**，全部通过。仿真同时检查共享乘法器的请求与返回计数，以及逐点乘的原位写回。 [回归记录](reports/verification/rns_n8192_iverilog.txt)
- **历史单模数核心**的完整多项式乘法为 **4,188,844 个核心周期**，包括两次正变换、点乘、逆变换和预后处理。此计数以核心启动和完成为边界。 [周期与资源记录](reports/vivado/e9_42dsp_pareto.md)

| 实验范围 | 工具与条件 | 主要结果 |
|---|---|---|
| 完整三模数 RNS 顶层 | Vivado 2019.2，XC7K325T，5 ns OOC 综合 | 8,955 LUT、14,664 FF、224 BRAM36、42 DSP48。综合网表估计 WNS **+0.575 ns**。 [综合报告](reports/vivado/final_rns/) |
| 单模数共享 TFG 核心 | Vivado 2019.2，XC7K325T，5 ns 布线后 | 5,405 LUT、7,020 FF、32 BRAM36、42 DSP48，WNS **+0.132 ns**。 [实现报告](reports/vivado/vivado_e9_42dsp/) |
| 单模数逻辑核，独立 TFG 乘法器 | Design Compiler，SMIC 40 nm，SS / 1.08 V / 125°C，5 ns | 系数 SRAM 按黑盒建模。逻辑 setup slack **+0.0001 ns**。 [DC 报告](reports/dc/) |

各实验的顶层、参数和时序口径见[报告索引](reports/README.md)。

## 代码入口

| 位置 | 内容 |
|---|---|
| [`rtl/src/top/rns_polymul_top.v`](rtl/src/top/rns_polymul_top.v) | 系统顶层，包含主机接口、各模数的参数与数据调度 |
| [`rtl/src/ntt/mont_ntt_top_tfg_r24.v`](rtl/src/ntt/mont_ntt_top_tfg_r24.v) | 单模数 NTT 多项式乘法核 |
| [`rtl/src/core/`](rtl/src/core/) | Montgomery 乘法、蝶形运算和旋转因子生成 |
| [`rtl/scripts/`](rtl/scripts/) 与 [`rtl/tb/`](rtl/tb/) | 测试向量、参考模型、回归脚本和自检测试平台 |
| [`rtl/synth/`](rtl/synth/) 与 [`reports/`](reports/) | Vivado、DC 综合脚本与原始报告 |

主机先通过 `cfg_*` 和 `op_*` 写入参数及两个操作数，再在 `start` 脉冲时给出 `active_primes`。计算完成后，按 `rd_prime_idx` 和 `rd_coeff_idx` 读回系数。配置地址与激励示例见[顶层端口注释](rtl/src/top/rns_polymul_top.v)和[测试平台](rtl/tb/top/tb_final_rns.v)。

## 快速复现

在 Ubuntu 或 WSL 中运行以下命令。快速仿真用 16 点朴素负循环卷积验证三个模数，并检查同一实例的再次启动。完整仿真使用 8192 点 Python 参考模型。

```bash
sudo apt-get install -y git iverilog python3 python3-sympy
git clone https://github.com/Xylon221/ntt_poly_mul.git
cd ntt_poly_mul
python3 rtl/scripts/run_final_rns.py
python3 rtl/scripts/run_final_rns.py --full
sha256sum -c reports/SHA256SUMS
```

使用 Vivado 2019.2 对 RNS 顶层进行独立综合，报告输出至 `runs/vivado_final_rns/`。

```bash
vivado -mode batch -source rtl/synth/vivado/synth_final_rns.tcl
```

<details>
<summary>复现历史单模数 Vivado 与 DC 实验</summary>

复现 42-DSP 单核在 KC705 上的 5 ns 布局布线配置。

```bash
vivado -mode batch -source rtl/synth/vivado/paper_impl_200m.tcl \
  -tclargs 8192 64 13 xc7k325tffg900-2 5.0 1 1 1 Explore 1 0 . 1
```

DC 使用有许可的 Synopsys Design Compiler、DesignWare 及对应工艺角的目标库。

```bash
export NTT_DC_PROJECT="$PWD"
export NTT_DC_RUN="$PWD/runs/dc_blackbox"
export NTT_DC_TARGET_DB=/absolute/path/to/licensed_target.db
mkdir -p "$NTT_DC_RUN"
dc_shell -f rtl/synth/dc/scripts/synthesize_blackbox_logic.tcl
```

</details>

# NTT 多项式乘法加速器 · 最终 RTL

顶层 `rns_polymul_top` 按模数串行复用一个 Montgomery 多项式乘法核，默认 `N=8192`、`WIDTH=64`、最多三个 RNS 模数。内核实现 `Z_q[x]/(x^N+1)` 上的乘法，使用前向 R2/4 合并、在线 TFG、2N 系数存储、活动门控和共享 Montgomery 乘法器。每组输入独立计算模 `q_i` 的结果，由上层按需做 CRT 或 CKKS 操作。

## 克隆后运行

```bash
sudo apt-get install -y git iverilog python3 python3-sympy
git clone https://github.com/Xylon221/ntt-polymul-final.git
cd ntt-polymul-final
python3 rtl/scripts/run_final_rns.py
python3 rtl/scripts/run_final_rns.py --full
```

快速测试运行 N=16 的三模数乘法，并在同一个实例上再运行一次单模数乘法。采用朴素负循环卷积逐系数校验。`--full` 生成 N=8192、三个 60 位素数的向量，与 Python Montgomery 参考模型比较全部 24,576 个系数。固定随机种子，仿真退出码在任何比较或断言失败时为非零。运行完整矩阵时，为向量生成安装 SymPy。

## RTL 和主机接口

- `rtl/src/core/` 与 `rtl/src/ntt/` 保留历史 DC 源清单中的 RTL。Vivado 42-DSP 核设置 `SHARE_TFG_MM=1`，RNS 顶层也使用这个设置。
- `rtl/src/top/rns_polymul_top.v` 调度每模数的输入、参数加载和读回。配置值由主机通过 `cfg_we/cfg_prime/cfg_addr/cfg_wdata` 写入，各模数使用不同的 Montgomery 和 TFG 常量。
- `op_we/op_prime_idx/op_component/op_coeff_idx/op_wdata` 写入各个模数下的 A、B 系数，`op_component=0` 表示 A，`1` 表示 B。配置和输入写完后，给 `start` 一个时钟周期脉冲，同时传入 `active_primes`。`done` 指示本次完成，随后用 `rd_prime_idx/rd_coeff_idx` 读残余系数，预留两个时钟周期读出。
- `2N` 对应计算核心的两个系数缓冲区。外层 RNS 有单独的操作数和结果缓存，综合资源由所选模数数目决定。

| 配置地址 | 数据 |
|---|---|
| 0–8 | `Q, MU, R², R, ψR, ψ⁻¹R, ωR, ω⁻¹R, N⁻¹`，各值按生成器口径编码 |
| `9 … 9+LOGN−1` | 正向阶段步进值 |
| `9+LOGN … 9+2×LOGN−1` | 逆向阶段步进值 |
| `9+2×LOGN … 9+2×LOGN+⌊LOGN/2⌋−1` | 每组 R4 的 W2 初值 |
| 随后 `⌊LOGN/2⌋` 项 | 每组 R4 的 W3 步进值 |

生成常量和输入的可执行例子见 `rtl/scripts/run_final_rns.py` 与 `rtl/scripts/vectors/gen_tfg_r24_vectors.py`。

## Vivado 2019.2

目标器件 `xc7k325tffg900-2`（KC705）。可从仓库根目录直接运行 Tcl，无需预先生成 `.xpr`。

```bash
# 综合本仓库的三模数 RNS 顶层，结果写到 runs/vivado_final_rns/
vivado -mode batch -source rtl/synth/vivado/synth_final_rns.tcl

# 重现历史 42-DSP 单核 200 MHz 布局布线配置
vivado -mode batch -source rtl/synth/vivado/paper_impl_200m.tcl \
  -tclargs 8192 64 13 xc7k325tffg900-2 5.0 1 1 1 Explore 1 0 . 1
```

`reports/vivado/final_rns/` 是本次集成后重新运行的 RNS 顶层 OOC 综合报告。`reports/vivado/vivado_e9_42dsp/` 和 `vivado_e11_42dsp/` 是历史上的单模数核心综合与布局布线报告。运行条件和口径见 [报告索引](reports/README.md)。

## Synopsys Design Compiler

`reports/dc/` 保留 SMIC40 逻辑黑盒实验的面积、时序、QoR、功耗和 RAM 边界报告，以及 RTL 和配置清单。用已有报告做分析可以直接打开文本。复跑需要带许可的 Design Compiler、DesignWare 和相同工艺角的目标 `.db`。工艺库由所在实验环境提供。

```bash
export NTT_DC_PROJECT="$PWD"
export NTT_DC_RUN="$PWD/runs/dc_blackbox"
export NTT_DC_TARGET_DB=/absolute/path/to/licensed_target.db
mkdir -p "$NTT_DC_RUN"
dc_shell -f rtl/synth/dc/scripts/synthesize_blackbox_logic.tcl
```

此 Tcl 复现历史单模数 DC 配置，系数 RAM 作为外部黑盒。可用 `sha256sum -c reports/SHA256SUMS` 校验交付的 RTL、综合入口和报告。

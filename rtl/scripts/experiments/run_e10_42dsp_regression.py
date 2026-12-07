#!/usr/bin/env python3
"""Run the bounded final 42-DSP regression matrix used by the paper."""

import argparse
import csv
import re
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
GEN = ROOT / "rtl/scripts/vectors/gen_tfg_r24_vectors.py"
SIM_ROOT = ROOT / "rtl/sim/e10_42dsp_regression"
REPORT_ROOT = ROOT / "rtl/reports/regression"
SOURCES = [
    ROOT / "rtl/src/core/wide_mult_pipe.v",
    ROOT / "rtl/src/core/mont_mult.v",
    ROOT / "rtl/src/core/mont_butterfly.v",
    ROOT / "rtl/src/core/mont_butterfly_shared.v",
    ROOT / "rtl/src/core/mont_twiddle_gen.v",
    ROOT / "rtl/src/core/mont_twiddle_gen_shared.v",
    ROOT / "rtl/src/ntt/mont_ntt_top_tfg_r24.v",
]
MATRIX = [
    (1024, 16, 12289, 7), (1024, 16, 12289, 20260909),
    (1024, 16, 12289, 314159), (1024, 16, 40961, 7),
    (1024, 16, 40961, 20260909), (1024, 16, 40961, 314159),
    (1024, 16, 59393, 7), (1024, 16, 59393, 20260909),
    (1024, 16, 59393, 314159),
    (8192, 64, 1152921504606830593, 7),
    (8192, 64, 1152921504606830593, 20260909),
    (8192, 64, 1152921504606748673, 7),
    (8192, 64, 1152921504606748673, 20260909),
    (8192, 64, 1152921504606683137, 7),
    (8192, 64, 1152921504606683137, 20260909),
]
RESULT_RE = re.compile(r"RESULT status=(\w+) N=(\d+) Q=(\d+) WIDTH=(\d+) SEED=(\d+) CYCLES=(\d+) ERRORS=(\d+)")
ASSERT_RE = re.compile(r"E7_ASSERTIONS_PASS REQUESTS=(\d+) OUTPUTS=(\d+) MEM_WRITES=(\d+) PW_OVERWRITES=(\d+)")


def checked(command):
    return subprocess.run([str(x) for x in command], text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          check=True).stdout


def run_case(case):
    n, width, q, seed = case
    label = f"N{n}_W{width}_Q{q}_S{seed}"
    out = SIM_ROOT / label
    out.mkdir(parents=True, exist_ok=True)
    log = REPORT_ROOT / "e10_42dsp_logs" / f"{label}.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    tb = out / f"tb_mont_ntt{n}_tfg_r24_auto.v"
    simv = out / "simv"
    gen = ["python3", GEN, "--N", n, "--Q", q, "--width", width,
           "--seed", seed, "--out", out, "--emit-tb", "--share-tfg-mm", 1]
    if n > 1024:
        gen.append("--skip-naive")
    started = time.monotonic()
    transcript = checked(gen)
    transcript += checked(["iverilog", "-g2012", "-Wall", "-o", simv, *SOURCES, tb])
    transcript += checked(["vvp", simv])
    elapsed = time.monotonic() - started
    log.write_text(transcript)
    result = RESULT_RE.search(transcript)
    assertions = ASSERT_RE.search(transcript)
    if not result or not assertions:
        raise RuntimeError(f"{label}: incomplete summary; see {log}")
    row = dict(
        status=result.group(1), n=int(result.group(2)), q=int(result.group(3)),
        width=int(result.group(4)), seed=int(result.group(5)),
        cycles=int(result.group(6)), errors=int(result.group(7)),
        shared_requests=int(assertions.group(1)),
        shared_outputs=int(assertions.group(2)),
        memory_writes=int(assertions.group(3)),
        pointwise_overwrites=int(assertions.group(4)),
        wall_seconds=round(elapsed, 3), log=str(log.relative_to(ROOT)))
    if row["status"] != "PASS" or row["errors"] or row["shared_requests"] != row["shared_outputs"] or row["pointwise_overwrites"] != n:
        raise RuntimeError(f"{label}: failed correctness or safety checks")
    return row


def write_reports(rows):
    csv_path = REPORT_ROOT / "e10_42dsp_multimodulus_regression.csv"
    md_path = REPORT_ROOT / "e10_42dsp_multimodulus_regression.md"
    with csv_path.open("w", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(rows[0]))
        writer.writeheader(); writer.writerows(rows)
    table = []
    for n in sorted({r["n"] for r in rows}):
        group = [r for r in rows if r["n"] == n]
        table.append(f"| {n} | {group[0]['width']} | {len({r['q'] for r in group})} | {len({r['seed'] for r in group})} | {len(group)}/{len(group)} PASS | {group[0]['cycles']:,} |")
    coefficients = sum(r["n"] for r in rows)
    requests = sum(r["shared_requests"] for r in rows)
    outputs = sum(r["shared_outputs"] for r in rows)
    overwrites = sum(r["pointwise_overwrites"] for r in rows)
    matrix = []
    for n in sorted({r["n"] for r in rows}):
        matrix.append(f"- N={n}: Q=" + ", ".join(str(q) for q in sorted({r['q'] for r in rows if r['n'] == n})))
    md_path.write_text(
        "# E10 Final 42-DSP Multi-Modulus RTL Regression\n\n"
        "All cases enable 2N storage, activity gating, R2/4 forward scheduling, data-MM sharing, and TFG-MM sharing. Thus TFG, butterfly, pointwise, and post-scale use the final single global Montgomery pipeline. Every output coefficient is compared with the independent Python model; N=1024 is also checked against naive negacyclic convolution.\n\n"
        "| N | Width | Moduli | Seeds/modulus | Result | Cycles/case |\n|---:|---:|---:|---:|:---|---:|\n" + "\n".join(table) +
        "\n\n## Aggregate Coverage\n\n"
        f"- RTL cases: {len(rows)} ({len(rows)} PASS)\n"
        f"- Output coefficients compared: {coefficients:,}\n"
        f"- Global shared-pipeline requests/outputs checked: {requests:,}/{outputs:,}\n"
        f"- Pointwise in-place overwrites checked: {overwrites:,}\n"
        "- Owner routing, request/output balance, 2N write bounds, and overwrite assertions passed in every complete trace.\n\n"
        "## Modulus Matrix\n\n" + "\n".join(matrix) +
        "\n\nThese are bounded full-operation RTL regressions with dynamic assertions, not an unbounded formal proof. This closes the final 42-DSP architecture's multi-modulus evidence gap; it adds no new architecture or performance claim.\n")
    return csv_path, md_path


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--jobs", type=int, default=2)
    args = parser.parse_args()
    rows = []
    with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
        pending = {pool.submit(run_case, case): case for case in MATRIX}
        for future in as_completed(pending):
            row = future.result(); rows.append(row)
            print(f"PASS N={row['n']} Q={row['q']} seed={row['seed']} cycles={row['cycles']} wall={row['wall_seconds']}s", flush=True)
    rows.sort(key=lambda r: (r["n"], r["q"], r["seed"]))
    csv_path, md_path = write_reports(rows)
    print(f"E10_COMPLETE CSV={csv_path} REPORT={md_path}")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Generate per-prime RNS inputs, compile the final design, and check readback."""
import argparse
from pathlib import Path
import random
import subprocess
from tempfile import TemporaryDirectory

from vectors.gen_tfg_r24_vectors import naive, params, poly, wh

ROOT = Path(__file__).resolve().parents[2]
SMALL = (16, 16, (97, 193, 257))
FULL = (8192, 64, (1152921504606830593, 1152921504606748673, 1152921504606683137))


def run(case, work):
    n, width, primes = case
    logn = n.bit_length() - 1
    rng = random.Random(20261207)
    a_words, b_words, cfg_words, expected_words = [], [], [], []
    for q in primes:
        p = params(q, n, width)
        a = [rng.randrange(q) for _ in range(n)]
        b = [rng.randrange(q) for _ in range(n)]
        base_keys = ("Q", "MU", "R2", "R", "PSI_M", "PSI_INV_M", "OMEGA_M", "OMEGA_INV_M", "N_INV")
        cfg_words.extend(p[key] for key in base_keys)
        for key in ("FWD", "INV", "W2", "ST2"):
            cfg_words.extend(p[key])
        a_words.extend(a)
        b_words.extend(b)
        expected_words.extend(naive(a, b, q, n) if n <= 64 else poly(a, b, p))

    for name, values in (("a", a_words), ("b", b_words),
                         ("config", cfg_words), ("expected", expected_words)):
        wh(work / f"{name}.hex", values, width)

    executable = work / "test.vvp"
    subprocess.run([
        "iverilog", "-g2012", "-s", "tb_final_rns", "-o", str(executable),
        f"-Ptb_final_rns.N={n}", f"-Ptb_final_rns.W={width}",
        f"-Ptb_final_rns.L={logn}", f"-Ptb_final_rns.P={len(primes)}",
        "-f", "rtl/filelists/final_rns.f", "rtl/tb/top/tb_final_rns.v",
    ], cwd=ROOT, check=True)
    subprocess.run(["vvp", str(executable)], cwd=work, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--full", action="store_true", help="test 3 moduli at N=8192, WIDTH=64")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="ntt-final-rns-") as directory:
        run(FULL if args.full else SMALL, Path(directory))


if __name__ == "__main__":
    main()

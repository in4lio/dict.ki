# Licences of code that packages adapted from elsewhere

Some packages of the app carry code adapted from projects whose licence is not in the package. `scripts/make-licenses.py`
puts these texts on the app's page "Licences and sources", beside the package that carries the code. Each was taken on
26 December 2026 from the source the package names:

| File | Project | Where the app's packages use it | Taken from |
|---|---|---|---|
| `pytorch-LICENSE` | PyTorch | MLX: `fp8.h`, `hypot` in `utils.h`, an approximation in `backend/cpu/simd/math.h` | `LICENSE` at a82aae9 (the revisions e3643e1 and abf2898 that MLX also names differ in one year of one line) |
| `numpy-LICENSE.txt` | NumPy | MLX: `einsum.cpp` | `LICENSE.txt` at 1d49c7f |
| `opt_einsum-LICENSE` | opt_einsum | MLX: `einsum.cpp`, through NumPy | `LICENSE` on main |
| `fastermath-NOTICE` | fastermath | MLX: `exp` in `backend/cpu/simd/math.h` | the notice at the head of `src/exp.c`; its author's e-mail address is left out, since this repository takes none |
| `neon_mathfun-NOTICE` | Julien Pommier's NEON math, in simd_utils | MLX: `sincos` in `backend/cpu/simd/math.h` | the notice in `neon_mathfun.h` at 3c1433a |
| `mlx-vlm-LICENSE` | mlx-vlm | mlx-swift-lm: `InterpolationUtils.swift`, `MTPSpeculativeTokenIterator.swift` | `LICENSE` at d49d428 |
| `supervised-lda-LICENSE` | supervised-lda | MLX: the loader of NumPy files, `io/load.cpp` | `LICENSE` on master |
| `erf-NOTICE` | two answers by Norbert Juffa on Stack Overflow | MLX: `erf` in `kernels/erf.h`, `erfinv` in `backend/cpu/simd/math.h` | the answers 35148199 (revision 4) and 49743348 (revision 3), CC BY-SA 4.0 as Stack Overflow lists them; MLX's own question about them is ml-explore/mlx issue 4902 |

The script checks that each source still names its upstream, and stops when one no longer does, so that a notice is
looked at again rather than kept or dropped unseen.

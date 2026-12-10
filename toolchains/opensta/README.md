# OpenSTA (infrastructure)

[OpenSTA](https://github.com/parallaxsw/OpenSTA) (Parallax; GPL-3), the static timing analyzer inside OpenROAD,
used for critical path and power (with simulation activity from VCD).

## Install

No usable prebuilt exists now: OpenROAD's GitHub releases moved to a vendor portal, and the litex-hub conda
`openroad` package (2024) no longer resolves (it needs `libboost` 1.73, gone from conda-forge). So `install.sh`
builds OpenSTA from source (~3 min):

- Build dependencies (CMake, compilers, Tcl, SWIG, Bison, Flex, Eigen, zlib) come from conda-forge through a
  standalone `micromamba` binary into `tools/opensta-env` (1.3 GB), so no sudo is needed.
- Gotchas: conda-forge's `tk` now brings Tcl 9, which OpenSTA's CMake doesn't find; pin `tk=8.6` and pass
  `TCL_LIBRARY`/`TCL_HEADER`. CUDD isn't on conda-forge; it's built from source (ivmai/cudd 3.0.0).
- `tools/bin/sta` is a wrapper setting `LD_LIBRARY_PATH` to the env's Tcl.

# core_jpeg (host design)

A baseline JPEG decoder in Verilog-2001 by Ultra-Embedded, vendored unmodified from
[ultraembedded/core_jpeg](https://github.com/ultraembedded/core_jpeg) at commit `bb03cce` (2020-10-26; Apache 2.0,
[LICENSE](LICENSE)). Only `src_v/` is copied (the repository's other content: a C model and docs).

It hosts the Verilog-integration designs (`designs/jpeg-input*`), in which an HDL implementation replaces one of its
modules. Keep it unmodified: the point is that implementations plug into existing Verilog as it is.

# hdl-apples-to-apples: agent instructions

Read `README.md` for the repo's purpose and layout. Skills in `.agents/skills/` (linked from `.claude/skills/` and
`.github/skills/`) hold the working conventions:

- `hdl-comparison-dev`: adding HDLs, implementations or designs; running `bin/compare`. Follow it for any change
  to `designs/`, `toolchains/` or `flow/`.
- `hdl-toolchains`: installing and using the HDL compilers.

Guidance:

- Record discoveries where they belong, as you make them: toolchain gotchas in `toolchains/<hdl>/README.md`,
  cross-HDL Makerchip lessons in `MAKERCHIP.md`, metric definitions in `METRICS.md`, conventions in the skills.
  Document each thing in one primary place and reference it elsewhere.
- Keep comparisons fair: idiomatic code per language, one spec, one testbench, one flow. When an HDL looks
  better or worse, check whether the language or the flow is responsible, and say which.
- Everything installs into `tools/` without root; pin versions.

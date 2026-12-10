# Literature for the HDL bug-provenance study (CV32E40P, Ibex)

Gathered 2026-11-30. Verification: [V] means title, authors, venue and year were confirmed against a primary or
catalog source (publisher/arXiv/USENIX page, OpenAlex, Crossref, or the paper PDF). [V-text] means I also read the
relevant part of the full text or dataset. [U] means some detail is from memory and is unverified (noted where).
Search caveat: general web search was unavailable. Searches used arXiv, OpenAlex, Crossref, GitHub and direct
fetches, so recent non-arXiv venue papers may be missing.

Local copies (scratch): `/tmp/bugs/pdfs/*.txt` (extracted text of CirFix, Encarsia, RemembERR, HardFails, Cascade,
Ah-kiow & Tan), `/tmp/bugs/data/v{1,2}_issue_summary.tsv` (OpenHW CV32E40P issue spreadsheets as TSV),
`/tmp/bugs/encarsia_natural.json` (Encarsia's per-PR classification of Ibex/CVA6/Rocket/BOOM bugs),
`/tmp/bugs/cv32e40p_verification.rst` (CV32E40P user manual, verification chapter).

---

## 1. Annotated bibliography

### A. Empirical studies of RTL bugs in open-source designs

- **Sudakrishnan, Madhavan, Whitehead, Renau. "Understanding bug fix patterns in Verilog." MSR 2008.**
  doi:10.1145/1370750.1370761 [V]. The first mining study of HDL bug fixes: 4 OpenCores Verilog projects, 25 manually
  defined fix patterns in 7 groups (if, module declaration, module instantiation, assignment, switch/case, always,
  class field). Assignment fixes are 29-55% and if fixes 18-25% (group names from Ah-kiow & Tan's summary [V-text]).
  *Reusable:* a syntactic fix-pattern dimension, and the baseline that CirFix and MANTRA build on.

- **Bölcskei, Solt, Ceesay-Seitz, Razavi. "Encarsia: Evaluating CPU Fuzzers via Automatic Bug Injection."
  USENIX Security 2025.** [V-text] PDF: https://comsec.ethz.ch/wp-content/files/encarsia_sec25.pdf; artifact
  https://github.com/comsec-group/encarsia (doi:10.5281/zenodo.14664723). They took the first 100 "fix" PRs per
  repository for Ibex, CVA6, Rocket and BOOM (plus Hack@DAC'19/'21 injected bugs). Of these, 177 were
  software-observable bugs, and all fit two classes: **signal mix-ups** (63%) and **broken conditionals** (37%). Ibex
  had 31 bugs: 17 conditionals and 14 mix-ups. *Reusable:* a per-PR labeled Ibex list
  (`survey/classification/natural.json`: 35 Ibex bug entries, 24 PRs marked not-bug), and evidence that bugs with
  complex effects usually come from simple code changes. Useful as a "fix shape" dimension, too coarse for root cause.

- **Ah-kiow, Tan. "An Investigation of Hardware Security Bug Characteristics in Open-Source Projects." arXiv
  2402.00684, 2024** (no venue listed) [V-text]. They kept 170 confirmed OpenTitan RTL bugs out of 235 reports and
  classified them as security or functional (52.9% security) by IP category, fix size (55% touch one file), and AST
  change type. *Reusable:* the method for judging security impact, the fix-size metrics, and their summary of
  Sudakrishnan.

- **Ma, Zuo, Loughlin, Zhang, Quinn, Kasikci. "Debugging in the Brave New World of Reconfigurable Hardware."
  ASPLOS 2022.** doi:10.1145/3503222.3507701 [V]. They studied 68 bugs from open-source FPGA designs, **14 of them
  from CVA6**. Bug list: https://github.com/efeslab/hardware-bugbase, which links a Google Sheet [V-text]. Subclasses
  and counts: buffer overflow 5, bit truncation 12, misindexing 5, endianness mismatch 1, failure-to-update 5,
  deadlock 3, producer-consumer mismatch 2, signal asynchrony 10, use-without-valid 1, protocol violation 3, API
  misuse 3, incomplete implementation 7, erroneous expression 11. The three top-level groups, *data mis-access*,

  *communication* and *semantic*, match the repo's d/c/s prefixes, but the group names are [U]. *Reusable:* the
  closest existing root-cause taxonomy that is meaningful to language designers, and the main source for the
  recommendation below.

- **Meng, Ji, Zhang, He, Yang, et al. (corresponding author Jiang Wu). "RTL design flaws revisited: a data-driven
  study of systematic bug patterns in Verilog code." J. Supercomputing 81(14):1321, 2025.**
  doi:10.1007/s11227-025-07811-9 [V metadata; content only via VeriBugBench's summary]. 1,298 bug-fix commits from 300
  Verilog projects, analyzed as AST edit actions. 54% of expression-level edits are operator/ternary edits, 21% are
  part-select/index edits, 15% are assignment edits, and 3% are edge edits. *Reusable:* frequency priors at the
  syntactic level.

- **Wu, Lei, Zhang, Meng, Yang, Li, He, Mao. "MANTRA: Mutation Testing of Hardware Design Code Based on Real Bugs."
  DAC 2023.** doi:10.1109/DAC56929.2023.10247962 [V]. Defines 19 mutation operators from real bug fixes.
  **VeriBugBench** (Meng et al., arXiv 2609.18022, 2026, submitted to TCAD) [V] extends it. Its operator families
  (expression, part-select/pointer, nonblocking-assignment insert/delete/move, blocking/nonblocking swap, edge flip,
  I/O direction) are a ready-made fix-pattern vocabulary.

- **Cui, Hou, Luo, Yin, Liang. "HWE-Bench: Benchmarking LLM Agents on Real-World Hardware Bug Repair Tasks." arXiv
  2604.14709, 2026** [V-text]. 417 real bug-fix PRs: OpenTitan 245, **Ibex 35**, CVA6 35, Caliptra 16, XiangShan 54
  and Rocket Chip 32 (the last two in Chisel). Data: https://huggingface.co/datasets/henryen/hwe-bench; code:
  https://github.com/pku-liang/hwe-bench. Bugs are grouped by dominant failure mode into functional logic errors,
  specification deviations, interface/protocol violations, timing/synchronization, configuration/integration, and
  SW/FW misuse. They note that "specification-related bugs dominate in CVA6 and Ibex". *Reusable:* a second labeled
  Ibex set with reproducible fail-to-pass tests, plus a top-level failure-mode scheme.

- **Zou, Yu, Tan, Cui, He, Wong. "Is Agentic AI Ready for Real-World Hardware Engineering? A Deep Dive with
  Phoenix-bench." NeurIPS 2026 (arXiv 2605.15226)** [V]. 511 Verilator-verified bug instances from 114 GitHub
  repositories. Main finding: hardware bugs propagate through signal flow across module hierarchy, so the symptom
  file is often not the fix file. *Reusable:* a "cross-hierarchy" locality dimension.

### B. Processor design-error and errata studies

- **Van Campenhout, Mudge, Hayes. "Collection and analysis of microprocessor design errors." IEEE Design & Test of
  Computers 17(4), 2000.** doi:10.1109/54.895006 [V; abstract only]. The classic collection of design errors from
  academic microprocessor projects. The companion paper **Van Campenhout, Al-Asaad, Hayes, Mudge, Brown,
  "High-level design verification of microprocessors via error modeling," ACM TODAES 1998**
  (doi:10.1145/296333.296347) [V] derives error models from it. The models (bus source/order/driver errors, module
  substitution) are [U] from memory. *Reusable:* the pre-HDL-era classes "wrong source" and "wrong module", which are
  ancestors of Encarsia's mix-up class.

- **Solt, Jattke, Razavi. "RemembERR: Leveraging Microprocessor Errata for Design Testing and Validation." MICRO
  2022.** doi:10.1109/MICRO56248.2022.00081 [V-text]. 2,563 Intel and AMD errata since 2008, each annotated with
  **triggers** (conjunctive), **contexts**, and **observations** (disjunctive). Database:
  https://github.com/comsec-group/rememberr. *Reusable:* the best scheme for rating how hard a bug was to catch.
  Count the conjunctive triggers and the required contexts (mode, configuration, event coincidence).

- **Hicks, Sturton, King, Smith. "SPECS: A Lightweight Runtime Mechanism for Protecting Software from
  Security-Critical Processor Bugs." ASPLOS 2015.** doi:10.1145/2694344.2694366 [V]. Studies security-critical errata
  in commercial processors. *Reusable:* a classification of errata by security impact.

- **Constantinides, Mutlu, Austin. "Online design bug detection: RTL analysis, flexible mechanisms, and evaluation."
  MICRO 2008.** doi:10.1109/MICRO.2008.4771798 [V metadata]. **Wagner, Bertacco, Austin. "Using Field-Repairable
  Control Logic to Correct Design Errors in Microprocessors." IEEE TCAD 2008** (doi:10.1109/TCAD.2007.907239) [V
  metadata]. Both motivate their work with errata analyses. I could not check the claim that most escapes are in
  control logic rather than datapath [U].

### C. Bug benchmarks and repair tools (their implicit taxonomies)

- **Ahmad, Huang, Weimer. "CirFix: Automatically Repairing Defects in Hardware Design Code." ASPLOS 2022.**
  doi:10.1145/3503222.3507763 [V-text]. 32 defects transplanted by experts into 11 open-source projects, rated
  "Category 1 (easy)" or "Category 2 (hard)". The repair templates target four defect classes: conditionals,
  sensitivity lists, blocking/nonblocking assignments, and numeric off-by-one. Three of these come from Sudakrishnan.
  Extended in **Santiesteban, Huang, Weimer, Ahmad, "CirFix: Automated Hardware Repair and its Real-World
  Applications," IEEE TSE 2023** (doi:10.1109/TSE.2023.3269899) [V]. *Reusable:* sensitivity-list and
  blocking/nonblocking defects are classes created by Verilog semantics, which most of the 21 HDLs make impossible.

- **Laeufer, Fajardo, Ahuja, Iyer, Nikolić, Sen. "RTL-Repair: Fast Symbolic Repair of Hardware Design Code." ASPLOS
  2024.** doi:10.1145/3620666.3651346 [V]. Evaluated on the CirFix benchmarks plus reproducible bugs from Ma et al.
  (artifact doi:10.5281/zenodo.10798649). *Reusable:* small-repair templates (constant, operator, condition changes)
  that support the "most bugs are local edits" observation.

- **Ahmad, Thakur, Tan, Karri, Pearce. "On Hardware Security Bug Code Fixes by Prompting Large Language Models."
  IEEE TIFS 2024** (doi:10.1109/TIFS.2024.3374558; arXiv 2302.01215) [V]. A CWE-mapped set of security bugs drawn
  from OpenTitan and Hack@DAC. *Reusable:* examples of CWE mappings.

### D. Hardware security bug classes

- **Dessouky, Gens, Haney, Persyn, Kanuparthi, Khattri, Fung, Sadeghi, Rajendran. "HardFails: Insights into
  Software-Exploitable Hardware Bugs." USENIX Security 2019**, pp. 213-230 (arXiv 1812.00197) [V-text]. 31 bugs,
  mostly from Hack@DAC 2018, in PULPissimo (built around RI5CY, CV32E40P's predecessor) and Ariane (now CVA6). They
  define four classes that verification misses: **cross-modular effects, timing-flow gap, cache-state gap, and
  hardware-software interactions**. Formal properties could be written for only 17 of the 31 bugs. *Reusable:*
  detection-difficulty classes, and a link back to CV32E40P's ancestry.

- **MITRE CWE-1194 "Hardware Design" view** (CWE v5.0) [V]: https://cwe.mitre.org/data/definitions/1194.html. Its
  categories include 1195 manufacturing/lifecycle, 1196 security flow, 1197 integration, 1198 privilege
  separation/access control, 1199 general circuit and logic, 1201 core and compute, 1202 memory/storage, 1203
  peripherals/fabric/IO, 1205 security primitives, 1206 power/clock/thermal/reset, and 1207 debug/test. CWE-1298
  (hardware race conditions) is the one Anvil cites. *Reusable:* tag security impact with CWE categories, not root
  cause.

- **Ahmad, Liu, Collini, Pearce, Fung, Valamehr, Bidmeshki, Sapiecha, Brown, Chakrabarty, Karri, Tan. "Don't CWEAT
  It: Toward CWE Analysis Techniques in Early Stages of Hardware Design." ICCAD 2022.**
  doi:10.1145/3508352.3549369 [V]. Shows which hardware CWEs lint-like static checks can detect. *Reusable:* which
  classes are statically detectable, a proxy for "would a stricter language catch this?".

- **Paria et al. "Lessons from the Hardware Hacking Competitions: Verification Techniques, Findings, and Insights."
  arXiv 2608.22202, 2026** [V, abstract]. Maps verification techniques (simulation, formal, lint, LLM, fuzzing) to
  the classes of security flaws each exposes in Hack@DAC-style SoCs.

### E. CPU fuzzing bug corpora

- **Solt, Ceesay-Seitz, Razavi. "Cascade: CPU Fuzzing via Intricate Program Generation." USENIX Security 2024**,
  pp. 5341-5358 [V-text]. 37 new bugs in VexRiscv, PicoRV32, Kronos, CVA6, Rocket and BOOM. Ibex and CV32E40P were
  not fuzzed. Classes include missing or spurious exceptions, hangs, and wrong values. Security impact has six
  categories (e.g. data-flow integrity, DoS). Artifact: https://github.com/comsec-group/cascade-artifacts.
- **TheHuzz (Kande, Crump, Persyn, Jauernig, Sadeghi, Tyagi, Rajendran; arXiv 2201.09941)** [V arXiv; USENIX
  Security 2022 venue U] and **Trippel, Shin, Chernyakhovsky, Kelly, Rizzo, Hicks, "Fuzzing Hardware Like Software"
  (arXiv 2102.02308)** [V arXiv; USENIX Security 2022 venue U]. These are further fuzzer-found bug lists (or1200,
  mor1kx, Ariane; OpenTitan IPs), mostly in exceptions, CSRs and decode.

### F. Industry verification surveys

- **Foster, "Part 12: The 2022 Wilson Research Group Functional Verification Study"**, Siemens Verification Horizons
  blog, 2023-01-09 [V]:
  https://blogs.sw.siemens.com/verificationhorizons/2023/01/09/part-12-the-2022-wilson-research-group-functional-verification-study/.
  First-silicon success fell to about 24%, logic/functional flaws are the leading cause of respins, and design errors
  are their leading root cause, followed by changed, incorrect or incomplete specs. Exact percentages are only in the
  figures [U]. A 2026 edition of the study exists [V, title only]. *Reusable:* the industrial prior that spec-related
  root causes are large, which languages cannot fix.

### G. Languages, and claims that a language prevents bug classes

- **Bachrach et al. "Chisel: constructing hardware in a Scala embedded language." DAC 2012.**
  doi:10.1145/2228360.2228584 [V]. Claims productivity and correctness from generators, type checking and width
  inference. No bug-rate data.
- **Nikhil. "Bluespec System Verilog: efficient, correct RTL from high-level specifications." MEMOCODE 2004.**
  doi:10.1109/MEMCOD.2004.1459818 [V]. Claims that guarded atomic rules plus implicit conditions remove races and
  handshake/flow-control errors by construction. Formalized in **Bourgeat, Pit-Claudel, Chlipala, Arvind, "The
  essence of Bluespec: a core language for rule-based hardware design," PLDI 2020** (Kôika;
  doi:10.1145/3385412.3385965) [V].
- **Hoover. "Timing-Abstract Circuit Design in Transaction-Level Verilog." ICCD 2017** (doi:10.1109/ICCD.2017.91)
  [V]. Also **Hoover, Salman, "Top-Down Transaction-Level Design with TL-Verilog," arXiv 1811.01780** [V]. Claims
  that timing abstraction (pipelines, staging, validity) separates behavior from timing, so retiming or rebalancing
  pipelines cannot break function, and that `$valid`/`when` scoping removes use-without-valid bugs.
- **Nigam, Azevedo de Amorim, Sampson. "Modular Hardware Design with Timeline Types." PLDI 2023 (PACMPL).**
  doi:10.1145/3591234 [V]. Filament's timeline types statically rule out reading signals outside their valid
  interval and resource conflicts in pipelined modules.
- **Yu, Jha, Mathur, Carlson, Saxena. "Anvil: A General-Purpose Timing-Safe Hardware Description Language." ASPLOS
  2026.** doi:10.1145/3779212.3790125; arXiv 2503.19447 [V-text]. Its type system prevents "timing hazards": a value
  used outside its lifetime, a register mutated while loaned, or overlapping message sends. Motivated by real issues
  (Ibex commit f5d408d INSTR_VALID_ID decoupling, OpenTitan #10983, core-v-xif #145/#194, verilog-ethernet #121,
  pulp core2axi missing w_valid). The follow-up **Pact (Jha et al., arXiv 2610.26599, 2026)** [V] adds
  communication safety (protocol agreement, deadlock freedom).
- **Zagieboylo, Sherk, Suh, Myers. "PDL: a high-level hardware design language for pipelined processors." PLDI
  2022.** doi:10.1145/3519939.3523455 [V]. Claims that pipelines are correct by construction with respect to
  sequential ISA semantics (hazards, forwarding, speculation).
- **Jang, Rhee, Lee, Zhao, Kang. "Modular Hardware Design of Pipelined Circuits with Hazards." PLDI 2024
  (HazardFlow).** doi:10.1145/3656378 [V]. Covers hazard handling in a modular way.
- **Christensen, Sherwood, Balkind, Hardekopf. "Wire sorts: a language abstraction for safe hardware composition."
  PLDI 2021.** doi:10.1145/3453483.3454037 [V]. Prevents combinational loops that arise only when modules are
  composed.
- **Zhang, Wang, Suh, Myers. "A Hardware Design Language for Timing-Sensitive Information-Flow Security"
  (SecVerilog). ASPLOS 2015.** doi:10.1145/2694344.2694372 [V]. Information-flow types against the HardFails-style
  leakage class. None of the 21 HDLs has this.
- **Skarman, Gustafsson. "Spade: An HDL Inspired by Modern Software Languages." FPL 2022.**
  doi:10.1109/FPL57034.2022.00075 [V]. Claims for pipeline constructs, exhaustive `match`, and strong types.
- **Ray, Devlin, Quah, Yesantharao. "Hardcaml: An OCaml Hardware Domain-Specific Language for Efficient and Robust
  Design." arXiv 2312.15035, 2023** [V]. Claims for strong width typing and testing/formal in one language.
- **Truong, Hanrahan. "A Golden Age of Hardware Description Languages: Applying Programming Language Techniques to
  Improve Design Productivity." SNAPL 2019.** doi:10.4230/LIPIcs.SNAPL.2019.7 [V]. A survey of PL techniques in HDLs,
  useful for framing.
- **Gap:** I found **no empirical study that compares bug rates or bug classes across HDLs**, such as Chisel vs
  Verilog, BSV vs SV, or HLS vs RTL. arXiv and OpenAlex searches for Chisel and HLS design-bug studies returned only
  tool-bug studies (e.g. of Verilator or Bambu) and benchmarks. Every language claim above is analytical or
  anecdotal, so this study would be novel.

---

## 2. Existing CV32E40P and Ibex bug datasets

**CV32E40P** (repo moved to `openhwfoundation`; old `openhwgroup` URLs redirect):
1. **OpenHW v1.0.0 Issue Summary**, a per-issue spreadsheet with *Found By* for each issue: `programs` repo,
   `Project-Descriptions-and-Plans/CV32E40Pv1/Milestone-data/RTL_Freeze_v1.0.0/Reports/CV32E40P_Issue_Summary.xlsx`.
   47 RTL issues between 2020-02-27 and RTL freeze. Found by: simulation 18 (directed 10, step-and-compare vs ISS 6,
   corev-dv 2), inspection 13, formal 13 (OneSpin, Axiomise, SiLabs), lint 2, unknown 1. Type: 40 RTL functional, 4
   coding style. Each row has issue number, title, type, resolution and found-by. TSV copy:
   `/tmp/bugs/data/v1_issue_summary.tsv`.
2. **OpenHW v1.8.3 (CV32E40Pv2) Design Issue Summary**: `programs` repo at tag `cv32e40p_v1.8.3`,
   `.../CV32E40Pv2/Milestone-data/RTL_v1.8.3/CV32E40Pv2_Design_Issue_Summary.xlsx`. 55 rows. Found by: formal 18-19
   (Siemens Questa Processor, Sail-based ISA app), inspection 15, corev-dv 8, directed 7, lint 2. TSV copy:
   `/tmp/bugs/data/v2_issue_summary.tsv`.
3. **CV32E40P User Manual, "Verification" chapter** (`docs/source/verification.rst`). It publishes both
   classifications. For v1.8.3 the formal RTL bugs are: illegal-instruction exception 5, multi-cycle F-instruction
   interactions 8, and F result/flags 5. The simulation bugs are: multi-cycle F forwarding 5, hardware loops 4,
   illegal-instruction 3, deadlock 1, register-file control 1, MIMPID 1, MSTATUS.FS 1, redundant RF write 1, missing
   case defaults 2, and FPU clock enable 1.
4. **Formal vendor reports**: `.../RTL_Freeze_v1.0.0/Reports/Formal/` holds Axiomise final update (Dec 2020),
   Axiomise key deliverables, and OneSpin results (18 Dec 2020 and 11 Jan 2021), all PDFs. I did not read them.
5. **GitHub issues labeled `Type:Bug`**: 155 total, 98 also `Component:RTL`. Other labels include `PARAM:FPU`,
   `PARAM:PULP_XPULP`, `PARAM:PULP_ZFINX` and `WAIVED:CV32E40P`. This is the set already indexed in
   `hdl-apples-to-apples/bugs/cv32e40p/index.toml`. Cross-check that file's `found_by` against items 1 and 2.
6. Related: HardFails and Hack@DAC 2018 used PULPissimo with RI5CY, the core CV32E40P grew out of. Those bugs were
   injected, not organic.

**Ibex**:
1. **Encarsia survey** (`comsec-group/encarsia/survey/classification/natural.json`): 59 Ibex PRs from the first 100
   "fix" PRs, of which 35 are bug entries (18 broken conditionals, 17 signal mix-ups; the paper reports 31). Each
   entry has a PR URL, a security-relevance flag, and a one-line comment.
2. **HWE-Bench**: 35 Ibex bug-fix PRs, each linked to an issue and runnable with fail-to-pass tests. The paper's
   Figure 4 gives per-project failure-mode labels.
3. **GitHub issues**: 248 labeled `Type:Bug` out of 957 issues. Labels include `Type:Spec-Compliance`,
   `Component:RTL/DV`, and `Priority:P0-P3`.
4. lowRISC's formal proof of Ibex against a Sail spec (`dv/formal`, by Louis-Emile Ploix) has a "bug hunting"
   guide. I found no list of the bugs it found.

Related cores: CVA6 has 14 bugs in Ma et al., 33 in Encarsia, 35 in HWE-Bench, and Cascade CVEs. OpenTitan (which
contains Ibex) has 170 classified bugs in Ah-kiow & Tan and 245 in HWE-Bench.

---

## 3. Recommended root-cause taxonomy

Classify each bug on one **primary root cause**: the design decision or slip that produced it, judged from the fix
diff and discussion. Keep the other dimensions separate (see below). The classes are chosen so that each one either
maps to a language feature that could prevent it, or is plainly language-neutral. That is what the per-HDL judgment
needs.

| # | Class | Definition | Drawn from |
|---|---|---|---|
| 1 | **Spec misread / spec gap** | The RTL does what the designer intended, but the intent contradicts the ISA, privileged or debug spec (or the spec was ambiguous or changed). | HWE-Bench "spec deviations"; Wilson study (spec root causes); CV32E40P "User Manual" issues; Ibex `Type:Spec-Compliance` |
| 2 | **Missing case / incomplete implementation** | A legal input, mode or encoding is unhandled: a missing decode, exception, `default`, or feature path. | Ma "incomplete implementation"; Encarsia broken conditionals (missing switch case); CV32E40P illegal-instruction and missing-default issues; Cascade missing exceptions |
| 3 | **Wrong condition / guard** | A predicate for enable, stall, flush, kill or select is wrong or omits a term. | Sudakrishnan if-related; CirFix conditionals; Encarsia broken conditionals |
| 4 | **Signal / operand mix-up** | The wrong signal, operand, operator, constant or module output is used. | Encarsia signal mix-ups; Ma "erroneous expression"; Van Campenhout bus-source/module-substitution errors; MANTRA/Meng expression edits |
| 5 | **Width / indexing / representation** | Truncation, sign or zero extension, off-by-one index or part-select, endianness, or out-of-range index. | Ma data mis-access (bit truncation, misindexing, buffer overflow, endianness); VeriBugBench part-select/pointer operators; CirFix numeric |
| 6 | **State-update error** | A register or counter is not updated, updated twice, updated under the wrong condition, or not cleared on flush, reset or cancel. | Ma failure-to-update; CV32E40P hwloop `lpcount`, cancelled `cv.end`, redundant RF write; VeriBugBench nonblocking insert/delete |
| 7 | **Pipeline hazard / instruction interaction** | Wrong forwarding, stall or flush interplay between in-flight instructions, including multi-cycle units writing back over younger instructions and write-port conflicts. | CV32E40P multi-cycle F (13 issues); Encarsia CVA6 flush cases; PDL; HazardFlow |
| 8 | **Handshake / protocol / communication** | A valid/ready or bus-protocol violation: data used without valid, a dropped or duplicated transaction, a producer-consumer mismatch, or deadlock. | Ma communication + protocol violation; HWE-Bench interface/protocol; CV32E40P OBI R-7/R-8, deadlock #887; Anvil/Pact |
| 9 | **Cycle-timing misalignment** | The value is right but sampled in the wrong cycle (signal asynchrony), or a latency assumption between modules is broken. | Ma signal asynchrony; Anvil timing hazards; Filament; HWE-Bench timing/sync |
| 10 | **Asynchronous-event interaction** | Wrong behavior when interrupts, debug requests, triggers, exceptions, WFI/sleep or reset coincide with each other or with particular instructions. | CV32E40P #404, #418, #449, #460; RemembERR contexts/triggers; Cascade exceptions |
| 11 | **Configuration / parameterization / integration** | The bug appears only for some parameter values or generate branches, or comes from wrong wiring or defaults at integration. | HWE-Bench config/integration; CWE-1197; CV32E40P `PARAM:*` labels, ZFINX, MIMPID |
| 12 | **Datapath algorithm** | An arithmetic or algorithmic unit computes the wrong function (FP result or flags, divider corner cases). | CV32E40P "F result or flags"; Encarsia "algorithmic mistakes" |
| 13 | **HDL-semantics pitfall** | Caused by the language's own semantics: blocking vs nonblocking, sensitivity list, inferred latch, implicit net, multiple drivers, sim/synth mismatch, `unique`/`priority` misuse, X-optimism. | CirFix sensitivity lists and assignments; Sudakrishnan always-related; VeriBugBench B2N/N2B and edge operators; CV32E40P #756, #901 (latches) |
| 14 | **Reset / init / clock / power** | Wrong reset values, missing initialization, or clock-gating or enable errors. | CWE-1206; CirFix reset sensitivity; CV32E40P FPU clock enable |

**Orthogonal dimensions** to record alongside each bug:
- **Impact**: functional, security (with a CWE-1194 category; method from Ah-kiow & Tan), performance (e.g.
  CV32E40P #434), power, or code quality only (lint or style).
- **Found by** (OpenHW's own scheme): simulation (directed, step-and-compare/co-sim, constrained-random), formal,
  inspection, lint, user/field, or fuzzer.
- **Difficulty to catch** (RemembERR): number of conjunctive triggers; required contexts (configuration, privilege
  or debug mode, event coincidence); cycles or instruction distance between triggers; and whether the bug is
  cross-modular (HardFails L-1, Phoenix-bench).
- **Fix shape**: Encarsia mix-up vs conditional; Sudakrishnan construct; files and lines changed.
- **Configuration dependence**: which parameters must be set (CV32E40P `PARAM:*`).

---

## 4. Language-feature and bug-class claims worth testing

1. **Strict width typing** (VHDL, Veryl, Spade, Clash, Hardcaml, SpinalHDL, Amaranth/DFHDL checks) **reduces class 5**.
   Counterpoint: Chisel and FIRRTL width *inference* silently widens values.
2. **No blocking/nonblocking distinction and no sensitivity lists** (nearly every non-SV HDL, plus Veryl's
   `always_ff`/`always_comb` discipline) **makes class 13 impossible**. CirFix shows this class is real in Verilog,
   so it is worth measuring how large it is in mature cores.
3. **Exhaustive `match` on enums or ADTs** (Spade, Clash, Hardcaml variants, BSV tagged unions) **catches a subset of
   class 2**, and of Encarsia's missing-switch-case conditionals, at compile time.
4. **Timeline/lifetime types** (Filament; Anvil, not in the set) **eliminate class 9 and part of class 8**.
5. **Timing-abstract pipelines and staging** (TL-Verilog, Silice and Spade pipelines, PipelineC, XLS/Kanagawa
   scheduling; PDL and HazardFlow not in the set) **reduce classes 7 and 9**, especially bugs introduced when
   latency changes (the CV32E40P FPU-latency cluster).
6. **Guarded atomic rules** (Bluespec; Kôika) **eliminate classes 8 and 6 caused by concurrent-update races**, and
   implicit conditions remove use-without-valid.
7. **Built-in valid/stream abstractions** (TL-Verilog `$valid`/`when`, Chisel `Decoupled`, SpinalHDL `Stream`, XLS
   channels) **reduce use-without-valid and failure-to-update**.
8. **Generators** (Chisel, SpinalHDL, Amaranth, Hardcaml) **reduce or increase class 11**. This is open: CV32E40P's
   parameter-specific bugs suggest configuration space is itself a bug source.
9. **Null hypothesis from the data**: most real bugs are classes 1-4 and 10 (Encarsia: 100% of 177 bugs are simple
   mix-ups or conditionals; HWE-Bench: spec-related bugs dominate in Ibex and CVA6; Wilson: design errors and specs),
   so language features address only a minority. Measuring that minority per HDL is the study's main result.
10. **Detectability shift**: some classes may not be prevented but caught earlier, by the compiler or elaboration
    instead of simulation or formal. Recording "found by" lets the study compare against OpenHW's actual detection
    channel (e.g. 13 of 47 v1 issues found only by formal).

### Unverified or partly verified items
- Ma et al.: the top-level group names (data mis-access, communication, semantic) [U]. Subclasses and counts are
  verified from the released sheet.
- Van Campenhout error-model class names [U]. Constantinides and Wagner errata findings [U]. Wilson-study
  percentages [U].
- TheHuzz and Trippel: venues (USENIX Security 2022) [U]. Titles and authors are verified on arXiv.
- Meng et al. 2025: findings come only from VeriBugBench's summary, since the Springer page was not accessible.
- Kami (ICFP 2017), Clash (Baaij et al. 2010) and Hack@DAC overview papers were not verified, so they are left out.

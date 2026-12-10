\m5_TLV_version 1d: tl-x.org
\SV
   // A Makerchip visualization of ../jpeg_idct.tlv's idct_1d, in jpeg_idct_x, from the IDCT testbench's own trace
   // (a development aid: dev/ isn't counted or built by the flow). Make the trace with ./trace.sh, load it into the
   // Makerchip panel ("Load VCD", or the makerchip_load_vcd tool), and compile this file.
   //
   // The computation graph of one row: each value at the cycle it's computed (t, from the row's first input), on a
   // row per register, with arcs from its operands. The row's coefficients c0-c7 come from the host's RAM a half at a
   // time: even (c0, c2, c4, c6) at t = 0, 2, 5; odd (c1, c3, c5, c7) at 1, 3, 4. The multipliers' operand
   // registers load at t = index (@0); products are computed a cycle later and used two cycles after that (@3), by
   // the butterflies (@3) at t = index + 3; the results load at t = index + 4, and go out one a cycle from t = 11.
   // Values are this row's, from the trace. The blue column is now; the dashed one is where the previous row is now
   // (rows overlap, sharing the hardware).
   m5_makerchip_module
\TLV
   \viz_js
      box: {width: 1560, height: 1060, fill: "#fbfbfb", strokeWidth: 0},
      init() {
         // [register, t, label, sources ([register, t])]
         const c = [
            ["in", 0, "even", []], ["in", 1, "odd", []], ["in", 2, "even", []], ["in", 3, "odd", []],
            ["in", 4, "odd", []], ["in", 5, "even", []],
            ["Isum", 0, "c0+c4", [["in", 0]]], ["Isum", 2, "c0-c4", [["in", 2]]],
            ["Op0", 0, "c2*C2", [["in", 0]]], ["Op0", 1, "c1*C1", [["in", 1]]], ["Op0", 3, "c1*C7", [["in", 3]]],
            ["Op0", 4, "c1*C7", [["in", 4]]], ["Op0", 5, "c2*C6", [["in", 5]]],
            ["Op1", 0, "c6*C6", [["in", 0]]], ["Op1", 1, "c7*C7", [["in", 1]]], ["Op1", 3, "c7*C1", [["in", 3]]],
            ["Op1", 4, "c7*C1", [["in", 4]]], ["Op1", 5, "c6*C2", [["in", 5]]],
            ["Op2", 1, "c5*C5", [["in", 1]]], ["Op2", 3, "c5*C3", [["in", 3]]], ["Op2", 4, "c5*C3", [["in", 4]]],
            ["Op3", 1, "c3*C3", [["in", 1]]], ["Op3", 3, "c3*C5", [["in", 3]]], ["Op3", 4, "c3*C5", [["in", 4]]],
            ["Op4", 1, "Isum*C4", [["Isum", 0]]], ["Op4", 5, "Isum*C4", [["Isum", 2]]],
            // Butterflies (@3, t = index + 3).
            ["Ot3", 3, "m0+m1", [["mul0", 3], ["mul1", 3]]],
            ["Os7", 4, "m0+m1", [["mul0", 4], ["mul1", 4]]], ["Os6", 4, "m2+m3", [["mul2", 4], ["mul3", 4]]],
            ["Ot0", 4, "m4", [["mul4", 4]]],
            ["Ot0", 5, "Ot0+Ot3", [["Ot0", 4], ["Ot3", 3]]], ["Ot3", 5, "Ot0-Ot3", [["Ot0", 4], ["Ot3", 3]]],
            ["Ot7", 5, "Os6+Os7", [["Os6", 4], ["Os7", 4]]],
            ["Ot4", 6, "m0-m1+m2-m3", [["mul0", 6], ["mul1", 6], ["mul2", 6], ["mul3", 6]]],
            ["Ot0", 7, "m0-m1", [["mul0", 7], ["mul1", 7]]], ["Os5", 7, "m2-m3", [["mul2", 7], ["mul3", 7]]],
            ["Ot3", 8, "m0-m1", [["mul0", 8], ["mul1", 8]]], ["Ot4", 8, "m4", [["mul4", 8]]],
            ["Ot5", 8, "Ot0-Os5", [["Ot0", 7], ["Os5", 7]]], ["Ot6", 8, "Os7-Os6", [["Os7", 4], ["Os6", 4]]],
            ["Ot1", 9, "Ot4+Ot3", [["Ot4", 8], ["Ot3", 8]]], ["Ot2", 9, "Ot4-Ot3", [["Ot4", 8], ["Ot3", 8]]],
            ["Ot65", 9, "Ot6-Ot5", [["Ot6", 8], ["Ot5", 8]]], ["Ot56", 9, "Ot5+Ot6", [["Ot5", 8], ["Ot6", 8]]],
            ["Os5", 10, "Ot65*181/256", [["Ot65", 9]]], ["Os6", 10, "Ot56*181/256", [["Ot56", 9]]],
            // Results (t = index + 4), scaled.
            ["Res0", 7, "Ot0+Ot7", [["Ot0", 5], ["Ot7", 5]]], ["Held", 7, "Ot0-Ot7", [["Ot0", 5], ["Ot7", 5]]],
            ["Res3", 7, "Ot3+Ot4", [["Ot3", 5], ["Ot4", 6]]], ["Res4", 7, "Ot3-Ot4", [["Ot3", 5], ["Ot4", 6]]],
            ["Res7", 10, "Held", [["Held", 7]]],
            ["Res1", 11, "Ot1+Os6", [["Ot1", 9], ["Os6", 10]]], ["Res6", 11, "Ot1-Os6", [["Ot1", 9], ["Os6", 10]]],
            ["Res2", 11, "Ot2+Os5", [["Ot2", 9], ["Os5", 10]]], ["Res5", 11, "Ot2-Os5", [["Ot2", 9], ["Os5", 10]]],
         ];
         // The products: each multiplier's operands (t), used by the butterflies at t + 3.
         c.filter(x => x[0].startsWith("Op")).forEach(([r, t]) =>
            c.push(["mul" + r[2], t + 3, "m" + r[2], [[r, t]]]));
         // The outputs, one a cycle.
         [7, 11, 11, 7, 7, 11, 11, 10].forEach((t, i) => c.push(["out", 11 + i, "y" + i, [["Res" + i, t]]]));
         this.cells = c;
         // Rows (top to bottom), with the signal holding each register's value, and the cycle after its load (t)
         // that the value appears in the signal.
         this.rows = [["in", "", 0], ["Isum", "Isum_a0", 1],
                      ...[0, 1, 2, 3, 4].map(i => ["Op" + i, `op${i}_a1`, 1]),
                      ...[0, 1, 2, 3, 4].map(i => ["mul" + i, `mul${i}_a3`, 0]),
                      ...["Ot0", "Ot1", "Ot2", "Ot3", "Ot4", "Ot5", "Ot6", "Ot7", "Os5", "Os6", "Os7", "Ot65", "Ot56", "Held"]
                         .map(r => [r, r + "_a3", 1]),
                      ...[0, 1, 2, 3, 4, 5, 6, 7].map(i => ["Res" + i, `Res${i}_a3`, 1]), ["out", "", 0]];
         this.groups = [["inputs (@0)", 0, 0], ["operands (@0)", 1, 6], ["products (@3)", 7, 11],
                        ["butterflies (@3)", 12, 25], ["results", 26, 33], ["output", 34, 34]];
         return {};
      },
      render() {
         const P = "jpeg_idct_tb.dut.u_x.", T = 19, L = 160, COL = 72, ROW = 27, TOP = 70;
         const objs = [], font = {fontFamily: "monospace"};
         const text = (s, l, t, o = {}) => objs.push(new fabric.Text(String(s), {left: l, top: t, fontSize: 11, ...font, ...o}));
         const rect = (l, t, w, h, o) => objs.push(new fabric.Rect({left: l, top: t, width: w, height: h, strokeWidth: 0, ...o}));
         const rowOf = {}; this.rows.forEach((r, i) => rowOf[r[0]] = i);
         const x = t => L + t * COL, y = r => TOP + rowOf[r] * ROW;
         const s32 = v => v >= 2147483648 ? v - 4294967296 : v;
         const short = v => Math.abs(v) < 100000 ? String(v) : (v / 1e6).toFixed(1) + "M";
         // This row: the latest first input (index 0 at @0) at or before now; and the previous row.
         const at = (name, cyc) => this.sigVal(P + "u_idct.IDCT_" + name, cyc);
         const starts = [];
         for (let o = 0; o <= 40 && starts.length < 2; o++)
            if (at("valid_a0", -o).asBool(false) && at("idx_a0", -o).asInt(-1) === 0) starts.push(-o);
         const s = starts.length ? starts[0] : 0, now = -s, prev = starts.length > 1 ? -starts[1] : null;
         // Columns.
         for (let t = 0; t < T; t++) {
            if (t === now) rect(x(t), TOP - 22, COL - 2, ROW * this.rows.length + 22, {fill: "#dbeafe"});
            if (t === prev) rect(x(t), TOP - 22, COL - 2, ROW * this.rows.length + 22,
                                 {fill: "transparent", stroke: "#93c5fd", strokeWidth: 2, strokeDashArray: [5, 4]});
            text("t" + t, x(t) + 4, TOP - 18, {fontWeight: "bold"});
         }
         // Rows and stage groups.
         this.groups.forEach(([g, a, b], i) => {
            rect(4, TOP + a * ROW, L - 8, (b - a + 1) * ROW - 2, {fill: i % 2 ? "#eef2f7" : "#f6f1e7"});
            text(g, 8, TOP + a * ROW + 3, {fontSize: 10, fill: "#555"});
         });
         this.rows.forEach(([r]) => text(r, L - 56, y(r) + 7, {fontWeight: "bold"}));
         // Arcs, under the cells: emphasized where they feed what's computed now.
         this.cells.forEach(([r, t, , src]) => src.forEach(([sr, st]) => {
            const x1 = x(st) + COL - 8, y1 = y(sr) + ROW / 2, x2 = x(t) + 2, y2 = y(r) + ROW / 2, live = t === now;
            const dx = Math.max(24, (x2 - x1) / 2);
            objs.push(new fabric.Path(`M ${x1} ${y1} C ${x1 + dx} ${y1} ${x2 - dx} ${y2} ${x2} ${y2}`,
                                      {fill: "", stroke: live ? "#2563eb" : "#c8ccd4", strokeWidth: live ? 2 : 1}));
         }));
         // Cells: what's computed, and this row's value.
         const sigOf = {}; this.rows.forEach(([r, sig, d]) => sigOf[r] = [sig, d]);
         this.cells.forEach(([r, t, label]) => {
            const live = t === now, [sig, d] = sigOf[r];
            rect(x(t), y(r) + 1, COL - 8, ROW - 3, {fill: live ? "#fde68a" : "#ffffff", stroke: "#9aa3b2", strokeWidth: 1});
            text(label, x(t) + 3, y(r) + 2, {fontSize: 10});
            const cyc = s + t + d;
            const v = r === "out" ? s32(this.sigVal(P + "outport_data_o", cyc).asInt(0)) :
                      sig ? (r.startsWith("Op") ? s32(at(sig, cyc).asInt(0)) : s32(at(sig, cyc).asInt(0))) : null;
            if (v !== null) text(short(v), x(t) + 3, y(r) + 13, {fontSize: 9, fill: "#555"});
         });
         text("JPEG IDCT (jpeg_idct_x): the computation graph of one row, by cycle from its first input", 8, 8,
              {fontSize: 18, fontWeight: "bold"});
         text("Indexes: operands t, products t+1 (used t+3), butterflies t+3, results t+4.  Ck = cos(k pi/16) x 4096." +
              "  Products m0-m4 are the outputs of the multipliers, used three cycles after its operands load.", 8, 34, {fontSize: 11, fill: "#555"});
         return objs;
      }
\SV
   endmodule

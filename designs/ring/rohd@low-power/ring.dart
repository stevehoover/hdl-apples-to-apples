// The ring (../SPEC.md) in ROHD, low-power (@low-power): each stop's packet register is clocked by a ROHD-HCL
// ClockGate, enabled only when the stop forwards a packet. The gate's clock generator (its customization hook) is
// an integrated clock gate cell, Icg. Wrapped as ring_dut as in ../rohd/ring.dart.
import 'dart:io';

// BEGIN-COMPONENT
import 'package:rohd/rohd.dart';
import 'package:rohd_hcl/rohd_hcl.dart';

// BEGIN-CORE
class Packet extends LogicStructure {
  Logic get dest => elements[0];
  Logic get data => elements[1];

  Packet(int n, int w, {String name = 'packet'})
      : super([Logic(name: 'dest', width: n.log2Ceil), Logic(name: 'data', width: w)], name: name);
  Packet._clone(Packet p, {String? name}) : super(p.elements.map((e) => e.clone()), name: name ?? p.name);

  @override
  Packet clone({String? name}) => Packet._clone(this, name: name);
}
// END-CORE

/// An integrated clock gate: sky130's ICG cell for synthesis, or its behavior (also ROHD's simulation model).
class Icg extends Module with SystemVerilog {
  Logic get gclk => output('gclk');

  Icg(Logic clk, Logic en) : super(name: 'icg', definitionName: 'Icg') {
    clk = addInput('clk', clk);
    en = addInput('en', en);
    addOutput('gclk') <= clk & flop(~clk, en);
  }

  @override
  String? definitionVerilog(String definitionType) => '''
module $definitionType (input logic clk, en, output logic gclk);
`ifdef SYNTHESIS
   sky130_fd_sc_hd__dlclkp_1 icg (.GCLK(gclk), .CLK(clk), .GATE(en));
`else
   logic en_latched;
   always_latch if (!clk) en_latched = en;
   assign gclk = clk && en_latched;
`endif
endmodule''';
}

class Ring extends Module {
  Ring(Logic clk, Logic reset, List<ReadyValidInterface<Packet>> inp, List<ValidOnlyInterface<Logic>> out)
      : super(name: 'ring', definitionName: 'ring') {
    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    final n = inp.length;
    inp = [for (var i = 0; i < n; i++) addPairInterfacePorts(inp[i], PairRole.consumer, uniquify: (s) => 'in${i}_$s')];
    out = [for (var i = 0; i < n; i++) addPairInterfacePorts(out[i], PairRole.provider, uniquify: (s) => 'out${i}_$s')];
    // BEGIN-CORE
    // Written by each stop, for the next.
    final ringValid = [for (var i = 0; i < n; i++) Logic(name: 'ring_valid$i')];
    final ringPkt = [for (var i = 0; i < n; i++) inp[i].data.clone(name: 'ring_pkt$i')];
    final gating = ClockGateControlInterface(gatedClockGenerator: (intf, clk, en) => Icg(clk, en).gclk);
    for (var i = 0; i < n; i++) {
      final up = (i + n - 1) % n;
      final pkt = mux(ringValid[up], ringPkt[up], inp[i].data);
      final valid = ringValid[up] | inp[i].valid;
      final exits = valid & pkt.dest.eq(i);
      inp[i].ready <= ~ringValid[up];
      final forward = valid & ~exits;
      ringValid[i] <= flop(clk, forward, reset: reset);
      ringPkt[i] <= flop(ClockGate(clk, enable: forward, controlIntf: gating).gatedClk, pkt);
      // END-CORE
      out[i].valid <= exits;
      out[i].data <= pkt.data;
    // BEGIN-CORE
    }
    // END-CORE
  }
}
// END-COMPONENT

/// The ring at N=4, W=16, with the testbench's flat ports (stop i uses bit i and field i of each).
class RingDut extends Module {
  RingDut(Logic clk, Logic reset, Logic inValid, Logic inDest, Logic inData) : super(definitionName: 'ring_dut') {
    const n = 4, w = 16;
    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    inValid = addInput('in_valid', inValid, width: n);
    inDest = addInput('in_dest', inDest, width: 2 * n);
    inData = addInput('in_data', inData, width: w * n);
    final inp = [for (var i = 0; i < n; i++) ReadyValidInterface(Packet(n, w))];
    final out = [for (var i = 0; i < n; i++) ValidOnlyInterface(Logic(name: 'data', width: w))];
    for (var i = 0; i < n; i++) {
      inp[i].valid <= inValid[i];
      inp[i].data.dest <= inDest.getRange(2 * i, 2 * i + 2);
      inp[i].data.data <= inData.getRange(w * i, w * i + w);
    }
    Ring(clk, reset, inp, out);
    addOutput('in_ready', width: n) <= [for (final s in inp) s.ready].rswizzle();
    addOutput('out_valid', width: n) <= [for (final s in out) s.valid].rswizzle();
    addOutput('out_data', width: w * n) <= [for (final s in out) s.data].rswizzle();
  }
}

Future<void> main(List<String> args) async {
  final ring = RingDut(Logic(), Logic(), Logic(width: 4), Logic(width: 8), Logic(width: 64));
  await ring.build();
  File('${args[0]}/ring.sv').writeAsStringSync(ring.dumpSystemVerilog());
}

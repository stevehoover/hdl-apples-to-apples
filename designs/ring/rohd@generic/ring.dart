// The ring (../SPEC.md) in ROHD, generic over the payload type (SPEC.md "Variants"), wrapped as ring_dut with 16-bit
// data (see ../rohd/ring.dart).
import 'dart:io';

// BEGIN-COMPONENT
import 'package:rohd/rohd.dart';
import 'package:rohd_hcl/rohd_hcl.dart';

/// A [payload] routed to stop [dest].
// BEGIN-CORE
class Packet<T extends Logic> extends LogicStructure {
  Logic get dest => elements[0];
  T get payload => elements[1] as T;

  Packet(Logic dest, T payload, {String name = 'packet'}) : super([dest, payload], name: name);

  @override
  Packet<T> clone({String? name}) => Packet(dest.clone(), payload.cloneTyped(), name: name ?? this.name);
}
// END-CORE

class Ring<T extends Logic> extends Module {
  Ring(Logic clk, Logic reset, List<ReadyValidInterface<Packet<T>>> inp, List<ValidOnlyInterface<T>> out)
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
    for (var i = 0; i < n; i++) {
      final up = (i + n - 1) % n;
      final pkt = mux(ringValid[up], ringPkt[up], inp[i].data);
      final valid = ringValid[up] | inp[i].valid;
      final exits = valid & pkt.dest.eq(i);
      inp[i].ready <= ~ringValid[up];
      ringValid[i] <= flop(clk, valid & ~exits, reset: reset);
      ringPkt[i] <= flop(clk, pkt);
      // END-CORE
      out[i].valid <= exits;
      out[i].data <= pkt.payload;
    // BEGIN-CORE
    }
    // END-CORE
  }
}
// END-COMPONENT

/// The ring at N=4 with 16-bit data, with the testbench's flat ports (stop i uses bit i and field i of each).
class RingDut extends Module {
  RingDut(Logic clk, Logic reset, Logic inValid, Logic inDest, Logic inData) : super(definitionName: 'ring_dut') {
    const n = 4, w = 16;
    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    inValid = addInput('in_valid', inValid, width: n);
    inDest = addInput('in_dest', inDest, width: 2 * n);
    inData = addInput('in_data', inData, width: w * n);
    Logic data() => Logic(name: 'data', width: w);
    final inp = [for (var i = 0; i < n; i++) ReadyValidInterface(Packet(Logic(name: 'dest', width: 2), data()))];
    final out = [for (var i = 0; i < n; i++) ValidOnlyInterface(data())];
    for (var i = 0; i < n; i++) {
      inp[i].valid <= inValid[i];
      inp[i].data.dest <= inDest.getRange(2 * i, 2 * i + 2);
      inp[i].data.payload <= inData.getRange(w * i, w * i + w);
    }
    Ring<Logic>(clk, reset, inp, out);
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

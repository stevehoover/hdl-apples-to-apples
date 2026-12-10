// The UART (../SPEC.md) in ROHD: a FiniteStateMachine per direction, whose states' actions drive the strobes of a
// Sequential datapath, around ROHD-HCL's Fifo, in a module with ready/valid interfaces, wrapped as uart_dut, a module
// with the testbench's flat ports.
import 'dart:io';

// BEGIN-COMPONENT
import 'package:rohd/rohd.dart';
import 'package:rohd_hcl/rohd_hcl.dart';

// BEGIN-CORE
enum Parity { none, even, odd }

enum TxState { idle, start, data, parity, stop, stop2 }

enum RxState { idle, start, data, parity, stop }

/// A received frame, as queued.
class RxFrame extends LogicStructure {
  Logic get data => elements[0];
  Logic get parityError => elements[1];
  Logic get framingError => elements[2];

  RxFrame({String name = 'frame'})
      : super([Logic(name: 'data', width: 9), Logic(name: 'parity_error'), Logic(name: 'framing_error')],
            name: name);

  @override
  RxFrame clone({String? name}) => RxFrame(name: name ?? this.name);
}
// END-CORE

class Uart extends Module {
  /// The configuration (divisor, dataBits, parity, stopBits) is constant outside reset.
  Uart(Logic clk, Logic reset, Logic divisor, Logic dataBits, Logic parity, Logic stopBits,
      ReadyValidInterface<Logic> tx, Logic rxd, ReadyValidInterface<RxFrame> rx)
      : super(name: 'uart', definitionName: 'uart') {
    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    divisor = addInput('divisor', divisor, width: 16);
    dataBits = addInput('data_bits', dataBits, width: 4);
    parity = addInput('parity', parity, width: 2);
    stopBits = addInput('stop_bits', stopBits);
    tx = addPairInterfacePorts(tx, PairRole.consumer, uniquify: (s) => 'tx_$s');
    final txd = addOutput('txd');
    rxd = addInput('rxd', rxd);
    rx = addPairInterfacePorts(rx, PairRole.provider, uniquify: (s) => 'rx_$s');
    final rxOverrun = addOutput('rx_overrun');

    // BEGIN-CORE
    // Baud ticks: one every divisor cycles; each bit lasts 16 ticks.
    final presc = Logic(name: 'presc', width: 16);
    final tick = presc.eq(divisor - 1).named('tick');
    Sequential(clk, reset: reset, [If(tick, then: [presc < 0], orElse: [presc < presc + 1])]);
    final odd = parity.eq(Parity.odd.index);
    final hasParity = parity.neq(Parity.none.index);

    // Transmitter: the FIFO, and a frame FSM that moves on at the tick ending each bit.
    final take = Logic(name: 'take'); // Start a frame with the oldest entry.
    final txFifo = Fifo(clk, reset, writeEnable: tx.valid & tx.ready, writeData: tx.data, readEnable: take, depth: 8);
    tx.ready <= ~txFifo.full;
    final txTick = Logic(name: 'tx_tick', width: 4); // Ticks into the current bit.
    final txShift = Logic(name: 'tx_shift', width: 9); // The data bits still to send, from bit 0.
    final txCount = Logic(name: 'tx_count', width: 4); // Data bits started.
    final txParity = Logic(name: 'tx_parity'); // The parity bit, over the data bits started.
    final bitEnd = (tick & txTick.eq(15)).named('bit_end');
    final dataDone = txCount.eq(dataBits);
    final nextFrame = bitEnd & ~txFifo.empty; // Back to back, at the end of the last stop bit.
    final sendData = Logic(name: 'send_data'), sendParity = Logic(name: 'send_parity');
    final sendStop = Logic(name: 'send_stop');
    final txFsm = FiniteStateMachine<TxState>(clk, reset, TxState.idle, setupActions: [
      take < 0,
      sendData < 0,
      sendParity < 0,
      sendStop < 0,
    ], [
      State(TxState.idle, events: {tick & ~txFifo.empty: TxState.start}, actions: [take < tick & ~txFifo.empty]),
      State(TxState.start, events: {bitEnd: TxState.data}, actions: [sendData < bitEnd]),
      State(TxState.data, conditionalType: ConditionalType.priority, events: {
        bitEnd & dataDone & hasParity: TxState.parity,
        bitEnd & dataDone: TxState.stop,
      }, actions: [
        sendData < bitEnd & ~dataDone,
        sendParity < bitEnd & dataDone & hasParity,
        sendStop < bitEnd & dataDone & ~hasParity,
      ]),
      State(TxState.parity, events: {bitEnd: TxState.stop}, actions: [sendStop < bitEnd]),
      State(TxState.stop, conditionalType: ConditionalType.priority, events: {
        bitEnd & stopBits: TxState.stop2,
        nextFrame: TxState.start,
        bitEnd: TxState.idle,
      }, actions: [take < nextFrame & ~stopBits]),
      State(TxState.stop2, conditionalType: ConditionalType.priority, events: {
        nextFrame: TxState.start,
        bitEnd: TxState.idle,
      }, actions: [take < nextFrame]),
    ]);
    Sequential(clk, reset: reset, resetValues: {txd: 1}, [
      If.block([
        Iff(take, [txd < 0]),
        ElseIf(sendData, [txd < txShift[0]]),
        ElseIf(sendParity, [txd < txParity]),
        ElseIf(sendStop, [txd < 1]),
      ]),
    ]);
    Sequential(clk, [
      If.block([
        Iff(take, [txTick < 0, txShift < txFifo.readData, txCount < 0, txParity < odd]),
        ElseIf(tick & txFsm.currentState.neq(TxState.idle), [txTick < txTick + 1]),
      ]),
      If(sendData, then: [
        txShift < txShift >>> 1,
        txCount < txCount + 1,
        txParity < txParity ^ txShift[0],
      ]),
    ]);

    // Receiver: a synchronizer, and a frame FSM that takes each bit as the majority of its samples 7-9 (of 16, one
    // per tick), deciding at sample 9.
    final line = flop(clk, flop(clk, rxd, reset: reset, resetValue: 1), reset: reset, resetValue: 1).named('line');
    final sample = Logic(name: 'sample', width: 4); // The sample number of the next tick.
    final history = Logic(name: 'history', width: 2); // Samples 7 and 8.
    final majority = (history[0] & history[1] | line & (history[0] | history[1])).named('majority');
    final decide = (tick & sample.eq(9)).named('decide');
    final rxCount = Logic(name: 'rx_count', width: 4); // Data bits received.
    final rxData = Logic(name: 'rx_data', width: 9);
    final rxParity = Logic(name: 'rx_parity'); // The expected parity bit, over the data bits received.
    final rxPerr = Logic(name: 'rx_perr');
    final lastData = rxCount.eq(dataBits - 1);
    final storeData = Logic(name: 'store_data'), storeParity = Logic(name: 'store_parity');
    final complete = Logic(name: 'complete');
    final rxFsm = FiniteStateMachine<RxState>(clk, reset, RxState.idle, setupActions: [
      storeData < 0,
      storeParity < 0,
      complete < 0,
    ], [
      State(RxState.idle, events: {tick & ~line: RxState.start}, actions: []),
      State(RxState.start, conditionalType: ConditionalType.priority, events: {
        decide & majority: RxState.idle, // A glitch, not a start bit.
        decide: RxState.data,
      }, actions: []),
      State(RxState.data, conditionalType: ConditionalType.priority, events: {
        decide & lastData & hasParity: RxState.parity,
        decide & lastData: RxState.stop,
      }, actions: [storeData < decide]),
      State(RxState.parity, events: {decide: RxState.stop}, actions: [storeParity < decide]),
      // The first stop bit completes the frame.
      State(RxState.stop, events: {decide: RxState.idle}, actions: [complete < decide]),
    ]);
    final entry = RxFrame(name: 'entry');
    entry.data <= rxData;
    entry.parityError <= rxPerr;
    entry.framingError <= ~majority;
    final rxWrite = Logic(name: 'rx_write');
    final rxFifo = Fifo(clk, reset, writeEnable: rxWrite, writeData: entry, readEnable: rx.valid & rx.ready, depth: 8);
    rxWrite <= complete & ~rxFifo.full;
    rx.valid <= ~rxFifo.empty;
    Sequential(clk, reset: reset, [rxOverrun < complete & rxFifo.full]);
    Sequential(clk, [
      If.block([
        Iff(rxFsm.currentState.eq(RxState.idle), [
          If(tick & ~line, then: [sample < 1, rxCount < 0, rxData < 0, rxParity < odd, rxPerr < 0]),
        ]),
        ElseIf(tick, [
          sample < sample + 1,
          If(sample.eq(7) | sample.eq(8), then: [history < [history[0], line].swizzle()]),
        ]),
      ]),
      If(storeData, then: [
        rxData < rxData | majority.zeroExtend(9) << rxCount,
        rxCount < rxCount + 1,
        rxParity < rxParity ^ majority,
      ]),
      If(storeParity, then: [rxPerr < majority.neq(rxParity)]),
    ]);
    // END-CORE
    rx.data <= rxFifo.readData;
  }
}
// END-COMPONENT

/// The UART with the testbench's flat ports.
class UartDut extends Module {
  UartDut(Logic clk, Logic reset, Logic divisor, Logic dataBits, Logic parity, Logic stopBits, Logic txValid,
      Logic txData, Logic rxd, Logic rxReady)
      : super(definitionName: 'uart_dut') {
    final tx = ReadyValidInterface(Logic(name: 'data', width: 9));
    final rx = ReadyValidInterface(RxFrame());
    final uart = Uart(addInput('clk', clk), addInput('reset', reset), addInput('divisor', divisor, width: 16),
        addInput('data_bits', dataBits, width: 4), addInput('parity', parity, width: 2),
        addInput('stop_bits', stopBits), tx, addInput('rxd', rxd), rx);
    tx.valid <= addInput('tx_valid', txValid);
    tx.data <= addInput('tx_data', txData, width: 9);
    rx.ready <= addInput('rx_ready', rxReady);
    addOutput('tx_ready') <= tx.ready;
    addOutput('txd') <= uart.output('txd');
    addOutput('rx_valid') <= rx.valid;
    addOutput('rx_data', width: 9) <= rx.data.data;
    addOutput('rx_parity_error') <= rx.data.parityError;
    addOutput('rx_framing_error') <= rx.data.framingError;
    addOutput('rx_overrun') <= uart.output('rx_overrun');
  }
}

Future<void> main(List<String> args) async {
  final uart = UartDut(Logic(), Logic(), Logic(width: 16), Logic(width: 4), Logic(width: 2), Logic(), Logic(),
      Logic(width: 9), Logic(), Logic());
  await uart.build();
  File('${args[0]}/uart.sv').writeAsStringSync(uart.dumpSystemVerilog());
}

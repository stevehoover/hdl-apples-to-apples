(* The UART (../SPEC.md) in Hardcaml: Always state machines for the transmitter and receiver, and Hardcaml's Fifo.
   Prints the Verilog. *)
(* BEGIN-COMPONENT *)
open! Core
open Hardcaml
open Signal

(* BEGIN-CORE *)
module Config = struct
  type 'a t =
    { divisor : 'a [@bits 16]
    ; data_bits : 'a [@bits 4]
    ; parity : 'a [@bits 2]
    ; stop_bits : 'a
    }
  [@@deriving hardcaml]
end

module Rx_entry = struct
  type 'a t =
    { data : 'a [@bits 9]
    ; parity_error : 'a
    ; framing_error : 'a
    }
  [@@deriving hardcaml]
end

(* The bit of the frame being sent, or to be decided next when receiving. *)
module State = struct
  type t =
    | Idle
    | Start
    | Data
    | Parity
    | Stop
  [@@deriving sexp_of, compare, enumerate]
end
(* END-CORE *)

module I = struct
  type 'a t =
    { clk : 'a
    ; reset : 'a
    ; config : 'a Config.t
    ; tx_valid : 'a
    ; tx_data : 'a [@bits 9]
    ; rxd : 'a
    ; rx_ready : 'a
    }
  [@@deriving hardcaml]
end

module O = struct
  type 'a t =
    { tx_ready : 'a
    ; txd : 'a
    ; rx_valid : 'a
    ; rx : 'a Rx_entry.t [@rtlprefix "rx_"]
    ; rx_overrun : 'a
    }
  [@@deriving hardcaml]
end

let create (i : _ I.t) : _ O.t =
  (* BEGIN-CORE *)
  let open Always in
  let spec = Reg_spec.create ~clock:i.clk () in (* For data registers, not reset. *)
  let spec_clear = Reg_spec.create ~clock:i.clk ~clear:i.reset () in
  let spec_high = Reg_spec.override spec_clear ~clear_to:vdd in
  let c = i.config in
  let parity_on = c.parity <>:. 0 in
  let odd = c.parity ==:. 2 in
  let last_data count = count ==: c.data_bits -:. 1 in
  (* Showahead: q is the oldest entry, from a register that adds one entry to the RAM's capacity. *)
  let fifo ~wr ~d ~rd =
    Fifo.create ~showahead:true ~ram_attributes:[ Rtl_attribute.Vivado.Ram_style.distributed ] () ~capacity:7
      ~clock:i.clk ~clear:i.reset ~wr ~d ~rd
  in
  let presc = Variable.reg spec_clear ~width:16 in
  let tick = presc.value ==: c.divisor -:. 1 in
  (* Transmitter *)
  let tx = State_machine.create (module State) spec_clear in
  let tx_take = Variable.wire ~default:gnd in
  let tx_fifo = fifo ~wr:i.tx_valid ~d:i.tx_data ~rd:tx_take.value in
  let tx_tick = Variable.reg spec ~width:4 in (* Ticks into the bit. *)
  let tx_count = Variable.reg spec ~width:4 in (* Data bits, then stop bits, sent. *)
  let tx_shift = Variable.reg spec ~width:9 in
  let tx_parity = Variable.reg spec ~width:1 in (* The parity bit for the data bits so far. *)
  let txd = Variable.reg spec_high ~width:1 in
  let send state b = proc [ tx.set_next state; txd <-- b ] in
  let next_frame =
    if_ tx_fifo.empty
      [ send Idle vdd ]
      [ tx_take <-- vdd
      ; tx_shift <-- tx_fifo.q
      ; tx_tick <--. 0
      ; tx_count <--. 0
      ; tx_parity <-- odd
      ; send Start gnd
      ]
  in
  let data_bit = lsb tx_shift.value in
  let sent = tx_tick.value ==:. 15 in
  (* Receiver *)
  let line = pipeline spec_high ~n:2 i.rxd in
  let rx = State_machine.create (module State) spec_clear in
  let rx_tick = Variable.reg spec ~width:4 in (* The last sample's number. *)
  let rx_count = Variable.reg spec ~width:4 in
  let rx_data = Variable.reg spec ~width:9 in (* Cleared at the start, then set by index. *)
  let rx_parity = Variable.reg spec ~width:1 in
  let rx_parity_error = Variable.reg spec ~width:1 in
  let recent = Variable.reg spec ~width:2 in (* Samples 7 and 8. *)
  let rx_done = Variable.wire ~default:gnd in
  let mid = rx_tick.value ==:. 8 in (* This tick is sample 9. *)
  let v =
    let a, b = recent.value.:(1), recent.value.:(0) in
    a &: b |: (line &: (a |: b))
  in
  let entry =
    { Rx_entry.data = rx_data.value
    ; parity_error = rx_parity_error.value
    ; framing_error = ~:v
    }
  in
  let rx_fifo = fifo ~wr:rx_done.value ~d:(Rx_entry.Of_signal.pack entry) ~rd:i.rx_ready in
  compile
    [ if_ tick [ presc <--. 0 ] [ presc <-- presc.value +:. 1 ]
    ; when_ tick
        [ unless (tx.is Idle) [ tx_tick <-- tx_tick.value +:. 1 ]
        ; tx.switch
            [ Idle, [ next_frame ]
            ; Start, [ when_ sent [ send Data data_bit ] ]
            ; ( Data
              , [ when_ sent
                    [ tx_shift <-- srl tx_shift.value 1
                    ; tx_parity <-- tx_parity.value ^: data_bit
                    ; tx_count <-- tx_count.value +:. 1
                    ; if_ (last_data tx_count.value)
                        [ tx_count <--. 0
                        ; if_ parity_on [ send Parity (tx_parity.value ^: data_bit) ] [ send Stop vdd ]
                        ]
                        [ send Data tx_shift.value.:(1) ]
                    ]
                ] )
            ; Parity, [ when_ sent [ send Stop vdd ] ]
            ; Stop, [ when_ sent [ if_ (lsb tx_count.value ==: c.stop_bits) [ next_frame ] [ tx_count <--. 1 ] ] ]
            ]
        ; unless (rx.is Idle)
            [ rx_tick <-- rx_tick.value +:. 1
            ; when_ (rx_tick.value ==:. 6 |: (rx_tick.value ==:. 7)) [ recent <-- lsb recent.value @: line ]
            ]
        ; rx.switch
            [ ( Idle
              , [ when_ ~:line
                    [ rx_tick <--. 0
                    ; rx_count <--. 0
                    ; rx_data <--. 0
                    ; rx_parity <-- odd
                    ; rx_parity_error <--. 0
                    ; rx.set_next Start
                    ]
                ] )
            ; Start, [ when_ mid [ if_ v [ rx.set_next Idle ] [ rx.set_next Data ] ] ]
            ; ( Data
              , [ when_ mid
                    [ rx_data <-- (rx_data.value |: mux2 v (sel_bottom (binary_to_onehot rx_count.value) 9) (zero 9))
                    ; rx_parity <-- rx_parity.value ^: v
                    ; rx_count <-- rx_count.value +:. 1
                    ; when_ (last_data rx_count.value)
                        [ if_ parity_on [ rx.set_next Parity ] [ rx.set_next Stop ] ]
                    ]
                ] )
            ; Parity, [ when_ mid [ rx_parity_error <-- (v ^: rx_parity.value); rx.set_next Stop ] ]
            ; Stop, [ when_ mid [ rx_done <-- vdd; rx.set_next Idle ] ]
            ]
        ]
    ];
  { O.tx_ready = ~:(tx_fifo.full)
  ; txd = txd.value
  ; rx_valid = ~:(rx_fifo.empty)
  ; rx = Rx_entry.Of_signal.unpack rx_fifo.q
  ; rx_overrun = reg spec_clear (rx_done.value &: rx_fifo.full)
  }
  (* END-CORE *)
(* END-COMPONENT *)

let () =
  let module Circuit = Circuit.With_interface (I) (O) in
  Rtl.print Verilog (Circuit.create_exn ~name:"uart_dut" create)

"""Fanout buffering of a synthesized netlist (Yosys JSON): the flow's stand-in for a physical flow's design repair.

Yosys and ABC leave high-fanout nets unbuffered (a RAM read select driving thousands of pins), and OpenSTA then
extrapolates those loads' delay and internal power far past the Liberty tables, so timing and power would depend on
how ABC happened to map such nets rather than on the design (METRICS.md "Timing and power"). This gives every net
more than MAX_FANOUT cell input loads a tree of buffers, each driving at most MAX_FANOUT. Clock nets (those reaching
a CLK pin) are left alone: the flow's clocks are ideal.
"""
import collections
import json

MAX_FANOUT = 16
BUFFER = "sky130_fd_sc_hd__buf_4"


def buffer_fanout(src, dst):
    """Read Yosys JSON src, buffer each module's high-fanout nets, write dst. Returns the buffers added."""
    design = json.loads(src.read_text())
    # (Without the cell library's blackbox modules, which the reader of dst gets from the Liberty file.)
    design["modules"] = {k: m for k, m in design["modules"].items() if not m.get("attributes", {}).get("blackbox")}
    added = 0
    for module in design["modules"].values():
        cells, nets = module["cells"], module["netnames"]
        loads, clocks = collections.defaultdict(list), set()
        last = 1
        for name, cell in cells.items():
            for pin, bits in cell["connections"].items():
                last = max([last, *(b for b in bits if isinstance(b, int))])
                if cell.get("port_directions", {}).get(pin) != "input":
                    continue
                for i, b in enumerate(bits):
                    if isinstance(b, int):  # (Not a constant.)
                        loads[b].append((name, pin, i))
                        if pin == "CLK":
                            clocks.add(b)
        for net in nets.values():
            last = max([last, *(b for b in net["bits"] if isinstance(b, int))])
        for bit, level in loads.items():
            if bit in clocks or len(level) <= MAX_FANOUT:
                continue
            while len(level) > MAX_FANOUT:  # Buffer groups of loads; then group the buffers, until the driver's few.
                groups, level = [level[k:k + MAX_FANOUT] for k in range(0, len(level), MAX_FANOUT)], []
                for group in groups:
                    last += 1
                    added += 1
                    name = f"fanbuf_{added}"
                    cells[name] = {"hide_name": 0, "type": BUFFER, "parameters": {}, "attributes": {},
                                   "port_directions": {"A": "input", "X": "output"},
                                   "connections": {"A": [bit], "X": [last]}}
                    nets[f"{name}_X"] = {"hide_name": 0, "bits": [last], "attributes": {}}
                    for cell, pin, i in group:
                        cells[cell]["connections"][pin][i] = last
                    level.append((name, "A", 0))
    dst.write_text(json.dumps(design))
    return added

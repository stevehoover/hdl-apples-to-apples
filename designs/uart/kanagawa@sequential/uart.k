// The UART (../SPEC.md "Variants", @sequential) in Kanagawa, in its sequential style: threads (a transmitter, a
// receiver and a delivery thread, started by a [[reset]] function) that wait for the times they act on, the library's
// FIFOs (data.fifo), and the host's streams as a method (transmit) and a callback (received), all scheduled by the
// compiler. RTL remains where Kanagawa has no other way: a method called every cycle (cycle, a [[latency(0)]] method,
// as in ../kanagawa) is the only way to read a wire every cycle and drive one continuously, so it samples rxd, counts
// ticks, timestamps the line's falling edges and returns txd, which the transmitter writes. Each thread waits for a
// tick count (`wait`) rather than counting ticks, so the cycles its code takes don't accumulate; but its reaction is
// late by those cycles (several, at each loop's back edge), so the receiver measures from the timestamp of the edge it
// reacts to, and the transmitter takes its next byte while the last stop bit is still on the line.
// The target device, device/asic, sizes the compiler's FIFOs for standard cells (see its header).
//
// Not passing gate-level simulation (see toolchains/kanagawa/README.md): threads need Kanagawa's own reset (rst) to
// initialize, and after it the design is blind for its startup (~20 cycles), while the testbench starts a frame on rxd
// a cycle after each reset. So, as in ../kanagawa, rst is tied low and the spec's reset is an argument (a soft reset:
// the epoch, a count of resets, tags queued work, and work from an earlier epoch is dropped), relying on the runtime's
// power-up values to initialize the threads, which RTL simulation has and a netlist doesn't.

// BEGIN-COMPONENT
import control.wait
import data.bits
import data.fifo

// BEGIN-CORE
enum Parity : uint2
{
    None,
    Even,
    Odd
}

// END-CORE
// The line control and divisor settings (constant except during reset).
struct Config
{
    uint16 divisor;
    uint4 data_bits;
    Parity parity;
    uint1 stop_bits;
}

// BEGIN-CORE
struct RxFrame
{
    uint9 data;
    bool parity_error;
    bool framing_error;
}

// A FIFO entry, with the epoch it was queued in.
template <typename T>
struct Queued
{
    T value;
    uint2 epoch;
}

// The parity bit transmitted with data (which has no bits above data_bits).
inline bool parity_bit(Config c, uint9 data)
{
    return reduction_xor(data) != (c.parity == Parity::Odd);
}

// END-CORE
class Uart
{
private:
    [[async]] (RxFrame frame) -> void received;
    [[async]] () -> void overrun;

    // BEGIN-CORE
    Config _config;
    uint16 _prescaler;
    uint8 _ticks;     // Counts ticks (wrapping).
    uint2 _sync = 3;  // The synchronizer, its output in bit 1.
    uint8 _fell;      // _ticks when the line last fell.
    uint1 _txd = 1;
    bool _reset;
    uint2 _epoch;
    FIFO<Queued<uint9>, 8> _tx_fifo;
    fifo_nb<Queued<RxFrame>, 8> _rx_fifo;

    // Waits for tick t (or a reset after epoch e), returning the line.
    inline uint1 line_at(uint8 t, uint2 e)
    {
        return wait([t, e]() { return make_optional(cast<int8>(_ticks - t) >= 0 || _epoch != e,
                                                    cast<uint1>(_sync >> 1)); });
    }

    [[reset]] void start()
    {
        transmitter();
        receiver();
        deliver();
    }

    [[async, max_threads(1)]] void transmitter()
    {
        uint8 t = _ticks;  // The end of the last frame.
        do
        {
            // A byte that comes before the last frame ends starts the next frame at its end.
            const bool idle = wait([t]() { const bool ended = cast<int8>(_ticks - t) >= 0;
                                           return make_optional(ended || _tx_fifo.count() != 0, ended); });
            const auto byte = _tx_fifo.dequeue();
            if (idle)
            {
                t = _ticks + 1;
            }
            if (byte.epoch == _epoch)
            {
                const uint9 data = byte.value & ((1 << _config.data_bits) - 1);
                const uint4 has_parity = _config.parity != Parity::None ? 1 : 0;
                // A start bit, the data, the parity bit (if enabled) and the stop bits.
                uint13 frame = (0x1FFF << (_config.data_bits + has_parity + 1)) |
                               (cast<uint1>(parity_bit(_config, data)) << (_config.data_bits + 1)) | (data << 1);
                uint4 left = _config.data_bits + has_parity + 2 + _config.stop_bits;
                do
                {
                    line_at(t, byte.epoch);
                    _txd = byte.epoch == _epoch ? cast<uint1>(frame) : 1;
                    frame = frame >> 1;
                    t += 16;
                    left--;
                } while (left != 0 && byte.epoch == _epoch);
            }
        } while (true);
    }

    [[async, max_threads(1)]] void receiver()
    {
        do
        {
            uint8 t;  // The middle of the current bit.
            uint2 e;
            do
            {
                t = wait([]() { return make_optional((_sync >> 1) == 0, _fell); }) + 8;
                e = _epoch;
            } while (line_at(t, e) == 1);  // (A glitch.)
            uint9 data = 0;
            uint4 i = 0;
            do
            {
                t += 16;
                data |= cast<uint9>(line_at(t, e)) << i;
                i++;
            } while (i != _config.data_bits);
            bool parity_error = false;
            if (_config.parity != Parity::None)
            {
                t += 16;
                parity_error = (line_at(t, e) == 1) != parity_bit(_config, data);
            }
            t += 16;
            const bool framing_error = line_at(t, e) == 0;
            if (e == _epoch)
            {
                bool room;
                atomic
                {
                    room = _rx_fifo.check_and_reserve();
                }
                if (room)
                {
                    _rx_fifo.enqueue({{data, parity_error, framing_error}, e});
                }
                else
                {
                    overrun();
                }
            }
        } while (true);
    }

    [[async, max_threads(1)]] void deliver()
    {
        do
        {
            wait([]() { return !_rx_fifo.empty(); });
            const auto entry = _rx_fifo.front();
            _rx_fifo.pop();
            if (entry.epoch == _epoch)
            {
                received(entry.value);
            }
        } while (true);
    }
    // END-CORE

public:
    // The host's transmit stream (with the spec's reset, which drops a byte offered during it).
    [[async, max_threads(1)]] void transmit(uint9 data, bool reset)
    {
        // BEGIN-CORE
        if (!reset)
        {
            _tx_fifo.enqueue({data, _epoch});
        }
        // END-CORE
    }

    // One cycle of the line: the caller calls it every cycle, with the spec's reset.
    [[latency(0)]] uint1 cycle(bool reset, Config c, uint1 rxd)
    {
        // BEGIN-CORE
        _config = c;
        const bool tick = _prescaler == c.divisor - 1;
        _prescaler = tick || reset ? 0 : _prescaler + 1;
        if (tick)
        {
            _ticks++;
        }
        if (_sync == 0b10)
        {
            _fell = _ticks;
        }
        _sync = concat(cast<uint1>(_sync), rxd);
        if (reset && !_reset)
        {
            _epoch++;
        }
        _reset = reset;
        // END-CORE
        return _txd;
    }
}
// END-COMPONENT

[[name("uart")]] export Uart;

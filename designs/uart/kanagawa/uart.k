// The UART (../SPEC.md) in Kanagawa: a class per direction, each owning its state machine and FIFO, written in the
// sequential style (a member read after a write in the same call sees the new value; the last write is registered).
// As for the ring and the riscv (toolchains/kanagawa/README.md), the spec's cycle-level timing is RTL in Kanagawa
// syntax: a method, cycle, computes one clock cycle combinationally, the caller calling it every cycle, with the
// spec's reset as an argument. The compiler's threads can't meet the spec: an exported method's
// ready is its own call FIFO's occupancy and its result arrives cycles later, a loop takes several cycles per
// iteration, and the design starts long after reset. The FIFOs are registers: the library's (data.fifo) are memories,
// which a [[latency(0)]] method can't access ("[[schedule()]] constraints are impossible to satisfy").

// BEGIN-COMPONENT
import data.bits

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

// END-CORE
struct Outputs
{
    bool tx_ready;
    uint1 txd;
    optional<RxFrame> rx;
    bool rx_overrun;
}

// BEGIN-CORE
// The parity bit for data (its bits above data_bits are ignored).
inline bool parity_bit(Config c, uint9 data)
{
    return reduction_xor(data & ((1 << c.data_bits) - 1)) != (c.parity == Parity::Odd);
}

// A FIFO of N (a power of 2) registers. Its state is as of the start of the cycle until update, which pushes and
// pops.
template <typename T, auto N>
class Queue
{
private:
    T[N] _items;
    index_t<2 * N> _wr;  // With a wrap bit, to tell full from empty.
    index_t<2 * N> _rd;

public:
    inline bool full() { return _wr == (_rd ^ N); }
    inline bool empty() { return _wr == _rd; }
    inline T front() { return _items[cast<index_t<N>>(_rd)]; }

    inline void update(bool reset, bool push, T item, bool pop)
    {
        if (push)
        {
            _items[cast<index_t<N>>(_wr)] = item;
            _wr++;
        }
        if (pop)
        {
            _rd++;
        }
        if (reset)
        {
            _wr = 0;
            _rd = 0;
        }
    }
}

// A frame's phase: the bit being sent, or the bit whose sample 9 comes next.
enum Phase : uint3
{
    Idle,
    StartBit,
    DataBit,
    ParityBit,
    StopBit
}

class Transmitter
{
private:
    Queue<uint9, 8> _fifo;
    Phase _phase;
    uint4 _ticks;  // Into the current bit (0-15).
    uint4 _bit;    // The data or stop bit.
    uint9 _shift;  // The data, from the current data bit.
    bool _parity;
    uint1 _txd;

public:
    inline bool ready() { return !_fifo.full(); }
    inline uint1 txd() { return _txd; }

    inline void advance(bool reset, Config c, bool tick, bool push, uint9 data)
    {
        const bool accept = push && ready();
        // Start a frame from idle, or back to back at the end of the last stop bit.
        const bool load = tick && !_fifo.empty() &&
                          (_phase == Phase::Idle || _phase == Phase::StopBit && _ticks == 15 && _bit == c.stop_bits);
        if (load)
        {
            _phase = Phase::StartBit;
            _ticks = 0;
            _shift = _fifo.front();
            _parity = parity_bit(c, _fifo.front());
            _txd = 0;
        }
        else if (tick && _phase != Phase::Idle)
        {
            if (_ticks == 15)
            {
                switch (_phase)
                {
                case Phase::StartBit:
                    _phase = Phase::DataBit;
                    _bit = 0;
                    _txd = cast<uint1>(_shift);
                    break;
                case Phase::DataBit:
                    if (_bit == c.data_bits - 1)
                    {
                        _phase = c.parity == Parity::None ? Phase::StopBit : Phase::ParityBit;
                        _bit = 0;
                        _txd = c.parity == Parity::None || _parity ? 1 : 0;
                    }
                    else
                    {
                        _bit++;
                        _shift = _shift >> 1;
                        _txd = cast<uint1>(_shift);
                    }
                    break;
                case Phase::ParityBit:
                    _phase = Phase::StopBit;
                    _txd = 1;
                    break;
                default:
                    if (_bit == c.stop_bits)
                    {
                        _phase = Phase::Idle;
                    }
                    else
                    {
                        _bit++;
                    }
                    break;
                }
            }
            _ticks++;
        }
        _fifo.update(reset, accept, data, load);
        if (reset)
        {
            _phase = Phase::Idle;
            _txd = 1;
        }
    }
}

class Receiver
{
private:
    uint2 _sync;  // The synchronizer, its output in bit 1.
    Phase _phase;
    uint4 _sample;  // Of the current bit.
    uint2 _last;    // Samples 7 and 8.
    uint4 _bit;
    uint9 _data;
    bool _parity_error;
    Queue<RxFrame, 8> _fifo;
    bool _overrun;

public:
    inline optional<RxFrame> front() { return make_optional(!_fifo.empty(), _fifo.front()); }
    inline bool overrun() { return _overrun; }

    inline void advance(bool reset, Config c, bool tick, uint1 rxd, bool pop)
    {
        const uint1 line = _sync >> 1;
        const bool v = pop_count(concat(_last, line)) >= 2;  // The majority of samples 7, 8 and 9.
        const bool full = _fifo.full();
        optional<RxFrame> received = {};
        if (tick)
        {
            if (_phase == Phase::Idle)
            {
                if (line == 0)
                {
                    _phase = Phase::StartBit;
                    _sample = 0;
                }
            }
            else
            {
                _sample++;
                if (_sample == 7 || _sample == 8)
                {
                    _last = concat(cast<uint1>(_last), line);
                }
                if (_sample == 9)
                {
                    switch (_phase)
                    {
                    case Phase::StartBit:
                        _phase = v ? Phase::Idle : Phase::DataBit;  // (If 1, a glitch.)
                        _bit = 0;
                        _data = 0;
                        _parity_error = false;
                        break;
                    case Phase::DataBit:
                        _data |= cast<uint1>(v) << _bit;
                        _bit++;
                        if (_bit == c.data_bits)
                        {
                            _phase = c.parity == Parity::None ? Phase::StopBit : Phase::ParityBit;
                        }
                        break;
                    case Phase::ParityBit:
                        _parity_error = v != parity_bit(c, _data);
                        _phase = Phase::StopBit;
                        break;
                    default:  // The first stop bit: the frame is complete.
                        received = make_optional<RxFrame>(true, {_data, _parity_error, !v});
                        _phase = Phase::Idle;
                        break;
                    }
                }
            }
        }
        _sync = concat(cast<uint1>(_sync), rxd);
        _fifo.update(reset, received.is_valid && !full, received.value, pop && !_fifo.empty());
        _overrun = received.is_valid && full;
        if (reset)
        {
            _sync = 0b11;
            _phase = Phase::Idle;
            _overrun = false;
        }
    }
}

// END-CORE
class Uart
{
private:
    // BEGIN-CORE
    uint16 _prescaler;
    Transmitter _tx;
    Receiver _rx;
    // END-CORE

public:
    // One clock cycle. (The spec's reset is an argument, not Kanagawa's reset; see the README.)
    inline Outputs cycle(bool reset, Config c, bool tx_valid, uint9 tx_data, uint1 rxd, bool rx_ready)
    {
        const Outputs out = {_tx.ready(), _tx.txd(), _rx.front(), _rx.overrun()};
        // BEGIN-CORE
        const bool tick = _prescaler == c.divisor - 1;
        _prescaler = tick || reset ? 0 : _prescaler + 1;
        _tx.advance(reset, c, tick, tx_valid, tx_data);
        _rx.advance(reset, c, tick, rxd, rx_ready);
        // END-CORE
        return out;
    }
}
// END-COMPONENT

// The module: one cycle per call of a [[latency(0)]] method (combinational, and not callable from Kanagawa), which
// adapter.sv calls every cycle, with the configuration as separate ports.
class UartDut
{
private:
    Uart _uart;

public:
    [[latency(0)]] Outputs cycle(bool reset, uint16 divisor, uint4 data_bits, Parity parity, uint1 stop_bits,
                                 bool tx_valid, uint9 tx_data, uint1 rxd, bool rx_ready)
    {
        return _uart.cycle(reset, {divisor, data_bits, parity, stop_bits}, tx_valid, tx_data, rxd, rx_ready);
    }
}

[[name("uart")]] export UartDut;

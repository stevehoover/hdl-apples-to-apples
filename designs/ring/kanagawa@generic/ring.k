// The ring (../SPEC.md) in Kanagawa, generic over the payload type T (see SPEC.md "Variants").

// BEGIN-COMPONENT
// BEGIN-CORE
template <auto N, typename T>
struct packet
{
    index_t<N> dest;
    T data;
}
// END-CORE

// What each stop presents to its producer and consumer.
template <auto N, typename T>
struct stops
{
    bool[N] in_ready;
    optional<T>[N] out;
}

template <auto N, typename T>
class Ring
{
private:
    // BEGIN-CORE
    optional<packet<N, T>>[N] _ring;  // Written by each stop, for the next.
    // END-CORE

public:
    // One cycle of the ring: the caller calls it every cycle. (The spec's reset is an argument, not Kanagawa's
    // reset; see the README.)
    inline stops<N, T> tick(bool reset, optional<packet<N, T>>[N] input)
    {
        stops<N, T> result;
        // BEGIN-CORE
        const auto up_ring = _ring;  // (A read after a write to _ring in this call would see the write.)
        static for (const auto i : N)
        {
            const auto up = up_ring[(i + N - 1) % N];
            const auto pkt = up.is_valid ? up : input[i];  // The ring has priority.
            const bool exits = pkt.is_valid && pkt.value.dest == i;
            result.in_ready[i] = !up.is_valid;
            // END-CORE
            result.out[i] = make_optional(exits, pkt.value.data);
            // BEGIN-CORE
            _ring[i] = make_optional(!reset && pkt.is_valid && !exits, pkt.value);
        }
        // END-CORE
        return result;
    }
}
// END-COMPONENT

// The module: the ring at N=4 with 16-bit data, ports flattened to per-stop arrays (element i at [i*w +: w]), and
// one cycle per call of a [[latency(0)]] method (combinational, and not callable from Kanagawa), which adapter.sv
// calls every cycle.
struct ports
{
    bool[4] in_ready;
    bool[4] out_valid;
    uint16[4] out_data;
}

class RingDut
{
private:
    Ring<4, uint16> _ring;

public:
    [[latency(0)]] ports tick(bool reset, bool[4] in_valid, index_t<4>[4] in_dest, uint16[4] in_data)
    {
        optional<packet<4, uint16>>[4] input;
        static for (const auto i : 4)
        {
            const packet<4, uint16> pkt = {in_dest[i], in_data[i]};
            input[i] = make_optional(in_valid[i], pkt);
        }
        const auto ring = _ring.tick(reset, input);
        ports result;
        result.in_ready = ring.in_ready;
        static for (const auto i : 4)
        {
            result.out_valid[i] = ring.out[i].is_valid;
            result.out_data[i] = ring.out[i].value;
        }
        return result;
    }
}

[[name("ring")]] export RingDut;

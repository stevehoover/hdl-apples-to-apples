// Derived FSMs (uart_tx_FSM, uart_rx_FSM) with a reset. PipelineC's C front end has none: an FSM starts from its
// one-hot state registers' initial values, which an ASIC's flip-flops don't have, so in a gate-level netlist it starts
// with no state active and never runs. This header takes the place of the library's (build.sh puts it ahead on the
// include path) and returns those registers to their initial values on uart_reset.
#include_next "one_hot.h"
#undef ONE_HOT_REG_DECL
#define ONE_HOT_REG_DECL(name, num_states, init_state_num) \
static uint1_t name[num_states] = {[init_state_num]=1}; \
uint1_t name##_INIT[num_states] = {[init_state_num]=1}; \
if (uart_reset) { name = name##_INIT; }

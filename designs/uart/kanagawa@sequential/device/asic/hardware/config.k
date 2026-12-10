// A Kanagawa target device for standard cells (toolchains/kanagawa/build.sh passes --target-device=asic): Kanagawa's
// "mock" device (library/device/mock/hardware/config.k), whose behavioral HAL makes FIFOs and memories of flip-flops,
// with FIFOs sized for flip-flops instead of FPGA RAMs: no minimum depth (the mock device's 32, a LUT RAM's depth, makes
// each FIFO between basic blocks 32 entries of its live variables: ~8,500 flip-flops here instead of ~1,500), no rounding
// up to a power of 2, and an almost-full margin of 1 (the HAL's FIFOs raise almost-full with no added latency; 4 is
// for FPGA FIFOs).
module hardware.config
    { module hardware.config
    }

import compiler.device.schema

const auto version = 1;
const string vendor = "Microsoft";
const string device_family = "mock";
const string hal_device_family = "mock";
const string device_name = "asic";

const auto integer_mul_src_width = 27;
const string unsigned_integer_mul_name = "umul27";
const string signed_integer_mul_name = "imul27";

const auto min_fifo_depth = 1;
const auto min_dual_clock_fifo_depth = 32;
const auto min_almost_full_depth = 1;
const auto almost_empty_depth = 0;
const auto fifo_width_alignment = 8;
const auto fifo_depth_alignment = 32;
const auto fifo_fixed_cost = 128;
const auto fifo_bits_per_register = 16;
const bool fifo_depth_pow2 = false;
const bool use_internal_buffer_fifo_optimization = false;
const bool use_thread_rate_in_fifo_sizing = true;

const string verilog_dont_merge_pragma_name = "dont_touch";
const auto small_lut_size = 4;
const bool lut_based_shift_register_available = false;
const bool registers_require_power_on_initial_value = true;

const bool block_ram_supports_hardened_bypass = false;
const bool block_ram_supports_ecc = true;
const bool block_ram_supports_true_dual_port = true;
const bool block_ram_supports_quad_port = true;
const auto global_data_propagation_ram_alignment = 40;
const MemoryInitFileType memory_init_file_type = MemoryInitFileType::Mem;
const MemoryConfiguration[2] memory_configurations =
{
    {.type_id = MemoryType::LUT, .cost = 10.0, .width = 20, .depth = 32},
    {.type_id = MemoryType::Block, .cost = 320.0, .width = 40, .depth = 512}
};
const MemoryResource[2] memory_resources =
{
    {.type_id = MemoryType::LUT, .num_available = 4154},
    {.type_id = MemoryType::Block, .num_available = 2713}
};
const float32 array_mux_cost_factor = 0.5;
const float32 array_register_cost_factor = 0.0;
const float32 array_write_port_cost_factor = 0.25;

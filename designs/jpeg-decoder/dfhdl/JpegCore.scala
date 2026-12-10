// core_jpeg's jpeg_core (../SPEC.md) in DFHDL: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels
// with their coordinates out, as a pipeline of RT designs, the original's modules:
//
//   JpegInput      markers and segments: DQT bodies to JpegDqt, the frame header's fields to the stages, scan bytes
//   JpegBitBuffer  the scan's next 32 bits, from any bit position
//   JpegMcuProc    Huffman decoding of each block's coefficients (with JpegDht, the standard tables generated in
//                  Scala from T.81 Annex K, and McuId, each block's kind and position)
//   JpegDqt        dequantization, and zig-zag order to row-major
//   JpegIdct2d     the 2-D IDCT (block buffers and JpegIdct, for rows and for columns)
//   JpegOutput     YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
//
// Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can
// take it; the output stage holds back IDCT blocks when its buffers are full. jpeg-input, jpeg-idct2d and jpeg-output
// are reused, copied (each file's header says what changed); the entropy decoding is new, its block ids jpeg-output's
// BlockId struct. Reset (and an image start) clears only control state; RAMs are register vectors read into
// registers, the original's timing. The writable Huffman tables (SUPPORT_WRITABLE_DHT) aren't implemented: the host
// uses the standard ones, and DHT segments are accepted and ignored, as there. JpegCore only connects the stages, a
// child's ports referenced directly: its core is stitching. Named by @hw.annotation.setName, its clock and reset by
// @timing annotations, as jpeg-input; the sub-designs take them from it.
//> using scala 3.8.4
//> using dep io.github.dfianthdl::dfhdl::0.23.3
//> using plugin io.github.dfianthdl:::dfhdl-plugin:0.23.3
//> using mainClass JpegCore

// BEGIN-COMPONENT
import dfhdl.*
import dfhdl.hw.constraints.timing

@hw.annotation.setName("jpeg_core")
@timing.clock(portName = "clk_i")
@timing.reset(portName = "rst_i")
class JpegCore extends RTDesign:
  val inport_valid_i   = Bit      <> IN // JPEG file bytes, four per word (AXI-Stream).
  val inport_data_i    = Bits(32) <> IN
  val inport_strb_i    = Bits(4)  <> IN
  val inport_last_i    = Bit      <> IN
  val outport_accept_i = Bit      <> IN
  val inport_accept_o  = Bit      <> OUT
  val outport_valid_o  = Bit      <> OUT // A pixel.
  val outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o = UInt(16) <> OUT
  val outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o                 = UInt(8)  <> OUT
  val idle_o = Bit <> OUT

  // BEGIN-CORE
  // BEGIN-STITCH
  val input  = JpegInput()
  val bits   = JpegBitBuffer()
  val dht    = JpegDht()
  val mcu    = JpegMcuProc()
  val dqt    = JpegDqt()
  val idct   = JpegIdct2d()
  val output = JpegOutput()

  input.inport_valid_i   <> inport_valid_i
  input.inport_data_i    <> inport_data_i
  input.inport_strb_i    <> inport_strb_i
  input.inport_last_i    <> inport_last_i
  input.dqt_cfg_accept_i <> 1
  input.dht_cfg_accept_i <> 1
  input.data_accept_i    <> bits.inport_accept_o
  input.inport_accept_o  <> inport_accept_o

  bits.img_start_i    <> input.img_start_o
  bits.inport_valid_i <> input.data_valid_o
  bits.inport_data_i  <> input.data_data_o
  bits.inport_last_i  <> input.data_last_o
  bits.outport_pop_i  <> mcu.inport_pop_o

  dht.lookup_req_i   <> mcu.lookup_req_o
  dht.lookup_table_i <> mcu.lookup_table_o
  dht.lookup_input_i <> mcu.lookup_input_o

  mcu.img_start_i         <> input.img_start_o
  mcu.img_end_i           <> input.img_end_o
  mcu.img_width_i         <> input.img_width_o
  mcu.img_mode_i          <> input.img_mode_o
  mcu.inport_valid_i      <> bits.outport_valid_o
  mcu.inport_data_i       <> bits.outport_data_o
  mcu.lookup_valid_i      <> dht.lookup_valid_o
  mcu.lookup_width_i      <> dht.lookup_width_o
  mcu.lookup_value_i      <> dht.lookup_value_o
  mcu.outport_blk_space_i <> dqt.inport_blk_space_o

  dqt.img_start_i        <> input.img_start_o
  dqt.img_dqt_table_y_i  <> input.img_dqt_table_y_o
  dqt.img_dqt_table_cb_i <> input.img_dqt_table_cb_o
  dqt.img_dqt_table_cr_i <> input.img_dqt_table_cr_o
  dqt.cfg_valid_i        <> input.dqt_cfg_valid_o
  dqt.cfg_data_i         <> input.dqt_cfg_data_o
  dqt.cfg_last_i         <> input.dqt_cfg_last_o
  dqt.inport_valid_i     <> mcu.outport_valid_o
  dqt.inport_data_i      <> mcu.outport_data_o
  dqt.inport_idx_i       <> mcu.outport_idx_o
  dqt.inport_id_i        <> mcu.outport_id_o
  dqt.inport_eob_i       <> mcu.outport_eob_o
  dqt.outport_accept_i   <> idct.inport_accept_o

  idct.img_start_i      <> input.img_start_o
  idct.img_end_i        <> input.img_end_o
  idct.inport_valid_i   <> dqt.outport_valid_o
  idct.inport_data_i    <> dqt.outport_data_o.bits.sint
  idct.inport_idx_i     <> dqt.outport_idx_o
  idct.inport_eob_i     <> dqt.outport_eob_o
  idct.inport_id_i      <> dqt.outport_id_o.bits
  idct.outport_accept_i <> output.inport_accept_o

  output.img_start_i       <> input.img_start_o
  output.img_end_i         <> input.img_end_o
  output.img_width_i       <> input.img_width_o
  output.img_height_i      <> input.img_height_o
  output.img_mode_i        <> input.img_mode_o
  output.inport_valid_i    <> idct.outport_valid_o
  output.inport_data_i     <> idct.outport_data_o
  output.inport_idx_i      <> idct.outport_idx_o
  output.inport_id_i       <> idct.outport_id_o
  output.outport_accept_i  <> outport_accept_i
  output.outport_valid_o   <> outport_valid_o
  output.outport_width_o   <> outport_width_o
  output.outport_height_o  <> outport_height_o
  output.outport_pixel_x_o <> outport_pixel_x_o
  output.outport_pixel_y_o <> outport_pixel_y_o
  output.outport_pixel_r_o <> outport_pixel_r_o
  output.outport_pixel_g_o <> outport_pixel_g_o
  output.outport_pixel_b_o <> outport_pixel_b_o
  output.idle_o            <> idle_o
  // END-STITCH
  // END-CORE
end JpegCore
// END-COMPONENT

-- The five-stage RV32I pipeline (../SPEC.md) in VHDL-2008, in the two-process style: the pipeline registers are
-- one record, computed by a combinational process (in variables) and registered by a clocked one. NREGS registers
-- (32: RV32I; 16: RV32E, as riscv_dut delivers it), and the Zba and Zbb extensions.
-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity riscv_core is
  generic (NREGS : positive := 32);
  port (
    clk, reset : in  std_logic;
    imem_addr  : out std_logic_vector(31 downto 0);
    imem_data  : in  std_logic_vector(31 downto 0);
    dmem_addr  : out std_logic_vector(31 downto 0);
    dmem_wstrb : out std_logic_vector(3 downto 0);
    dmem_wdata : out std_logic_vector(31 downto 0);
    dmem_rdata : in  std_logic_vector(31 downto 0);
    dmem_ready : in  std_logic);
end entity;

architecture rtl of riscv_core is
  -- BEGIN-CORE
  constant REG_BITS : positive := integer(ceil(log2(real(NREGS))));
  subtype word_t is unsigned(31 downto 0);
  subtype reg_idx_t is unsigned(REG_BITS - 1 downto 0);  -- Register indices, narrowed to NREGS.
  type opcode_t is (OP, OP_IMM, LOAD, STORE, BRANCH, JAL, JALR, LUI, AUIPC, OTHER);  -- OTHER: FENCE (a no-op).
  -- Zba/Zbb operations (ZB_ROR is ror and rori), executed by the ALU in place of the base OP/OP_IMM operation.
  type zb_op_t is (ZB_NONE, ZB_SH1ADD, ZB_SH2ADD, ZB_SH3ADD, ZB_ANDN, ZB_ORN, ZB_XNOR, ZB_CLZ, ZB_CTZ, ZB_CPOP,
                   ZB_MAX, ZB_MAXU, ZB_MIN, ZB_MINU, ZB_SEXT_B, ZB_SEXT_H, ZB_ZEXT_H, ZB_ROL, ZB_ROR, ZB_ORC_B, ZB_REV8);
  type regs_t is array (1 to NREGS - 1) of word_t;

  -- Pipeline registers, named for the stage they feed.
  type id_t is record
    valid     : boolean;
    pc, instr : word_t;
  end record;
  type ex_t is record
    valid               : boolean;
    op                  : opcode_t;
    pc, imm, a, b       : word_t;  -- a, b: rs1 and rs2 as read in ID.
    rs1, rs2, rd        : reg_idx_t;  -- rd is 0 if the instruction writes no register.
    funct3              : unsigned(2 downto 0);
    alt                 : std_ulogic;  -- SUB/SRA (instr(30)).
    zb                  : zb_op_t;
  end record;
  type mem_t is record
    valid              : boolean;
    op                 : opcode_t;
    rd                 : reg_idx_t;
    funct3             : unsigned(2 downto 0);
    result, store_data : word_t;  -- result: the ALU result, link address or load/store address.
    redirect           : boolean;  -- A taken branch or jump, redirecting fetch to target.
    target             : word_t;
  end record;
  type wb_t is record
    valid  : boolean;
    rd     : reg_idx_t;
    result : word_t;
  end record;
  type state_t is record
    pc  : word_t;
    id  : id_t;
    ex  : ex_t;
    mem : mem_t;
    wb  : wb_t;
  end record;

  function sext(x : unsigned) return word_t is
  begin
    return unsigned(resize(signed(x), 32));
  end function;

  function decode(d : id_t) return ex_t is
    alias i : word_t is d.instr;
    variable e : ex_t;
  begin
    case i(6 downto 0) is
      when "0110011" => e.op := OP;
      when "0010011" => e.op := OP_IMM;
      when "0000011" => e.op := LOAD;
      when "0100011" => e.op := STORE;
      when "1100011" => e.op := BRANCH;
      when "1101111" => e.op := JAL;
      when "1100111" => e.op := JALR;
      when "0110111" => e.op := LUI;
      when "0010111" => e.op := AUIPC;
      when others    => e.op := OTHER;
    end case;
    case e.op is
      when STORE       => e.imm := sext(i(31 downto 25) & i(11 downto 7));
      when BRANCH      => e.imm := sext(i(31) & i(7) & i(30 downto 25) & i(11 downto 8) & '0');
      when LUI | AUIPC => e.imm := i(31 downto 12) & x"000";
      when JAL         => e.imm := sext(i(31) & i(19 downto 12) & i(20) & i(30 downto 21) & '0');
      when others      => e.imm := sext(i(31 downto 20));
    end case;
    e.valid := d.valid;
    e.pc := d.pc;
    e.rs1 := i(14 + REG_BITS downto 15);
    e.rs2 := i(19 + REG_BITS downto 20);
    e.rd := (others => '0') when e.op = STORE or e.op = BRANCH or e.op = OTHER else i(6 + REG_BITS downto 7);
    e.funct3 := i(14 downto 12);
    e.alt := i(30) when e.op = OP or e.funct3 = "101" else '0';
    case? i is  -- funct7, rs2 (the unary ones), rs1, funct3, rd, opcode.
      when B"0010000_-----_-----_010_-----_0110011" => e.zb := ZB_SH1ADD;
      when B"0010000_-----_-----_100_-----_0110011" => e.zb := ZB_SH2ADD;
      when B"0010000_-----_-----_110_-----_0110011" => e.zb := ZB_SH3ADD;
      when B"0100000_-----_-----_111_-----_0110011" => e.zb := ZB_ANDN;
      when B"0100000_-----_-----_110_-----_0110011" => e.zb := ZB_ORN;
      when B"0100000_-----_-----_100_-----_0110011" => e.zb := ZB_XNOR;
      when B"0000101_-----_-----_110_-----_0110011" => e.zb := ZB_MAX;
      when B"0000101_-----_-----_111_-----_0110011" => e.zb := ZB_MAXU;
      when B"0000101_-----_-----_100_-----_0110011" => e.zb := ZB_MIN;
      when B"0000101_-----_-----_101_-----_0110011" => e.zb := ZB_MINU;
      when B"0000100_00000_-----_100_-----_0110011" => e.zb := ZB_ZEXT_H;
      when B"0110000_-----_-----_001_-----_0110011" => e.zb := ZB_ROL;
      when B"0110000_-----_-----_101_-----_0110011" => e.zb := ZB_ROR;
      when B"0110000_-----_-----_101_-----_0010011" => e.zb := ZB_ROR;
      when B"0110000_00000_-----_001_-----_0010011" => e.zb := ZB_CLZ;
      when B"0110000_00001_-----_001_-----_0010011" => e.zb := ZB_CTZ;
      when B"0110000_00010_-----_001_-----_0010011" => e.zb := ZB_CPOP;
      when B"0110000_00100_-----_001_-----_0010011" => e.zb := ZB_SEXT_B;
      when B"0110000_00101_-----_001_-----_0010011" => e.zb := ZB_SEXT_H;
      when B"0010100_00111_-----_101_-----_0010011" => e.zb := ZB_ORC_B;
      when B"0110100_11000_-----_101_-----_0010011" => e.zb := ZB_REV8;
      when others                                   => e.zb := ZB_NONE;
    end case?;
    return e;
  end function;

  function reads_rs1(opc : opcode_t) return boolean is
  begin
    return opc = OP or opc = OP_IMM or opc = LOAD or opc = STORE or opc = BRANCH or opc = JALR;
  end function;

  function reads_rs2(opc : opcode_t) return boolean is
  begin
    return opc = OP or opc = STORE or opc = BRANCH;
  end function;

  function flag(c : boolean) return word_t is
  begin
    if c then
      return to_unsigned(1, 32);
    end if;
    return to_unsigned(0, 32);
  end function;

  function alu(funct3 : unsigned(2 downto 0); alt : std_ulogic; zb : zb_op_t; a, b : word_t) return word_t is
    constant SHAMT : natural := to_integer(b(4 downto 0));
    variable n     : natural range 0 to 32;
    variable w     : word_t;
  begin
    case zb is
      when ZB_SH1ADD => return shift_left(a, 1) + b;
      when ZB_SH2ADD => return shift_left(a, 2) + b;
      when ZB_SH3ADD => return shift_left(a, 3) + b;
      when ZB_ANDN   => return a and not b;
      when ZB_ORN    => return a or not b;
      when ZB_XNOR   => return a xnor b;
      when ZB_CLZ =>
        n := 32;
        for k in a'reverse_range loop  -- Bit 0 up: the last 1 found is the highest.
          n := 31 - k when a(k);
        end loop;
        return to_unsigned(n, 32);
      when ZB_CTZ =>
        n := 32;
        for k in a'range loop  -- Bit 31 down: the last 1 found is the lowest.
          n := k when a(k);
        end loop;
        return to_unsigned(n, 32);
      when ZB_CPOP =>
        n := 0;
        for k in a'range loop
          n := n + 1 when a(k);
        end loop;
        return to_unsigned(n, 32);
      when ZB_MAX    => return unsigned(maximum(signed(a), signed(b)));
      when ZB_MAXU   => return maximum(a, b);
      when ZB_MIN    => return unsigned(minimum(signed(a), signed(b)));
      when ZB_MINU   => return minimum(a, b);
      when ZB_SEXT_B => return sext(a(7 downto 0));
      when ZB_SEXT_H => return sext(a(15 downto 0));
      when ZB_ZEXT_H => return resize(a(15 downto 0), 32);
      when ZB_ROL    => return rotate_left(a, SHAMT);
      when ZB_ROR    => return rotate_right(a, SHAMT);
      when ZB_ORC_B =>
        for k in 0 to 3 loop
          w(8 * k + 7 downto 8 * k) := (others => or a(8 * k + 7 downto 8 * k));
        end loop;
        return w;
      when ZB_REV8   => return a(7 downto 0) & a(15 downto 8) & a(23 downto 16) & a(31 downto 24);
      when ZB_NONE   => null;
    end case;
    case funct3 is
      when "000" =>
        if alt then
          return a - b;
        end if;
        return a + b;
      when "001" => return shift_left(a, SHAMT);
      when "010" => return flag(signed(a) < signed(b));
      when "011" => return flag(a < b);
      when "100" => return a xor b;
      when "101" =>
        if alt then
          return unsigned(shift_right(signed(a), SHAMT));
        end if;
        return shift_right(a, SHAMT);
      when "110"  => return a or b;
      when others => return a and b;
    end case;
  end function;

  function taken(funct3 : unsigned(2 downto 0); a, b : word_t) return boolean is
  begin
    case funct3 is
      when "000"  => return a = b;
      when "001"  => return a /= b;
      when "100"  => return signed(a) < signed(b);
      when "101"  => return signed(a) >= signed(b);
      when "110"  => return a < b;
      when others => return a >= b;
    end case;
  end function;

  signal r, rin : state_t;
  signal regs   : regs_t;
begin
  comb : process (all)
    variable v          : state_t;
    variable a, b, op_b : word_t;
    variable redirect   : boolean;
    variable d          : ex_t;
    variable stall      : boolean;
    variable word       : word_t;
    variable sd, lanes  : word_t;
    variable strb       : unsigned(3 downto 0);

    -- The register file, written through from WB.
    impure function read_reg(i : reg_idx_t) return word_t is
    begin
      if i = 0 then
        return (others => '0');
      elsif r.wb.valid and i = r.wb.rd then
        return r.wb.result;
      else
        return regs(to_integer(i));
      end if;
    end function;

    -- EX's operands, forwarded from WB (the stall keeps EX from depending on MEM).
    impure function forward(i : reg_idx_t; val : word_t) return word_t is
    begin
      if i /= 0 and r.wb.valid and i = r.wb.rd then
        return r.wb.result;
      else
        return val;
      end if;
    end function;
  begin
    v := r;

    -- MEM
    sd := r.mem.store_data;
    case r.mem.funct3(1 downto 0) is
      when "00" =>
        lanes := sd(7 downto 0) & sd(7 downto 0) & sd(7 downto 0) & sd(7 downto 0);
        strb := "0001";
      when "01" =>
        lanes := sd(15 downto 0) & sd(15 downto 0);
        strb := "0011";
      when others =>
        lanes := sd;
        strb := "1111";
    end case;
    dmem_wdata <= std_logic_vector(lanes);
    dmem_wstrb <= std_logic_vector(shift_left(strb, to_integer(r.mem.result(1 downto 0))))
                  when r.mem.valid and r.mem.op = STORE else "0000";
    v.wb.valid := r.mem.valid;
    v.wb.rd := r.mem.rd;
    v.wb.result := r.mem.result;
    if r.mem.op = LOAD then
      word := shift_right(unsigned(dmem_rdata), 8 * to_integer(r.mem.result(1 downto 0)));
      case r.mem.funct3 is
        when "000"  => v.wb.result := sext(word(7 downto 0));
        when "001"  => v.wb.result := sext(word(15 downto 0));
        when "100"  => v.wb.result := resize(word(7 downto 0), 32);
        when "101"  => v.wb.result := resize(word(15 downto 0), 32);
        when others => v.wb.result := word;
      end case;
    end if;

    -- EX
    a := forward(r.ex.rs1, r.ex.a);
    b := forward(r.ex.rs2, r.ex.b);
    op_b := b when r.ex.op = OP else r.ex.imm;
    redirect := r.ex.valid and (r.ex.op = JAL or r.ex.op = JALR or (r.ex.op = BRANCH and taken(r.ex.funct3, a, b)));
    v.mem := (valid => r.ex.valid, op => r.ex.op, rd => r.ex.rd, funct3 => r.ex.funct3, store_data => b,
              result => alu(r.ex.funct3, r.ex.alt, r.ex.zb, a, op_b), redirect => redirect, target => r.mem.target);
    case r.ex.op is
      when LOAD | STORE => v.mem.result := a + r.ex.imm;
      when JAL | JALR   => v.mem.result := r.ex.pc + 4;
      when LUI          => v.mem.result := r.ex.imm;
      when AUIPC        => v.mem.result := r.ex.pc + r.ex.imm;
      when others       => null;
    end case;
    if redirect then  -- The target is held otherwise.
      v.mem.target := (a + r.ex.imm) and not to_unsigned(1, 32) when r.ex.op = JALR else r.ex.pc + r.ex.imm;
    end if;

    -- ID
    d := decode(r.id);
    d.a := read_reg(d.rs1);
    d.b := read_reg(d.rs2);
    stall := r.id.valid and r.ex.valid and r.ex.rd /= 0 and
             ((reads_rs1(d.op) and d.rs1 = r.ex.rd) or (reads_rs2(d.op) and d.rs2 = r.ex.rd));

    -- IF, and the pipeline's advance
    v.ex := d;
    if r.mem.redirect then  -- Squashing the three younger instructions.
      v.pc := r.mem.target;
      v.id.valid := false;
      v.ex.valid := false;
      v.mem.valid := false;
      v.mem.redirect := false;
    elsif stall then
      v.ex.valid := false;
    else
      v.pc := r.pc + 4;
      v.id := (valid => true, pc => r.pc, instr => unsigned(imem_data));
    end if;
    -- A load or store waiting in MEM holds the whole pipeline.
    if r.mem.valid and (r.mem.op = LOAD or r.mem.op = STORE) and dmem_ready = '0' then
      v := r;
    end if;

    -- Reset only the control state, so data registers need no reset logic.
    if reset then
      v.pc := (others => '0');
      v.id.valid := false;
      v.ex.valid := false;
      v.mem.valid := false;
      v.mem.redirect := false;
      v.wb.valid := false;
    end if;
    rin <= v;
  end process;

  seq : process (clk)
  begin
    if rising_edge(clk) then
      r <= rin;
      if r.wb.valid and r.wb.rd /= 0 then
        regs(to_integer(r.wb.rd)) <= r.wb.result;
      end if;
    end if;
  end process;

  -- END-CORE
  imem_addr <= std_logic_vector(r.pc);
  dmem_addr <= std_logic_vector(r.mem.result);
end architecture;

library ieee;
use ieee.std_logic_1164.all;

-- The delivered core: RV32E.
entity riscv_dut is
  port (
    clk, reset : in  std_logic;
    imem_addr  : out std_logic_vector(31 downto 0);
    imem_data  : in  std_logic_vector(31 downto 0);
    dmem_addr  : out std_logic_vector(31 downto 0);
    dmem_wstrb : out std_logic_vector(3 downto 0);
    dmem_wdata : out std_logic_vector(31 downto 0);
    dmem_rdata : in  std_logic_vector(31 downto 0);
    dmem_ready : in  std_logic);
end entity;

architecture rtl of riscv_dut is
begin
  core : entity work.riscv_core
    generic map (NREGS => 16)
    port map (clk => clk, reset => reset, imem_addr => imem_addr, imem_data => imem_data, dmem_addr => dmem_addr,
              dmem_wstrb => dmem_wstrb, dmem_wdata => dmem_wdata, dmem_rdata => dmem_rdata,
              dmem_ready => dmem_ready);
end architecture;
-- END-COMPONENT

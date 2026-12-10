-- The five-stage RV32I pipeline (../SPEC.md) in VHDL-2008, in the two-process style: the pipeline registers are
-- one record, computed by a combinational process (in variables) and registered by a clocked one.
-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity riscv_dut is
  port (
    clk, reset : in  std_logic;
    imem_addr  : out std_logic_vector(31 downto 0);
    imem_data  : in  std_logic_vector(31 downto 0);
    dmem_addr  : out std_logic_vector(31 downto 0);
    dmem_wstrb : out std_logic_vector(3 downto 0);
    dmem_wdata : out std_logic_vector(31 downto 0);
    dmem_rdata : in  std_logic_vector(31 downto 0));
end entity;

architecture rtl of riscv_dut is
  -- BEGIN-CORE
  subtype word_t is unsigned(31 downto 0);
  subtype reg_idx_t is unsigned(4 downto 0);
  type opcode_t is (OP, OP_IMM, LOAD, STORE, BRANCH, JAL, JALR, LUI, AUIPC, OTHER);  -- OTHER: FENCE (a no-op).
  type regs_t is array (1 to 31) of word_t;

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
  end record;
  type mem_t is record
    valid              : boolean;
    op                 : opcode_t;
    rd                 : reg_idx_t;
    funct3             : unsigned(2 downto 0);
    result, store_data : word_t;  -- result: the ALU result, link address or load/store address.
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
    e.rs1 := i(19 downto 15);
    e.rs2 := i(24 downto 20);
    e.rd := (others => '0') when e.op = STORE or e.op = BRANCH or e.op = OTHER else i(11 downto 7);
    e.funct3 := i(14 downto 12);
    e.alt := i(30) when e.op = OP or e.funct3 = "101" else '0';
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

  function alu(funct3 : unsigned(2 downto 0); alt : std_ulogic; a, b : word_t) return word_t is
    constant SHAMT : natural := to_integer(b(4 downto 0));
  begin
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
    variable target     : word_t;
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

    impure function forward(i : reg_idx_t; val : word_t) return word_t is
    begin
      if i /= 0 and r.mem.valid and i = r.mem.rd then
        return r.mem.result;
      elsif i /= 0 and r.wb.valid and i = r.wb.rd then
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
    v.mem := (valid => r.ex.valid, op => r.ex.op, rd => r.ex.rd, funct3 => r.ex.funct3, store_data => b,
              result => alu(r.ex.funct3, r.ex.alt, a, op_b));
    case r.ex.op is
      when LOAD | STORE => v.mem.result := a + r.ex.imm;
      when JAL | JALR   => v.mem.result := r.ex.pc + 4;
      when LUI          => v.mem.result := r.ex.imm;
      when AUIPC        => v.mem.result := r.ex.pc + r.ex.imm;
      when others       => null;
    end case;
    redirect := r.ex.valid and (r.ex.op = JAL or r.ex.op = JALR or (r.ex.op = BRANCH and taken(r.ex.funct3, a, b)));
    target := (a + r.ex.imm) and not to_unsigned(1, 32) when r.ex.op = JALR else r.ex.pc + r.ex.imm;

    -- ID
    d := decode(r.id);
    d.a := read_reg(d.rs1);
    d.b := read_reg(d.rs2);
    stall := r.id.valid and r.ex.valid and r.ex.op = LOAD and r.ex.rd /= 0 and
             ((reads_rs1(d.op) and d.rs1 = r.ex.rd) or (reads_rs2(d.op) and d.rs2 = r.ex.rd));

    -- IF, and the pipeline's advance
    v.ex := d;
    if redirect then
      v.pc := target;
      v.id.valid := false;
      v.ex.valid := false;
    elsif stall then
      v.ex.valid := false;
    else
      v.pc := r.pc + 4;
      v.id := (valid => true, pc => r.pc, instr => unsigned(imem_data));
    end if;

    -- Reset only the control state, so data registers need no reset logic.
    if reset then
      v.pc := (others => '0');
      v.id.valid := false;
      v.ex.valid := false;
      v.mem.valid := false;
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
-- END-COMPONENT

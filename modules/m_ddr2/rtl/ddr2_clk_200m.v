// ============================================================================
//  modules/m_ddr2/rtl/ddr2_clk_200m.v
//  100 MHz -> 200 MHz MIG 参考与系统时钟生成 (MMCME2_BASE 原语 + BUFG)
//
//  频率计算：100 MHz * 10.0 / 1 / 5.0 = 200.000 MHz (VCO = 1000 MHz)
//  自带非综合分支行为时钟，兼容 Vivado xsim 与独立模块仿真。
// ============================================================================
`timescale 1ns / 1ps
`default_nettype none

module ddr2_clk_200m (
    input  wire clk,            // 100 MHz 板载系统时钟
    input  wire rst,            // 高有效系统复位
    output wire clk_200m,       // 200 MHz MIG sys_clk_i / clk_ref_i
    output wire clk_200m_locked // 高有效 MMCM 锁定指示
);

`ifdef SYNTHESIS
    wire feedback_raw;
    wire feedback;
    wire clk_200m_raw;

    MMCME2_BASE #(
        .CLKIN1_PERIOD   (10.0),
        .DIVCLK_DIVIDE   (1),
        .CLKFBOUT_MULT_F (10.0),
        .CLKOUT0_DIVIDE_F(5.0)
    ) u_mmcm_200m (
        .CLKIN1   (clk),
        .CLKFBIN  (feedback),
        .RST      (rst),
        .PWRDWN   (1'b0),
        .CLKFBOUT (feedback_raw),
        .CLKOUT0  (clk_200m_raw),
        .LOCKED   (clk_200m_locked)
    );

    BUFG u_fb_buf (
        .I (feedback_raw),
        .O (feedback)
    );

    BUFG u_200m_buf (
        .I (clk_200m_raw),
        .O (clk_200m)
    );
`else
    reg       clk_sim  = 1'b0;
    reg [3:0] lock_sim = 4'd0;

    // 200 MHz -> 半周期 2.5 ns
    always #2.5 clk_sim = ~clk_sim;

    always @(posedge clk or posedge rst) begin
        if (rst)
            lock_sim <= 4'd0;
        else
            lock_sim <= {lock_sim[2:0], 1'b1};
    end

    assign clk_200m        = clk_sim;
    assign clk_200m_locked = lock_sim[3];
`endif

endmodule

`default_nettype wire

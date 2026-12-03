// ============================================================================
//  modules/m_disp_vga/sim/tb_vga_ui_fsm.v
//  5 按键三界面状态机、区间防交叉编辑与 SW[10/11/15] 最后操作生效自检仿真
// ============================================================================
`timescale 1ns / 1ps

module tb_vga_ui_fsm;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg        rst = 1'b1;
    reg [4:0]  btn = 5'b00000; // {BTNR, BTNL, BTND, BTNU, BTNC}
    reg [15:0] sw  = 16'h0400; // 上电：SW[10]=1 (BUZZ ON), SW[11]=0, SW[15]=0 (DARK)

    wire [1:0]         page_id;
    wire               home_box_id;
    wire               home_hud_compact;
    wire [1:0]         data_view;
    wire               edit_limit_mode;
    wire [2:0]         edit_slot;
    wire [2:0]         setting_cursor;
    wire signed [15:0] t_min_x10, t_max_x10;
    wire        [15:0] h_min_x10, h_max_x10, l_min, l_max;
    wire               auto_react_master;
    wire [1:0]         led_mode, fan_mode, humid_mode;
    wire               cfg_buzz_en, cfg_global_mute, cfg_theme_light;

    vga_ui_fsm #(
        .HOLD_DELAY_CYCLES    (20),
        .REPEAT_PERIOD_CYCLES (5)
    ) dut (
        .clk               (clk),
        .rst               (rst),
        .btn               (btn),
        .sw                (sw),
        .page_id           (page_id),
        .home_box_id       (home_box_id),
        .home_hud_compact  (home_hud_compact),
        .data_view         (data_view),
        .edit_limit_mode   (edit_limit_mode),
        .edit_slot         (edit_slot),
        .setting_cursor    (setting_cursor),
        .t_min_x10         (t_min_x10),
        .t_max_x10         (t_max_x10),
        .h_min_x10         (h_min_x10),
        .h_max_x10         (h_max_x10),
        .l_min             (l_min),
        .l_max             (l_max),
        .auto_react_master (auto_react_master),
        .led_mode          (led_mode),
        .fan_mode          (fan_mode),
        .humid_mode        (humid_mode),
        .cfg_buzz_en       (cfg_buzz_en),
        .cfg_global_mute   (cfg_global_mute),
        .cfg_theme_light   (cfg_theme_light)
    );

    integer errors = 0;

    task check;
        input [255:0] name;
        input         cond;
        begin
            if (!cond) begin
                $display("  [FAIL] %0s", name);
                errors = errors + 1;
            end else begin
                $display("  [ ok ] %0s", name);
            end
        end
    endtask

    task press_btn;
        input integer bit_idx;
        begin
            @(negedge clk); btn[bit_idx] = 1'b1;
            repeat (2) @(negedge clk);
            btn[bit_idx] = 1'b0;
            repeat (2) @(negedge clk);
        end
    endtask

    integer k;

    initial begin
        $display("=====================================================");
        $display(" tb_vga_ui_fsm : 5-button FSM, limits & Last-Change-Wins");
        $display("=====================================================");

        repeat (5) @(posedge clk);
        rst = 1'b0;
        repeat (4) @(posedge clk);

        // 1) 上电默认值与硬拨码初始同步
        check("default page == 0",       page_id == 2'd0);
        check("default T [180,300]",     t_min_x10 == 16'sd180 && t_max_x10 == 16'sd300);
        check("default H [350,750]",     h_min_x10 == 16'd350  && h_max_x10 == 16'd750);
        check("default L [80,650]",      l_min == 16'd80       && l_max == 16'd650);
        check("init SW10 buzz_en == 1",  cfg_buzz_en == 1'b1);
        check("init SW11 mute == 0",     cfg_global_mute == 1'b0);
        check("init SW15 theme == 0",    cfg_theme_light == 1'b0);

        // 2) 界面 0 (HOME)：标本切换与底座切换
        press_btn(1); // BTNU
        check("HOME BTNU -> BOX-02",     home_box_id == 1'b1);
        press_btn(0); // BTNC
        check("HOME BTNC -> compact",    home_hud_compact == 1'b1);

        // 3) 翻页循环：0 -> 1 -> 2 -> 0，再左翻 0 -> 2 -> 1
        press_btn(4); // BTNR -> 1
        check("BTNR -> page 1 (DATA)",   page_id == 2'd1);
        press_btn(4); // BTNR -> 2
        check("BTNR -> page 2 (CONFIG)", page_id == 2'd2);
        press_btn(4); // BTNR -> 0
        check("BTNR wrap -> page 0",     page_id == 2'd0);
        press_btn(3); // BTNL -> 2
        check("BTNL wrap -> page 2",     page_id == 2'd2);
        press_btn(3); // BTNL -> 1
        check("BTNL -> page 1 (DATA)",   page_id == 2'd1);

        // 4) 界面 1 (DATA)：子视图切换 + BTNC 锁定编辑 + 防交叉验证
        press_btn(2); // BTND -> data_view = 1 (TEMP)
        check("DATA BTND -> view TEMP",  data_view == 2'd1);
        press_btn(0); // BTNC -> enter EDIT_LIMIT_MODE (slot 0 = T_MAX)
        check("DATA BTNC -> edit lock",  edit_limit_mode == 1'b1 && edit_slot == 3'd0);

        // 在 TEMP 视图按 BTNR 应在 slot 0 (T_MAX) 与 slot 1 (T_MIN) 间切换
        press_btn(4);
        check("TEMP edit BTNR -> T_MIN", edit_slot == 3'd1);
        press_btn(3);
        check("TEMP edit BTNL -> T_MAX", edit_slot == 3'd0);

        // 疯狂调低 T_MAX (15 次)，必须钳位在 T_MIN + 20 = 200 (20.0 C)
        for (k = 0; k < 15; k = k + 1) press_btn(2);
        check("T_MAX anti-crossover 200", t_max_x10 == 16'sd200);

        // 切到 T_MIN，疯狂调低 30 次，必须钳位在 -50 (-5.0 C)
        press_btn(4);
        for (k = 0; k < 30; k = k + 1) press_btn(2);
        check("T_MIN clamp -50",         t_min_x10 == -16'sd50);

        // 退出编辑态并切回 ALL 视图，验证 6 槽位循环
        press_btn(0); // BTNC exit
        check("DATA BTNC -> exit edit",  edit_limit_mode == 1'b0);
        press_btn(1); // BTNU -> data_view = 0 (ALL)
        press_btn(0); // enter edit at slot 0
        press_btn(3); // BTNL wrap 0 -> 5 (L_MIN)
        check("ALL edit wrap 0 -> 5",    edit_slot == 3'd5);
        press_btn(4); // BTNR wrap 5 -> 0
        check("ALL edit wrap 5 -> 0",    edit_slot == 3'd0);
        press_btn(0); // exit edit

        // 5) 界面 2 (CONFIG)：8 项设置与最后操作生效
        press_btn(4); // BTNR -> page 2 (CONFIG)
        check("to page 2 CONFIG",        page_id == 2'd2 && setting_cursor == 3'd0);
        press_btn(0); // item 0: auto_react_master 1 -> 0
        check("item 0 auto_react -> 0",  auto_react_master == 1'b0);
        press_btn(2); // cursor -> 1 (LED mode)
        press_btn(0); // AUTO -> ON
        check("item 1 LED -> ON",        led_mode == 2'd1);
        press_btn(0); // ON -> OFF
        check("item 1 LED -> OFF",       led_mode == 2'd2);
        press_btn(0); // OFF -> AUTO
        check("item 1 LED -> AUTO",      led_mode == 2'd0);

        // 跳到 item 7 (UI THEME): 从 cursor=1 往上 2 格 (1->0->7)
        press_btn(1);
        press_btn(1);
        check("cursor wrap -> 7",        setting_cursor == 3'd7);
        press_btn(0); // 菜单软切 theme_light: 0 -> 1
        check("menu toggle theme -> 1",  cfg_theme_light == 1'b1);

        // 硬拨码 SW[15] 拨到 1 再拨回 0 -> 立即以硬拨码为准覆盖
        @(negedge clk); sw[15] = 1'b1;
        repeat (2) @(negedge clk);
        check("SW15=1 keeps theme 1",    cfg_theme_light == 1'b1);
        @(negedge clk); sw[15] = 1'b0;
        repeat (2) @(negedge clk);
        check("SW15=0 overrides -> 0",   cfg_theme_light == 1'b0);

        // 测试 SW[11] 静音与菜单软切共存
        press_btn(1); // cursor -> 6
        press_btn(1); // cursor -> 5 (GLOBAL MUTE)
        press_btn(0); // 菜单开静音 -> 1
        check("menu mute -> 1",          cfg_global_mute == 1'b1);
        @(negedge clk); sw[11] = 1'b1;
        repeat (2) @(negedge clk);
        @(negedge clk); sw[11] = 1'b0;
        repeat (2) @(negedge clk);
        check("SW11=0 overrides -> 0",   cfg_global_mute == 1'b0);

        // 测试编辑态下长按连发（HOLD_DELAY=20, REPEAT_PERIOD=5）
        press_btn(3); // page 2 -> page 1 (02 DATA)
        check("back to page 1",          page_id == 2'd1);
        // 导航态长按 BTNU 不应连发（仅单步 data_view - 1）
        @(negedge clk); btn[1] = 1'b1;
        repeat (35) @(negedge clk);
        btn[1] = 1'b0;
        repeat (2) @(negedge clk);
        check("nav hold no repeat",      data_view == 2'd3);

        // 进入编辑态（默认 slot = L_MAX = 4）切回 slot 0 (T_MAX) 测长按连发
        press_btn(1); // data_view -> 2
        press_btn(1); // data_view -> 1
        press_btn(1); // data_view -> 0 (ALL)
        press_btn(0); // enter edit_limit_mode, edit_slot = 0 (T_MAX)
        check("enter edit for hold",     edit_limit_mode == 1'b1 && edit_slot == 3'd0);
        // 记住当前 t_max_x10，长按 BTNU 38 拍（1 次按下 + 20 拍首连发 + 3 次 5 拍连发 = +5 步）
        begin : hold_test_blk
            reg signed [15:0] t_before;
            t_before = t_max_x10;
            @(negedge clk); btn[1] = 1'b1;
            repeat (38) @(negedge clk);
            btn[1] = 1'b0;
            repeat (3) @(negedge clk);
            check("hold BTNU repeats T_MAX+", t_max_x10 >= (t_before + 16'sd40));

            t_before = t_max_x10;
            @(negedge clk); btn[2] = 1'b1;
            repeat (38) @(negedge clk);
            btn[2] = 1'b0;
            repeat (3) @(negedge clk);
            check("hold BTND repeats T_MAX-", t_max_x10 <= (t_before - 16'sd40));
        end
        press_btn(0); // exit edit mode

        $display("=====================================================");
        if (errors == 0)
            $display("==== VGA_UI_FSM TEST PASSED ====");
        else
            $display("==== VGA_UI_FSM TEST FAILED : %0d error(s) ====", errors);
        $display("=====================================================");
        $finish;
    end

endmodule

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
    wire [2:0]         edit_step_idx;
    wire [3:0]         setting_cursor;
    wire signed [15:0] t_min_x10, t_max_x10;
    wire        [15:0] h_min_x10, h_max_x10, l_min, l_max;
    wire               auto_react_master;
    wire [1:0]         led_mode, fan_mode, humid_mode;
    wire               cfg_buzz_en, cfg_global_mute, cfg_theme_light;
    wire [1:0]         cfg_audio_mode;
    wire               cfg_lang_zh, cfg_test_mode;

    vga_ui_fsm #(
        .HOLD_DELAY_CYCLES  (20),
        .REPEAT_SLOW_CYCLES (12),
        .REPEAT_MED_CYCLES  (6),
        .REPEAT_FAST_CYCLES (2),
        .ACCEL1_STEPS       (3),
        .ACCEL2_STEPS       (4)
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
        .edit_step_idx     (edit_step_idx),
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
        .cfg_theme_light   (cfg_theme_light),
        .cfg_audio_mode    (cfg_audio_mode),
        .cfg_lang_zh       (cfg_lang_zh),
        .cfg_test_mode     (cfg_test_mode)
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
        check("default step == 2 (1.0)", edit_step_idx == 3'd2);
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

        // 在 TEMP 视图按 BTNR/BTNL 应在 0(T_MAX) <-> 1(T_MIN) <-> 6(STEP) 间循环
        press_btn(4);
        check("TEMP edit BTNR -> T_MIN", edit_slot == 3'd1);
        press_btn(4);
        check("TEMP edit BTNR -> STEP",  edit_slot == 3'd6);
        press_btn(4);
        check("TEMP edit BTNR -> T_MAX", edit_slot == 3'd0);
        press_btn(3);
        check("TEMP edit BTNL -> STEP",  edit_slot == 3'd6);
        press_btn(4);
        check("TEMP edit back -> T_MAX", edit_slot == 3'd0);

        // 疯狂调低 T_MAX (15 次)，必须钳位在 T_MIN + 20 = 200 (20.0 C)
        for (k = 0; k < 15; k = k + 1) press_btn(2);
        check("T_MAX anti-crossover 200", t_max_x10 == 16'sd200);

        // 切到 T_MIN，疯狂调低 30 次，必须钳位在 -50 (-5.0 C)
        press_btn(4);
        for (k = 0; k < 30; k = k + 1) press_btn(2);
        check("T_MIN clamp -50",         t_min_x10 == -16'sd50);

        // 退出编辑态并切回 ALL 视图，验证 7 槽位循环 (6(STEP) <-> 0..5)
        press_btn(0); // BTNC exit
        check("DATA BTNC -> exit edit",  edit_limit_mode == 1'b0);
        press_btn(1); // BTNU -> data_view = 0 (ALL)
        press_btn(0); // enter edit at slot 0
        press_btn(3); // BTNL wrap 0 -> 6 (STEP)
        check("ALL edit wrap 0 -> 6",    edit_slot == 3'd6);
        press_btn(3); // BTNL 6 -> 5 (L_MIN)
        check("ALL edit 6 -> 5 (L_MIN)", edit_slot == 3'd5);
        press_btn(4); // BTNR 5 -> 6 (STEP)
        check("ALL edit 5 -> 6 (STEP)",  edit_slot == 3'd6);
        press_btn(4); // BTNR wrap 6 -> 0
        check("ALL edit wrap 6 -> 0",    edit_slot == 3'd0);

        // 4B) 验证 5 档刻度切换 (10/5/1/0.5/0.1)、各通道步进、防下溢与退出保留
        press_btn(3); // slot 0 -> 6 (STEP)
        // SLOT_STEP 下长按 BTNU 不应连发，仅单步 2 -> 1 (step=5)
        @(negedge clk); btn[1] = 1'b1;
        repeat (40) @(negedge clk);
        btn[1] = 1'b0;
        repeat (2) @(negedge clk);
        check("STEP hold no repeat -> 1", edit_step_idx == 3'd1);
        press_btn(1); // 1 -> 0 (step=10 -> raw 100)
        check("STEP BTNU -> 0 (10)",      edit_step_idx == 3'd0);

        // 用 step=10 (raw 100) 测试 T_MAX, H_MAX, L_MIN 防下溢
        press_btn(4); // slot 6 -> 0 (T_MAX, 当前 200)
        press_btn(1); // +100 -> 300
        check("step=10 T_MAX +10.0C",     t_max_x10 == 16'sd300);
        press_btn(4); // 1 (T_MIN)
        press_btn(4); // 2 (H_MAX, 当前 750)
        press_btn(1); // +100 -> 850
        check("step=10 H_MAX +10.0%",     h_max_x10 == 16'd850);
        press_btn(4); // 3 (H_MIN)
        press_btn(4); // 4 (L_MAX, 当前 650)
        press_btn(1); // +100 -> 750
        check("step=10 L_MAX +100lx",     l_max == 16'd750);
        press_btn(4); // 5 (L_MIN, 当前 80)
        press_btn(2); // -100 防下溢钳位到 20
        check("step=10 L_MIN clamp 20",   l_min == 16'd20);

        // 切回 STEP 测 0.5 (idx=3 -> raw 5) 与 0.1 (idx=4 -> raw 1)
        press_btn(4); // 5 -> 6 (STEP)
        press_btn(2); // 0 -> 1 (5)
        press_btn(2); // 1 -> 2 (1)
        press_btn(2); // 2 -> 3 (0.5)
        check("STEP BTND -> 3 (0.5)",     edit_step_idx == 3'd3);
        press_btn(4); // 6 -> 0 (T_MAX=300)
        press_btn(1); // +5 -> 305
        check("step=0.5 T_MAX +0.5C",     t_max_x10 == 16'sd305);
        press_btn(3); // 0 -> 6 (STEP)
        press_btn(2); // 3 -> 4 (0.1)
        check("STEP BTND -> 4 (0.1)",     edit_step_idx == 3'd4);
        press_btn(4); // 6 -> 0 (T_MAX=305)
        press_btn(1); // +1 -> 306
        check("step=0.1 T_MAX +0.1C",     t_max_x10 == 16'sd306);
        press_btn(0); // exit edit -> 刻度应保持 4
        check("exit edit keeps step=4",   edit_step_idx == 3'd4);
        // 切回默认刻度 2 (1.0) 供后续测试使用
        press_btn(0); // enter edit
        press_btn(3); // 0 -> 6 (STEP)
        press_btn(1); // 4 -> 3
        press_btn(1); // 3 -> 2
        check("restore step -> 2 (1.0)",  edit_step_idx == 3'd2);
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

        press_btn(2); // cursor -> 2 (FAN)
        check("item 2 FAN starts AUTO", fan_mode == 2'd0);
        press_btn(0);
        check("item 2 FAN -> FWD", fan_mode == 2'd1);
        press_btn(0);
        check("item 2 FAN -> OFF", fan_mode == 2'd2);
        press_btn(0);
        check("item 2 FAN -> REV", fan_mode == 2'd3);
        press_btn(0);
        check("item 2 FAN -> AUTO", fan_mode == 2'd0);
        press_btn(1); // cursor -> 1 (LED)

        // 跳到 item 7 (UI THEME): 从 cursor=1 往上 (1->0->10->9->8->7)
        press_btn(1); // -> 0
        press_btn(1); // -> 10 (wrap)
        check("cursor wrap -> 10",       setting_cursor == 4'd10);
        press_btn(1); // -> 9
        press_btn(1); // -> 8
        press_btn(1); // -> 7
        check("cursor -> 7 (UI THEME)",  setting_cursor == 4'd7);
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

        // 进入编辑态并切到 slot 0 (T_MAX) 测三段渐进长按加速
        // 参数：HOLD_DELAY=20, SLOW=12(3步), MED=6(4步), FAST=2
        press_btn(1); // data_view -> 2
        press_btn(1); // data_view -> 1
        press_btn(1); // data_view -> 0 (ALL)
        press_btn(0); // enter edit_limit_mode, edit_slot = 0 (T_MAX)
        check("enter edit for hold",     edit_limit_mode == 1'b1 && edit_slot == 3'd0);
        // 设 step=0.1 (raw 1) 便于精确计数每次连发步数且不触顶
        press_btn(3); // 0 -> 6 (STEP)
        press_btn(2); // 2 -> 3
        press_btn(2); // 3 -> 4 (0.1)
        press_btn(4); // 6 -> 0 (T_MAX)
        begin : hold_test_blk
            reg signed [15:0] t_before;
            integer steps_s1, steps_s2, steps_s3;
            t_before = t_max_x10;
            @(negedge clk); btn[1] = 1'b1;
            // 1) 按下 + 20 拍起步 + 36 拍 Stage1(12拍/步) = 56 拍
            repeat (58) @(negedge clk);
            steps_s1 = t_max_x10 - t_before;
            // 2) 再按 24 拍 Stage2(6拍/步) -> 应增加约 4 步
            repeat (24) @(negedge clk);
            steps_s2 = (t_max_x10 - t_before) - steps_s1;
            // 3) 再按 24 拍 Stage3(2拍/步) -> 应增加约 12 步（显著快于 Stage2）
            repeat (24) @(negedge clk);
            steps_s3 = (t_max_x10 - t_before) - steps_s1 - steps_s2;
            btn[1] = 1'b0;
            repeat (3) @(negedge clk);
            $display("  [info] 3-stage hold steps: S1=%0d, S2=%0d, S3=%0d", steps_s1, steps_s2, steps_s3);
            check("hold Stage1 slow repeat",    steps_s1 >= 4 && steps_s1 <= 6);
            check("hold Stage2 faster than S1", steps_s2 >= 4);
            check("hold Stage3 fastest (>=10)", steps_s3 >= 10);

            // 测长按 BTND 连发
            t_before = t_max_x10;
            @(negedge clk); btn[2] = 1'b1;
            repeat (90) @(negedge clk);
            btn[2] = 1'b0;
            repeat (3) @(negedge clk);
            check("hold BTND 3-stage T_MAX-",   t_max_x10 <= (t_before - 16'sd12));
        end
        press_btn(0); // exit edit mode

        // ------------------------------------------------------------------
        // 阶段 9C：SW[13]/SW[14] 最后操作生效 + 11 项配置 + 04 TEST 自动路由与只读保护
        // ------------------------------------------------------------------
        // 1) SW[14] 中英切换
        @(negedge clk); sw[14] = 1'b1;
        repeat (3) @(negedge clk);
        check("SW14=1 -> cfg_lang_zh=1", cfg_lang_zh == 1'b1);

        // 2) SW[13] 0->1 自动跳入 04 TEST (当前在 page 1)
        @(negedge clk); sw[13] = 1'b1;
        repeat (3) @(negedge clk);
        check("SW13 0->1 -> cfg_test_mode=1", cfg_test_mode == 1'b1);
        check("SW13 0->1 -> auto jump page 3", page_id == 2'd3);

        // 3) 04 TEST 只读保护：BTNU/BTND/BTNC 无动作，BTNR 循环 3 -> 0
        press_btn(1); // BTNU
        press_btn(2); // BTND
        press_btn(0); // BTNC
        check("04 TEST read-only stays page 3", page_id == 2'd3);
        press_btn(4); // BTNR -> 0
        check("test_mode BTNR 3->0", page_id == 2'd0);
        press_btn(3); // BTNL -> 3
        check("test_mode BTNL 0->3", page_id == 2'd3);

        // 4) SW[13] 1->0 自动退回 prev_page_id (page 1)
        @(negedge clk); sw[13] = 1'b0;
        repeat (3) @(negedge clk);
        check("SW13 1->0 -> return page 1", page_id == 2'd1);

        // 5) 03 CONFIG 第 8/9/10 项测试 (AUDIO MODE / LANGUAGE / TEST MODE)
        press_btn(4); // page 1 -> page 2 (03 CONFIG)
        // 当前 cursor 在 5，按 3 次 BTND -> 8 (AUDIO MODE)
        press_btn(2); press_btn(2); press_btn(2);
        check("cursor == 8 (AUDIO MODE)", setting_cursor == 4'd8);
        press_btn(0); // DUAL(0) -> BUZZ(1)
        check("AUDIO MODE -> 1 (BUZZ)", cfg_audio_mode == 2'd1);
        press_btn(2); // cursor -> 9 (LANGUAGE)
        press_btn(0); // ZH(1) -> EN(0)
        check("CONFIG soft lang -> 0 (EN)", cfg_lang_zh == 1'b0);
        press_btn(2); // cursor -> 10 (TEST MODE)
        press_btn(0); // OFF(0) -> ON(1) -> 自动跳 04 TEST
        repeat (2) @(negedge clk);
        check("CONFIG soft test -> page 3", cfg_test_mode == 1'b1 && page_id == 2'd3);

        $display("=====================================================");
        if (errors == 0)
            $display("==== VGA_UI_FSM TEST PASSED ====");
        else
            $display("==== VGA_UI_FSM TEST FAILED : %0d error(s) ====", errors);
        $display("=====================================================");
        $finish;
    end

endmodule

`timescale 1ns/1ps
// Count one entire raster. Porch positions are checked at every pixel,
// independently of the production sync and active-video expressions.
module tb_env_vga;
    reg sys_clk=0, reset_button=0, lock_tests_done=0;
    always #5 sys_clk=~sys_clk;
    wire pix_clk, rst;
    video_clock_720p clock_gen(.clk(sys_clk),.rst(reset_button),.pix_clk(pix_clk),.pix_rst(rst));
    wire [10:0] x;
    wire [9:0] y;
    wire hs, vs, visible, frame_load, frame_start;
    video_timing_720p dut(.clk(pix_clk),.rst(rst),.x(x),.y(y),.hs(hs),.vs(vs),
                          .visible(visible),.frame_load(frame_load),.frame_start(frame_start));

    integer row, col, active_count=0, hs_count=0, vs_count=0, frame_count=0;
    reg expected_hs, expected_vs, expected_visible;
    task check_lock_release;
        begin
            @(posedge clock_gen.locked); #0.001;
            if(rst!==1) $fatal(1,"pixel reset released on lock before a pixel edge");
            @(posedge pix_clk); #0.001;
            if(rst!==1) $fatal(1,"pixel reset released at first locked pixel edge");
            @(posedge pix_clk); #0.001;
            if(rst!==0) $fatal(1,"pixel reset still asserted after second locked pixel edge");
        end
    endtask
    initial begin
        #1000;
        if(!lock_tests_done) $fatal(1,"pixel clock did not lock or relock");
    end
    initial begin
        // Power-up without a button press still holds the pixel side in reset.
        #0.001;
        if(clock_gen.locked!==0 || rst!==1) $fatal(1,"wrong power-up reset state");
        check_lock_release;
        repeat(8) @(negedge pix_clk);
        if(x==0) $fatal(1,"raster did not start after initial lock");

        // Assert between active system and pixel clock edges. A model that
        // only drops LOCKED on the next system clock will fail this check.
        @(negedge sys_clk); #0.2; reset_button=1; #0.001;
        if(clock_gen.locked!==0 || rst!==1) $fatal(1,"button did not asynchronously clear lock and assert pixel reset");
        repeat(6) begin
            @(negedge pix_clk);
            if(clock_gen.locked!==0 || rst!==1) $fatal(1,"clock locked while reset held");
        end
        if(x!==0 || y!==0) $fatal(1,"raster did not reset");
        @(negedge sys_clk); #0.2; reset_button=0; #0.001;
        if(clock_gen.locked!==0 || rst!==1) $fatal(1,"pixel reset released before relock");
        check_lock_release;
        lock_tests_done=1;
        @(negedge pix_clk);
        for(row=0;row<750;row=row+1) begin
            for(col=0;col<1650;col=col+1) begin
                expected_hs=col>=1390 && col<1430;
                expected_vs=row>=725 && row<730;
                expected_visible=col<1280 && row<720;
                if(x!==col || y!==row || hs!==expected_hs || vs!==expected_vs ||
                   visible!==expected_visible || frame_load!==(col==1280 && row==719) ||
                   frame_start!==(col==0 && row==720))
                    $fatal(1,"720p timing at (%0d,%0d) got x=%0d y=%0d H=%b V=%b DE=%b",
                           col,row,x,y,hs,vs,visible);
                hs_count=hs_count+hs;
                vs_count=vs_count+vs;
                active_count=active_count+visible;
                frame_count=frame_count+frame_start;
                @(negedge pix_clk);
            end
        end
        if(x!==0 || y!==0 || hs_count!=40*750 || vs_count!=5*1650 ||
           active_count!=1280*720 || frame_count!=1)
            $fatal(1,"720p frame dimensions, pulse widths or wrap");
        $display("PASS env_vga: startup lock, asynchronous reset, two-pixel-edge relock, 1650x750 raster and positive sync");
        $finish;
    end
endmodule

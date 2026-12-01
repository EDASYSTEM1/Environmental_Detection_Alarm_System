`timescale 1ns/1ps
// "+PAGE=0..3 +OUT=<file>" captures one entire output raster after a
// debounced-button-style page selection. The default run is a fast regression.
module tb_four_page_vga;
    reg clk=0, pix_clk=0, rst=1;
    always #5 clk=~clk;
    always #6.734 pix_clk=~pix_clk;
    reg signed [15:0] temperature=253;
    reg [15:0] humidity=550, lux=320, sw=16'h0086;
    reg [4:0] btn=0;
    reg [7:0] status=8'h03;
    reg [6:0] media=0;
    reg [3:0] level=0, src=0;
    reg bg_ready=0, bg_we=0;
    reg [17:0] addr=0;
    reg [7:0] data=0;
    wire [3:0] r,g,b;
    wire hs,vs;
    env_vga dut(.clk(clk),.rst(rst),.pix_clk(pix_clk),.pix_rst(rst),
                .bg_we(bg_we),.bg_waddr(addr),.bg_wdata(data),.bg_ready(bg_ready),
                .temp_x10(temperature),.humi_x10(humidity),.lux(lux),
                .sensor_status(status),.alarm_level(level),.alarm_src(src),.sw(sw),
                .btn(btn),.storage_status(media),.vga_r(r),.vga_g(g),.vga_b(b),
                .vga_hs(hs),.vga_vs(vs));

    // Four picture stages followed by the pin register. The timing-only bench
    // separately traverses the whole CEA-720p raster without counter deposits.
    localparam PIN_LATENCY=5;
    task seek;
        input integer xx,yy;
        begin
            @(negedge pix_clk);
            dut.timing.x=xx;
            dut.timing.y=yy;
        end
    endtask
    // Hash a visible text field from output pins so changes to a sensor or
    // status bit are checked beyond the boundary of the UI tile renderer.
    task region;
        input integer left,top,width,height;
        output [31:0] digest;
        integer xx,yy;
        begin
            digest=32'h811c9dc5;
            for(yy=top;yy<top+height;yy=yy+1) begin
                seek(left-8,yy); repeat(8+PIN_LATENCY) @(negedge pix_clk);
                for(xx=0;xx<width;xx=xx+1) begin
                    if(^{r,g,b}===1'bx) $fatal(1,"unknown color inside text field at %d,%d",left+xx,yy);
                    digest=(digest^{r,g,b})*32'h01000193;
                    @(negedge pix_clk);
                end
            end
        end
    endtask
    task frame;
        begin
            repeat(36) @(negedge clk);
            seek(1280,719); repeat(3) @(negedge pix_clk);
            seek(0,720); repeat(160) @(negedge pix_clk);
        end
    endtask
    task press;
        input integer key;
        begin
            @(negedge clk); btn[key]=1'b1;
            repeat(4) @(negedge clk); btn=0;
            repeat(2) @(negedge clk);
        end
    endtask
    task selection;
        input [1:0] which,which_item;
        begin
            if({dut.page,dut.item}!=={which,which_item})
                $fatal(1,"pixel-domain selection %d/%d expected %d/%d",dut.page,dut.item,which,which_item);
        end
    endtask
    task pixel;
        input integer xx,yy;
        output [11:0] result;
        begin
            seek(xx-8,yy);
            repeat(8+PIN_LATENCY) @(negedge pix_clk);
            result={r,g,b};
            if(^result===1'bx) $fatal(1,"unknown VGA pixel at %d,%d",xx,yy);
        end
    endtask
    reg [8*1024-1:0] out_name;
    integer page_number,fd,col,row,sample,j,t,seen=0;
    task capture;
        begin
            // Model environmental changes through the real input bus. Fast
            // frame-boundary visits skip idle scan time while filling history.
            if(page_number==1) begin
                for(sample=0;sample<128;sample=sample+1) begin
                    t=(sample%48<24)?sample%48:47-sample%48;
                    temperature=230+t*3; humidity=505+(sample%31)*4;
                    lux=240+(sample%40)*8 + t*4;
                    if(sample==127) begin temperature=253; humidity=550; lux=320; end
                    frame;
                    repeat(59) begin seek(0,720); repeat(2) @(negedge pix_clk); end
                end
            end
            temperature=253; humidity=550; lux=320;
            repeat(page_number) press(4);
            // The accelerated history loop can finish while a decimal
            // conversion is still busy. Give the final live sample its own
            // normal vertical blank before collecting the first active pixel.
            repeat(2) frame;
            selection(page_number,0);
            if(dut.ui.t_bcd!==16'h0253 || dut.ui.h_bcd!==16'h0550 ||
               dut.ui.l_bcd!==16'h0320) $fatal(1,"capture has the wrong live readings");
            // Starting at the last blanking pixel lets the real timing core
            // advance naturally for every clock of the captured frame.
            seek(1649,749);
            repeat(1+PIN_LATENCY) @(negedge pix_clk);
            fd=$fopen(out_name,"w");
            if(!fd) $fatal(1,"could not open VGA capture file");
            for(row=0;row<750;row=row+1) begin
                for(col=0;col<1650;col=col+1) begin
                    if(hs!==(col>=1390 && col<1430) || vs!==(row>=725 && row<730))
                        $fatal(1,"pin sync misalignment at %0d,%0d (%b,%b)",col,row,hs,vs);
                    if(col<1280 && row<720) begin
                        if(^{r,g,b}===1'bx) $fatal(1,"unknown visible color at %0d,%0d",col,row);
                        $fwrite(fd,"%03x",{r,g,b});
                        seen=seen+1;
                    end else if({r,g,b}!==0) $fatal(1,"non-black blanking at %0d,%0d",col,row);
                    @(negedge pix_clk);
                end
                if(row<720) $fwrite(fd,"\n");
            end
            $fclose(fd);
            if(seen!=921600) $fatal(1,"incomplete active video");
        end
    endtask

    reg [11:0] original, replacement, recovered;
    reg [31:0] good_t,good_h,good_l,changed;
    initial begin
        repeat(8) @(negedge pix_clk); rst=0;
        frame; selection(0,0);
        if($value$plusargs("PAGE=%d",page_number)) begin
            if(page_number<0 || page_number>3 || !$value$plusargs("OUT=%s",out_name))
                $fatal(1,"capture requires PAGE=0..3 and OUT=file");
            capture;
        end else begin
            // Unit writes exercise the native 1:1 art coordinates without a
            // card. A drop of bg_ready must return to the built-in image.
            pixel(800,173,original);
            @(negedge clk); addr=37*512+64; data=8'he0; bg_we=1;
            @(negedge clk); bg_we=0; bg_ready=1;
            repeat(12) @(negedge pix_clk); pixel(800,173,recovered);
            if(recovered!==original) $fatal(1,"partial card image became visible before blanking");
            frame; pixel(800,173,replacement);
            if(replacement!==12'hf00) $fatal(1,"TF image did not replace the built-in pixel");
            bg_ready=0; repeat(12) @(negedge pix_clk); pixel(800,173,recovered);
            if(recovered!==original) $fatal(1,"remove card did not restore built-in art");
            region(256,176,288,80,good_t); region(256,352,240,80,good_h); region(256,528,192,80,good_l);
            status=8'h02; frame;
            region(256,176,288,80,changed); if(changed==good_t) $fatal(1,"invalid temperature still shows the live digits");
            region(256,352,240,80,changed); if(changed==good_h) $fatal(1,"invalid humidity still shows the live digits");
            region(256,528,192,80,changed); if(changed!=good_l) $fatal(1,"temperature fault affected illumination");
            status=8'h03; frame;
            press(2); frame; selection(0,1);
            press(4); selection(0,1); frame; selection(1,0);
            press(2); frame; selection(1,1);
            temperature=-16'sd53; humidity=1000; lux=4095;
            repeat(61) frame;
            if(dut.ui.temp_value!==24'hcca5b3 || dut.ui.humidity_value!==24'hc100b0 ||
               dut.ui.lux_value!==24'hcc4095) $fatal(1,"-5.3 / 100.0 / 4095 formatting");
            // Last history point with each single-channel plot stretched over
            // its full vertical range. 100 % exceeds this fixture's 80 % limit.
            pixel(1212,577,replacement);
            if(replacement!==12'hb52) $fatal(1,"temperature trend point");
            sw[15]=1; frame; pixel(1212,577,replacement);
            if(replacement!==12'hfc8) $fatal(1,"dark theme temperature trend");
            sw[15]=0; press(2); frame; selection(1,2);
            pixel(1212,251,replacement); if(replacement!==12'hb42) $fatal(1,"humidity alarm trend");
            press(2); frame; selection(1,3);
            pixel(1212,251,replacement); if(replacement!==12'h986) $fatal(1,"illumination trend");
            temperature=253; humidity=550; lux=320;
            press(2); frame; selection(1,0);
            press(2); frame; selection(1,1);
            press(1); frame; selection(1,0);
            press(4); frame; selection(2,0);
            region(1088,192,112,48,good_t);
            src=1;level=2;frame;region(1088,192,112,48,changed);
            if(changed==good_t) $fatal(1,"over-temperature indicator did not change");
            press(4); frame; selection(3,0);
            region(896,288,208,48,good_t);
            media=7'h0f; frame;region(896,288,208,48,changed);
            if(changed==good_t) $fatal(1,"TF insertion did not reach diagnostics");
            press(0); frame; selection(3,0);
            press(4); frame; selection(0,0);
            press(3); frame; selection(3,0);
            sw[14:13]=1; frame; selection(1,0);
            sw[14:13]=0; frame; selection(0,0);
            region(40,16,192,32,good_t);
            sw[15]=1; frame;region(40,16,192,32,changed);
            if(changed==good_t) $fatal(1,"light theme did not reach display pins");
            pixel(1390,350,replacement);
            if({hs,vs,replacement}!=={2'b10,12'h000}) $fatal(1,"positive H sync / RGB blanking");
            pixel(400,725,replacement);
            if({hs,vs,replacement}!=={2'b01,12'h000}) $fatal(1,"positive V sync / RGB blanking");
        end
        $display("PASS four_page_vga");
        $finish;
    end
endmodule

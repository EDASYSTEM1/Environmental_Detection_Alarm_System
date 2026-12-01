// Pixel-clock renderer with a factory illustration and a writable TF override.
module env_vga (
    input wire clk, rst, pix_clk, pix_rst,
    input wire bg_we, bg_ready,
    input wire [17:0] bg_waddr,
    input wire [7:0] bg_wdata,
    input wire signed [15:0] temp_x10,
    input wire [15:0] humi_x10, lux, sw,
    input wire [7:0] sensor_status,
    input wire [3:0] alarm_level, alarm_src,
    input wire [4:0] btn,
    input wire [6:0] storage_status,
    output reg [3:0] vga_r, vga_g, vga_b,
    output reg vga_hs, vga_vs
);
    wire [10:0] x;
    wire [9:0] y;
    wire hs, vs, visible, frame_load, frame_start;
    video_timing_720p timing (.clk(pix_clk), .rst(pix_rst), .x(x), .y(y),
        .hs(hs), .vs(vs), .visible(visible), .frame_load(frame_load), .frame_start(frame_start));

    wire [1:0] menu_page, menu_item;
    vga_menu_ctrl navigation (.clk(clk), .rst(rst), .sw(sw), .btn(btn),
        .tab_id(menu_page), .item_idx(menu_item), .theme_light());

    wire [1:0] page, item;
    wire signed [15:0] p_temp;
    wire [15:0] p_humi, p_lux, p_sw;
    wire [7:0] p_status;
    wire [3:0] p_level, p_src;
    wire [6:0] p_storage;
    localparam SNAP_WIDTH = 4 + 3*16 + 16 + 8 + 8 + 7;
    video_mailbox #(.WIDTH(SNAP_WIDTH)) u_video_mailbox (
        .clk(clk), .rst(rst), .pix_clk(pix_clk), .pix_rst(pix_rst), .frame_load(frame_load),
        .live_data({menu_page,menu_item,temp_x10,humi_x10,lux,sw,sensor_status,alarm_level,alarm_src,storage_status}),
        .frame_data({page,item,p_temp,p_humi,p_lux,p_sw,p_status,p_level,p_src,p_storage})
    );

    wire [11:0] ui_rgb;
    ui_720p ui (.pix_clk(pix_clk), .rst(pix_rst), .x(x), .y(y), .frame_start(frame_start),
        .page(page), .item(item), .theme_light(p_sw[15]), .temp_x10(p_temp), .humi_x10(p_humi),
        .lux(p_lux), .sw(p_sw), .sensor_status(p_status), .alarm_level(p_level),
        .alarm_src(p_src), .storage_status(p_storage), .rgb(ui_rgb));

    // Each scanline of the atlas is exactly 512 bytes. It contains three
    // consecutive 512x144 landscapes, displayed at native resolution.
    wire scene0 = y>=136 && y<280;
    wire scene1 = y>=312 && y<456;
    wire scene2 = y>=488 && y<632;
    wire art_window = page==0 && x>=736 && x<1248 && (scene0 || scene1 || scene2);
    wire [8:0] art_y = y[8:0] - (scene0 ? 9'd136 : scene1 ? 9'd168 : 9'd200);
    wire [8:0] art_x = x[8:0] - 9'd224;
    reg [17:0] art_addr_q;
    always @(posedge pix_clk)
        if (art_window) art_addr_q <= {art_y,art_x};

    // The built-in artwork has many identical runs of eight pixels. This
    // lossless dictionary saves BRAM without reducing the on-screen detail.
    (* ROM_STYLE="block" *) reg [9:0] strip_map [0:27647];
    (* ROM_STYLE="block" *) reg [7:0] strip_pixels [0:8191];
    (* RAM_STYLE="block" *) reg [7:0] card_art [0:221183];
`ifdef ENV720_REPO_SIM
    initial $readmemh("rtl/art720_map.mem", strip_map);
    initial $readmemh("rtl/art720_pixels.mem", strip_pixels);
`else
    initial $readmemh("art720_map.mem", strip_map);
    initial $readmemh("art720_pixels.mem", strip_pixels);
`endif
    reg [9:0] strip_id;
    reg [2:0] strip_x;
    reg [7:0] factory_s3, card_q, card_s3;
    always @(posedge clk) if (bg_we) card_art[bg_waddr] <= bg_wdata;
    always @(posedge pix_clk) begin
        strip_id <= strip_map[art_addr_q[17:3]];
        strip_x <= art_addr_q[2:0];
        factory_s3 <= strip_pixels[{strip_id,strip_x}];
        card_q <= card_art[art_addr_q];
        card_s3 <= card_q;
    end

    // Enabling a completed image waits for a frame boundary. If the loader
    // invalidates it, switch to the factory ROM before new pixels arrive.
    (* ASYNC_REG="TRUE" *) reg [1:0] art_ready_sync;
    reg display_card_art;
    always @(posedge pix_clk) begin
        if (pix_rst) begin
            art_ready_sync <= 0;
            display_card_art <= 0;
        end else begin
            art_ready_sync <= {art_ready_sync[0],bg_ready};
            if (!art_ready_sync[1]) display_card_art <= 0;
            else if (frame_load) display_card_art <= 1;
        end
    end
    reg [7:0] art_s4;
    always @(posedge pix_clk) begin
        art_s4 <= display_card_art ? card_s3 : factory_s3;
    end
    wire [11:0] art_rgb = {art_s4[7:5],art_s4[7],art_s4[4:2],art_s4[4],art_s4[1:0],art_s4[1:0]};
    localparam UI_LATENCY=4;
    reg [UI_LATENCY-1:0] art_pipe, de_pipe, hs_pipe, vs_pipe;
    always @(posedge pix_clk) begin
        if (pix_rst) begin
            art_pipe <= 0; de_pipe <= 0; hs_pipe <= 0; vs_pipe <= 0;
            {vga_r,vga_g,vga_b} <= 0; vga_hs <= 0; vga_vs <= 0;
        end else begin
            art_pipe <= {art_pipe[UI_LATENCY-2:0],art_window};
            de_pipe <= {de_pipe[UI_LATENCY-2:0],visible};
            hs_pipe <= {hs_pipe[UI_LATENCY-2:0],hs};
            vs_pipe <= {vs_pipe[UI_LATENCY-2:0],vs};
            vga_hs <= hs_pipe[UI_LATENCY-1];
            vga_vs <= vs_pipe[UI_LATENCY-1];
            {vga_r,vga_g,vga_b} <= !de_pipe[UI_LATENCY-1] ? 12'h000 :
                                      art_pipe[UI_LATENCY-1] ? art_rgb : ui_rgb;
        end
    end
endmodule

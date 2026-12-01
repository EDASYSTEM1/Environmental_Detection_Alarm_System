// Pixel-domain renderer. A coordinate sampled on rising edge N has its final
// RGB at the output immediately after edge N+3 (four registered stages).
module ui_720p (
    input pix_clk, rst, input [10:0] x, input [9:0] y, input frame_start,
    input [1:0] page, item, input theme_light,
    input signed [15:0] temp_x10, input [15:0] humi_x10,lux,sw,
    input [7:0] sensor_status, input [3:0] alarm_level,alarm_src,
    input [6:0] storage_status, output reg [11:0] rgb
);
    // The system hands us a coherent snapshot at the start of vertical blank.
    // Allow time for its input registers and history quantizer before sampling.
    reg [3:0] blank_delay;
    always @(posedge pix_clk)
        if (rst) blank_delay<=0; else blank_delay<={blank_delay[2:0],frame_start};
    wire [15:0] stat_min,stat_max;
    wire plot_hit;
    wire [11:0] plot_rgb;
    ui_720p_plot trend(.clk(pix_clk),.rst(rst),.frame_start(blank_delay[2]),
        .theme_light(theme_light),.x(x),.y(y),.item(item),.temp_x10(temp_x10),
        .humi_x10(humi_x10),.lux(lux),.sw(sw),.sensor_status(sensor_status),
        .stat_min(stat_min),.stat_max(stat_max),.plot_hit(plot_hit),.plot_rgb(plot_rgb));

    wire [15:0] t_bcd,h_bcd,l_bcd,min_bcd,max_bcd;
    wire [7:0] t_lim;
    wire [11:0] h_lim,l_lim;
    wire t_neg,min_neg,max_neg;
    vga_bcd decimal_unit(.clk(pix_clk),.rst(rst),.frame_start(blank_delay[3]),
        .temp_x10(temp_x10),.humi_x10(humi_x10),.lux(lux),
        .stat_min(stat_min),.stat_max(stat_max),.stat_signed(item==1),
        .sw_thresh(sw[9:0]),.t_neg(t_neg),.min_neg(min_neg),.max_neg(max_neg),
        .t_d3(t_bcd[15:12]),.t_d2(t_bcd[11:8]),.t_d1(t_bcd[7:4]),.t_d0(t_bcd[3:0]),
        .h_d3(h_bcd[15:12]),.h_d2(h_bcd[11:8]),.h_d1(h_bcd[7:4]),.h_d0(h_bcd[3:0]),
        .l_d3(l_bcd[15:12]),.l_d2(l_bcd[11:8]),.l_d1(l_bcd[7:4]),.l_d0(l_bcd[3:0]),
        .min_d3(min_bcd[15:12]),.min_d2(min_bcd[11:8]),.min_d1(min_bcd[7:4]),.min_d0(min_bcd[3:0]),
        .max_d3(max_bcd[15:12]),.max_d2(max_bcd[11:8]),.max_d1(max_bcd[7:4]),.max_d0(max_bcd[3:0]),
        .th_t_d1(t_lim[7:4]),.th_t_d0(t_lim[3:0]),
        .th_h_d2(h_lim[11:8]),.th_h_d1(h_lim[7:4]),.th_h_d0(h_lim[3:0]),
        .th_l_d2(l_lim[11:8]),.th_l_d1(l_lim[7:4]),.th_l_d0(l_lim[3:0]));

    localparam [3:0] MINUS=10, DOT=11, SPACE=12;
    function [23:0] reading;
        input [15:0] bcd;
        input negative,valid,whole;
        reg [3:0] a,b,c,d;
        begin
            {a,b,c,d}=bcd;
            if (!valid)
                reading=whole?{SPACE,SPACE,SPACE,SPACE,MINUS,MINUS}:
                              {SPACE,SPACE,MINUS,MINUS,DOT,MINUS};
            else if (whole)
                reading={SPACE,SPACE,(a!=0?a:SPACE),(|bcd[15:8]?b:SPACE),
                         (|bcd[15:4]?c:SPACE),d};
            else
                reading={(negative && a!=0?MINUS:SPACE),
                         (a!=0?a:(negative && b!=0?MINUS:SPACE)),
                         (|bcd[15:8]?b:(negative?MINUS:SPACE)),c,DOT,d};
        end
    endfunction
    wire th_valid=sensor_status[0]&&!sensor_status[2];
    wire ls_valid=sensor_status[1]&&!sensor_status[3];
    wire [23:0] temp_value=reading(t_bcd,t_neg,th_valid,0);
    wire [23:0] humidity_value=reading(h_bcd,0,th_valid,0);
    wire [23:0] lux_value=reading(l_bcd,0,ls_valid,1);
    wire detail_valid=(item==3)?ls_valid:th_valid;
    wire [23:0] min_value=reading(min_bcd,min_neg,detail_valid,item==3);
    wire [23:0] max_value=reading(max_bcd,max_neg,detail_valid,item==3);

    // Selector numbers are shared with tools/make_ui_tiles.py. Characters and
    // status messages settle here before the tile and glyph lookup pipeline.
    wire [3:0] selector [0:63];
    assign selector[0]=0;
    genvar i;
    generate
        for (i=0;i<6;i=i+1) begin: six_chars
            assign selector[1+i]=temp_value[23-4*i-:4];
            assign selector[24+i]=min_value[23-4*i-:4];
            assign selector[30+i]=max_value[23-4*i-:4];
        end
        for (i=0;i<5;i=i+1) begin: humidity_chars
            assign selector[7+i]=humidity_value[19-4*i-:4];
        end
        for (i=0;i<4;i=i+1) begin: light_and_alarms
            assign selector[12+i]=lux_value[15-4*i-:4];
            assign selector[37+i]={3'b000,alarm_src[i]};
        end
        for (i=0;i<7;i=i+1) begin: card_bits
            if (i!=5) assign selector[46+i]={3'b000,storage_status[i]};
        end
        for (i=59;i<64;i=i+1) begin: unused
            assign selector[i]=0;
        end
    endgenerate
    assign {selector[16],selector[17]}=t_lim;
    assign {selector[18],selector[19],selector[20]}=
        {(h_lim[11:8]==0?SPACE:h_lim[11:8]),h_lim[7:0]};
    assign {selector[21],selector[22],selector[23]}=
        {(l_lim[11:8]==0?SPACE:l_lim[11:8]),l_lim[7:0]};
    assign selector[36]=alarm_level;
    assign selector[41]={3'b0,th_valid};
    assign selector[42]={3'b0,ls_valid};
    assign selector[43]={3'b0,sw[10]};
    assign selector[44]={3'b0,sw[11]};
    assign selector[45]={3'b0,sw[10]&&!sw[11]&&alarm_level>=2};
    assign selector[51]=!storage_status[3] ? 0 : storage_status[5] ? 2 : 1;
    assign {selector[53],selector[54]}=sensor_status;
    assign {selector[55],selector[56],selector[57],selector[58]}=sw;
    reg [3:0] fields [0:63];
    generate for (i=0;i<64;i=i+1) begin: field_registers
        always @(posedge pix_clk) fields[i]<=selector[i];
    end endgenerate

    // Only 107 distinct tile-map strips are needed by all seven views.
    wire [2:0] scene=page==0 ? 0 : page==1 ? {1'b0,item}+3'd1 : page==2 ? 5 : 6;
    wire [6:0] strip;
    ui_720p_rows row_lookup(.scene(scene),.tile_y(y[9:4]),.row(strip));
    function [11:0] color_ink;
        input [2:0] role;
        input contrast;
        input [3:0] level;
        begin
            case (role)
                2: color_ink=contrast?12'hbcd:12'h566;
                3: color_ink=contrast?12'h8ed:12'h075;
                4: color_ink=contrast?12'hfc8:12'ha52;
                5: color_ink=contrast?12'h6df:12'h078;
                6: color_ink=contrast?12'hfe7:12'h875;
                7: color_ink=level>=2?(contrast?12'hfa9:12'h922):
                             level==1?(contrast?12'hfc8:12'h854):(contrast?12'h9fa:12'h075);
                default: color_ink=contrast?12'hfff:12'h232;
            endcase
        end
    endfunction
    wire [11:0] canvas=theme_light?12'h112:12'hfed;
    wire [11:0] paper=theme_light?12'h223:12'hfff;
    wire [11:0] edge_color=theme_light?12'h456:12'hdcb;
    wire [11:0] focus_color=theme_light?12'h8ed:12'h075;
    wire [1:0] nav_id=x<320?0:x<640?1:x<960?2:3;
    wire [1:0] overview_row=y<304?0:y<480?1:2;
    wire in_overview=(y>=128&&y<288)||(y>=304&&y<464)||(y>=480&&y<640);
    wire [1:0] alarm_row=y<256?0:y<336?1:y<416?2:3;
    wire [1:0] diagnostic_card=x<456?0:x<872?1:2;
    wire [1:0] view_tab=x<208?0:x<400?1:x<592?2:3;
    reg [11:0] background;
    always @* begin
        background=canvas;
        if (y<64) background=paper;
        else if (y<112) begin
            background=nav_id==page ? (theme_light?12'h345:12'heeb) : paper;
            if (y>=108) background=nav_id==page?focus_color:edge_color;
        end else if (y>=664) background=y<666?edge_color:paper;
        else if (page==0 && in_overview && x>=32 && x<1248) begin
            background=paper;
            if (x<40 && item==overview_row) background=focus_color;
        end else if (page==1) begin
            if(y>=128 && y<176 && x>=32 && x<784)
                background=(view_tab==item && y>=172)?focus_color:paper;
            if(y>=192 && y<640 && x>=32 && x<1248) background=paper;
        end else if(page==2 && x>=32 && x<1248) begin
            if (y>=176 && y<496) begin
                background=paper;
                if (y==255 || y==335 || y==415) background=edge_color;
                if (x<40 && alarm_row==item) background=focus_color;
            end
            if (y>=544 && y<624) background=paper;
        end else if(page==3 && x>=32 && x<1248) begin
            if(y>=144 && y<352) begin
                if(!((x>=432 && x<448)||(x>=848 && x<864))) background=paper;
                if(diagnostic_card==item && y>=348) background=focus_color;
            end
            if(y>=376 && y<640) background=(item==3 && x<40)?focus_color:paper;
        end
    end

    wire [20:0] entry1;
    reg [3:0] x1,x2,x3,y1,y2;
    reg [11:0] bg1,bg2,bg3,ink2,ink3;
    reg trend1,trend2,trend3;
    wire [10:0] dynamic_tile2;
    reg [10:0] static_tile2;
    reg dynamic2;
    wire [15:0] font_row3;
    ui_720p_assets assets(.clk(pix_clk),.map_address({strip,x[10:4]}),
        .map_word(entry1),.variant_address({entry1[7:0],fields[entry1[17:12]]}),
        .variant_tile(dynamic_tile2),.font_address({(dynamic2?dynamic_tile2:static_tile2),y2}),
        .font_word(font_row3));
    always @(posedge pix_clk) begin
        // Stage 1. Synchronous character map, geometry and tile coordinates.
        x1<=x[3:0]; y1<=y[3:0]; bg1<=background; trend1<=page==1;
        // Stage 2. Select the tile slice for the active digit or status string.
        dynamic2<=entry1[17:12]!=0; static_tile2<=entry1[10:0];
        x2<=x1; y2<=y1; bg2<=bg1; trend2<=trend1;
        ink2<=color_ink(entry1[20:18],theme_light,alarm_level);
        // Stage 3. Synchronous read of one row of the native text bitmap.
        x3<=x2; bg3<=bg2; ink3<=ink2; trend3<=trend2;
        // Stage 4. Composite the type, trend graph and layout.
        if (rst) rgb<=0;
        else rgb<=font_row3[4'd15-x3] ? ink3 : (trend3 && plot_hit ? plot_rgb : bg3);
    end
endmodule

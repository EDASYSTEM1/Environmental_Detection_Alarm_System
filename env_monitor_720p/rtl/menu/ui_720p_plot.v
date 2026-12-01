// Rasterize a 128-point time history. All plot outputs correspond to the
// coordinate captured three rising edges earlier (stage 1, stage 2, stage 3).
module ui_720p_plot (
    input clk, rst, frame_start, theme_light,
    input [10:0] x, input [9:0] y, input [1:0] item,
    input signed [15:0] temp_x10, input [15:0] humi_x10, lux, sw,
    input [7:0] sensor_status,
    output [15:0] stat_min, stat_max,
    output reg plot_hit, output reg [11:0] plot_rgb
);
    wire [6:0] tc,tp,hc,hp,lc,lp,tt,ht,lt;
    wire [1:0] current_valid,previous_valid;
    wire signed [15:0] tmin,tmax;
    wire [15:0] hmin,hmax,lmin,lmax;
    wire [10:0] dx=x-11'd192;
    vga_history hist(.clk(clk),.rst(rst),.frame_start(frame_start),
        .temp_x10(temp_x10),.humi_x10(humi_x10),.lux(lux),.sensor_status(sensor_status),
        .sw_thresh(sw[9:0]),.rd_idx(dx[9:3]),.t_cur_q(tc),.t_prev_q(tp),
        .h_cur_q(hc),.h_prev_q(hp),.l_cur_q(lc),.l_prev_q(lp),
        .valid_cur_q(current_valid),.valid_prev_q(previous_valid),
        .th_t_q(tt),.th_h_q(ht),.th_l_q(lt),.t_min(tmin),.t_max(tmax),
        .h_min(hmin),.h_max(hmax),.l_min(lmin),.l_max(lmax));
    assign stat_min = item==1 ? tmin : item==2 ? hmin : lmin;
    assign stat_max = item==1 ? tmax : item==2 ? hmax : lmax;

    wire detail=item!=0;
    wire [1:0] ch=detail ? item-2'd1 : y<360 ? 0 : y<512 ? 1 : 2;
    wire [9:0] base_y=detail ? 599 : ch==0 ? 323 : ch==1 ? 475 : 627;
    wire in_row=detail ? (y>=240 && y<608) :
                         ((y>=208 && y<328)||(y>=360 && y<480)||(y>=512 && y<632));
    reg inside1,detail1,grid1,join1,dash1,dim1;
    reg [1:0] ch1;
    reg [9:0] height1;
    always @(posedge clk) begin
        inside1 <= x>=192 && x<1216 && in_row;
        ch1 <= ch; detail1 <= detail; height1 <= base_y-y;
        grid1 <= (dx[6:0]==0) || y[5:0]==0;
        join1 <= dx[2:1]==0; dash1 <= !dx[3]; dim1 <= theme_light;
    end
    wire [6:0] point=ch1==0?tc:ch1==1?hc:lc;
    wire [6:0] prev=ch1==0?tp:ch1==1?hp:lp;
    wire [6:0] threshold=ch1==0?tt:ch1==1?ht:lt;
    wire active=ch1==2 ? (sensor_status[1]&&!sensor_status[3]) :
                         (sensor_status[0]&&!sensor_status[2]);
    function [9:0] scale_y;
        input [6:0] n; input large_view;
        reg [9:0] v;
        begin
            v={3'b0,n};
            scale_y=large_view ? (v<<1)+(v>>1)+(v>>2) : v-(v>>3);
        end
    endfunction
    reg inside2,grid2,dash2,join2,has2,previous2,alarm2,dim2;
    reg [1:0] ch2;
    reg [9:0] height2,point2,previous_y2,threshold2;
    always @(posedge clk) begin
        inside2<=inside1; grid2<=grid1; dash2<=dash1; join2<=join1; dim2<=dim1;
        has2<=active && (ch1==2 ? current_valid[1] : current_valid[0]);
        previous2<=ch1==2 ? previous_valid[1] : previous_valid[0];
        alarm2<=ch1==2 ? point<threshold : point>threshold;
        ch2<=ch1; height2<=height1;
        point2<=scale_y(point,detail1); previous_y2<=scale_y(prev,detail1);
        threshold2<=scale_y(threshold,detail1);
    end
    wire curve=height2==point2 || height2==point2+1'b1 ||
        (join2 && previous2 && ((height2>=point2 && height2<=previous_y2) ||
                                (height2<=point2 && height2>=previous_y2)));
    wire [11:0] line_color=ch2==0?(dim2?12'hfc8:12'hb52):
                           ch2==1?(dim2?12'h5df:12'h078):(dim2?12'hfe5:12'h986);
    always @(posedge clk) begin
        plot_hit<=inside2;
        if (has2 && curve) plot_rgb<=alarm2 ? (dim2?12'hf87:12'hb42) : line_color;
        else if (dash2 && height2==threshold2) plot_rgb<=dim2?12'hd87:12'hb65;
        else if (grid2) plot_rgb<=dim2?12'h345:12'hdde;
        else plot_rgb<=dim2?12'h123:12'hfff;
    end
endmodule

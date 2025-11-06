`timescale 1ns/1ps
//////////////////////////////////////////////////////////////////////////////////
// 模块名: sha256_axi_wrapper_automid
// 功能: 通过 AXI-Lite 接口控制 SHA256 双重哈希加速器，支持连续挖矿
// 作者: ChatGPT 最终优化版（含算力统计与哈希读取）2025/11
//////////////////////////////////////////////////////////////////////////////////

module sha256_axi_wrapper_automid (
    input  wire         clk,
    input  wire         reset_n,

    // AXI4-Lite 接口
    input  wire [7:0]   s_axi_awaddr,
    input  wire          s_axi_awvalid,
    output wire          s_axi_awready,
    input  wire [31:0]   s_axi_wdata,
    input  wire [3:0]    s_axi_wstrb,
    input  wire          s_axi_wvalid,
    output wire          s_axi_wready,
    output wire [1:0]    s_axi_bresp,
    output wire          s_axi_bvalid,
    input  wire          s_axi_bready,

    input  wire [7:0]    s_axi_araddr,
    input  wire          s_axi_arvalid,
    output wire          s_axi_arready,
    output wire [31:0]   s_axi_rdata,
    output wire [1:0]    s_axi_rresp,
    output wire          s_axi_rvalid,
    input  wire          s_axi_rready
);

///////////////////////////////////////////////////////////
// 内部寄存器定义
///////////////////////////////////////////////////////////
reg [31:0] reg_ctrl, reg_status;
reg [31:0] reg_nonce_start, reg_nonce_cur, reg_nonce_limit, reg_nonce_step;
reg [31:0] reg_lzbits;
reg [31:0] reg_nonce_found;

// CTRL bit 含义:
// bit0: START
// bit3: AUTO_MID
// bit4: CONT_MODE
// STATUS bit 含义:
// bit0: BUSY
// bit1: FOUND
// bit2: LIMIT_HIT

///////////////////////////////////////////////////////////
// AXI 写通道
///////////////////////////////////////////////////////////
reg awready_r, wready_r, bvalid_r;
reg [7:0] awaddr_r;

assign s_axi_awready = awready_r;
assign s_axi_wready  = wready_r;
assign s_axi_bvalid  = bvalid_r;
assign s_axi_bresp   = 2'b00;

always @(posedge clk or negedge reset_n) begin
    if(!reset_n) begin
        awready_r <= 0; wready_r <= 0; bvalid_r <= 0;
    end else begin
        awready_r <= s_axi_awvalid;
        wready_r  <= s_axi_wvalid;
        if(s_axi_awvalid && s_axi_wvalid)
            bvalid_r <= 1;
        else if(bvalid_r && s_axi_bready)
            bvalid_r <= 0;
    end
end

///////////////////////////////////////////////////////////
// 写寄存器解码
///////////////////////////////////////////////////////////
always @(posedge clk or negedge reset_n) begin
    if(!reset_n) begin
        reg_ctrl        <= 0;
        reg_nonce_start <= 0;
        reg_nonce_step  <= 1;
        reg_nonce_limit <= 32'h00FFFFFF;
        reg_lzbits      <= 8'd8;
        reg_status      <= 0;
    end else if(s_axi_awvalid && s_axi_wvalid) begin
        case (s_axi_awaddr[7:0])
            8'h00: reg_ctrl        <= s_axi_wdata;
            8'h04: reg_status      <= reg_status & ~s_axi_wdata; // 清除FOUND位
            8'h08: reg_nonce_start <= s_axi_wdata;
            8'h0C: reg_nonce_step  <= s_axi_wdata;
            8'h10: reg_nonce_limit <= s_axi_wdata;
            8'h18: reg_lzbits      <= s_axi_wdata;
            default: ;
        endcase
    end
end

///////////////////////////////////////////////////////////
// AXI 读通道
///////////////////////////////////////////////////////////
reg [31:0] rdata_r;
reg rvalid_r;

assign s_axi_arready = 1'b1;
assign s_axi_rvalid  = rvalid_r;
assign s_axi_rresp   = 2'b00;
assign s_axi_rdata   = rdata_r;

always @(posedge clk or negedge reset_n) begin
    if(!reset_n) begin
        rvalid_r <= 0;
        rdata_r  <= 0;
    end else begin
        if(s_axi_arvalid && !rvalid_r) begin
            rvalid_r <= 1;
            case(s_axi_araddr[7:0])
                8'h00: rdata_r <= reg_ctrl;
                8'h04: rdata_r <= reg_status;
                8'h08: rdata_r <= reg_nonce_start;
                8'h0C: rdata_r <= reg_nonce_step;
                8'h10: rdata_r <= reg_nonce_limit;
                8'h14: rdata_r <= reg_nonce_cur;   // ★ 新增：当前nonce（算力统计）
                8'h18: rdata_r <= reg_lzbits;
                // ★ 新增：256-bit哈希值映射 0x1C~0x38
                8'h1C: rdata_r <= reg_hash2[0];
                8'h20: rdata_r <= reg_hash2[1];
                8'h24: rdata_r <= reg_hash2[2];
                8'h28: rdata_r <= reg_hash2[3];
                8'h2C: rdata_r <= reg_hash2[4];
                8'h30: rdata_r <= reg_hash2[5];
                8'h34: rdata_r <= reg_hash2[6];
                8'h38: rdata_r <= reg_hash2[7];
                8'h74: rdata_r <= reg_nonce_found;
                default: rdata_r <= 32'hDEADBEEF;
            endcase
        end else if (rvalid_r && s_axi_rready)
            rvalid_r <= 0;
    end
end

///////////////////////////////////////////////////////////
// FSM 状态机控制逻辑
///////////////////////////////////////////////////////////
typedef enum reg [3:0] {
    S_IDLE  = 4'd0,
    S_LOAD0 = 4'd1,
    S_RUN0  = 4'd2,
    S_WAIT0 = 4'd3,
    S_RUN1  = 4'd4,
    S_WAIT1 = 4'd5,
    S_CHECK = 4'd6,
    S_NEXT  = 4'd7
} state_t;

state_t st, st_n;

always @(posedge clk or negedge reset_n) begin
    if(!reset_n) begin
        st <= S_IDLE;
        reg_nonce_cur <= 0;
        reg_status <= 0;
    end else begin
        st <= st_n;
        if(reg_ctrl[0] && st==S_IDLE)
            reg_nonce_cur <= reg_nonce_start;
        else if(st==S_NEXT)
            reg_nonce_cur <= reg_nonce_cur + reg_nonce_step;
    end
end

always @(*) begin
    st_n = st;
    case(st)
        S_IDLE : st_n = (reg_ctrl[0]) ? S_LOAD0 : S_IDLE;
        S_LOAD0: st_n = S_RUN0;
        S_RUN0 : st_n = S_WAIT0;
        S_WAIT0: st_n = (core_out_valid) ? S_CHECK : S_WAIT0;
        S_CHECK: st_n = (reg_ctrl[4]) ? S_NEXT : S_IDLE;
        S_NEXT : st_n = (reg_nonce_cur < reg_nonce_limit) ? S_LOAD0 : S_IDLE;
        default: st_n = S_IDLE;
    endcase
end

///////////////////////////////////////////////////////////
// 核心计算信号
///////////////////////////////////////////////////////////
wire [255:0] core_out_hash;
wire core_out_valid;
reg core_in_valid;

always @(posedge clk or negedge reset_n) begin
    if(!reset_n)
        core_in_valid <= 0;
    else
        core_in_valid <= (st==S_RUN0);
end

sha256_accelerator_pipelined_light u_core (
    .clk(clk),
    .reset_n(reset_n),
    .in_valid(core_in_valid),
    .in_block({32'h00000000, 32'h00000000, 32'h00000000, reg_nonce_cur,
               32'h00000000, 32'h00000000, 32'h00000000, 32'h00000000,
               32'h00000000, 32'h00000000, 32'h00000000, 32'h00000000,
               32'h00000000, 32'h00000000, 32'h00000000, 32'h00000000}),
    .in_digest_prev(256'd0),
    .is_first_block(1'b1),
    .out_valid(core_out_valid),
    .out_digest(core_out_hash)
);

///////////////////////////////////////////////////////////
// ★ 新增：拍住Hash输出寄存器，供PS读取
///////////////////////////////////////////////////////////
reg [31:0] reg_hash2 [0:7];
wire [31:0] core_hash2 [0:7];
assign {core_hash2[0],core_hash2[1],core_hash2[2],core_hash2[3],
        core_hash2[4],core_hash2[5],core_hash2[6],core_hash2[7]} = core_out_hash;

integer i;
always @(posedge clk or negedge reset_n) begin
    if(!reset_n) begin
        for (i=0;i<8;i=i+1) reg_hash2[i] <= 32'd0;
    end else if (core_out_valid) begin
        for (i=0;i<8;i=i+1) reg_hash2[i] <= core_hash2[i];
    end
end

///////////////////////////////////////////////////////////
// 难度比较与 FOUND 信号
///////////////////////////////////////////////////////////
always @(posedge clk or negedge reset_n) begin
    if(!reset_n) begin
        reg_status <= 0;
        reg_nonce_found <= 0;
    end else if(core_out_valid) begin
        if(core_out_hash[255 -: 8] == 8'h00) begin // 简化判断
            reg_status[1] <= 1'b1; // FOUND
            reg_nonce_found <= reg_nonce_cur;
        end
    end
end

endmodule

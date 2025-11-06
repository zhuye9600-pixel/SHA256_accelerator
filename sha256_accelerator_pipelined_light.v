`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// 模块名: sha256_accelerator_pipelined_light
// 功能: SHA256 全流水线加速器（B版最终修正版）
// 作者: ChatGPT 最终优化版
//////////////////////////////////////////////////////////////////////////////////

module sha256_accelerator_pipelined_light (
    input                       clk,
    input                       reset_n,
    input                       in_valid,
    input  [511:0]              in_block,
    input  [255:0]              in_digest_prev,
    input                       is_first_block,
    output                      out_valid,
    output reg [255:0]          out_digest
);

/////////////////////////////////////////////////////
// 常量定义
/////////////////////////////////////////////////////
localparam [255:0] SHA256_IV = {
    32'h6a09e667, 32'hbb67ae85, 32'h3c6ef372, 32'ha54ff53a,
    32'h510e527f, 32'h9b05688c, 32'h1f83d9ab, 32'h5be0cd19
};

localparam [31:0] K [0:63] = '{
    32'h428a2f98,32'h71374491,32'hb5c0fbcf,32'he9b5dba5,
    32'h3956c25b,32'h59f111f1,32'h923f82a4,32'hab1c5ed5,
    32'hd807aa98,32'h12835b01,32'h243185be,32'h550c7dc3,
    32'h72be5d74,32'h80deb1fe,32'h9bdc06a7,32'hc19bf174,
    32'he49b69c1,32'hefbe4786,32'h0fc19dc6,32'h240ca1cc,
    32'h2de92c6f,32'h4a7484aa,32'h5cb0a9dc,32'h76f988da,
    32'h983e5152,32'ha831c66d,32'hb00327c8,32'hbf597fc7,
    32'hc6e00bf3,32'hd5a79147,32'h06ca6351,32'h14292967,
    32'h27b70a85,32'h2e1b2138,32'h4d2c6dfc,32'h53380d13,
    32'h650a7354,32'h766a0abb,32'h81c2c92e,32'h92722c85,
    32'ha2bfe8a1,32'ha81a664b,32'hc24b8b70,32'hc76c51a3,
    32'hd192e819,32'hd6990624,32'hf40e3585,32'h106aa070,
    32'h19a4c116,32'h1e376c08,32'h2748774c,32'h34b0bcb5,
    32'h391c0cb3,32'h4ed8aa4a,32'h5b9cca4f,32'h682e6ff3,
    32'h748f82ee,32'h78a5636f,32'h84c87814,32'h8cc70208,
    32'h90befffa,32'ha4506ceb,32'hbef9a3f7,32'hc67178f2
};

/////////////////////////////////////////////////////
// 输入锁存
/////////////////////////////////////////////////////
reg [511:0] block_reg;
reg [255:0] H_init;
reg start_d;

always @(posedge clk or negedge reset_n) begin
    if(!reset_n)
        start_d <= 1'b0;
    else
        start_d <= in_valid;
end

always @(posedge clk or negedge reset_n) begin
    if(!reset_n) begin
        block_reg <= 512'd0;
        H_init    <= 256'd0;
    end else if(in_valid) begin
        block_reg <= in_block;
        H_init    <= is_first_block ? SHA256_IV : in_digest_prev;
    end
end

/////////////////////////////////////////////////////
// 消息扩展模块 (W 生成)
/////////////////////////////////////////////////////
wire [2047:0] W_packed;

sha256_message_schedule u_w (
    .clk(clk),
    .reset_n(reset_n),
    .load_en(start_d),
    .block_in(block_reg),
    .W(W_packed)
);

/////////////////////////////////////////////////////
// 主流水线寄存器定义
/////////////////////////////////////////////////////
reg [31:0] a[0:64],b[0:64],c[0:64],d[0:64],
           e[0:64],f[0:64],g[0:64],h[0:64];
reg [255:0] H_pipe[0:63];

integer i;
always @(posedge clk or negedge reset_n) begin
    if(!reset_n) begin
        for(i=0;i<8;i=i+1) begin
            a[i]<=0;b[i]<=0;c[i]<=0;d[i]<=0;
            e[i]<=0;f[i]<=0;g[i]<=0;h[i]<=0;
        end
    end else if(start_d) begin
        {a[0],b[0],c[0],d[0],
         e[0],f[0],g[0],h[0]} <= H_init;
    end
end

/////////////////////////////////////////////////////
// 64级流水线计算逻辑
/////////////////////////////////////////////////////
genvar r;
generate
    for(r=0;r<64;r=r+1) begin : rounds
        wire [31:0] s1 = ({e[r][5:0],e[r][31:6]} ^
                          {e[r][10:0],e[r][31:11]} ^
                          {e[r][24:0],e[r][31:25]});
        wire [31:0] ch = (e[r]&f[r]) ^ (~e[r]&g[r]);
        wire [31:0] temp1 = h[r] + s1 + ch + K[r] + W_packed[r*32 +: 32];

        wire [31:0] s0 = ({a[r][1:0],a[r][31:2]} ^
                          {a[r][12:0],a[r][31:13]} ^
                          {a[r][21:0],a[r][31:22]});
        wire [31:0] maj = (a[r]&b[r]) ^ (a[r]&c[r]) ^ (b[r]&c[r]);
        wire [31:0] temp2 = s0 + maj;

        always @(posedge clk or negedge reset_n) begin
            if(!reset_n) begin
                a[r+1]<=0;b[r+1]<=0;c[r+1]<=0;d[r+1]<=0;
                e[r+1]<=0;f[r+1]<=0;g[r+1]<=0;h[r+1]<=0;
                H_pipe[r]<=0;
            end else begin
                a[r+1]<=temp1+temp2;
                b[r+1]<=a[r];
                c[r+1]<=b[r];
                d[r+1]<=c[r];
                e[r+1]<=d[r]+temp1;
                f[r+1]<=e[r];
                g[r+1]<=f[r];
                h[r+1]<=g[r];
                H_pipe[r] <= (r==0)? H_init : H_pipe[r-1];
            end
        end
    end
endgenerate

/////////////////////////////////////////////////////
// 输出控制 (延迟65拍)
/////////////////////////////////////////////////////
reg [64:0] valid_sr;
always @(posedge clk or negedge reset_n)
    if(!reset_n) valid_sr <= 65'd0;
    else valid_sr <= {valid_sr[63:0], start_d};

assign out_valid = valid_sr[64];

always @(posedge clk or negedge reset_n) begin
    if(!reset_n)
        out_digest <= 256'd0;
    else if(out_valid)
        out_digest <= {
            H_pipe[63][255:224]+a[64],
            H_pipe[63][223:192]+b[64],
            H_pipe[63][191:160]+c[64],
            H_pipe[63][159:128]+d[64],
            H_pipe[63][127:96]+e[64],
            H_pipe[63][95:64]+f[64],
            H_pipe[63][63:32]+g[64],
            H_pipe[63][31:0]+h[64]
        };
end

endmodule

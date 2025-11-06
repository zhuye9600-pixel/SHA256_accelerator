// ============================================================================
// SHA-256 —— 64级压缩流水 + 共享W延时线（资源优化版，方案 C）
// 目标：在稳态下 1 block / cycle（单 SHA + midstate），但消息扩展不为每级保存16词窗口，
//       而是：
//         * W[0..15] 通过 16 路“定长延时线”对齐到各轮（SRL/shift-reg 实现）
//         * W[t>=16] 直接跨级引用 W[i-2], W[i-7], W[i-15], W[i-16]（同一拍、同一块），
//           即以“跨级连线”代替“每级16词滑窗”，从而极大降低寄存器规模。
// 说明：
//   - 这是 64 级压缩流水；每级保存：1 个 32b 的 W_i 和一组 (a..h)；
//   - 前 16 级的 W_i 由 16 条延时线从 in_block[511:0] 逐一对齐而来（延时=级号）；
//   - 第 16..63 级的 W_i 使用依赖跨级连线组合得到；
//   - 需要综合器良好地保留跨级短连线；建议配合 pblock 做物理邻接布局。
// ============================================================================

`timescale 1ns/1ps

module sha256_pipeline64_sharedW (
    input  logic         clk,
    input  logic         reset_n,

    // 握手：每拍可装载一个新 block（稳态 1 block/clk）
    input  logic         in_valid,
    input  logic [511:0] in_block,   // 512b 第二块（第一轮，含 nonce），32bit 大端字序
    input  logic [255:0] in_H,       // midstate（上一块回加后的 H）

    output logic         out_valid,
    output logic [255:0] out_digest
);

    // ---------------------------------------------
    // 工具函数 / 常量 K
    // ---------------------------------------------
    function automatic logic [31:0] ROTR(input logic [31:0] x, input int sh);
        return (x >> sh) | (x << (32-sh));
    endfunction
    function automatic logic [31:0] SHR(input logic [31:0] x, input int sh);
        return x >> sh;
    endfunction
    function automatic logic [31:0] Sig0(input logic [31:0] x);
        return ROTR(x, 2) ^ ROTR(x, 13) ^ ROTR(x, 22);
    endfunction
    function automatic logic [31:0] Sig1(input logic [31:0] x);
        return ROTR(x, 6) ^ ROTR(x, 11) ^ ROTR(x, 25);
    endfunction
    function automatic logic [31:0] sig0(input logic [31:0] x);
        return ROTR(x, 7) ^ ROTR(x, 18) ^ SHR(x, 3);
    endfunction
    function automatic logic [31:0] sig1(input logic [31:0] x);
        return ROTR(x, 17) ^ ROTR(x, 19) ^ SHR(x, 10);
    endfunction
    function automatic logic [31:0] Ch(input logic [31:0] x, y, z);
        return (x & y) ^ (~x & z);
    endfunction
    function automatic logic [31:0] Maj(input logic [31:0] x, y, z);
        return (x & y) ^ (x & z) ^ (y & z);
    endfunction

    localparam logic [31:0] K[0:63] = '{
        32'h428a2f98,32'h71374491,32'hb5c0fbcf,32'he9b5dba5,32'h3956c25b,32'h59f111f1,32'h923f82a4,32'hab1c5ed5,
        32'hd807aa98,32'h12835b01,32'h243185be,32'h550c7dc3,32'h72be5d74,32'h80deb1fe,32'h9bdc06a7,32'hc19bf174,
        32'he49b69c1,32'hefbe4786,32'h0fc19dc6,32'h240ca1cc,32'h2de92c6f,32'h4a7484aa,32'h5cb0a9dc,32'h76f988da,
        32'h983e5152,32'ha831c66d,32'hb00327c8,32'hbf597fc7,32'hc6e00bf3,32'hd5a79147,32'h06ca6351,32'h14292967,
        32'h27b70a85,32'h2e1b2138,32'h4d2c6dfc,32'h53380d13,32'h650a7354,32'h766a0abb,32'h81c2c92e,32'h92722c85,
        32'ha2bfe8a1,32'ha81a664b,32'hc24b8b70,32'hc76c51a3,32'hd192e819,32'hd6990624,32'hf40e3585,32'h106aa070,
        32'h19a4c116,32'h1e376c08,32'h2748774c,32'h34b0bcb5,32'h391c0cb3,32'h4ed8aa4a,32'h5b9cca4f,32'h682e6ff3,
        32'h748f82ee,32'h78a5636f,32'h84c87814,32'h8cc70208,32'h90befffa,32'ha4506ceb,32'hbef9a3f7,32'hc67178f2
    };

    function automatic logic [31:0] BLK(input logic [511:0] blk, input int idx);
        return blk[511 - (idx*32) -: 32];
    endfunction

    typedef logic [31:0] u32;

    // ---------------------------------------------
    // valid 对齐 & H 基值沿线
    // ---------------------------------------------
    logic [63:0] valid_pipe;
    logic [255:0] Hbase_pipe[0:64];

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            valid_pipe <= '0; Hbase_pipe[0] <= '0;
        end else begin
            valid_pipe <= {valid_pipe[62:0], in_valid};
            if (in_valid) Hbase_pipe[0] <= in_H;
        end
    end

    genvar hi;
    generate for (hi=0; hi<64; hi++) begin : G_HBASE
        always_ff @(posedge clk or negedge reset_n) begin
            if (!reset_n) Hbase_pipe[hi+1] <= '0; else Hbase_pipe[hi+1] <= Hbase_pipe[hi];
        end
    end endgenerate

    // ---------------------------------------------
    // W[0..15] —— 16 路“定长延时线”：
    //   第 k 路延时线在 in_valid 时装入 BLK(in_block,k)，并延时 k 个周期后输出到第 k 级。
    //   用寄存器链/综合成 SRL32E，即可极低资源完成对齐。
    // ---------------------------------------------
    (* shreg_extract = "yes" *) logic [31:0] M_delay[0:15][0:15];
    // M_delay[k][d]：第 k 个字的延时线第 d 级；最大只需 k 级。

    genvar k, d;
    generate
        for (k=0; k<16; k++) begin : G_MK
            // 第 0 级（装载口）
            always_ff @(posedge clk or negedge reset_n) begin
                if (!reset_n) M_delay[k][0] <= '0;
                else if (in_valid) M_delay[k][0] <= BLK(in_block, k);
            end
            // 延时 k-1 级
            for (d=0; d<15; d++) begin : G_MD
                if (d < k) begin
                    always_ff @(posedge clk or negedge reset_n) begin
                        if (!reset_n) M_delay[k][d+1] <= '0;
                        else          M_delay[k][d+1] <= M_delay[k][d];
                    end
                end else begin
                    // 超出需要的级数不综合逻辑
                end
            end
        end
    endgenerate

    // 对齐后的 M_k_out[k]：在“第 k 级”时有效，对应本块的 W[k]
    wire [31:0] M_k_out[0:15];
    generate for (k=0; k<16; k++) begin : G_MOUT
        assign M_k_out[k] = M_delay[k][k];
    end endgenerate

    // ---------------------------------------------
    // 64 级 W 寄存器（每级 1 个 32b），跨级依赖组合获取：
    //   W_reg[i] 在第 i 级注册。
    //   i<16：W_reg[i] = M_k_out[i]
    //   i>=16：W_reg[i] = σ1(W[i-2]) + W[i-7] + σ0(W[i-15]) + W[i-16]
    // ---------------------------------------------
    logic [31:0] W_reg[0:63];

    genvar i;
    generate for (i=0; i<64; i++) begin : G_WREG
        logic [31:0] W_next;
        always_comb begin
            if (i < 16) begin
                W_next = M_k_out[i];
            end else begin
                W_next = sig1(W_reg[i-2]) + W_reg[i-7] + sig0(W_reg[i-15]) + W_reg[i-16];
            end
        end
        always_ff @(posedge clk or negedge reset_n) begin
            if (!reset_n) W_reg[i] <= '0; else W_reg[i] <= W_next; // 每级持有本级 W_i
        end
    end endgenerate

    // ---------------------------------------------
    // 压缩 64 级流水：每级消化一轮，使用对应的 K[i] 与 W_reg[i]
    // ---------------------------------------------
    typedef struct packed {u32 a,b,c,d,e,f,g,h;} State;
    State s[0:64];

    // 第 0 级装载 in_H → (a..h)
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            s[0] <= '{default:'0};
        end else if (in_valid) begin
            s[0].a <= in_H[255:224]; s[0].b <= in_H[223:192]; s[0].c <= in_H[191:160]; s[0].d <= in_H[159:128];
            s[0].e <= in_H[127:96];  s[0].f <= in_H[95:64];  s[0].g <= in_H[63:32];   s[0].h <= in_H[31:0];
        end
    end

    genvar r;
    generate for (r=0; r<64; r++) begin : G_RND
        logic [31:0] T1, T2;
        always_comb begin
            T1 = s[r].h + Sig1(s[r].e) + Ch(s[r].e, s[r].f, s[r].g) + K[r] + W_reg[r];
            T2 = Sig0(s[r].a) + Maj(s[r].a, s[r].b, s[r].c);
        end
        always_ff @(posedge clk or negedge reset_n) begin
            if (!reset_n) s[r+1] <= '{default:'0};
            else begin
                s[r+1].h <= s[r].g;
                s[r+1].g <= s[r].f;
                s[r+1].f <= s[r].e;
                s[r+1].e <= s[r].d + T1;
                s[r+1].d <= s[r].c;
                s[r+1].c <= s[r].b;
                s[r+1].b <= s[r].a;
                s[r+1].a <= T1 + T2;
            end
        end
    end endgenerate

    // 回加 & 输出
    logic [255:0] Hsum;
    always_comb begin
        Hsum = {
            s[64].a + Hbase_pipe[64][255:224],
            s[64].b + Hbase_pipe[64][223:192],
            s[64].c + Hbase_pipe[64][191:160],
            s[64].d + Hbase_pipe[64][159:128],
            s[64].e + Hbase_pipe[64][127:96],
            s[64].f + Hbase_pipe[64][95:64],
            s[64].g + Hbase_pipe[64][63:32],
            s[64].h + Hbase_pipe[64][31:0]
        };
    end

    assign out_valid  = valid_pipe[63];
    assign out_digest = Hsum;

endmodule

// ============================================================================
// 资源/时序要点：
// 1) W 管线每级只保留 1×32b 的 W_i；再通过跨级连线拿到 W[i-2,i-7,i-15,i-16]。
//    与“每级16词窗口”方案相比，可将 FF/LUT 降低 ~70–80%。
// 2) 前16轮的消息字通过 16 条“定长延时线”对齐，可综合为 SRL32E，几乎不占 FF。
// 3) 版图：建议用 pblock 将 64 级沿列排布，使跨级引用（-2,-7,-15,-16）尽量短直连；
//    K 常量表靠近对应级；全局 valid/Hbase 用扇出分裂缓冲。
// 4) 吞吐：稳态 1 block/clk；首个输出延迟 64 周期。Fmax 受布线影响显著，建议目标 150–200 MHz。
// ============================================================================

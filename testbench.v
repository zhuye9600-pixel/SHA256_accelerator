`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// 模块名: tb_sha256_accelerator_pipelined_light
// 功能: 测试 sha256_accelerator_pipelined_light 模块
// 作者: ChatGPT 测试版
// 使用方法: 在 Vivado 中添加本文件到 Simulation Sources，直接运行 Behavioral Simulation
//////////////////////////////////////////////////////////////////////////////////

module tb_sha256_accelerator_pipelined_light;

    // ----------------------------
    // 信号定义
    // ----------------------------
    reg         clk;
    reg         reset_n;
    reg         in_valid;
    reg  [511:0] in_block;
    reg  [255:0] in_digest_prev;
    reg         is_first_block;
    wire        out_valid;
    wire [255:0] out_digest;

    // ----------------------------
    // 时钟信号生成 (10ns周期 = 100MHz)
    // ----------------------------
    initial begin
        clk = 0;
        forever #5 clk = ~clk;
    end

    // ----------------------------
    // DUT 实例化
    // ----------------------------
    sha256_accelerator_pipelined_light uut (
        .clk(clk),
        .reset_n(reset_n),
        .in_valid(in_valid),
        .in_block(in_block),
        .in_digest_prev(in_digest_prev),
        .is_first_block(is_first_block),
        .out_valid(out_valid),
        .out_digest(out_digest)
    );

    // ----------------------------
    // 仿真流程
    // ----------------------------
    initial begin
        $display("==== SHA256 Pipeline Accelerator Testbench ====");
        $display("仿真开始时间: %0t ns", $time);
        
        // 初始化信号
        reset_n        = 0;
        in_valid       = 0;
        in_block       = 512'd0;
        in_digest_prev = 256'd0;
        is_first_block = 1'b1;

        // 释放复位
        #100;
        reset_n = 1;
        #20;

        // ----------------------------
        // 输入一个测试区块
        // ----------------------------
        // 示例数据: "abc" 的 512-bit 填充块 (标准 SHA-256 测试)
        // "abc" => 0x61626380 后跟 0 填充至 448 位，末尾 64 位为消息长度 (24)
        in_block = {
            32'h61626380, 32'h00000000, 32'h00000000, 32'h00000000,
            32'h00000000, 32'h00000000, 32'h00000000, 32'h00000000,
            32'h00000000, 32'h00000000, 32'h00000000, 32'h00000000,
            32'h00000000, 32'h00000000, 32'h00000000, 32'h00000018
        };

        in_valid = 1;
        #10;
        in_valid = 0;

        // ----------------------------
        // 等待输出有效
        // ----------------------------
        wait(out_valid);
        @(posedge clk);
        #1; // 等待非阻塞赋值更新完成
        $strobe("仿真时间: %0t ns", $time);
        $strobe("输出有效信号 out_valid = %b", out_valid);
        $strobe("SHA256 输出摘要 = %h", out_digest);
        $strobe("预期结果应为: BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD");


       #100;
        $display("==== 仿真结束 ====");
        $finish;
    end

endmodule

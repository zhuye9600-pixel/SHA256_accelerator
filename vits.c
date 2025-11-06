#include "xparameters.h"
#include "xil_io.h"
#include "xil_printf.h"
#include "xtime_l.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// =======================================================
// AXI 地址映射（与 sha256_axi_wrapper_automid 匹配）
// =======================================================
#define REG_CTRL        0x00
#define REG_STATUS      0x04
#define REG_NONCE_START 0x08
#define REG_NONCE_STEP  0x0C
#define REG_NONCE_LIMIT 0x10
#define REG_NONCE_FOUND 0x74
#define REG_LZBITS      0x18
#define REG_HASH2_BASE  0x1C

#define CTRL_START      (1 << 0)
#define CTRL_AUTO_MID   (1 << 3)
#define CTRL_CONT_MODE  (1 << 4)

#define ST_BUSY         (1 << 0)
#define ST_FOUND        (1 << 1)

// FPGA SHA256 基地址（根据 Vivado 修改）
#define SHA256_BASEADDR 0x43C00000U

#define WR(off, val)  Xil_Out32(SHA256_BASEADDR + (off), (val))
#define RD(off)       Xil_In32(SHA256_BASEADDR + (off))

// =======================================================
// 区块头结构（Bitcoin标准）
// =======================================================
typedef struct {
    uint32_t version;        // 版本号
    uint8_t  prev_hash[32];  // 上一区块哈希
    uint8_t  merkle_root[32];// Merkle 根
    uint32_t time;           // 时间戳
    uint32_t bits;           // 难度目标
    uint32_t nonce;          // 当前Nonce
} BlockHeader;

// =======================================================
// 用硬件计时器生成伪时间戳（替代 time()）
// =======================================================
uint32_t get_fpga_timestamp()
{
    XTime t;
    XTime_GetTime(&t);
    // 转换为秒级（COUNTS_PER_SECOND 定义在 xtime_l.h）
    return (uint32_t)(t / COUNTS_PER_SECOND);
}

// =======================================================
// 随机生成一个标准区块头
// =======================================================
void generate_block_header(BlockHeader *hdr, uint32_t nonce)
{
    hdr->version = 0x20000000;
    for (int i = 0; i < 32; i++) {
        hdr->prev_hash[i] = rand() & 0xFF;
        hdr->merkle_root[i] = rand() & 0xFF;
    }
    hdr->time = get_fpga_timestamp();   // ✅ 使用硬件计时器时间
    hdr->bits = 0x1d00ffff;             // 比特币难度压缩形式(示意)
    hdr->nonce = nonce;
}

// =======================================================
// 将区块头转换为16个32位字（512-bit块）
// =======================================================
void pack_block_to_words(const BlockHeader *hdr, uint32_t *block_words)
{
    memcpy(block_words, hdr, 80);   // BlockHeader共80字节
    for (int i = 20; i < 32; i++)   // 填充剩余部分(全0)
        block_words[i] = 0;
}

// =======================================================
// 读取 FPGA 返回的哈希值
// =======================================================
void read_hash2(uint32_t *hash)
{
    for (int i = 0; i < 8; i++)
        hash[i] = RD(REG_HASH2_BASE + i * 4);
}

// =======================================================
// 主函数：持续出块 + 算力统计
// =======================================================
int main()
{
    xil_printf("==== FPGA Miner with Auto Block + Hashrate ====\r\n");

    BlockHeader header;
    uint32_t block_words[32];
    uint32_t hash2[8];
    uint32_t nonce_found;
    uint32_t difficulty = 8;

    XTime t_start, t_now;
    double elapsed_s = 0.0;
    uint32_t nonce_prev = 0;
    double hashrate = 0.0;

    srand(2025);

    while (1)
    {
        // === Step1: 生成区块头 ===
        generate_block_header(&header, 0);
        pack_block_to_words(&header, block_words);

        // === Step2: 写挖矿参数 ===
        WR(REG_NONCE_START, 0x00000000);
        WR(REG_NONCE_STEP,  1);
        WR(REG_NONCE_LIMIT, 0x00FFFFFF);
        WR(REG_LZBITS, difficulty);

        xil_printf("\r\n[START] Mining block at time=%08X, difficulty=%d\r\n",
                   header.time, difficulty);

        WR(REG_CTRL, CTRL_START | CTRL_AUTO_MID | CTRL_CONT_MODE);

        // === Step3: 统计时间与算力 ===
        XTime_GetTime(&t_start);
        nonce_prev = RD(REG_NONCE_START);

        while (1)
        {
            uint32_t status = RD(REG_STATUS);
            uint32_t nonce_cur = RD(REG_NONCE_FOUND);

            XTime_GetTime(&t_now);
            elapsed_s = (double)(t_now - t_start) / COUNTS_PER_SECOND;

            // 每秒更新算力统计
            if (elapsed_s >= 1.0) {
                uint32_t delta = nonce_cur - nonce_prev;
                hashrate = delta / elapsed_s;
                xil_printf("Hashrate ≈ %.2f H/s (nonce=%08X)\r\n",
                           hashrate, nonce_cur);
                nonce_prev = nonce_cur;
                XTime_GetTime(&t_start);
            }

            // 若找到nonce则出块
            if (status & ST_FOUND) {
                nonce_found = RD(REG_NONCE_FOUND);
                read_hash2(hash2);

                xil_printf("\nFOUND! Nonce=%08X\r\n", nonce_found);
                xil_printf("Hash2 = ");
                for (int i = 0; i < 8; i++)
                    xil_printf("%08X", hash2[i]);
                xil_printf("\r\n");

                WR(REG_STATUS, ST_FOUND); // 清标志
                break;
            }
        }

        // === Step4: 模拟新区块 ===
        difficulty += 1;
        if (difficulty > 24)
            difficulty = 8;

        xil_printf("==== New Block Completed ====\r\n");
    }

    return 0;
}

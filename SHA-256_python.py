import hashlib
import time
import os

# ============================
# 配置参数
# ============================
DIFFICULTY = 8       # 前导零比特数（可与FPGA设置的LZBITS匹配）
NONCE_LIMIT = 0x00FFFFFF

def double_sha256(data: bytes) -> bytes:
    """执行一次 SHA256d"""
    return hashlib.sha256(hashlib.sha256(data).digest()).digest()

def mine_block(header: bytes, difficulty_bits: int):
    """CPU 模拟挖矿"""
    target = (1 << (256 - difficulty_bits))
    start_time = time.time()

    for nonce in range(NONCE_LIMIT):
        # 拼接头部+nonce
        nonce_bytes = nonce.to_bytes(4, byteorder='big')
        hash_result = double_sha256(header + nonce_bytes)

        # 转为整数以便比较
        hash_int = int.from_bytes(hash_result, byteorder='big')

        # 检查是否满足难度
        if hash_int < target:
            elapsed = time.time() - start_time
            return nonce, hash_result, elapsed

        # 每隔一定间隔打印算力
        if nonce % 500000 == 0 and nonce > 0:
            elapsed = time.time() - start_time
            hashrate = nonce / elapsed
            print(f"Hashrate ≈ {hashrate:.2f} H/s  (nonce={nonce})")

    return None, None, None

if __name__ == "__main__":
    print("==== CPU SHA256d Miner (Python) ====")

    # 生成一个随机“区块头”80字节
    header = os.urandom(76)  # 前76字节随机
    header += b'\x00\x00\x00\x00'  # 占位nonce

    print(f"Start mining... Difficulty={DIFFICULTY}")
    nonce, hash_val, elapsed = mine_block(header, DIFFICULTY)

    if nonce is not None:
        print(f"\nFOUND! Nonce={nonce:08X}")
        print(f"Hash2 = {hash_val.hex()}")
        print(f"Elapsed: {elapsed:.2f} s")
        print(f"Hashrate ≈ {nonce/elapsed:.2f} H/s")
    else:
        print("No valid nonce found within range.")

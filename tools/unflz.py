# Decompress Noita's FastLZ files: u32 compressed size, u32 raw size, FastLZ stream.
import struct, sys

def fastlz(src, level):
    ip, op = 0, bytearray()
    ctrl = src[ip] & 31; ip += 1
    n = len(src)
    while True:
        if ctrl >= 32:
            length = (ctrl >> 5) - 1
            ofs = (ctrl & 31) << 8
            if length == 6:
                if level == 1:
                    length += src[ip]; ip += 1
                else:
                    while True:
                        c = src[ip]; ip += 1; length += c
                        if c != 255: break
            code = src[ip]; ip += 1
            ref = len(op) - ofs - code
            if level == 2 and code == 255 and ofs == (31 << 8):
                ofs = (src[ip] << 8) | src[ip + 1]; ip += 2
                ref = len(op) - ofs - 8191
            ref -= 1
            for _ in range(length + 3):
                op.append(op[ref]); ref += 1
        else:
            ctrl += 1
            op += src[ip:ip + ctrl]; ip += ctrl
        if ip >= n: break
        ctrl = src[ip]; ip += 1
    return bytes(op)

def unflz(data):
    csize, rsize = struct.unpack_from('<II', data)
    body = data[8:8 + csize]
    out = fastlz(body, (body[0] >> 5) + 1)
    assert len(out) == rsize, (len(out), rsize)
    return out

if __name__ == '__main__':
    d = unflz(open(sys.argv[1], 'rb').read())
    sys.stdout.buffer.write(d)

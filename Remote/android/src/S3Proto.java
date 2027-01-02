package com.antonvanke.switchly;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;

// Only the scalar and nested fields used by the watch installer are retained.
final class S3Proto {
    private final Map<Integer, Object> values = new HashMap<>();
    private final byte[] data;
    private int offset;

    private S3Proto(byte[] data) { this.data = data; }

    private static void varint(ByteArrayOutputStream out, long n) {
        while ((n & ~127L) != 0) {
            out.write(128 | (int)(n & 127));
            n >>>= 7;
        }
        out.write((int)n);
    }

    static byte[] pack(Object... fields) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        for (int i = 0; i < fields.length; i += 2) {
            int tag = ((Integer) fields[i]) << 3;
            Object value = fields[i + 1];
            if (value instanceof Number) {
                varint(out, tag);
                varint(out, ((Number) value).longValue());
            } else {
                byte[] bytes = value instanceof String
                        ? ((String) value).getBytes(StandardCharsets.UTF_8) : (byte[]) value;
                varint(out, tag | 2);
                varint(out, bytes.length);
                out.write(bytes, 0, bytes.length);
            }
        }
        return out.toByteArray();
    }

    private long varint() throws IOException {
        long n = 0;
        for (int bits = 0; bits < 64 && offset < data.length; bits += 7) {
            int b = data[offset++] & 255;
            if (bits == 63 && b > 1) break;
            n |= ((long)(b & 127)) << bits;
            if (b < 128) return n;
        }
        throw new IOException("手表数据编码错误");
    }

    private int take(long length) throws IOException {
        if (length < 0 || length > data.length - offset) throw new IOException("手表数据不完整");
        int index = offset;
        offset += (int)length;
        return index;
    }

    static S3Proto parse(byte[] data) throws IOException {
        S3Proto p = new S3Proto(data);
        while (p.offset < data.length) {
            long tag = p.varint();
            if (tag < 8 || tag > 0xffffffffL) throw new IOException("手表数据字段无效");
            int key = (int)(tag >>> 3);
            switch ((int)tag & 7) {
                case 0: p.values.put(key, p.varint()); break;
                case 1: p.take(8); break;
                case 2:
                    int start = p.take(p.varint());
                    p.values.put(key, Arrays.copyOfRange(data, start, p.offset));
                    break;
                case 5: p.take(4); break;
                default: throw new IOException("手表数据格式不支持");
            }
        }
        return p;
    }

    boolean has(int key) { return values.containsKey(key); }
    long number(int key, long fallback) {
        Object value = values.get(key);
        return value instanceof Long ? (Long)value : fallback;
    }
    byte[] bytes(int key) throws IOException {
        Object value = values.get(key);
        if (!(value instanceof byte[])) throw new IOException("手表回复缺少必要字段");
        return (byte[])value;
    }
    S3Proto child(int key) throws IOException { return parse(bytes(key)); }
}

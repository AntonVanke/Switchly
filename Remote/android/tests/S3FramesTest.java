package com.antonvanke.switchly;

import java.nio.charset.StandardCharsets;
import java.util.List;

public final class S3FramesTest {
    public static void main(String[] args) {
        String boundary = "\"" + "x".repeat(798) + "\"";
        List<byte[]> plain = S3Frames.encode(boundary, 10);
        assert plain.size() == 1;
        assert boundary.equals(new String(plain.get(0), StandardCharsets.UTF_8));
        for (String text : new String[]{"a".repeat(799), "汉字📱✅🙂".repeat(400),
                "多行\\n\\t\\\"文件夹\\\\测试\\\"⚙".repeat(480), "\\\\".repeat(30000)}) {
            String json = "\"" + text + "\"";
            List<byte[]> packets = S3Frames.encode(json, 10);
            assert packets.size() > 1;
            StringBuilder raw = new StringBuilder();
            for (int i = 0; i < packets.size(); i++) {
                byte[] bytes = packets.get(i);
                assert bytes.length <= S3Frames.LIMIT;
                String data = new String(bytes, StandardCharsets.UTF_8);
                String header = "{\"f\":\"a\",\"i\":" + i + ",\"n\":" + packets.size() + ",\"d\":\"";
                assert data.startsWith(header) && data.endsWith("\"}");
                for (int p = header.length(); p < data.length() - 2; p++) {
                    if (data.charAt(p) == '\\') p++;
                    else assert data.charAt(p) != '"';
                    raw.append(data.charAt(p));
                }
            }
            assert raw.toString().equals(json);
        }
    }
}

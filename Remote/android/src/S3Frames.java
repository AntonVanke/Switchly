package com.antonvanke.switchly;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

final class S3Frames {
    static final int LIMIT = 800;

    // The WebView sends compact JSON. Account for the second level of escaping in "d".
    static List<byte[]> encode(String json, long sequence) {
        byte[] plain = json.getBytes(StandardCharsets.UTF_8);
        if (plain.length <= LIMIT) return Collections.singletonList(plain);

        ArrayList<String> parts = new ArrayList<>();
        StringBuilder chunk = new StringBuilder();
        int size = 0;
        for (int i = 0; i < json.length();) {
            int c = json.codePointAt(i);
            i += Character.charCount(c);
            boolean escape = c == '"' || c == '\\';
            int width = escape ? 2 : c < 128 ? 1 : c < 2048 ? 2 : c < 65536 ? 3 : 4;
            if (size + width > LIMIT - 64) {
                parts.add(chunk.toString());
                chunk.setLength(0);
                size = 0;
            }
            if (escape) chunk.append('\\');
            chunk.appendCodePoint(c);
            size += width;
        }
        parts.add(chunk.toString());
        ArrayList<byte[]> frames = new ArrayList<>(parts.size());
        for (int i = 0; i < parts.size(); i++) {
            String frame = "{\"f\":\"" + Long.toHexString(sequence) + "\",\"i\":" + i
                    + ",\"n\":" + parts.size() + ",\"d\":\"" + parts.get(i) + "\"}";
            frames.add(frame.getBytes(StandardCharsets.UTF_8));
        }
        return frames;
    }
}

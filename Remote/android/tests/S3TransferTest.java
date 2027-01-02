package com.antonvanke.switchly;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.zip.CRC32;

import static com.antonvanke.switchly.S3Proto.pack;

public final class S3TransferTest {
    private static final String NAME = "com.antonvanke.switchly";
    private static final byte[] SAMPLE = "123456789".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] FILE_ID = hex("25f9e794323b453885f5181f1b624d0b");

    private static byte[] hex(String text) {
        byte[] bytes = new byte[text.length() / 2];
        for (int i = 0; i < bytes.length; i++) bytes[i] = (byte)Integer.parseInt(text.substring(2*i, 2*i+2), 16);
        return bytes;
    }

    private static byte[] result(byte[] body) {
        return pack(1, 20, 2, 2, 22, pack(4, body));
    }

    private static byte[] fileReply(byte[] id, int status, int retained, int limit) {
        return pack(1, 22, 2, 0, 24, pack(2, pack(1, id, 2, status, 4, retained, 5, limit)));
    }

    private static final class Watch implements S3Transfer.Channel {
        final ArrayDeque<byte[]> input = new ArrayDeque<>(), results = new ArrayDeque<>();
        final ArrayList<byte[]> controls = new ArrayList<>();
        final ArrayList<Integer> progress = new ArrayList<>(), drains = new ArrayList<>();
        final ByteArrayOutputStream frame = new ByteArrayOutputStream();
        int installStatus, transferStatus, hint, limit, retained, cancel, parts, total;
        int capacity = 4096;
        boolean noPrepare, noFile, lostAck, malformed;

        public void control(byte[] data) throws IOException {
            controls.add(data);
            if (controls.size() == 1) {
                input.add(pack(1, 20, 2, 9, 22, pack(3, pack(1, 4))));
                input.add(pack(1, 1, 2, 1));
                if (malformed) input.add(hex("0800b201e0"));
                if (!noPrepare) input.add(pack(1, 20, 2, 1, 22, pack(3, pack(1, installStatus, 2, hint))));
            } else {
                assert controls.size() == 2;
                byte[] id = S3Proto.parse(data).child(24).child(1).bytes(2);
                input.add(fileReply(new byte[16], 3, 0, 20));
                if (!noFile) input.add(fileReply(id, transferStatus, retained, limit));
            }
        }

        public byte[] next(long timeoutMs) throws IOException {
            assert timeoutMs >= 0 && timeoutMs <= 120_000;
            if (parts != 0 && parts < total) assert timeoutMs == 0;
            if (noFile && controls.size() == 2 && input.isEmpty()) throw new SocketTimeoutException();
            return input.poll();
        }

        public int maxPayload() { return capacity; }

        public void mass(byte[] data) {
            assert data.length + 2 <= capacity;
            ByteBuffer block = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN);
            int count = block.getShort() & 0xffff;
            if (parts == 0) total = count;
            ++parts;
            assert total == count && parts <= total;
            assert (block.getShort() & 0xffff) == parts;
            frame.write(data, 4, data.length - 4);
        }

        public void drain(long timeoutMs) throws IOException {
            assert timeoutMs == 30_000;
            if (lostAck) throw new SocketTimeoutException("分片确认超时");
            drains.add(parts);
            if (cancel > 0) input.add(pack(1, 22, 2, 1, 24, pack(3, pack(1, cancel, 2, 64, 3, FILE_ID))));
            if (parts == total) input.addAll(results);
        }

        void send(byte[] data) throws IOException {
            S3Transfer.install(this, data, 70, value -> {
                if (value > 0) assert drains.contains(parts);
                if (value == 100 || value == -1) assert parts > 0 && parts == total;
                progress.add(value);
            });
        }

        void expectFailure(String reason) {
            try {
                send(SAMPLE);
                throw new AssertionError("Expected failure: " + reason);
            } catch (IOException e) {
                assert e.getMessage().contains(reason) : e;
            }
        }
    }

    public static void main(String[] args) throws IOException {
        Watch watch = new Watch();
        watch.hint = 20;
        watch.limit = 10;
        watch.results.add(result(pack(1, 1, 2, "other.app")));
        watch.results.add(result(pack(1, 2, 3, pack(1, NAME, 3, 69))));
        watch.results.add(result(pack(1, 0, 3, pack(1, NAME, 3, 70))));
        watch.send(SAMPLE);
        assert watch.input.isEmpty();
        assert Arrays.equals(watch.controls.get(0), hex("08141001b2011f121d0a17636f6d2e616e746f6e76616e6b652e7377697463686c7910461809"));
        assert Arrays.equals(watch.controls.get(1), hex("08161000c201180a160840121025f9e794323b453885f5181f1b624d0b1809"));
        assert Arrays.equals(watch.frame.toByteArray(), hex("004025f9e794323b453885f5181f1b624d0b09000000313233343536373839377526cd"));
        assert watch.drains.equals(List.of(8, 9));
        assert watch.progress.equals(List.of(0, 99, 100, -1));

        watch = new Watch();
        watch.retained = 4;
        watch.hint = 14;
        watch.results.add(result(pack(1, 0, 2, NAME)));
        watch.send(SAMPLE);
        assert watch.total == 4;
        assert Arrays.equals(watch.frame.toByteArray(), hex("004025f9e794323b453885f5181f1b624d0b050000003536373839e705794f"));

        watch = new Watch();
        watch.capacity = 105;
        watch.results.add(result(pack(1, 0)));
        watch.send(new byte[94_150]);
        assert watch.total == 952;
        byte[] frame = watch.frame.toByteArray();
        CRC32 crc = new CRC32();
        crc.update(frame, 0, frame.length - 4);
        assert (int)crc.getValue() == ByteBuffer.wrap(frame).order(ByteOrder.LITTLE_ENDIAN).getInt(frame.length - 4);

        watch = new Watch();
        watch.noPrepare = true;
        watch.expectFailure("准备安装超时");
        assert watch.controls.size() == 1;
        watch = new Watch();
        watch.noFile = true;
        watch.expectFailure("接收安装包超时");
        watch = new Watch();
        watch.installStatus = 3;
        watch.expectFailure("存储空间不足");
        assert watch.controls.size() == 1;
        watch = new Watch();
        watch.transferStatus = 4;
        watch.expectFailure("电量不足");
        assert watch.parts == 0;
        watch = new Watch();
        watch.limit = 6;
        watch.expectFailure("分片长度");
        watch = new Watch();
        watch.retained = 10;
        watch.expectFailure("续传位置");
        watch = new Watch();
        watch.malformed = true;
        watch.expectFailure("数据");
        watch = new Watch();
        watch.lostAck = true;
        watch.expectFailure("分片确认");
        assert watch.progress.equals(List.of(0));
        watch = new Watch();
        watch.limit = 9;
        watch.cancel = 2;
        watch.expectFailure("取消");
        assert watch.parts == 8 && watch.parts < watch.total;
        watch = new Watch();
        watch.results.add(result(pack(1, 0, 2, "other.app")));
        watch.results.add(result(pack(1, 0, 3, pack(1, NAME, 3, 69))));
        watch.results.add(pack(1, 20, 2, 1, 22, pack(4, pack(1, 0))));
        watch.expectFailure("未收到手表安装结果");
        watch = new Watch();
        watch.results.add(result(pack(1, 2, 2, NAME)));
        watch.expectFailure("校验");
        watch = new Watch();
        Thread.currentThread().interrupt();
        try { watch.expectFailure("取消"); }
        finally { Thread.interrupted(); }
        assert watch.controls.isEmpty();
    }
}

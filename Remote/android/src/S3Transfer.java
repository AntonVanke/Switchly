package com.antonvanke.switchly;

import java.io.IOException;
import java.io.InterruptedIOException;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;
import java.util.function.IntConsumer;
import java.util.zip.CRC32;

import static com.antonvanke.switchly.S3Proto.pack;

final class S3Transfer {
    interface Channel {
        void control(byte[] protobuf) throws IOException;
        byte[] next(long timeoutMs) throws IOException;
        void mass(byte[] fragment) throws IOException;
        void drain(long timeoutMs) throws IOException;
        int maxPayload();
    }

    private static final String PACKAGE = "com.antonvanke.switchly";
    private static final int APP = 20, MASS = 22, RPK = 64;
    private static final int PREPARE_MS = 30_000, RESULT_MS = 120_000;
    private enum Stage { INSTALL, FILE, SENDING, RESULT }

    private final Channel channel;
    private final int versionCode;
    private final byte[] fileId;
    private final IntConsumer progress;

    private S3Transfer(Channel channel, int versionCode, byte[] fileId, IntConsumer progress) {
        this.channel = channel;
        this.versionCode = versionCode;
        this.fileId = fileId;
        this.progress = progress;
    }

    static void install(Channel channel, byte[] rpk, int versionCode, IntConsumer progress) throws IOException {
        if (rpk.length == 0 || versionCode < 1) throw new IOException("手表安装包无效");
        checkCancelled();
        try {
            // MASS identifies a transfer by the raw 16-byte digest of the entire RPK.
            byte[] id = MessageDigest.getInstance("MD5").digest(rpk);
            new S3Transfer(channel, versionCode, id, progress).send(rpk);
        } catch (NoSuchAlgorithmException e) {
            throw new IOException("无法计算安装包标识", e);
        }
    }

    private void send(byte[] rpk) throws IOException {
        progress.accept(0);
        checkCancelled();
        byte[] install = pack(1, PACKAGE, 2, versionCode, 3, rpk.length);
        channel.control(pack(1, APP, 2, 1, 22, pack(2, install)));
        S3Proto app = receive(Stage.INSTALL);
        checkReady(app.number(1, -1));

        byte[] file = pack(1, RPK, 2, fileId, 3, rpk.length);
        channel.control(pack(1, MASS, 2, 0, 24, pack(1, file)));
        S3Proto transfer = receive(Stage.FILE);
        checkReady(transfer.number(2, -1));
        if (transfer.number(3, 0) != 0) throw new IOException("手表选择了未支持的压缩方式");
        long retained = transfer.number(4, 0);
        if (retained < 0 || retained > rpk.length) throw new IOException("手表返回的续传位置无效");
        long limit = transfer.number(5, 0);
        if (limit == 0) limit = app.number(2, 0);
        if (limit == 0) limit = 4096;
        limit = Math.min(limit, channel.maxPayload());
        if (limit <= 6) throw new IOException("手表返回的分片长度无效");
        transmit(rpk, (int)retained, (int)limit - 6);
        progress.accept(-1);
        receive(Stage.RESULT);
    }

    private void transmit(byte[] rpk, int retained, int capacity) throws IOException {
        int length = rpk.length - retained;
        ByteBuffer frame = ByteBuffer.allocate(length + 26).order(ByteOrder.LITTLE_ENDIAN);
        frame.put((byte)0).put((byte)RPK).put(fileId).putInt(length).put(rpk, retained, length);
        CRC32 crc = new CRC32();
        crc.update(frame.array(), 0, frame.position());
        frame.putInt((int)crc.getValue());

        int count = 1 + (frame.capacity() - 1) / capacity;
        if (count > 0xffff) throw new IOException("手表安装包分片数量超出限制");
        int sent = 0;
        for (int part = 1; part <= count; ++part) {
            checkCancelled();
            int size = Math.min(capacity, frame.capacity() - sent);
            ByteBuffer fragment = ByteBuffer.allocate(size + 4).order(ByteOrder.LITTLE_ENDIAN);
            fragment.putShort((short)count).putShort((short)part).put(frame.array(), sent, size);
            channel.mass(fragment.array());
            sent += size;
            if (part % 8 == 0 || part == count) {
                channel.drain(PREPARE_MS);
                if (part < count) receive(Stage.SENDING);
                long confirmed = retained + Math.max(0, sent - 22);
                progress.accept(part == count ? 100 : (int)Math.min(99, confirmed * 100 / rpk.length));
            }
        }
    }

    private S3Proto receive(Stage stage) throws IOException {
        long deadline = System.nanoTime() + (stage == Stage.RESULT ? RESULT_MS : PREPARE_MS) * 1_000_000L;
        while (true) {
            checkCancelled();
            long left = deadline - System.nanoTime();
            if (left <= 0) throw timeout(stage);
            byte[] data;
            try {
                data = channel.next(stage == Stage.SENDING ? 0 : 1 + (left - 1) / 1_000_000L);
            } catch (SocketTimeoutException e) {
                throw timeout(stage);
            }
            checkCancelled();
            if (data == null) {
                if (stage == Stage.SENDING) return null;
                throw timeout(stage);
            }
            S3Proto packet = S3Proto.parse(data);
            long type = packet.number(1, -1), id = packet.number(2, -1);
            if (type == MASS && packet.has(24)) {
                S3Proto mass = packet.child(24);
                if (id == 1 && mass.has(3)) checkControl(mass.child(3));
                if (stage == Stage.FILE && id == 0 && mass.has(2)) {
                    S3Proto reply = mass.child(2);
                    if (Arrays.equals(reply.bytes(1), fileId)) return reply;
                }
            }
            if (type != APP || !packet.has(22)) continue;
            S3Proto app = packet.child(22);
            if (stage == Stage.INSTALL && id == 1 && app.has(3)) return app.child(3);
            if (id != 2 || !app.has(4)) continue;
            S3Proto result = app.child(4);
            if (!matches(result)) continue;
            long code = result.number(1, -1);
            if (code == 2) throw new IOException("手表未通过安装包校验");
            if (code == 1) throw new IOException("手表安装失败");
            if (code != 0) throw new IOException("手表返回了未知的安装结果（" + code + "）");
            if (stage == Stage.RESULT) return result;
        }
    }

    private boolean matches(S3Proto result) throws IOException {
        byte[] name = PACKAGE.getBytes(StandardCharsets.UTF_8);
        if (result.has(2) && !Arrays.equals(result.bytes(2), name)) return false;
        if (!result.has(3)) return true;
        S3Proto item = result.child(3);
        return Arrays.equals(item.bytes(1), name) && item.number(3, -1) == versionCode;
    }

    private void checkControl(S3Proto command) throws IOException {
        if (command.number(2, -1) != RPK || !Arrays.equals(command.bytes(3), fileId)) return;
        long op = command.number(1, -1);
        if (op == 1) throw new IOException("手表已暂停传输");
        if (op == 2) throw new InterruptedIOException("手表已取消安装");
        throw new IOException("手表中止了安装包传输");
    }

    private static void checkCancelled() throws InterruptedIOException {
        if (Thread.currentThread().isInterrupted()) throw new InterruptedIOException("安装已取消");
    }

    private static IOException timeout(Stage stage) {
        if (stage == Stage.INSTALL) return new SocketTimeoutException("等待手表准备安装超时");
        if (stage == Stage.RESULT) return new SocketTimeoutException("未收到手表安装结果，请在手表上查看");
        return new SocketTimeoutException("等待手表接收安装包超时");
    }

    private static void checkReady(long status) throws IOException {
        if (status == 0) return;
        String[] reasons = {"", "手表正忙，请稍后重试", "手表已安装此版本", "手表存储空间不足",
                "手表电量不足", "手表已安装更高版本", "此固件不支持安装快应用", "手表应用数已达上限",
                "手表网络连接失败"};
        if (status > 0 && status < reasons.length) throw new IOException(reasons[(int)status]);
        throw new IOException("手表拒绝安装（" + status + "）");
    }
}

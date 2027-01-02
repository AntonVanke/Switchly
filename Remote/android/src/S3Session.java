package com.antonvanke.switchly;

import java.io.IOException;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.function.IntConsumer;
import static com.antonvanke.switchly.S3Proto.pack;

final class S3Session implements S3Transfer.Channel {
    private static final byte PB = 1, MASS = 2, WRITE = 1, ENCRYPTED = 2;
    private final S3Link link;
    private final S3Auth auth;

    private S3Session(S3Link link, S3Auth auth) {
        this.link = link;
        this.auth = auth;
    }

    static void install(S3Link link, byte[] key, byte[] rpk, int version, IntConsumer progress) throws IOException {
        try {
            byte[] phone = new byte[16];
            new SecureRandom().nextBytes(phone);
            S3Proto reply = new S3Session(link, null).account(26, 30, pack(1, phone));
            byte[] watch = reply.bytes(1);
            try (S3Auth auth = new S3Auth(key, phone, watch, reply.bytes(2))) {
                Arrays.fill(key, (byte)0);
                S3Session channel = new S3Session(link, auth);
                byte[] device = pack(1, 0, 3, "Switchly", 4, 0xffffffffL);
                S3Proto confirm = channel.account(27, 32,
                        pack(1, auth.proof(phone, watch), 2, auth.companion(device)));
                if (confirm.number(1, 0) != 1) throw new IOException("手表没有授权本次连接");
                S3Transfer.install(channel, rpk, version, progress);
            }
        } finally {
            Arrays.fill(key, (byte)0);
        }
    }

    private S3Proto account(int id, int field, byte[] value) throws IOException {
        send(PB, WRITE, pack(1, 1, 2, id, 3, pack(field, value)));
        long deadline = System.nanoTime() + 15_000_000_000L;
        while (true) {
            long left = deadline - System.nanoTime();
            S3Proto packet;
            try {
                if (left <= 0) throw new SocketTimeoutException();
                packet = S3Proto.parse(next(1 + (left - 1) / 1_000_000L));
            } catch (SocketTimeoutException e) {
                throw new SocketTimeoutException("手表授权超时，请检查小米运动健康是否仍在连接");
            }
            if (packet.number(1, -1) != 1 || packet.number(2, -1) != id) continue;
            if (packet.has(100)) throw new IOException("手表不接受本次授权请求");
            S3Proto account = packet.child(3);
            if (account.has(3)) throw new IOException("手表拒绝授权（" + account.number(3, -1) + "）");
            if (account.has(field + 1)) return account.child(field + 1);
        }
    }

    private void send(byte type, byte op, byte[] data) throws IOException {
        link.send(ByteBuffer.allocate(data.length + 2).put(type).put(op).put(data).array());
    }

    @Override public void control(byte[] protobuf) throws IOException {
        send(PB, ENCRYPTED, auth.control(true, protobuf));
    }

    @Override public void mass(byte[] fragment) throws IOException { send(MASS, WRITE, fragment); }
    @Override public int maxPayload() { return link.maxPayload(); }
    @Override public void drain(long timeoutMs) throws IOException { link.drain(timeoutMs); }

    @Override public byte[] next(long timeoutMs) throws IOException {
        long deadline = System.nanoTime() + timeoutMs * 1_000_000L;
        while (true) {
            long left = deadline - System.nanoTime();
            if (timeoutMs > 0 && left <= 0) throw new SocketTimeoutException();
            byte[] frame = link.receive(timeoutMs == 0 ? 0 : 1 + (left - 1) / 1_000_000L);
            if (frame == null) return null;
            if (frame.length < 3 || frame[0] != PB) continue;
            if (frame[1] == WRITE) return Arrays.copyOfRange(frame, 2, frame.length);
            if (frame[1] == ENCRYPTED && auth != null)
                return auth.control(false, Arrays.copyOfRange(frame, 2, frame.length));
        }
    }
}

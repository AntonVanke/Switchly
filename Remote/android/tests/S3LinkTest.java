package com.antonvanke.switchly;

import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.InterruptedIOException;
import java.io.OutputStream;
import java.io.PipedInputStream;
import java.io.PipedOutputStream;
import java.net.SocketTimeoutException;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.FutureTask;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;

public final class S3LinkTest {
    private static final byte[] REQUEST = hex("a5a5020016001d4d0101030001000002020000fc03020020000402001027");
    private static final byte[] RESPONSE = hex("a5a5020016006e580201030001000002020000fc03020020000402001027");
    private static final byte[] SMALL = hex("a5a502000b0038ae0203020002000202000002");
    private static final byte[] PAYLOAD = "123456789".getBytes(StandardCharsets.US_ASCII);

    private interface Action { void run() throws IOException; }

    private static FutureTask<Void> async(Action action) {
        FutureTask<Void> task = new FutureTask<>(() -> { action.run(); return null; });
        Thread worker = new Thread(task, "test operation");
        worker.setDaemon(true);
        worker.start();
        return task;
    }

    private static void failed(FutureTask<Void> task, Class<? extends IOException> expected) throws Exception {
        try {
            task.get(2, TimeUnit.SECONDS);
            throw new AssertionError("Unexpected success");
        } catch (ExecutionException e) {
            if (!expected.isInstance(e.getCause())) throw e;
        }
    }

    private static final class Peer implements Closeable {
        final BlockingQueue<byte[]> input = new LinkedBlockingQueue<>(), output = new LinkedBlockingQueue<>();
        final CountDownLatch closed = new CountDownLatch(2);
        final S3Link link;
        volatile CountDownLatch blocked;

        Peer(int retryMs) {
            link = new S3Link(new InputStream() {
                @Override public int read() { throw new AssertionError(); }

                @Override public int read(byte[] b, int start, int count) throws IOException {
                    try {
                        byte[] bytes = input.take();
                        if (bytes.length == 0) return -1;
                        System.arraycopy(bytes, 0, b, start, bytes.length);
                        return bytes.length;
                    } catch (InterruptedException e) {
                        throw new InterruptedIOException();
                    }
                }

                @Override public void close() {
                    closed.countDown();
                    input.offer(new byte[0]);
                }
            }, new OutputStream() {
                @Override public void write(int value) { throw new AssertionError(); }

                @Override public void write(byte[] bytes, int offset, int length) throws IOException {
                    output.add(Arrays.copyOfRange(bytes, offset, offset + length));
                    if (blocked != null) {
                        try { blocked.await(); }
                        catch (InterruptedException e) { throw new InterruptedIOException(); }
                    }
                }

                @Override public void close() {
                    closed.countDown();
                    if (blocked != null) blocked.countDown();
                }
            }, retryMs);
        }

        void expect(byte[] bytes) throws InterruptedException {
            byte[] result = output.poll(2, TimeUnit.SECONDS);
            if (!Arrays.equals(result, bytes)) throw new AssertionError("Expected " + Arrays.toString(bytes)
                    + ", received " + Arrays.toString(result));
        }

        FutureTask<Void> request() throws Exception {
            FutureTask<Void> task = async(link::start);
            expect(REQUEST);
            return task;
        }

        void connect(byte[] response) throws Exception {
            FutureTask<Void> task = request();
            for (byte b : response) input.add(new byte[]{b});
            task.get(2, TimeUnit.SECONDS);
            if (link.receive(0) != null) throw new AssertionError();
        }

        @Override public void close() { link.close(); }
    }

    private static byte[] hex(String text) {
        byte[] data = new byte[text.length() / 2];
        for (int i = 0; i < data.length; ++i)
            data[i] = (byte) Integer.parseInt(text.substring(i * 2, i * 2 + 2), 16);
        return data;
    }

    private static byte[] join(byte[]... parts) {
        ByteArrayOutputStream result = new ByteArrayOutputStream();
        for (byte[] part : parts) result.writeBytes(part);
        return result.toByteArray();
    }

    private static byte[] frame(int flags, int seq, byte... data) {
        int check = 0;
        for (byte b : data) {
            for (int bit = 0; bit < 8; ++bit) {
                boolean feedback = ((check ^ (b >>> bit)) & 1) != 0;
                check >>>= 1;
                if (feedback) check ^= 0xa001;
            }
        }
        return join(new byte[]{-91, -91, (byte) flags, (byte) seq, (byte) data.length,
                (byte) (data.length >>> 8), (byte) check, (byte) (check >>> 8)}, data);
    }

    private static void framing() throws Exception {
        try (Peer p = new Peer(1000)) {
            p.connect(SMALL);
            assert p.link.maxPayload() == 512;
            failed(async(() -> p.link.send(new byte[513])), IOException.class);
            p.link.send(PAYLOAD);
            p.expect(hex("a5a5030009003dbb313233343536373839"));
            failed(async(() -> p.link.drain(15)), SocketTimeoutException.class);
            p.input.add(frame(1, 0));
            p.link.drain(1000);
            byte[] damaged = frame(3, 0, PAYLOAD);
            damaged[8] ^= 1;
            p.input.add(join(hex("f02fa5a57f00a5"), damaged, frame(3, 1, PAYLOAD)));
            p.expect(frame(0, 0));
            p.expect(frame(0, 0));
            assert p.link.receive(0) == null;
            byte[] first = frame(3, 0, PAYLOAD);
            byte[] second = hex("01a5a5010000000000");
            p.input.add(join(first, first, frame(3, 1, second)));
            p.expect(frame(1, 0));
            p.expect(frame(1, 0));
            p.expect(frame(1, 1));
            assert Arrays.equals(p.link.receive(0), PAYLOAD);
            assert Arrays.equals(p.link.receive(0), second);
            assert p.link.receive(0) == null;
            failed(async(() -> p.link.receive(10)), SocketTimeoutException.class);
            p.input.add(join(frame(0x13, 44, PAYLOAD), frame(3, 92, (byte) 7),
                    frame(3, 121, (byte) 10), frame(3, 2, PAYLOAD)));
            p.expect(frame(1, 2));
            for (int i = 0; i < 4; ++i) assert p.link.receive(0) != null;
        }
    }

    private static void window() throws Exception {
        try (Peer p = new Peer(1000)) {
            p.connect(SMALL);
            byte[] a = frame(3, 0, PAYLOAD), b = frame(3, 1, PAYLOAD);
            p.link.send(PAYLOAD);
            p.link.send(PAYLOAD);
            p.expect(a);
            p.expect(b);
            FutureTask<Void> third = async(() -> p.link.send(PAYLOAD));
            p.input.add(join(frame(1, 255), frame(1, 5)));
            assert p.output.poll(25, TimeUnit.MILLISECONDS) == null;
            p.input.add(join(frame(0, 1), frame(0, 1)));
            p.expect(b);
            p.expect(frame(3, 2, PAYLOAD));
            third.get(2, TimeUnit.SECONDS);
            p.input.add(frame(1, 2));
            p.link.drain(500);
            for (int i = 3; i <= 260; i += 2) {
                p.link.send(PAYLOAD);
                p.link.send(PAYLOAD);
                p.expect(frame(3, i, PAYLOAD));
                p.expect(frame(3, i + 1, PAYLOAD));
                p.input.add(frame(1, i + 1));
                p.link.drain(500);
            }
            for (int i = 0; i <= 260; ++i) {
                p.input.add(frame(3, i, PAYLOAD));
                p.expect(frame(1, i));
                assert Arrays.equals(p.link.receive(0), PAYLOAD);
            }
        }
    }

    private static void retries() throws Exception {
        try (Peer p = new Peer(100)) {
            FutureTask<Void> task = p.request();
            p.expect(REQUEST);
            p.input.add(join(SMALL, SMALL));
            task.get(2, TimeUnit.SECONDS);
            p.link.send(PAYLOAD);
            p.link.send(PAYLOAD);
            for (int i = 0; i < 2; ++i) {
                p.expect(frame(3, 0, PAYLOAD));
                p.expect(frame(3, 1, PAYLOAD));
            }
            p.input.add(frame(1, 1));
            p.link.drain(500);
        }
        try (Peer p = new Peer(60)) {
            failed(p.request(), SocketTimeoutException.class);
            assert p.output.size() == 3;
        }
        try (Peer p = new Peer(60)) {
            p.connect(RESPONSE);
            p.link.send(PAYLOAD);
            failed(async(() -> p.link.drain(1500)), SocketTimeoutException.class);
            assert p.output.size() == 4 && p.closed.await(500, TimeUnit.MILLISECONDS);
        }
    }

    private static void negotiation() throws Exception {
        try (Peer p = new Peer(1000)) {
            p.connect(REQUEST);
            p.expect(RESPONSE);
            assert p.link.maxPayload() == 64512;
            byte[] largest = new byte[64512];
            Arrays.fill(largest, (byte) 0xa5);
            p.link.send(largest);
            p.expect(frame(3, 0, largest));
            p.input.add(frame(1, 0));
            p.input.add(frame(3, 0, largest));
            p.expect(frame(1, 0));
            assert Arrays.equals(p.link.receive(0), largest);
        }
        try (Peer p = new Peer(1000)) {
            FutureTask<Void> task = p.request();
            p.input.add(frame(2, 0, hex("0202020001")));
            failed(task, IOException.class);
        }
        for (byte[] reset : new byte[][]{REQUEST, RESPONSE, frame(2, 0, (byte) 3), new byte[0]}) {
            try (Peer p = new Peer(1000)) {
                p.connect(RESPONSE);
                p.link.send(PAYLOAD);
                p.input.add(reset);
                failed(async(() -> p.link.drain(5000)), IOException.class);
                assert p.closed.await(500, TimeUnit.MILLISECONDS);
            }
        }
    }

    private static void cancellation() throws Exception {
        try (Peer p = new Peer(1000)) {
            FutureTask<Void> task = p.request();
            p.link.close();
            p.link.close();
            failed(task, IOException.class);
            assert p.closed.await(500, TimeUnit.MILLISECONDS);
        }
        try (Peer p = new Peer(1000)) {
            p.connect(RESPONSE);
            p.blocked = new CountDownLatch(1);
            FutureTask<Void> sending = async(() -> p.link.send(PAYLOAD));
            p.expect(frame(3, 0, PAYLOAD));
            FutureTask<Void> receiving = async(() -> p.link.receive(60000));
            FutureTask<Void> draining = async(() -> p.link.drain(60000));
            p.link.close();
            failed(sending, IOException.class);
            failed(receiving, IOException.class);
            failed(draining, IOException.class);
            assert p.closed.await(500, TimeUnit.MILLISECONDS);
        }
        try (Peer p = new Peer(40)) {
            p.connect(RESPONSE);
            p.blocked = new CountDownLatch(1);
            failed(async(() -> p.link.send(PAYLOAD)), SocketTimeoutException.class);
            assert p.closed.await(500, TimeUnit.MILLISECONDS);
        }
    }

    private static void duplex() throws Exception {
        PipedInputStream phone = new PipedInputStream(31), watch = new PipedInputStream(39);
        try (S3Link a = new S3Link(phone, new PipedOutputStream(watch));
             S3Link b = new S3Link(watch, new PipedOutputStream(phone))) {
            FutureTask<Void> left = async(a::start), right = async(b::start);
            left.get(2, TimeUnit.SECONDS);
            right.get(2, TimeUnit.SECONDS);
            byte[] large = new byte[8192];
            Arrays.fill(large, (byte) 2);
            left = async(() -> a.send(large));
            right = async(() -> b.send(PAYLOAD));
            assert Arrays.equals(b.receive(1500), large);
            assert Arrays.equals(a.receive(1500), PAYLOAD);
            left.get(2, TimeUnit.SECONDS);
            right.get(2, TimeUnit.SECONDS);
            a.drain(500);
            b.drain(500);
        }
    }

    public static void main(String[] args) throws Exception {
        if (!S3LinkTest.class.desiredAssertionStatus()) throw new AssertionError("Enable -ea");
        framing();
        window();
        retries();
        negotiation();
        cancellation();
        duplex();
        System.out.println("S3Link tests passed");
    }
}

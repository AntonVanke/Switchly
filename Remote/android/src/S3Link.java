package com.antonvanke.switchly;

import java.io.Closeable;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.InterruptedIOException;
import java.io.OutputStream;
import java.net.SocketTimeoutException;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.concurrent.TimeUnit;

/** Xiaomi SPP L1. Each send and receive carries exactly one opaque L2 packet. */
final class S3Link implements Closeable {
    private static final int NAK = 0, ACK = 1, COMMAND = 2, DATA = 3, FAST = 0x10;
    private static final int START = 1, STARTED = 2, STOP = 3, STOPPED = 4;
    private static final int HEADER = 8, MAX = 64512, WINDOW = 32, RTO = 10000, RETRIES = 3;
    private static final byte[] EMPTY = new byte[0];

    private static final class Packet {
        final byte[] wire;
        boolean due = true, started, written;
        long deadline, lastRetry;
        int retries;

        Packet(int type, int seq, byte[] payload) {
            wire = new byte[HEADER + payload.length];
            wire[0] = wire[1] = (byte) 0xa5;
            wire[2] = (byte) type;
            wire[3] = (byte) seq;
            put16(wire, 4, payload.length);
            System.arraycopy(payload, 0, wire, HEADER, payload.length);
            put16(wire, 6, crc(wire, HEADER, payload.length));
        }

        int seq() { return wire[3] & 255; }
    }

    private final InputStream in;
    private final OutputStream out;
    private final Thread reader = new Thread(this::readLoop, "S3 read");
    private final Thread writer = new Thread(this::writeLoop, "S3 write");
    private final long retryNanos;
    private final ArrayDeque<Packet> control = new ArrayDeque<>();
    private final ArrayDeque<Packet> pending = new ArrayDeque<>();
    private final ArrayDeque<byte[]> received = new ArrayDeque<>();
    private IOException failure;
    private boolean started, ready, seenData;
    private int limit = MAX, window = WINDOW, nextTx, nextRx, outstandingStarts;

    S3Link(InputStream in, OutputStream out) {
        this(in, out, RTO);
    }

    S3Link(InputStream in, OutputStream out, int retryMs) {
        this.in = in;
        this.out = out;
        retryNanos = TimeUnit.MILLISECONDS.toNanos(retryMs);
        reader.setDaemon(true);
        writer.setDaemon(true);
    }

    void start() throws IOException {
        synchronized (this) {
            check();
            if (started) throw new IOException("手表连接已启动");
            started = true;
        }
        try {
            synchronized (this) {
                check();
                writer.start();
                reader.start();
                for (int i = 0; i <= RETRIES && !ready; i++) {
                    queue(hello(START));
                    long end = System.nanoTime() + retryNanos;
                    while (!ready && waitUntil(end)) check();
                }
                check();
                if (!ready) throw new SocketTimeoutException("手表未响应连接请求");
            }
        } catch (IOException e) {
            stop(e);
            throw e;
        }
    }

    synchronized int maxPayload() { return limit; }

    void send(byte[] data) throws IOException {
        try {
            sendFrame(data);
        } catch (InterruptedIOException e) {
            // A stalled or interrupted write must not appear later in a new transfer.
            stop(e);
            throw e;
        }
    }

    private synchronized void sendFrame(byte[] data) throws IOException {
        requireReady();
        if (data.length == 0 || data.length > limit) throw new IOException("手表数据包长度超出限制");
        long end = System.nanoTime() + retryNanos * (RETRIES + 2);
        while (pending.size() >= window) {
            if (!waitUntil(end)) throw new SocketTimeoutException("等待手表确认超时");
            requireReady();
        }
        Packet packet = new Packet(DATA, nextTx, data);
        nextTx = (nextTx + 1) & 255;
        pending.addLast(packet);
        notifyAll();
        end = System.nanoTime() + retryNanos * (RETRIES + 2);
        while (!packet.written) {
            if (!waitUntil(end)) throw new SocketTimeoutException("向手表写入超时");
            requireReady();
        }
    }

    synchronized byte[] receive(long timeoutMs) throws IOException {
        requireReady();
        if (timeoutMs == 0) return received.pollFirst();
        long end = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs);
        while (received.isEmpty()) {
            if (!waitUntil(end)) throw new SocketTimeoutException("等待手表消息超时");
            requireReady();
        }
        return received.removeFirst();
    }

    synchronized void drain(long timeoutMs) throws IOException {
        requireReady();
        long end = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs);
        while (!pending.isEmpty()) {
            if (!waitUntil(end)) throw new SocketTimeoutException("等待手表确认超时");
            requireReady();
        }
    }

    private boolean waitUntil(long end) throws InterruptedIOException {
        long remaining = end - System.nanoTime();
        if (end != 0 && remaining <= 0) return false;
        try {
            if (end == 0) wait();
            else TimeUnit.NANOSECONDS.timedWait(this, remaining);
            return true;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new InterruptedIOException("手表传输中断");
        }
    }

    private void check() throws IOException {
        if (failure != null) throw failure;
    }

    private void requireReady() throws IOException {
        check();
        if (!ready) throw new IOException("手表尚未连接");
    }

    private static Packet hello(int command) {
        // L1 configuration TLVs: version, maximum payload, window, retransmit interval.
        byte[] fields = {(byte) command, 1, 3, 0, 1, 0, 0, 2, 2, 0, 0, 0,
                3, 2, 0, 0, 0, 4, 2, 0, 0, 0};
        put16(fields, 10, MAX);
        put16(fields, 15, WINDOW);
        put16(fields, 20, RTO);
        return new Packet(COMMAND, 0, fields);
    }

    private void command(byte[] payload) throws IOException {
        int cmd = payload[0] & 255;
        if (cmd == STOP || cmd == STOPPED || (cmd == START && ready))
            throw new IOException("手表已重置连接，请重新连接");
        if (cmd != START && cmd != STARTED) return;
        if (cmd == STARTED) {
            if (outstandingStarts == 0) throw new IOException("手表返回了意外的连接响应");
            outstandingStarts--;
        }
        int mps = MAX, win = WINDOW;
        for (int offset = 1; offset < payload.length;) {
            if (payload.length - offset < 3) throw new IOException("手表连接参数不完整");
            int key = payload[offset] & 255;
            int size = get16(payload, offset + 1);
            offset += 3;
            if (size > payload.length - offset) throw new IOException("手表连接参数长度错误");
            if (key == 2 || key == 3) {
                if (size != 2 || get16(payload, offset) == 0) throw new IOException("手表连接参数无效");
                int value = get16(payload, offset);
                if (key == 2) mps = Math.min(value, MAX);
                else win = Math.min(value, WINDOW);
            }
            offset += size;
        }
        if (ready) {
            if (limit != mps || window != win) throw new IOException("手表连接参数已变化，请重新连接");
            return;
        }
        limit = mps;
        window = win;
        control.clear();
        if (cmd == START) queue(hello(STARTED));
        ready = true;
        notifyAll();
    }

    private void queue(Packet packet) throws IOException {
        if (control.size() >= 256) throw new IOException("手表确认队列已满");
        control.addLast(packet);
        notifyAll();
    }

    // The reader never waits for an application read, an ACK or a socket write.
    private synchronized void accept(int flags, int seq, byte[] payload) throws IOException {
        check();
        int type = flags & 15;
        if (type == COMMAND) {
            command(payload);
            return;
        }
        if (!ready) return;
        if (type == ACK || type == NAK) {
            confirm(type, seq);
            return;
        }
        // Fast mode and the network and multimodal channels have no L1 sequence.
        if ((flags & FAST) == 0 && payload[0] != 7 && payload[0] != 10) {
            int gap = (seq - nextRx) & 255;
            if (gap != 0) {
                if (gap < 128 || !seenData) queue(new Packet(NAK, nextRx, EMPTY));
                else queue(new Packet(ACK, nextRx - 1, EMPTY));
                return;
            }
            seenData = true;
            nextRx = (nextRx + 1) & 255;
            queue(new Packet(ACK, seq, EMPTY));
        }
        if (received.size() >= 128) throw new IOException("手表接收队列已满");
        received.addLast(payload);
        notifyAll();
    }

    private void confirm(int type, int seq) throws IOException {
        Packet first = pending.peekFirst();
        if (first == null) return;
        int distance = (seq - first.seq()) & 255;
        if (distance >= pending.size()) return;
        // A cumulative ACK includes seq. A NAK names the first missing packet.
        for (Packet p : pending) {
            if (!p.started) return;
            if (p.seq() == seq) break;
        }
        int count = distance + (type == ACK ? 1 : 0);
        for (int i = 0; i < count; i++) pending.removeFirst();
        if (type == NAK) retransmit(pending.getFirst());
        notifyAll();
    }

    private void retransmit(Packet base) throws SocketTimeoutException {
        long now = System.nanoTime();
        if (base.due || (base.retries > 0 && now - base.lastRetry < retryNanos / 4)) return;
        if (++base.retries > RETRIES) throw new SocketTimeoutException("手表多次未确认数据");
        base.lastRetry = now;
        for (Packet p : pending) p.due = true;
    }

    // One writer preserves frame boundaries. Control frames preempt queued data.
    private synchronized Packet nextPacket() throws IOException {
        while (true) {
            check();
            if (!control.isEmpty()) {
                Packet p = control.removeFirst();
                if (p.wire[2] == COMMAND && p.wire[HEADER] == START) outstandingStarts++;
                return p;
            }
            Packet first = pending.peekFirst();
            if (first != null && !first.due && first.deadline - System.nanoTime() <= 0)
                retransmit(first);
            for (Packet p : pending) {
                if (p.due) {
                    p.due = false;
                    p.started = true;
                    return p;
                }
            }
            waitUntil(first == null ? 0 : first.deadline);
        }
    }

    private void writeLoop() {
        try {
            while (true) {
                Packet p = nextPacket();
                out.write(p.wire);
                out.flush();
                synchronized (this) {
                    p.written = true;
                    p.deadline = System.nanoTime() + retryNanos;
                    notifyAll();
                }
            }
        } catch (IOException e) {
            stop(e);
        } catch (RuntimeException e) {
            stop(new IOException("向手表写入失败", e));
        }
    }

    private void readLoop() {
        byte[] buffer = new byte[MAX + HEADER];
        int used = 0;
        try {
            while (true) {
                int read = in.read(buffer, used, buffer.length - used);
                if (read < 0) throw new EOFException("手表连接已断开");
                used += read;
                int pos = 0;
                while (used - pos >= HEADER) {
                    int flags = buffer[pos + 2] & 255, type = flags & 15;
                    int size = get16(buffer, pos + 4);
                    boolean empty = type == ACK || type == NAK;
                    if (get16(buffer, pos) != 0xa5a5 || (flags & ~(FAST | 3)) != 0 || size > MAX
                            || (empty ? size != 0 : size == 0)) {
                        pos++;
                        continue;
                    }
                    int end = pos + HEADER + size;
                    if (end > used) break;
                    if (crc(buffer, pos + HEADER, size) == get16(buffer, pos + 6)) {
                        accept(flags, buffer[pos + 3] & 255, Arrays.copyOfRange(buffer, pos + HEADER, end));
                    } else if (flags == DATA) {
                        synchronized (this) {
                            if (ready) queue(new Packet(NAK, nextRx, EMPTY));
                        }
                    }
                    pos = end;
                }
                used -= pos;
                if (pos > 0 && used > 0) System.arraycopy(buffer, pos, buffer, 0, used);
            }
        } catch (IOException e) {
            stop(e);
        } catch (RuntimeException e) {
            stop(new IOException("读取手表数据失败", e));
        }
    }

    private static int get16(byte[] bytes, int offset) {
        return (bytes[offset] & 255) | ((bytes[offset + 1] & 255) << 8);
    }

    private static void put16(byte[] bytes, int offset, int value) {
        bytes[offset] = (byte) value;
        bytes[offset + 1] = (byte) (value >>> 8);
    }

    private static int crc(byte[] bytes, int offset, int length) {
        int value = 0;
        for (int i = offset; i < offset + length; i++) {
            value ^= bytes[i] & 255;
            for (int bit = 0; bit < 8; bit++) value = (value >>> 1) ^ (0xa001 * (value & 1));
        }
        return value;
    }

    private void stop(IOException reason) {
        synchronized (this) {
            if (failure != null) return;
            failure = reason;
            pending.clear();
            received.clear();
            control.clear();
            notifyAll();
        }
        if (Thread.currentThread() != writer) writer.interrupt();
        if (Thread.currentThread() != reader) reader.interrupt();
        try { in.close(); } catch (IOException ignored) {}
        try { out.close(); } catch (IOException ignored) {}
    }

    @Override public void close() { stop(new IOException("手表连接已关闭")); }
}

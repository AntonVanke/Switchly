package com.antonvanke.switchly;

import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.PipedInputStream;
import java.io.PipedOutputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.zip.CRC32;
import javax.crypto.Cipher;
import javax.crypto.Mac;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import org.bouncycastle.crypto.engines.AESEngine;
import org.bouncycastle.crypto.modes.CCMBlockCipher;
import org.bouncycastle.crypto.modes.CCMModeCipher;
import org.bouncycastle.crypto.params.AEADParameters;
import org.bouncycastle.crypto.params.KeyParameter;

import static com.antonvanke.switchly.S3Proto.pack;

/** Independent in-memory watch peer. The only test input is an RPK. */
public final class S3SessionTest {
    private static final String PACKAGE = "com.antonvanke.switchly";
    private static final int LIMIT = 1024;
    private final SecureRandom random = new SecureRandom();
    private final PipedInputStream incoming = new PipedInputStream(65536);
    private final DataInputStream phone = new DataInputStream(incoming);
    private final PipedOutputStream watch = new PipedOutputStream();
    private int rx, tx;
    private byte[] fromPhone, fromWatch;

    private static void check(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }

    private static int crc16(byte[] bytes) {
        int crc = 0;
        for (byte value : bytes) {
            crc ^= value & 255;
            for (int bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ ((crc & 1) == 1 ? 0xa001 : 0);
        }
        return crc;
    }

    private void send(int kind, int seq, byte[] data) throws Exception {
        ByteBuffer header = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN);
        header.putShort((short)0xa5a5).put((byte)kind).put((byte)seq)
                .putShort((short)data.length).putShort((short)crc16(data));
        watch.write(header.array());
        watch.write(data);
        watch.flush();
    }

    private byte[] read(int channel, int op) throws Exception {
        while (true) {
            check(phone.readUnsignedShort() == 0xa5a5, "L1 sync");
            int kind = phone.readUnsignedByte(), seq = phone.readUnsignedByte();
            int size = Short.toUnsignedInt(Short.reverseBytes(phone.readShort()));
            int crc = Short.toUnsignedInt(Short.reverseBytes(phone.readShort()));
            byte[] data = new byte[size];
            phone.readFully(data);
            check(crc16(data) == crc, "L1 CRC");
            if (kind == 1) continue;
            if (kind == 2) {
                check(data[0] == 1 && rx == 0, "L1 start");
                send(2, 0, new byte[]{2, 2, 2, 0, 0, 4, 3, 2, 0, 4, 0});
                continue;
            }
            check(kind == 3 && seq == (rx++ & 255) && size <= LIMIT, "L1 sequence and size");
            check(data[0] == channel && data[1] == op, "L2 channel and opcode");
            send(1, seq, new byte[0]);
            return Arrays.copyOfRange(data, 2, size);
        }
    }

    private static byte[] ctr(int mode, byte[] key, byte[] input) throws Exception {
        Cipher cipher = Cipher.getInstance("AES/CTR/NoPadding");
        cipher.init(mode, new SecretKeySpec(key, "AES"), new IvParameterSpec(key));
        return cipher.doFinal(input);
    }

    private S3Proto request(int type, int id, int field) throws Exception {
        byte[] input = read(1, type == 1 ? 1 : 2);
        if (type != 1) input = ctr(Cipher.DECRYPT_MODE, fromPhone, input);
        S3Proto packet = S3Proto.parse(input);
        check(packet.number(1, -1) == type && packet.number(2, -1) == id, "request " + type + "/" + id);
        return packet.child(type + 2).child(field);
    }

    private void reply(int type, int id, int field, byte[] body) throws Exception {
        byte[] control = pack(1, type, 2, id, type + 2, pack(field, body));
        if (type != 1) control = ctr(Cipher.ENCRYPT_MODE, fromWatch, control);
        send(3, tx++, ByteBuffer.allocate(control.length + 2)
                .put((byte)1).put((byte)(type == 1 ? 1 : 2)).put(control).array());
    }

    private static byte[] mac(byte[] key, byte[]... blocks) throws Exception {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(key, "HmacSHA256"));
        for (byte[] block : blocks) mac.update(block);
        return mac.doFinal();
    }

    private void authenticate(byte[] key, boolean allow) throws Exception {
        byte[] client = request(1, 26, 30).bytes(1);
        check(client.length == 16, "phone random");
        byte[] device = new byte[16];
        random.nextBytes(device);
        // RFC 5869 expansion via JCE, independent of the phone's HKDF generator.
        byte[] salt = ByteBuffer.allocate(32).put(client).put(device).array();
        byte[] prk = mac(salt, key);
        byte[] info = "miwear-auth".getBytes(StandardCharsets.US_ASCII);
        byte[] first = mac(prk, info, new byte[]{1});
        byte[] second = mac(prk, first, info, new byte[]{2});
        fromWatch = Arrays.copyOf(first, 16);
        fromPhone = Arrays.copyOfRange(first, 16, 32);
        reply(1, 26, 31, pack(1, device, 2, mac(fromWatch, device, client)));
        S3Proto confirm = request(1, 27, 32);
        check(MessageDigest.isEqual(confirm.bytes(1), mac(fromPhone, client, device)), "phone proof");
        byte[] nonce = ByteBuffer.allocate(12).put(second, 4, 4).array();
        byte[] sealed = confirm.bytes(2);
        CCMModeCipher cipher = CCMBlockCipher.newInstance(AESEngine.newInstance());
        cipher.init(false, new AEADParameters(new KeyParameter(fromPhone), 32, nonce));
        byte[] plain = new byte[cipher.getOutputSize(sealed.length)];
        int offset = cipher.processBytes(sealed, 0, sealed.length, plain, 0);
        check(offset + cipher.doFinal(plain, offset) == plain.length, "companion size");
        S3Proto companion = S3Proto.parse(plain);
        check(companion.number(1, -1) == 0 && companion.bytes(3).length > 0, "Android companion");
        reply(1, 27, 33, pack(1, allow ? 1 : 0));
    }

    private int install(byte[] rpk, int version) throws Exception {
        S3Proto app = request(20, 1, 2);
        check(PACKAGE.equals(new String(app.bytes(1), StandardCharsets.UTF_8)), "package");
        check(app.number(2, -1) == version && app.number(3, -1) == rpk.length, "version and size");
        reply(20, 1, 3, pack(1, 0, 2, 4096));
        byte[] id = MessageDigest.getInstance("MD5").digest(rpk);
        S3Proto file = request(22, 0, 1);
        check(file.number(1, -1) == 64 && Arrays.equals(file.bytes(2), id)
                && file.number(3, -1) == rpk.length, "MASS file metadata");
        reply(22, 0, 2, pack(1, id, 2, 0, 5, LIMIT));

        ByteArrayOutputStream frame = new ByteArrayOutputStream();
        int count = (rpk.length + 26 + LIMIT - 7) / (LIMIT - 6);
        for (int i = 1; i <= count; i++) {
            byte[] part = read(2, 1);
            ByteBuffer block = ByteBuffer.wrap(part).order(ByteOrder.LITTLE_ENDIAN);
            check(Short.toUnsignedInt(block.getShort()) == count && Short.toUnsignedInt(block.getShort()) == i,
                    "MASS fragment " + i);
            frame.write(part, 4, part.length - 4);
        }
        ByteBuffer received = ByteBuffer.wrap(frame.toByteArray()).order(ByteOrder.LITTLE_ENDIAN);
        check(received.remaining() == rpk.length + 26 && received.get() == 0 && received.get() == 64, "MASS frame");
        byte[] actualId = new byte[16], payload = new byte[rpk.length];
        received.get(actualId);
        check(Arrays.equals(actualId, id) && received.getInt() == rpk.length, "MASS header");
        received.get(payload);
        check(Arrays.equals(payload, rpk), "RPK contents");
        CRC32 crc = new CRC32();
        crc.update(received.array(), 0, received.position());
        check(received.getInt() == (int)crc.getValue(), "MASS CRC");
        reply(20, 2, 4, pack(1, 0, 2, PACKAGE));
        return count;
    }

    private void run(byte[] rpk, int version, boolean allow) throws Exception {
        byte[] key = new byte[16];
        random.nextBytes(key);
        byte[] inputKey = key.clone();
        List<Integer> progress = new ArrayList<>();
        try (S3Link link = new S3Link(new PipedInputStream(watch, 65536), new PipedOutputStream(incoming))) {
            FutureTask<Void> client = new FutureTask<>(() -> {
                try (S3Link session = link) {
                    session.start();
                    try {
                        S3Session.install(session, inputKey, rpk.clone(), version, progress::add);
                        check(allow, "authorization required");
                    } catch (java.io.IOException e) {
                        if (allow || !"手表没有授权本次连接".equals(e.getMessage())) throw e;
                    }
                }
                return null;
            });
            new Thread(client, "S3 test client").start();
            int count;
            try {
                authenticate(key, allow);
                count = allow ? install(rpk, version) : 0;
            } catch (java.io.EOFException e) {
                client.get(2, TimeUnit.SECONDS);
                throw e;
            }
            client.get(5, TimeUnit.SECONDS);
            check(Arrays.equals(inputKey, new byte[16]), "temporary device key cleared");
            if (!allow) {
                check(progress.isEmpty(), "no install before authorization");
                return;
            }
            int n = progress.size();
            check(n >= 3 && progress.get(0) == 0 && progress.get(n - 2) == 100 && progress.get(n - 1) == -1,
                    "progress " + progress);
            for (int i = 1; i < n - 1; i++) check(progress.get(i) >= progress.get(i - 1), "progress order");
            System.out.println("S3SessionTest PASS: " + rpk.length + " bytes, " + count + " fragments, version " + version);
        }
    }

    public static void main(String[] args) throws Exception {
        String example = "0123456789aBcDeFFeDcBa9876543210";
        byte[] parsed = S3Auth.parseKey(new StringBuilder(" 0x" + example + "\n"));
        check(parsed != null && parsed[0] == 1 && parsed[7] == -17 && parsed[15] == 16, "key input");
        check(Arrays.equals(parsed, S3Auth.parseKey(example)), "optional prefix");
        check(S3Auth.parseKey(example + "0") == null && S3Auth.parseKey("") == null
                && S3Auth.parseKey("X" + example.substring(1)) == null, "invalid key input");
        byte[] rpk = Files.readAllBytes(Path.of(args[0]));
        int version = Integer.parseInt(args[1]);
        FutureTask<Void> test = new FutureTask<>(() -> {
            new S3SessionTest().run(rpk, version, false);
            new S3SessionTest().run(rpk, version, true);
            return null;
        });
        Thread peer = new Thread(test, "S3 test watch");
        peer.setDaemon(true);
        peer.start();
        test.get(15, TimeUnit.SECONDS);
    }
}

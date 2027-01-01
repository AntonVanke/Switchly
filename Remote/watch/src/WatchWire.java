package com.antonvanke.switchly.watch;

import java.math.BigInteger;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.security.interfaces.ECPublicKey;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.ECPoint;
import java.security.spec.ECPublicKeySpec;
import java.util.Arrays;
import java.util.Locale;
import javax.crypto.Cipher;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** RemoteWire's device side. A fresh instance is used for each peer connection. */
final class WatchWire {
    private static final SecureRandom random = new SecureRandom();
    private final byte[] root;
    private byte[] incoming, outgoing;
    private long sent, received;

    WatchWire(byte[] key) throws GeneralSecurityException {
        if (key.length != 32) throw new GeneralSecurityException();
        root = key.clone();
    }

    static byte[] randomBytes() {
        byte[] bytes = new byte[32];
        random.nextBytes(bytes);
        return bytes;
    }

    static String hex(byte[] bytes) {
        final String alphabet = "0123456789abcdef";
        StringBuilder str = new StringBuilder(2 * bytes.length);
        for (byte b : bytes) str.append(alphabet.charAt((b & 255) >> 4)).append(alphabet.charAt(b & 15));
        return str.toString();
    }

    private static byte[] hmac(byte[] key, byte[]... parts) throws GeneralSecurityException {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(key, "HmacSHA256"));
        for (byte[] part : parts) mac.update(part);
        return mac.doFinal();
    }

    String channel() throws GeneralSecurityException {
        return hex(hmac(root, new byte[]{0}));
    }

    boolean authenticated() { return incoming != null; }

    byte[] authenticate(byte[] frame) throws GeneralSecurityException {
        if (authenticated() || frame.length != 65 || frame[0] != 1 ||
                !MessageDigest.isEqual(Arrays.copyOfRange(frame, 33, 65), hmac(root, Arrays.copyOf(frame, 33))))
            throw new GeneralSecurityException();
        byte[] mac = Arrays.copyOfRange(frame, 1, 33), watch = randomBytes();
        outgoing = hmac(root, new byte[]{3}, mac, watch);
        incoming = hmac(root, new byte[]{4}, mac, watch);
        return ByteBuffer.allocate(65).put((byte)2).put(watch).put(hmac(root, new byte[]{2}, mac, watch)).array();
    }

    private byte[] crypt(byte[] key, int op, long counter, byte[] bytes) throws GeneralSecurityException {
        if (key == null || counter <= 0) throw new GeneralSecurityException();
        Cipher aes = Cipher.getInstance("AES/GCM/NoPadding");
        byte[] nonce = ByteBuffer.allocate(12).putLong(4, counter).array();
        aes.init(op, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce));
        return aes.doFinal(bytes);
    }

    byte[] seal(byte[] bytes) throws GeneralSecurityException {
        byte[] frame = crypt(outgoing, Cipher.ENCRYPT_MODE, sent + 1, bytes);
        sent++;
        return frame;
    }

    byte[] open(byte[] frame) throws GeneralSecurityException {
        byte[] bytes = crypt(incoming, Cipher.DECRYPT_MODE, received + 1, frame);
        received++;
        return bytes;
    }

    /** The short code locates a one-use room. Only Mac's explicit confirmation releases the key. */
    static final class Pairing {
        final String code = String.format(Locale.ROOT, "%08d", random.nextInt(100_000_000));
        private final byte[] label = ("switchly.watch.v1/" + code).getBytes(StandardCharsets.UTF_8);
        private byte[] commitment, watchPublic, secret;
        private KeyPair pair;
        private String check = "";
        private int stage;

        String channel() throws GeneralSecurityException {
            return hex(MessageDigest.getInstance("SHA-256").digest(label));
        }

        String check() { return check; }

        byte[] confirmedKey() throws GeneralSecurityException {
            if (stage != 3) throw new GeneralSecurityException();
            return secret.clone();
        }

        private static void putCoordinate(byte[] bytes, int start, BigInteger coordinate) {
            byte[] raw = coordinate.toByteArray();
            int size = Math.min(32, raw.length);
            System.arraycopy(raw, raw.length - size, bytes, start + 32 - size, size);
        }

        byte[] receive(byte[] frame) throws GeneralSecurityException {
            int prior = stage;
            stage = -1;
            if (prior == 0 && frame.length == 33 && frame[0] == 0x11) {
                commitment = Arrays.copyOfRange(frame, 1, 33);
                KeyPairGenerator generator = KeyPairGenerator.getInstance("EC");
                generator.initialize(new ECGenParameterSpec("secp256r1"));
                pair = generator.generateKeyPair();
                ECPoint point = ((ECPublicKey)pair.getPublic()).getW();
                watchPublic = new byte[65];
                watchPublic[0] = 4;
                putCoordinate(watchPublic, 1, point.getAffineX());
                putCoordinate(watchPublic, 33, point.getAffineY());
                stage = 1;
                return ByteBuffer.allocate(66).put((byte)0x12).put(watchPublic).array();
            }
            if (prior == 1 && frame.length == 98 && frame[0] == 0x13 && frame[1] == 4) {
                if (!MessageDigest.isEqual(commitment, MessageDigest.getInstance("SHA-256")
                        .digest(Arrays.copyOfRange(frame, 1, 98)))) throw new GeneralSecurityException();
                byte[] macPublic = Arrays.copyOfRange(frame, 1, 66);
                byte[] salt = Arrays.copyOfRange(frame, 66, 98);
                ECPoint macPoint = new ECPoint(new BigInteger(1, Arrays.copyOfRange(macPublic, 1, 33)),
                        new BigInteger(1, Arrays.copyOfRange(macPublic, 33, 65)));
                ECPublicKeySpec spec = new ECPublicKeySpec(macPoint, ((ECPublicKey)pair.getPublic()).getParams());
                KeyAgreement ecdh = KeyAgreement.getInstance("ECDH");
                ecdh.init(pair.getPrivate());
                ecdh.doPhase(KeyFactory.getInstance("EC").generatePublic(spec), true);
                pair = null;
                // HKDF-SHA256, one 32-byte output block.
                secret = hmac(hmac(salt, ecdh.generateSecret()), label, macPublic, watchPublic, new byte[]{1});
                long value = 0xffffffffL & ByteBuffer.wrap(hmac(secret, new byte[]{0x21})).getInt();
                check = String.format(Locale.ROOT, "%06d", value % 1_000_000);
                stage = 2;
                return null;
            }
            if (prior == 2 && frame.length == 33 && frame[0] == 0x14 &&
                    MessageDigest.isEqual(Arrays.copyOfRange(frame, 1, 33), hmac(secret, new byte[]{0x22}))) {
                stage = 3;
                return null;
            }
            throw new GeneralSecurityException();
        }

        boolean confirmed() { return stage == 3; }
    }
}

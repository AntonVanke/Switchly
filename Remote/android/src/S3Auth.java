package com.antonvanke.switchly;

import java.io.Closeable;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.Mac;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import org.bouncycastle.crypto.InvalidCipherTextException;
import org.bouncycastle.crypto.digests.SHA256Digest;
import org.bouncycastle.crypto.engines.AESEngine;
import org.bouncycastle.crypto.generators.HKDFBytesGenerator;
import org.bouncycastle.crypto.modes.CCMBlockCipher;
import org.bouncycastle.crypto.modes.CCMModeCipher;
import org.bouncycastle.crypto.params.AEADParameters;
import org.bouncycastle.crypto.params.HKDFParameters;
import org.bouncycastle.crypto.params.KeyParameter;

final class S3Auth implements Closeable {
    private final byte[] material = new byte[40];

    static byte[] parseKey(CharSequence input) {
        int start = 0, end = input.length();
        while (start < end && Character.isWhitespace(input.charAt(start))) start++;
        while (end > start && Character.isWhitespace(input.charAt(end - 1))) end--;
        if (end - start == 34 && input.charAt(start) == '0'
                && Character.toLowerCase(input.charAt(start + 1)) == 'x') start += 2;
        if (end - start != 32) return null;
        byte[] key = new byte[16];
        for (int i = 0; i < key.length; i++) {
            int hi = Character.digit(input.charAt(start++), 16);
            int lo = Character.digit(input.charAt(start++), 16);
            if (hi < 0 || lo < 0) {
                Arrays.fill(key, (byte)0);
                return null;
            }
            key[i] = (byte)((hi << 4) | lo);
        }
        return key;
    }

    S3Auth(byte[] deviceKey, byte[] phoneRandom, byte[] watchRandom, byte[] proof) throws IOException {
        if (deviceKey.length != 16 || phoneRandom.length != 16 || watchRandom.length != 16 || proof.length != 32)
            throw new IOException("手表认证消息不完整");
        byte[] salt = Arrays.copyOf(phoneRandom, 32);
        System.arraycopy(watchRandom, 0, salt, 16, 16);
        HKDFBytesGenerator generator = new HKDFBytesGenerator(new SHA256Digest());
        generator.init(new HKDFParameters(deviceKey, salt, "miwear-auth".getBytes(StandardCharsets.US_ASCII)));
        generator.generateBytes(material, 0, material.length);
        if (!MessageDigest.isEqual(proof, sign(0, watchRandom, phoneRandom))) {
            close();
            throw new IOException("设备验证未通过，请核对手表和 AuthKey");
        }
    }

    private byte[] sign(int start, byte[] first, byte[] second) throws IOException {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(material, start, 16, "HmacSHA256"));
            mac.update(first);
            return mac.doFinal(second);
        } catch (GeneralSecurityException error) {
            throw new IOException("设备认证服务不可用", error);
        }
    }

    byte[] proof(byte[] phoneRandom, byte[] watchRandom) throws IOException {
        return sign(16, phoneRandom, watchRandom);
    }

    byte[] companion(byte[] info) throws IOException {
        byte[] nonce = Arrays.copyOfRange(material, 36, 48);
        CCMModeCipher ccm = CCMBlockCipher.newInstance(AESEngine.newInstance());
        ccm.init(true, new AEADParameters(new KeyParameter(material, 16, 16), 32, nonce));
        byte[] result = new byte[ccm.getOutputSize(info.length)];
        int offset = ccm.processBytes(info, 0, info.length, result, 0);
        try {
            ccm.doFinal(result, offset);
            return result;
        } catch (InvalidCipherTextException error) {
            throw new IOException("无法生成设备确认消息", error);
        }
    }

    // Mi Wear v2 specifies a separate directional key and initial counter per side.
    byte[] control(boolean outgoing, byte[] data) throws IOException {
        int start = outgoing ? 16 : 0;
        try {
            Cipher cipher = Cipher.getInstance("AES/CTR/NoPadding");
            cipher.init(outgoing ? Cipher.ENCRYPT_MODE : Cipher.DECRYPT_MODE,
                    new SecretKeySpec(material, start, 16, "AES"), new IvParameterSpec(material, start, 16));
            return cipher.doFinal(data);
        } catch (GeneralSecurityException error) {
            throw new IOException("无法处理手表控制消息", error);
        }
    }

    @Override public void close() { Arrays.fill(material, (byte)0); }
}

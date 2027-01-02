package com.antonvanke.switchly;

import android.content.Context;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.AtomicFile;
import java.io.DataInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.BufferOverflowException;
import java.nio.ByteBuffer;
import java.security.GeneralSecurityException;
import java.security.Key;
import java.security.KeyStore;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

final class S3Vault {
    // The format and alias are independent of the app's version number.
    private static final byte[] HEADER = {'S', '3', 'V', 1};
    private static final int IV_BYTES = 12, TAG_BYTES = 16;
    private static final int PREFIX = HEADER.length + IV_BYTES;
    private static final int MAX_OWNER = 256, MAX_PLAIN = 32768;
    private static final int MAX_FILE = MAX_PLAIN + PREFIX + TAG_BYTES;
    private static final String CIPHER = "AES/GCM/NoPadding";
    private static final String INVALID = "本机手表授权已损坏或失效，请清除后重新同步";

    interface Storage {
        boolean exists();
        byte[] read() throws IOException;
        void write(byte[] sealed) throws IOException;
        void deleteFile() throws IOException;
        SecretKey key(boolean create) throws GeneralSecurityException, IOException;
        void deleteKey() throws GeneralSecurityException, IOException;
    }

    private final Storage store;

    S3Vault(Context app) { this(new AndroidStorage(app.getNoBackupFilesDir())); }

    S3Vault(Storage store) { this.store = store; }

    synchronized boolean exists() { return store.exists(); }

    synchronized S3DeviceList load() throws IOException {
        if (!exists()) return S3DeviceList.empty();
        byte[] plain = decrypt();
        try {
            ByteBuffer data = ByteBuffer.wrap(plain);
            readOwner(data, null);
            return S3DeviceList.readAuthorized(data);
        } finally {
            Arrays.fill(plain, (byte) 0);
        }
    }

    synchronized boolean belongsTo(String owner) throws IOException {
        if (!exists()) return true;
        byte[] plain = decrypt();
        try {
            ByteBuffer data = ByteBuffer.wrap(plain);
            boolean matches = readOwner(data, owner);
            S3DeviceList.readAuthorized(data).close();
            return matches;
        } finally {
            Arrays.fill(plain, (byte) 0);
        }
    }

    // Compare directly in the decrypted buffer, without creating a String for the saved owner.
    private static boolean readOwner(ByteBuffer data, String owner) throws IOException {
        if (data.remaining() < 2) throw new IOException(INVALID);
        int count = data.getShort() & 0xffff;
        if (count == 0 || count > MAX_OWNER || data.remaining() < 2 * count + 2) throw new IOException(INVALID);
        boolean matches = owner != null && owner.length() == count;
        for (int i = 0; i < count; i++) {
            char value = data.getChar();
            if (matches && value != owner.charAt(i)) matches = false;
        }
        return matches;
    }

    synchronized void save(String owner, S3DeviceList devices) throws IOException {
        if (owner == null || owner.length() > MAX_OWNER || owner.trim().isEmpty())
            throw new IOException("缺少有效的小米账号标识");
        if (devices == null) throw new IOException("没有可保存的手表授权");
        boolean create = !exists();
        if (!create && !belongsTo(owner)) throw new IOException("请先清除其他小米账号的手表授权");

        ByteBuffer plain = ByteBuffer.allocate(MAX_PLAIN);
        byte[] sealed;
        try {
            plain.putShort((short) owner.length());
            for (int i = 0; i < owner.length(); i++) plain.putChar(owner.charAt(i));
            devices.writeAuthorized(plain);
            Cipher cipher = Cipher.getInstance(CIPHER);
            cipher.init(Cipher.ENCRYPT_MODE, store.key(create));
            byte[] iv = cipher.getIV();
            if (iv == null || iv.length != IV_BYTES) throw new GeneralSecurityException();
            cipher.updateAAD(HEADER);
            sealed = new byte[PREFIX + plain.position() + TAG_BYTES];
            System.arraycopy(HEADER, 0, sealed, 0, HEADER.length);
            System.arraycopy(iv, 0, sealed, HEADER.length, IV_BYTES);
            int size = cipher.doFinal(plain.array(), 0, plain.position(), sealed, PREFIX);
            if (size != sealed.length - PREFIX) throw new GeneralSecurityException();
        } catch (BufferOverflowException e) {
            throw new IOException("手表授权列表过大");
        } catch (GeneralSecurityException | RuntimeException e) {
            throw new IOException("本机无法加密手表授权，请清除本机授权后重试");
        } finally {
            Arrays.fill(plain.array(), (byte) 0);
        }
        try {
            store.write(sealed);
        } catch (IOException | RuntimeException e) {
            throw new IOException("未能保存本机手表授权");
        }
    }

    private byte[] decrypt() throws IOException {
        try {
            byte[] sealed = store.read();
            if (sealed.length <= PREFIX + TAG_BYTES || sealed.length > MAX_FILE) throw new IOException(INVALID);
            for (int i = 0; i < HEADER.length; i++)
                if (sealed[i] != HEADER[i]) throw new IOException(INVALID);
            Cipher cipher = Cipher.getInstance(CIPHER);
            cipher.init(Cipher.DECRYPT_MODE, store.key(false),
                    new GCMParameterSpec(TAG_BYTES * 8, sealed, HEADER.length, IV_BYTES));
            cipher.updateAAD(HEADER);
            return cipher.doFinal(sealed, PREFIX, sealed.length - PREFIX);
        } catch (GeneralSecurityException | IOException | RuntimeException e) {
            throw new IOException(INVALID);
        }
    }

    synchronized void clear() throws IOException {
        boolean failed = false;
        try { store.deleteFile(); }
        catch (IOException | RuntimeException e) { failed = true; }
        try { store.deleteKey(); }
        catch (GeneralSecurityException | IOException | RuntimeException e) { failed = true; }
        if (failed) throw new IOException("未能清除本机手表授权，请重试");
    }

    private static final class AndroidStorage implements Storage {
        private static final String KEYSTORE = "AndroidKeyStore";
        private static final String ALIAS = "com.antonvanke.switchly.s3.vault.v1";
        private final AtomicFile file;
        private final File backup;

        AndroidStorage(File directory) {
            if (directory == null) throw new IllegalStateException("本机应用存储不可用");
            File base = new File(directory, "switchly-s3.vault");
            file = new AtomicFile(base);
            // Older AtomicFile implementations restore this file in openRead().
            backup = new File(directory, base.getName() + ".bak");
        }

        @Override public boolean exists() {
            return file.getBaseFile().exists() || backup.exists();
        }

        @Override public byte[] read() throws IOException {
            try (FileInputStream fileInput = file.openRead()) {
                long size = fileInput.getChannel().size();
                if (size <= 0 || size > MAX_FILE) throw new IOException(INVALID);
                byte[] sealed = new byte[(int) size];
                DataInputStream input = new DataInputStream(fileInput);
                input.readFully(sealed);
                if (input.read() != -1) throw new IOException(INVALID);
                return sealed;
            }
        }

        @Override public void write(byte[] sealed) throws IOException {
            FileOutputStream stream = file.startWrite();
            try {
                stream.write(sealed);
                stream.getFD().sync();
                file.finishWrite(stream);
            } catch (IOException | RuntimeException e) {
                file.failWrite(stream);
                throw new IOException("未能保存本机手表授权");
            }
            // AtomicFile.finishWrite has no return value on a failed rename.
            if (!Arrays.equals(read(), sealed)) throw new IOException("未能保存本机手表授权");
        }

        @Override public void deleteFile() throws IOException {
            file.delete();
            if (exists()) throw new IOException();
        }

        private static KeyStore open() throws GeneralSecurityException, IOException {
            KeyStore store = KeyStore.getInstance(KEYSTORE);
            store.load(null);
            return store;
        }

        @Override public SecretKey key(boolean create) throws GeneralSecurityException, IOException {
            KeyStore keys = open();
            Key key = keys.getKey(ALIAS, null);
            if (key instanceof SecretKey) return (SecretKey) key;
            if (!create || keys.containsAlias(ALIAS)) throw new GeneralSecurityException();
            KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE);
            generator.init(new KeyGenParameterSpec.Builder(ALIAS,
                    KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                    .setKeySize(256)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setRandomizedEncryptionRequired(true)
                    .build());
            return generator.generateKey();
        }

        @Override public void deleteKey() throws GeneralSecurityException, IOException {
            KeyStore keys = open();
            keys.deleteEntry(ALIAS);
            if (keys.containsAlias(ALIAS)) throw new GeneralSecurityException();
        }
    }
}

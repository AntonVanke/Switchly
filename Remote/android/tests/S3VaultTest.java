package com.antonvanke.switchly;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import org.json.JSONArray;
import org.json.JSONObject;

public final class S3VaultTest {
    private static final String OWNER = "synthetic-owner-甲";
    private static final String OTHER = "synthetic-owner-乙";
    private static final String ADDRESS = "02:10:20:30:40:50";
    private static final String NAME = "小米手表 S3 蓝牙版";

    private static final class Memory implements S3Vault.Storage {
        byte[] sealed;
        SecretKey current;
        boolean rejectWrite, rejectDeleteFile, rejectDeleteKey;
        int writes, generations;

        @Override public boolean exists() { return sealed != null; }
        @Override public byte[] read() { return sealed.clone(); }
        @Override public void write(byte[] bytes) throws IOException {
            if (rejectWrite) throw new IOException();
            sealed = bytes.clone();
            writes++;
        }

        @Override public SecretKey key(boolean create) throws GeneralSecurityException {
            if (current == null && create) {
                KeyGenerator generator = KeyGenerator.getInstance("AES");
                generator.init(256);
                current = generator.generateKey();
                generations++;
            }
            if (current == null) throw new GeneralSecurityException();
            return current;
        }

        @Override public void deleteFile() throws IOException {
            if (rejectDeleteFile) throw new IOException();
            sealed = null;
        }

        @Override public void deleteKey() throws GeneralSecurityException {
            if (rejectDeleteKey) throw new GeneralSecurityException();
            current = null;
        }
    }

    private interface Operation { void run() throws IOException; }

    private static void rejected(Operation operation) {
        try {
            operation.run();
            throw new AssertionError("Operation unexpectedly succeeded");
        } catch (IOException expected) {
            assert expected.getMessage() != null && !expected.getMessage().contains(OWNER);
        }
    }

    private static S3DeviceList watches(boolean authorized) throws IOException {
        JSONObject detail = new JSONObject().put("mac", ADDRESS);
        if (authorized) detail.put("encrypt_key", "ab".repeat(16));
        JSONArray list = new JSONArray().put(new JSONObject().put("name", NAME).put("model", "M2313W1")
                .put("detail", detail).put("status", 1))
                .put(new JSONObject().put("name", NAME)
                        .put("detail", new JSONObject().put("mac", "02:00:00:00:FE:00")));
        return S3DeviceList.parse(new JSONObject().put("code", 0).put("result", new JSONObject().put("list", list)));
    }

    private static void verify(S3Vault vault) throws IOException {
        try (S3DeviceList recovered = vault.load()) {
            assert recovered.entries().size() == 1;
            S3DeviceList.Entry watch = recovered.entries().get(0);
            assert watch.name.equals(NAME) && watch.address.equals(ADDRESS) && watch.authorized();
            byte[] material = watch.takeKey();
            try {
                assert material.length == 16;
                for (byte b : material) assert b == (byte) 0xab;
                assert !watch.authorized() && watch.takeKey() == null;
            } finally {
                Arrays.fill(material, (byte) 0);
            }
        }
    }

    private static void roundTrip() throws IOException {
        Memory store = new Memory();
        S3Vault vault = new S3Vault(store);
        assert !vault.exists() && vault.belongsTo(OWNER);
        try (S3DeviceList empty = vault.load()) {
            assert empty.entries().isEmpty();
            rejected(() -> vault.save(OWNER, empty));
            assert store.generations == 0;
        }
        try (S3DeviceList original = watches(true)) {
            vault.save(OWNER, original);
            assert original.entries().get(0).authorized();
            assert vault.exists() && vault.belongsTo(OWNER) && !vault.belongsTo(OTHER);
            assert !vault.belongsTo(OWNER + " ") && !vault.belongsTo(null);
            verify(vault);
            byte[] first = store.read();
            String ascii = new String(first, StandardCharsets.ISO_8859_1);
            assert !ascii.contains(ADDRESS);
            assert !ascii.contains(new String(OWNER.getBytes(StandardCharsets.UTF_16BE), StandardCharsets.ISO_8859_1));
            assert !ascii.contains(new String(NAME.getBytes(StandardCharsets.UTF_16BE), StandardCharsets.ISO_8859_1));
            vault.save(OWNER, original);
            assert !Arrays.equals(first, store.sealed);
            assert store.writes == 2 && store.generations == 1;
            byte[] material = original.entries().get(0).takeKey();
            try {
                assert material.length == 16;
                rejected(() -> vault.save(OWNER, original));
            } finally {
                Arrays.fill(material, (byte) 0);
            }
        }
        verify(new S3Vault(store));
        vault.clear();
        vault.clear();
        assert !vault.exists() && store.current == null;
        try (S3DeviceList next = watches(true)) {
            vault.save(OTHER, next);
            assert vault.belongsTo(OTHER) && !vault.belongsTo(OWNER);
            assert store.generations == 2;
        }
        vault.clear();
    }

    private static void preservation() throws IOException {
        Memory store = new Memory();
        S3Vault vault = new S3Vault(store);
        try (S3DeviceList list = watches(true); S3DeviceList unauthorized = watches(false)) {
            vault.save(OWNER, list);
            byte[] original = store.read();
            rejected(() -> vault.save(OTHER, list));
            rejected(() -> vault.save(null, list));
            rejected(() -> vault.save("", list));
            rejected(() -> vault.save(OWNER, unauthorized));
            rejected(() -> vault.save(OWNER, null));
            store.rejectWrite = true;
            rejected(() -> vault.save(OWNER, list));
            assert list.entries().get(0).authorized();
            assert Arrays.equals(original, store.sealed) && store.writes == 1;
            verify(vault);
        }
        vault.clear();
    }

    private static void damaged() throws IOException {
        Memory store = new Memory();
        S3Vault vault = new S3Vault(store);
        try (S3DeviceList list = watches(true)) {
            vault.save(OWNER, list);
            byte[] file = store.read();
            for (int index : new int[]{0, 3, 6, file.length / 2, file.length - 1}) {
                store.sealed = file.clone();
                store.sealed[index] ^= 1;
                rejected(vault::load);
                rejected(() -> vault.belongsTo(OWNER));
                rejected(() -> vault.save(OWNER, list));
                assert store.writes == 1;
            }
            for (int size : new int[]{0, 16, file.length - 1, file.length + 1, 65536}) {
                store.sealed = Arrays.copyOf(file, size);
                rejected(vault::load);
            }
            vault.clear();
            assert !vault.exists() && store.current == null;
            vault.save(OWNER, list);
            store.current = null;
            rejected(vault::load);
            rejected(() -> vault.save(OWNER, list));
            assert store.current == null;
            vault.clear();
            vault.save(OWNER, list);
            store.sealed = file;
            rejected(vault::load);
            vault.clear();
        }
    }

    private static void partialCleanup() throws IOException {
        Memory store = new Memory();
        S3Vault vault = new S3Vault(store);
        try (S3DeviceList list = watches(true)) {
            vault.save(OWNER, list);
            store.rejectDeleteFile = true;
            rejected(vault::clear);
            assert store.current == null && vault.exists();
            store.rejectDeleteFile = false;
            vault.clear();
            vault.save(OWNER, list);
            store.rejectDeleteKey = true;
            rejected(vault::clear);
            assert store.current != null && !vault.exists();
            store.rejectDeleteKey = false;
            vault.clear();
            assert store.current == null;
        }
    }

    public static void main(String[] args) throws IOException {
        if (!S3VaultTest.class.desiredAssertionStatus()) throw new AssertionError("Enable -ea");
        roundTrip();
        preservation();
        damaged();
        partialCleanup();
        System.out.println("S3Vault tests passed");
    }
}

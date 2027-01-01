package com.antonvanke.switchly.watch;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;
import org.json.JSONException;
import org.json.JSONObject;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

final class WatchVault {
    private static final String ALIAS = "switchly.watch.storage.v1";
    private final SharedPreferences preferences;
    private SecretKey key;

    WatchVault(Context context) {
        preferences = context.getSharedPreferences("watch", Context.MODE_PRIVATE);
    }

    private SecretKey key() throws GeneralSecurityException, IOException {
        if (key != null) return key;
        KeyStore store = KeyStore.getInstance("AndroidKeyStore");
        store.load(null);
        key = (SecretKey)store.getKey(ALIAS,null);
        if (key == null) {
            KeyGenerator generator = KeyGenerator.getInstance("AES","AndroidKeyStore");
            generator.init(new KeyGenParameterSpec.Builder(ALIAS,KeyProperties.PURPOSE_ENCRYPT|KeyProperties.PURPOSE_DECRYPT)
                    .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build());
            key = generator.generateKey();
        }
        return key;
    }

    JSONObject read(String name) throws GeneralSecurityException, IOException, JSONException {
        String value = preferences.getString(name,null);
        if (value == null) return null;
        byte[] data = Base64.decode(value,Base64.NO_WRAP);
        if (data.length < 28) throw new GeneralSecurityException();
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE,key(),new GCMParameterSpec(128,data,0,12));
        cipher.updateAAD(name.getBytes(StandardCharsets.UTF_8));
        return new JSONObject(new String(cipher.doFinal(data,12,data.length-12),StandardCharsets.UTF_8));
    }

    boolean write(String name, JSONObject value) {
        if (value == null) return preferences.edit().remove(name).commit();
        try {
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE,key());
            cipher.updateAAD(name.getBytes(StandardCharsets.UTF_8));
            byte[] sealed = cipher.doFinal(value.toString().getBytes(StandardCharsets.UTF_8));
            byte[] bytes = ByteBuffer.allocate(12 + sealed.length).put(cipher.getIV()).put(sealed).array();
            return preferences.edit().putString(name,Base64.encodeToString(bytes,Base64.NO_WRAP)).commit();
        } catch (GeneralSecurityException | IOException | RuntimeException e) { return false; }
    }

    void clear() {
        preferences.edit().clear().commit();
        key = null;
        try {
            KeyStore store = KeyStore.getInstance("AndroidKeyStore");
            store.load(null);
            store.deleteEntry(ALIAS);
        } catch (GeneralSecurityException | IOException ignored) {}
    }
}

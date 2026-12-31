package dev.pokyu.sosoremote;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;

import org.json.JSONObject;

import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.util.Base64;
import java.util.UUID;

import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** Passwords are never persisted. The installation UUID is scoped to this app. */
final class AccountStore {
    private static final String ALIAS = "SoSoRemote.login.v1";
    private final SharedPreferences prefs;
    static final class Login {
        final String user, token;
        final UUID device;
        Login(String user, String token, String id) {
            if (!token.matches("[a-zA-Z0-9_-]{43}")) throw new IllegalArgumentException("Token");
            this.user = user;
            this.token = token;
            this.device = UUID.fromString(id);
        }
    }

    AccountStore(Context context) { prefs = context.getSharedPreferences("device",Context.MODE_PRIVATE); }

    String installation() {
        String id = prefs.getString("installation",null);
        if (id != null) return id;
        id = UUID.randomUUID().toString();
        prefs.edit().putString("installation",id).apply();
        return id;
    }
    private static SecretKey key() throws Exception {
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        if (ks.containsAlias(ALIAS)) return (SecretKey)ks.getKey(ALIAS,null);
        KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore");
        generator.init(new KeyGenParameterSpec.Builder(ALIAS,KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build());
        return generator.generateKey();
    }
    void save(Login login) throws Exception {
        byte[] body = new JSONObject().put("user",login.user).put("token",login.token).put("device",login.device.toString())
                .toString().getBytes(StandardCharsets.UTF_8);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE,key());
        byte[] sealed = cipher.doFinal(body);
        byte[] data = ByteBuffer.allocate(12 + sealed.length).put(cipher.getIV()).put(sealed).array();
        prefs.edit().putString("session",Base64.getEncoder().encodeToString(data)).apply();
    }
    Login read() {
        String encoded = prefs.getString("session",null);
        if (encoded == null) return null;
        try {
            byte[] data = Base64.getDecoder().decode(encoded);
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE,key(),new GCMParameterSpec(128,data,0,12));
            JSONObject fields = new JSONObject(new String(cipher.doFinal(data,12,data.length-12),StandardCharsets.UTF_8));
            return new Login(fields.getString("user"),fields.getString("token"),fields.getString("device"));
        } catch (Exception invalid) { clear(); return null; }
    }
    void clear() { prefs.edit().remove("session").apply(); }
}

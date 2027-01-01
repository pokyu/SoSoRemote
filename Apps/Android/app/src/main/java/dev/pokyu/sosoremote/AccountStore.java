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
    private static String seal(JSONObject document, String scope) throws Exception {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE,key());
        if (scope != null) cipher.updateAAD(scope.getBytes(StandardCharsets.UTF_8));
        byte[] sealed = cipher.doFinal(document.toString().getBytes(StandardCharsets.UTF_8));
        byte[] data = ByteBuffer.allocate(12 + sealed.length).put(cipher.getIV()).put(sealed).array();
        return Base64.getEncoder().encodeToString(data);
    }
    private static JSONObject open(String encoded,String scope) throws Exception {
        byte[] data = Base64.getDecoder().decode(encoded);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE,key(),new GCMParameterSpec(128,data,0,12));
        if (scope != null) cipher.updateAAD(scope.getBytes(StandardCharsets.UTF_8));
        return new JSONObject(new String(cipher.doFinal(data,12,data.length-12),StandardCharsets.UTF_8));
    }
    synchronized void save(Login login) throws Exception {
        JSONObject document = new JSONObject().put("user",login.user).put("token",login.token)
                .put("device",login.device.toString());
        prefs.edit().remove("desktop").putString("session",seal(document,null)).apply();
    }
    synchronized Login read() {
        String encoded = prefs.getString("session",null);
        if (encoded == null) return null;
        try {
            JSONObject fields = open(encoded,null);
            return new Login(fields.getString("user"),fields.getString("token"),fields.getString("device"));
        } catch (Exception invalid) { clear(); return null; }
    }

    // Keep the pre-upgrade session readable. The desktop identity is separate,
    // authenticated for exactly this account and directory device registration.
    private String scope(Login login,UUID account) throws Exception {
        Login current = read();
        if (current == null || !current.device.equals(login.device) || !current.token.equals(login.token))
            throw new java.security.GeneralSecurityException("Account changed");
        return "SoSoRemote.desktop.v1/"+account+"/"+login.device;
    }

    synchronized byte[] desktopSeed(Login login,UUID account) throws Exception {
        String scope = scope(login,account);
        String sealed = prefs.getString("desktop",null);
        if (sealed == null) {
            byte[] seed = new byte[32];
            new java.security.SecureRandom().nextBytes(seed);
            JSONObject doc = new JSONObject().put("seed",Base64.getEncoder().encodeToString(seed));
            saveDesktop(doc,scope);
            return seed;
        }
        byte[] result = Base64.getDecoder().decode(open(sealed,scope).getString("seed"));
        if (result.length != 32) throw new java.security.GeneralSecurityException("Invalid identity");
        return result;
    }

    synchronized void checkPeer(Login login,UUID account,UUID host,byte[] peer,boolean authenticated) throws Exception {
        String scope = scope(login,account);
        JSONObject doc = open(prefs.getString("desktop",""),scope);
        String field = host.toString(), encoded = Base64.getEncoder().encodeToString(peer);
        if (peer.length != 32 || host.equals(login.device) ||
                (doc.has(field) && !encoded.equals(doc.getString(field))))
            throw new java.security.GeneralSecurityException("Mac identity changed");
        if (authenticated && !doc.has(field)) saveDesktop(doc.put(field,encoded),scope);
    }

    private void saveDesktop(JSONObject doc,String scope) throws Exception {
        if (!prefs.edit().putString("desktop",seal(doc,scope)).commit())
            throw new java.io.IOException("Cannot save device identity");
    }

    synchronized void clear() { prefs.edit().remove("desktop").remove("session").apply(); }
}

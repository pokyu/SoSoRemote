package dev.pokyu.sosoremote;

import java.math.BigInteger;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.interfaces.ECPublicKey;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.ECPoint;
import java.security.spec.ECPublicKeySpec;
import java.util.Arrays;
import java.util.Base64;
import java.util.UUID;

import javax.crypto.Cipher;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** Per-invitation key agreement. No device keys or session material on disk. */
final class AssistCipher {
    static final int FRAME_LIMIT = 512 * 1024;
    static final int INPUT_LIMIT = 2048;
    static final int HEADER = 44;
    private static final long MAX_SEQUENCE = (1L << 53) - 1;
    private final byte[] session;
    private final SecretKeySpec frames;
    private final SecretKeySpec gestures;
    final DatagramKeys datagrams;
    private final boolean isHost;
    private final boolean allowControl;
    private long sent;
    private long received;

    static final class Offer {
        private final KeyPair pair;
        Offer() throws GeneralSecurityException {
            KeyPairGenerator generator = KeyPairGenerator.getInstance("EC");
            generator.initialize(new ECGenParameterSpec("secp256r1"));
            pair = generator.generateKeyPair();
        }
        String publicKey() {
            ECPoint point = ((ECPublicKey)pair.getPublic()).getW();
            byte[] result = new byte[65];
            result[0] = 4;
            coordinate(point.getAffineX(), result, 1);
            coordinate(point.getAffineY(), result, 33);
            return Base64.getEncoder().encodeToString(result);
        }
        private static void coordinate(BigInteger n, byte[] out, int offset) {
            byte[] data = n.toByteArray();
            int length = Math.min(32, data.length);
            System.arraycopy(data, data.length - length, out, offset + 32 - length, length);
        }
        private byte[] agree(String peer) throws GeneralSecurityException {
            byte[] raw;
            try { raw = Base64.getDecoder().decode(peer); }
            catch (IllegalArgumentException e) { throw new GeneralSecurityException("Public key"); }
            if (raw.length != 65 || raw[0] != 4) throw new GeneralSecurityException("Point");
            ECPoint point = new ECPoint(new BigInteger(1, Arrays.copyOfRange(raw, 1, 33)),
                    new BigInteger(1, Arrays.copyOfRange(raw, 33, 65)));
            ECPublicKeySpec spec = new ECPublicKeySpec(point, ((ECPublicKey)pair.getPublic()).getParams());
            KeyAgreement agreement = KeyAgreement.getInstance("ECDH");
            agreement.init(pair.getPrivate());
            agreement.doPhase(KeyFactory.getInstance("EC").generatePublic(spec), true);
            return agreement.generateSecret();
        }
    }

    AssistCipher(Offer local, String peer, UUID id, UUID viewer, UUID host, String mode, boolean isHost)
            throws GeneralSecurityException {
        if (viewer.equals(host) || !("control".equals(mode) || "view".equals(mode)))
            throw new GeneralSecurityException("Session");
        this.session = id.toString().getBytes(StandardCharsets.US_ASCII);
        this.allowControl = "control".equals(mode);
        this.isHost = isHost;
        String context = "SoSoRemote/assist/v1|" + viewer + "|" + host + "|" + mode + "|";
        byte[] secret = local.agree(peer);
        try {
            // RFC 5869, HMAC-SHA256, one 32-byte output block per direction.
            Mac extract = Mac.getInstance("HmacSHA256");
            extract.init(new SecretKeySpec(session, "HmacSHA256"));
            byte[] prk = extract.doFinal(secret);
            try {
                String send = isHost ? "host" : "viewer", receive = isHost ? "viewer" : "host";
                datagrams = new DatagramKeys(expand(prk,context+"hint-"+send),expand(prk,context+"hint-"+receive),
                        expand(prk,context+"mac-"+send),expand(prk,context+"mac-"+receive));
                frames = expand(prk, context + "frame");
                gestures = allowControl ? expand(prk, context + "touch") : null;
            } finally { Arrays.fill(prk, (byte)0); }
        } finally { Arrays.fill(secret, (byte)0); }
    }

    private static SecretKeySpec expand(byte[] prk, String info) throws GeneralSecurityException {
        Mac expand = Mac.getInstance("HmacSHA256");
        expand.init(new SecretKeySpec(prk, "HmacSHA256"));
        expand.update(info.getBytes(StandardCharsets.UTF_8));
        expand.update((byte)1);
        return new SecretKeySpec(expand.doFinal(), "AES");
    }
    private Cipher cipher(int mode, boolean frame, long sequence) throws GeneralSecurityException {
        if (!frame && !allowControl) throw new GeneralSecurityException("View only");
        byte[] iv = ByteBuffer.allocate(12).putInt(0).putLong(sequence).array();
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(mode, frame ? frames : gestures, new GCMParameterSpec(128, iv));
        return cipher;
    }
    synchronized byte[] seal(byte[] body) throws GeneralSecurityException {
        if (body.length == 0 || body.length > (isHost ? FRAME_LIMIT : INPUT_LIMIT) - HEADER - 16
                || sent >= MAX_SEQUENCE) throw new GeneralSecurityException("Record");
        byte[] out = new byte[HEADER + body.length + 16];
        long n = ++sent;
        ByteBuffer.wrap(out).put(session).putLong(n);
        Cipher cipher = cipher(Cipher.ENCRYPT_MODE, isHost, n);
        cipher.updateAAD(out, 0, HEADER);
        cipher.doFinal(body, 0, body.length, out, HEADER);
        return out;
    }
    synchronized byte[] open(byte[] packet) throws GeneralSecurityException {
        if (packet.length <= HEADER+16 || packet.length > (isHost ? INPUT_LIMIT : FRAME_LIMIT))
            throw new GeneralSecurityException("Size");
        for (int i=0; i<session.length; ++i) if (packet[i] != session[i]) throw new GeneralSecurityException("Session");
        long n = sequence(packet);
        if (n <= received || n > MAX_SEQUENCE) throw new GeneralSecurityException("Sequence");
        Cipher cipher = cipher(Cipher.DECRYPT_MODE, !isHost, n);
        cipher.updateAAD(packet, 0, HEADER);
        byte[] result = cipher.doFinal(packet, HEADER, packet.length - HEADER);
        received = n;
        return result;
    }
    static final class DatagramKeys {
        private final SecretKeySpec offerOut,offerIn;
        private final SecretKeySpec sign,verify;

        DatagramKeys(SecretKeySpec out,SecretKeySpec in,SecretKeySpec signing,SecretKeySpec checking) {
            offerOut = out;
            offerIn = in;
            sign = new SecretKeySpec(signing.getEncoded(),"HmacSHA256");
            verify = new SecretKeySpec(checking.getEncoded(),"HmacSHA256");
        }
        String sealHint(byte[] endpoint) throws GeneralSecurityException {
            if (endpoint.length != 6) throw new GeneralSecurityException("Address");
            Cipher box = Cipher.getInstance("AES/GCM/NoPadding");
            box.init(Cipher.ENCRYPT_MODE,offerOut);
            byte[] iv = box.getIV();
            if (iv.length != 12) throw new GeneralSecurityException("IV length");
            return Base64.getEncoder().encodeToString(ByteBuffer.allocate(34).put(iv).put(box.doFinal(endpoint)).array());
        }
        byte[] openHint(String hint) throws GeneralSecurityException {
            byte[] bytes = Base64.getDecoder().decode(hint);
            if (bytes.length != 34) throw new GeneralSecurityException("Address");
            Cipher box = Cipher.getInstance("AES/GCM/NoPadding");
            box.init(Cipher.DECRYPT_MODE,offerIn,new GCMParameterSpec(128,bytes,0,12));
            return box.doFinal(bytes,12,22);
        }
        // Only the path metadata is authenticated here. The complete record
        // remains encrypted and authenticated by the regular session cipher.
        byte[] sign(byte[] data) throws GeneralSecurityException {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(sign);
            byte[] out = Arrays.copyOf(data,data.length+32);
            System.arraycopy(mac.doFinal(data),0,out,data.length,32);
            return out;
        }
        boolean verified(byte[] data,int length) throws GeneralSecurityException {
            if (length < 32 || length > data.length) return false;
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(verify);
            mac.update(data,0,length-32);
            return java.security.MessageDigest.isEqual(mac.doFinal(),Arrays.copyOfRange(data,length-32,length));
        }
    }
    static long sequence(byte[] packet) { return ByteBuffer.wrap(packet, 36, 8).getLong(); }
}

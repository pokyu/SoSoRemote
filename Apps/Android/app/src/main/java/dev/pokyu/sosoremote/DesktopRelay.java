package dev.pokyu.sosoremote;

import org.bouncycastle.crypto.InvalidCipherTextException;
import org.bouncycastle.crypto.digests.SHA256Digest;
import org.bouncycastle.crypto.generators.HKDFBytesGenerator;
import org.bouncycastle.crypto.modes.ChaCha20Poly1305;
import org.bouncycastle.crypto.params.AEADParameters;
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters;
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters;
import org.bouncycastle.crypto.params.HKDFParameters;
import org.bouncycastle.crypto.params.KeyParameter;
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters;
import org.bouncycastle.crypto.params.X25519PublicKeyParameters;
import org.bouncycastle.crypto.signers.Ed25519Signer;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.Locale;
import java.util.UUID;

/** Controller side of SecureRelay.swift. Exactly one reader and serialized writes. */
final class DesktopRelay {
    private static final byte[] READY = "SoSoRemote ready v1".getBytes(StandardCharsets.US_ASCII);
    private final DesktopSocket socket;
    private final byte[] outbound, inbound;
    private long sent, received;

    record Grant(UUID account, UUID relay, UUID generation, UUID host, UUID viewer) {
        String context() {
            String ids = account + "/" + relay + "/" + generation + "/" + host + "/" + viewer;
            return "SoSoRemote/1/"+ids.toUpperCase(Locale.ROOT);
        }
    }

    DesktopRelay(DesktopSocket socket, byte[] outbound, byte[] inbound) {
        this.socket = socket;
        this.outbound = outbound;
        this.inbound = inbound;
    }

    static byte[] publicKey(byte[] seed) {
        return new Ed25519PrivateKeyParameters(seed,0).generatePublicKey().getEncoded();
    }

    static DesktopRelay authenticate(DesktopSocket socket, Grant grant, byte[] seed, byte[] peer)
            throws IOException, GeneralSecurityException {
        byte[] me = publicKey(seed);
        if (seed.length != 32 || peer.length != 32 || MessageDigest.isEqual(me,peer))
            throw new GeneralSecurityException("Invalid peer");
        var ephemeral = new X25519PrivateKeyParameters(new SecureRandom());
        byte[] own = ephemeral.generatePublicKey().getEncoded();
        socket.write(own);
        byte[] remote = socket.read(32);
        byte[] context = grant.context().getBytes(StandardCharsets.US_ASCII);
        byte[] transcript = ByteBuffer.allocate(context.length+128).put(context)
                .put(peer).put(me).put(remote).put(own).array();
        var signer = new Ed25519Signer();
        signer.init(true,new Ed25519PrivateKeyParameters(seed,0));
        signer.update(transcript,0,transcript.length);
        signer.update((byte)1);
        socket.write(signer.generateSignature());
        signer.init(false,new Ed25519PublicKeyParameters(peer,0));
        signer.update(transcript,0,transcript.length);
        signer.update((byte)0);
        if (!signer.verifySignature(socket.read(64))) throw new GeneralSecurityException("Unknown Mac");
        byte[] shared = new byte[32];
        try {
            ephemeral.generateSecret(new X25519PublicKeyParameters(remote,0),shared,0);
            byte[] salt = MessageDigest.getInstance("SHA-256").digest(transcript);
            DesktopRelay result = new DesktopRelay(socket,derive(shared,salt,"viewer-to-host"),
                    derive(shared,salt,"host-to-viewer"));
            result.write(READY);
            if (!Arrays.equals(READY,result.read())) throw new IOException("Invalid confirmation");
            return result;
        } finally {
            Arrays.fill(shared,(byte)0);
        }
    }

    private static byte[] derive(byte[] shared,byte[] salt,String direction) {
        var generator = new HKDFBytesGenerator(new SHA256Digest());
        generator.init(new HKDFParameters(shared,salt,direction.getBytes(StandardCharsets.US_ASCII)));
        byte[] key = new byte[32];
        generator.generateBytes(key,0,key.length);
        return key;
    }

    static byte[] crypt(boolean encrypt, byte[] key, byte[] nonce, byte[] header, byte[] value)
            throws IOException {
        ChaCha20Poly1305 box = new ChaCha20Poly1305();
        box.init(encrypt,new AEADParameters(new KeyParameter(key),128,nonce,header));
        byte[] result = new byte[box.getOutputSize(value.length)];
        try {
            int n = box.processBytes(value,0,value.length,result,0);
            if (n+box.doFinal(result,n) != result.length) throw new IOException("Invalid record");
        } catch (InvalidCipherTextException error) { throw new IOException("Cannot authenticate record",error); }
        return result;
    }

    private static byte[] nonce(long index) throws IOException {
        if (index < 0) throw new IOException("End of session");
        return ByteBuffer.allocate(12).putInt(0).putLong(index).array();
    }

    byte[] seal(byte[] body) throws IOException {
        if (body.length > 65536) throw new IOException("Oversized desktop event");
        byte[] header = ByteBuffer.allocate(4).putInt(body.length).array();
        byte[] payload = crypt(true,outbound,nonce(sent++),header,body);
        return ByteBuffer.allocate(4+payload.length).put(header).put(payload).array();
    }

    synchronized void write(byte[] bytes) throws IOException { socket.write(seal(bytes)); }

    byte[] read() throws IOException {
        for (;;) {
            byte[] header = socket.read(4);
            int n = ByteBuffer.wrap(header).getInt();
            if (n < 0 || n > 65536) throw new IOException("Invalid desktop record length");
            byte[] payload = socket.read(n+16);
            byte[] body = crypt(false,inbound,nonce(received++),header,payload);
            if (body.length != 0) return body;
        }
    }
}

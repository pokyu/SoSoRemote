package dev.pokyu.sosoremote;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import java.util.Base64;
import java.util.UUID;

/** Interoperability fixture. Each side generates its own fresh offer. */
public class Peer {
    public static void main(String[] args) throws Exception {
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in,StandardCharsets.US_ASCII));
        for (String mode : new String[]{"control","view"}) {
            boolean host = mode.equals("control");
            String[] request = in.readLine().split(" ");
            AssistCipher.Offer offer = new AssistCipher.Offer();
            AssistCipher session = new AssistCipher(offer,request[0],UUID.fromString(request[1]),
                    UUID.fromString(request[2]),UUID.fromString(request[3]),mode,host);
            System.out.println(offer.publicKey());
            if (host) {
                byte[] frame = new byte[AssistCipher.FRAME_LIMIT - 60];
                Arrays.fill(frame,(byte)7);
                System.out.println(Base64.getEncoder().encodeToString(session.seal(frame)));
            }
            byte[] record = Base64.getDecoder().decode(in.readLine());
            byte[] bad = record.clone();
            bad[bad.length-1] ^= 1;
            try { session.open(bad); throw new AssertionError("tampered"); }
            catch (GeneralSecurityException expected) { /* invalid */ }
            if (!Arrays.equals(session.open(record),"手机".getBytes(StandardCharsets.UTF_8))) throw new AssertionError("decode");
            try { session.open(record); throw new AssertionError("replay"); }
            catch (GeneralSecurityException expected) { /* consumed */ }
            if (!host) {
                try { session.seal(new byte[]{1}); throw new AssertionError("read-only"); }
                catch (GeneralSecurityException expected) { /* viewing */ }
            }
            System.out.println("ok");
        }
    }
}

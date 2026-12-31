package dev.pokyu.sosoremote;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.net.DatagramSocket;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.UUID;

/** Exercises the actual exchange pump on an isolated pair of connected UDP sockets. */
final class PathPeer implements DirectAssist.Events {
    private static final byte[] gesture = {3,4,5};
    private final boolean host;
    private final AssistCipher session;
    private final DirectAssist path;
    private byte[] unconfirmed;
    private int acknowledgements, received, active, fallback, inactive, relayed;

    PathPeer(AssistCipher session, boolean host) {
        this.host = host;
        this.session = session;
        this.path = new DirectAssist(session.datagrams,host,this);
    }
    private static void check(boolean condition) {
        if (!condition) throw new AssertionError();
    }
    private byte[] frame(int i) {
        try {
            byte[] bytes = new byte[9137+i];
            Arrays.fill(bytes,(byte)i);
            return session.seal(bytes);
        } catch (Exception e) { throw new AssertionError(e); }
    }
    @Override public void status(boolean direct) {
        if (!direct) { inactive++; return; }
        active++;
        if (host) check(path.send(frame(1)));
    }
    @Override public void received(byte[] sealed) {
        received++;
        try {
            byte[] message = session.open(sealed);
            if (host) check(Arrays.equals(message,gesture));
            else {
                check(message.length == 9137+received);
                for (byte b:message) check(b==received);
                if (received == 1) path.displayed(1);
                // Deliberately omit the second ACK. Both endpoints must switch to relay.
            }
        } catch (Exception e) { throw new AssertionError(e); }
    }
    @Override public void displayed(long sequence) {
        check(host && sequence==1);
        acknowledgements++;
        unconfirmed = frame(2);
        check(path.send(unconfirmed));
    }
    @Override public void fallback() { fallback++; }
    @Override public void relay(byte[] sealed) { check(host && Arrays.equals(sealed,unconfirmed)); relayed++; }
    @Override public void offer(String hint) { throw new AssertionError(); }
    @Override public void stopped() { throw new AssertionError(); }
    @Override public void debug(String message) {}
    private void run(DatagramSocket socket) throws Exception {
        path.exchange(socket);
        check(active==1 && inactive==1 && !path.send(new byte[64]));
        check(host ? (acknowledgements==1 && received==1 && fallback==1 && relayed==1)
                   : (acknowledgements==0 && received==2 && fallback==0 && relayed==0));
    }
    public static void main(String[] args) throws Exception {
        BufferedReader input = new BufferedReader(new InputStreamReader(System.in,StandardCharsets.US_ASCII));
        InetAddress local = InetAddress.getByName("127.0.0.1");
        for (String mode : new String[]{"control","view"}) {
            String[] fields = input.readLine().split(" ");
            try (DatagramSocket socket = new DatagramSocket(0,local)) {
                boolean host = mode.equals("control");
                AssistCipher.Offer offer = new AssistCipher.Offer();
                AssistCipher session = new AssistCipher(offer,fields[0],UUID.fromString(fields[1]),
                        UUID.fromString(fields[2]),UUID.fromString(fields[3]),mode,host);
                socket.connect(local,Integer.parseInt(fields[4]));
                System.out.println(offer.publicKey()+" "+socket.getLocalPort());
                System.out.println(session.datagrams.sealHint(new byte[]{1,1,1,1,8,1}));
                check(Arrays.equals(session.datagrams.openHint(input.readLine()),new byte[]{8,8,8,8,16,1}));
                new PathPeer(session,host).run(socket);
                System.out.println("ok");
            }
        }
    }
}

package dev.pokyu.sosoremote;

import org.json.JSONObject;
import java.io.IOException;
import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.Base64;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

/** The relay remains open on a direct path, both for revocation and ordered failover. */
final class DesktopPath implements AutoCloseable {
    private final ExecutorService workers;
    private final DesktopSocket socket;
    private final SecureRandom random = new SecureRandom();
    private final byte[] localKey = new byte[32];
    private final ArrayBlockingQueue<byte[]> queue = new ArrayBlockingQueue<>(256);
    private final AtomicInteger queuedBytes = new AtomicInteger();
    private final CountDownLatch confirmed = new CountDownLatch(1);
    private volatile DatagramSocket udp;
    private volatile boolean closed, udpFailed;
    private Future<PublicMapping> candidate;
    private byte[] peerKey, first;
    private DesktopRelay relay;
    private DesktopWindow window;

    DesktopPath(DesktopSocket socket,ExecutorService workers) {
        this.socket = socket;
        this.workers = workers;
    }

    void discover() {
        candidate = workers.submit(()->{
            DatagramSocket local = new DatagramSocket();
            udp = local;
            if (closed) { local.close(); return null; }
            local.setReceiveBufferSize(524288);
            return PublicMapping.discover(local);
        });
    }

    private JSONObject offer() throws Exception {
        if (candidate == null) return null;
        PublicMapping map = null;
        try { map = candidate.get(1100,TimeUnit.MILLISECONDS); }
        catch (java.util.concurrent.ExecutionException | java.util.concurrent.TimeoutException ignored) {
            candidate.cancel(true);
        }
        if (map == null || !map.valid()) {
            if (udp != null) udp.close();
            return null;
        }
        random.nextBytes(localKey);
        return new JSONObject().put("ip",Integer.toUnsignedLong(map.ip())).put("port",map.port())
                .put("key",Base64.getEncoder().encodeToString(localKey)).put("pipeline",1);
    }

    void start(DesktopRelay relay,String quality,boolean modern,int codecs) throws Exception {
        this.relay = relay;
        byte[] hello = ("SoSoDesktop/1"+quality).getBytes(StandardCharsets.US_ASCII);
        JSONObject local = offer();
        relay.write(hello);
        relay.write(DesktopInput.welcome(local,modern,codecs));
        if (!Arrays.equals(hello,relay.read())) throw new IOException("Unknown desktop protocol");
        if (local == null) return;
        byte[] response = relay.read();
        if (!Arrays.equals(DesktopWindow.MAGIC,Arrays.copyOf(response,8))) {
            first = response;
            udp.close();
            return;
        }
        JSONObject peer = new JSONObject(new String(response,8,response.length-8,StandardCharsets.UTF_8));
        long ip = peer.getLong("ip"), port = peer.getLong("port");
        peerKey = Base64.getDecoder().decode(peer.getString("key"));
        if (ip < 0 || ip > 0xffffffffL || port < 1024 || port > 65535 || peerKey.length != 32 ||
                Arrays.equals(peerKey,localKey)) throw new IOException("Invalid route");
        PublicMapping address = new PublicMapping((int)ip,(int)port);
        window = new DesktopWindow(this::forward,this::emit,relay::write);
        if (address.valid() && peer.optInt("pipeline") == 1) {
            try {
                udp.connect(address.address());
                udp.setSoTimeout(1000);
                workers.execute(this::receive);
                for (int i=0;i<35 && !closed && !udpFailed;i++) {
                    emit(new byte[]{0});
                    if (confirmed.await(40,TimeUnit.MILLISECONDS)) break;
                }
            } catch (IOException unavailable) { udpFailed = true; }
        }
        if (closed) throw new IOException("Disconnected");
        if (confirmed.getCount() != 0 || udpFailed) window.switchToRelay();
        workers.execute(this::listenForFallback);
    }

    private void emit(byte[] clear) throws IOException {
        if (closed || udpFailed) return;
        byte[] nonce = new byte[12];
        random.nextBytes(nonce);
        byte[] encrypted = DesktopRelay.crypt(true,peerKey,nonce,null,clear);
        byte[] packet = ByteBuffer.allocate(12+encrypted.length).put(nonce).put(encrypted).array();
        try { udp.send(new DatagramPacket(packet,packet.length)); }
        catch (IOException failure) { udpFailed = true; }
    }

    private void receive() {
        DatagramPacket packet = new DatagramPacket(new byte[1280],1280);
        try {
            while (!closed && !udp.isClosed()) {
                packet.setLength(1280);
                try { udp.receive(packet); }
                catch (SocketTimeoutException ignored) { continue; }
                catch (IOException e) { udpFailed = true; return; }
                if (packet.getLength() < 29 || packet.getLength() > 1141) continue;
                byte[] clear;
                try {
                    clear = DesktopRelay.crypt(false,localKey,Arrays.copyOf(packet.getData(),12),null,
                            Arrays.copyOfRange(packet.getData(),12,packet.getLength()));
                } catch (IOException invalid) { continue; }
                if (clear.length == 1 && clear[0] == 0) emit(new byte[]{1});
                else if (clear.length == 1 && clear[0] == 1) confirmed.countDown();
                else window.receive(clear);
            }
        } catch (Exception failure) { close(); }
    }

    private void forward(byte[] bytes) throws IOException {
        if (closed || queuedBytes.addAndGet(bytes.length) > 8*1024*1024 || !queue.offer(bytes))
            throw new IOException("Decoder behind");
    }

    private void listenForFallback() {
        try {
            window.recover(relay.read(),relay::read);
            udp.close();
            while (!closed) forward(relay.read());
        } catch (Exception interrupted) { close(); }
    }

    boolean direct() { return !closed && window != null && window.direct(); }

    byte[] read() throws Exception {
        if (closed) throw new IOException("Disconnected");
        if (first != null) { byte[] result = first; first = null; return result; }
        if (window == null) return relay.read();
        byte[] bytes = queue.take();
        if (closed || bytes.length == 0) throw new IOException("Disconnected");
        queuedBytes.addAndGet(-bytes.length);
        return bytes;
    }

    // Called only from the serial event sender, never from an Android UI callback.
    void send(byte[] bytes,java.util.function.BooleanSupplier current) throws Exception {
        if (closed) throw new IOException("Disconnected");
        if (window == null) { if (current.getAsBoolean()) relay.write(bytes); return; }
        while (!closed && window.full()) Thread.sleep(2);
        if (closed) throw new IOException("Disconnected");
        if (current.getAsBoolean()) window.send(bytes,System.nanoTime()/1000000L);
    }

    void tick() throws IOException {
        if (closed) throw new IOException("Disconnected");
        if (window != null && window.direct()) {
            if (udpFailed) window.switchToRelay();
            else window.tick(System.nanoTime()/1000000L);
        }
    }

    @Override public void close() {
        closed = true;
        socket.close();
        if (udp != null) udp.close();
        queue.clear();
        queue.offer(new byte[0]);
    }
}

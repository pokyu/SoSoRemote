package dev.pokyu.sosoremote;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * DesktopPath's eight-message window. Only the controller sends through send(),
 * so a whole input (including the type byte) always fits in one datagram.
 * Media travelling the other way may occupy up to 180 fragments per message.
 */
final class DesktopWindow {
    interface Sink { void put(byte[] bytes) throws IOException; }
    interface Source { byte[] read() throws IOException; }
    static final byte[] MAGIC = "SoSoUDP1".getBytes(StandardCharsets.US_ASCII);
    private static final int LIMIT = 196613;
    private final Sink deliver, datagram, relay;
    private final Map<Integer,Assembly> incoming = new HashMap<>();
    private final Map<Integer,Pending> outgoing = new LinkedHashMap<>();
    private int received, sent;
    private boolean directIn = true, directOut = true;

    private static final class Assembly {
        final byte[][] parts;
        int filled, length;
        Assembly(int total) { parts = new byte[total][]; }
    }
    private static final class Pending {
        final byte[] frame;
        final long start;
        int retries;
        Pending(byte[] frame,long now) { this.frame = frame; start = now; }
    }

    DesktopWindow(Sink deliver,Sink datagram,Sink relay) {
        this.deliver = deliver;
        this.datagram = datagram;
        this.relay = relay;
    }
    synchronized boolean direct() { return directIn && directOut; }
    synchronized boolean full() { return outgoing.size() >= 8; }
    synchronized void send(byte[] input,long now) throws IOException {
        if (input.length < 1 || input.length >= 1024 || full()) throw new IOException("Invalid event");
        if (!directOut) { relay.put(input); return; }
        if (sent == Integer.MAX_VALUE) throw new IOException("Session expired");
        byte[] packet = ByteBuffer.allocate(input.length+14).put((byte)3).putInt(++sent)
                .putInt(0).putInt(1).put((byte)0).put(input).array();
        outgoing.put(sent,new Pending(packet,now));
        datagram.put(packet);
    }
    synchronized void tick(long now) throws IOException {
        for (Pending pending:outgoing.values()) {
            long age = now-pending.start;
            if (age >= 405) { switchToRelay(); return; }
            if (pending.retries == 0 && age >= 65 || pending.retries == 1 && age >= 185) {
                pending.retries++;
                datagram.put(pending.frame);
            }
        }
    }

    synchronized void receive(byte[] bytes) throws IOException {
        if (bytes.length < 5) return;
        ByteBuffer data = ByteBuffer.wrap(bytes);
        int type = data.get() & 255, id = data.getInt();
        if (type == 2 && bytes.length == 5 && id > 0 && id <= sent) {
            outgoing.keySet().removeIf(key -> key <= id);
            return;
        }
        if (!directIn || type != 3 || bytes.length <= 13 || bytes.length > 1113 ||
                id <= 0 || (long)id > received+8L) return;
        int index = data.getInt(), total = data.getInt();
        if (total < 1 || total > 180 || index < 0 || index >= total) return;
        if (id > received) {
            Assembly item = incoming.computeIfAbsent(id,ignored -> new Assembly(total));
            if (item.parts.length != total) return;
            if (item.parts[index] == null) {
                item.parts[index] = Arrays.copyOfRange(bytes,13,bytes.length);
                item.filled++;
                item.length += bytes.length-13;
                if (item.length > LIMIT) throw new IOException("Invalid media length");
            }
            if (item.filled < total) {
                if (index+1 == total) {
                    ByteBuffer missing = ByteBuffer.allocate(5+total-item.filled).put((byte)4).putInt(id);
                    for (int n=0;n<total;n++) if (item.parts[n] == null) missing.put((byte)n);
                    datagram.put(missing.array());
                }
                return;
            }
            while ((item = incoming.get(received+1)) != null && item.parts.length == item.filled) {
                ByteBuffer frame = ByteBuffer.allocate(item.length);
                for (byte[] part:item.parts) frame.put(part);
                unpack(frame.array());
                incoming.remove(++received);
            }
        } else if (index != 0) return;
        datagram.put(ByteBuffer.allocate(5).put((byte)2).putInt(received).array());
    }
    private void unpack(byte[] body) throws IOException {
        if (body.length < 2 || (body[0] != 0 && (body[0] != 4 || body.length <= 5)))
            throw new IOException("Invalid media message");
        if (body[0] == 4) deliver.put(Arrays.copyOfRange(body,1,5));
        deliver.put(Arrays.copyOfRange(body,body[0]+1,body.length));
    }

    static byte[] marker(int id,int length) {
        return ByteBuffer.allocate(16).put(MAGIC).putInt(id).putInt(length).array();
    }
    private static byte[] word(int value) { return ByteBuffer.allocate(4).putInt(value).array(); }
    private static int integer(Source source) throws IOException {
        byte[] value = source.read();
        if (value.length != 4) throw new IOException("Invalid replay header");
        return ByteBuffer.wrap(value).getInt();
    }

    // Keep marker, replay and all subsequent writes ordered even during simultaneous fallback.
    synchronized void switchToRelay() throws IOException {
        if (!directOut) return;
        directOut = false;
        relay.put(marker(sent,outgoing.isEmpty() ? 0 : -1));
        if (!outgoing.isEmpty()) {
            relay.put(word(sent-outgoing.size()+1));
            for (Pending pending:outgoing.values()) {
                byte[] frame = pending.frame;
                relay.put(word(frame.length-13));
                relay.put(Arrays.copyOfRange(frame,13,frame.length));
            }
            outgoing.clear();
        }
    }

    synchronized void recover(byte[] marker,Source source) throws IOException {
        if (!directIn || marker.length != 16 || !Arrays.equals(MAGIC,Arrays.copyOf(marker,8)))
            throw new IOException("Invalid relay marker");
        ByteBuffer input = ByteBuffer.wrap(marker);
        int last = input.getInt(8), size = input.getInt(12);
        directIn = false;
        incoming.clear();
        if (last < received || last == Integer.MAX_VALUE) throw new IOException("Invalid fallback");
        if (size == -1) {
            int first = integer(source);
            if (first < 1 || first > last || last-first >= 8 || first > received+1)
                throw new IOException("Invalid replay window");
            switchToRelay();
            for (int id=first;id<=last;id++) restore(source,id,integer(source));
        } else {
            if (size < 0 || size > LIMIT || last != received && (size == 0 || last != received+1))
                throw new IOException("Invalid final packet");
            switchToRelay();
            if (size != 0) restore(source,last,size);
        }
    }

    private void restore(Source source,int id,int length) throws IOException {
        if (length < 2 || length > LIMIT) throw new IOException("Invalid replay size");
        ByteBuffer buffer = ByteBuffer.allocate(length);
        while (buffer.hasRemaining()) {
            byte[] chunk = source.read();
            if (chunk.length == 0 || chunk.length > buffer.remaining()) throw new IOException("Invalid replay");
            buffer.put(chunk);
        }
        if (id > received) { unpack(buffer.array()); received = id; }
    }
}

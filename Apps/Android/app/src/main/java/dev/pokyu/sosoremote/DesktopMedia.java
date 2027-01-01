package dev.pokyu.sosoremote;

import java.io.IOException;
import java.nio.ByteBuffer;

/** Length checks precede every allocation, including a reconstructed JPEG. */
final class DesktopMedia {
    static final int LIMIT = 4194304;
    static final class LegacyRequired extends IOException {}
    interface Source { byte[] read() throws Exception; }
    record Frame(byte[] bytes,boolean video,long receipt,double arrival) {}
    private byte[] previous = new byte[0];
    private long received;

    Frame read(Source source) throws Exception {
        byte[] header = source.read();
        if (header.length != 4) throw new IOException("Invalid frame header");
        int raw = ByteBuffer.wrap(header).getInt();
        int size = raw & 0x3fffffff;
        boolean video = (raw & 0x40000000) != 0, compact = raw < 0;
        if (video && compact || size < 1 || size > LIMIT+(compact?12:0)) throw new IOException("Frame size");
        ByteBuffer result = ByteBuffer.allocate(size);
        while (result.hasRemaining()) {
            byte[] part = source.read();
            if (part.length == 0 || part.length > result.remaining()) throw new IOException("Invalid frame");
            result.put(part);
        }
        double arrival = System.nanoTime()*1e-9;
        byte[] data = result.array();
        if (compact) data = unpack(data);
        return new Frame(data,video,video || compact ? ++received : 0,arrival);
    }

    private byte[] unpack(byte[] bytes) throws IOException {
        if (bytes.length < 12) throw new IOException("Missing delta");
        ByteBuffer packet = ByteBuffer.wrap(bytes);
        int front = packet.getInt(), back = packet.getInt(), middle = packet.getInt();
        long total = (long)front+back+middle;
        if (front < 0 || back < 0 || middle < 0 || (long)front+back > previous.length ||
                total < 1 || total > LIMIT || packet.remaining() > middle)
            throw new IOException("Invalid delta");
        if (packet.remaining() != middle) {
            if (!packet.hasRemaining()) throw new IOException("Empty delta");
            // A pre-1.15 Mac may still send LZFSE. Reconnect once in plain JPEG mode.
            throw new LegacyRequired();
        }
        previous = ByteBuffer.allocate((int)total).put(previous,0,front).put(packet)
                .put(previous,previous.length-back,back).array();
        return previous;
    }
}

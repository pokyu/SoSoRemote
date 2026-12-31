package dev.pokyu.sosoremote;

import java.nio.ByteBuffer;

/**
 * Authenticated, size-bounded UDP fragments. One current record per direction.
 * A path confirmation contains a fresh challenge from this particular socket.
 * Completed data still goes through the normal end-to-end record decoder.
 */
final class DatagramRecords {
    static final int PROBE = 1, ECHO = 2, CHUNK = 3, SHOWN = 4, STOP = 5, FALLBACK = 6;
    static final int HEADER = 15, PART = 1100, TAG = 32, MAX = HEADER+PART+TAG;

    static byte[] header(int type,long id) {
        return ByteBuffer.allocate(HEADER).put((byte)type).putLong(id).array();
    }
    static byte[] chunk(byte[] record,long seq,int index) {
        int offset = index*PART, length = Math.min(PART,record.length-offset);
        return ByteBuffer.allocate(HEADER+length).put((byte)CHUNK).putLong(seq).putInt(record.length)
                .putShort((short)index).put(record,offset,length).array();
    }

    private final int maximum;
    private long sequence;
    private long delivered;
    private byte[] body;
    private boolean[] seen;
    private int count;
    DatagramRecords(int max) { maximum = max; }

    byte[] add(byte[] data,int signedLength) {
        if (signedLength > MAX || signedLength > data.length || signedLength <= HEADER+TAG || data[0] != CHUNK) return null;
        ByteBuffer chunk = ByteBuffer.wrap(data);
        long seq = chunk.getLong(1);
        int size = chunk.getInt(9), index = chunk.getShort(13)&65535;
        int offset = index*PART, n = signedLength-HEADER-TAG;
        if (seq <= delivered || seq < sequence || seq > (1L<<53)-1 ||
                size <= 60 || size > maximum || offset >= size || n != Math.min(PART,size-offset)) return null;
        if (sequence != seq) {
            sequence = seq;
            body = new byte[size];
            seen = new boolean[(size+PART-1)/PART];
            count = 0;
        }
        if (body.length != size || seen[index]) return null;
        System.arraycopy(data,HEADER,body,offset,n);
        seen[index] = true;
        count++;
        if (count != seen.length) return null;
        delivered = seq;
        byte[] complete = body;
        body = null;
        seen = null;
        return AssistCipher.sequence(complete) == seq ? complete : null;
    }
}

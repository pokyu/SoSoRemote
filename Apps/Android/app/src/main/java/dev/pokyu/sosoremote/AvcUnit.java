package dev.pokyu.sosoremote;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.Arrays;

/** Convert VideoToolbox length-prefixed AVC to MediaCodec Annex B. */
record AvcUnit(int width,int height,byte[] sps,byte[] pps,byte[] sample) {
    static AvcUnit parse(byte[] packet) throws IOException {
        ByteBuffer in = ByteBuffer.wrap(packet);
        if (!in.hasRemaining() || in.get() != 1) throw new IOException("Unsupported codec");
        byte[] sps = parameter(in,7), pps = parameter(in,8);
        int[] dimensions = new Sequence(sps).dimensions();
        if (in.remaining() < 5) throw new IOException("Missing sample");
        byte[] sample = Arrays.copyOfRange(packet,in.position(),packet.length);
        ByteBuffer units = ByteBuffer.wrap(sample);
        while (units.hasRemaining()) {
            if (units.remaining() < 5) throw new IOException("Missing NAL");
            int length = units.getInt();
            if (length <= 0 || length > units.remaining()) throw new IOException("NAL length");
            units.putInt(units.position()-4,1);
            units.position(units.position()+length);
        }
        return new AvcUnit(dimensions[0],dimensions[1],sps,pps,sample);
    }
    private static byte[] parameter(ByteBuffer in,int type) throws IOException {
        if (in.remaining() < 3) throw new IOException("Missing parameter");
        int count = in.getShort() & 65535;
        if (count < 1 || count > 4096 || count > in.remaining() || (in.get(in.position()) & 31) != type)
            throw new IOException("AVC format");
        byte[] parameter = ByteBuffer.allocate(count+4).putInt(1).array();
        in.get(parameter,4,count);
        return parameter;
    }

    // Only parse the fields required for a bounded decoder size, including
    // crop offsets (e.g. a 1080-line screen coded as 1088 lines).
    private static final class Sequence {
        final byte[] bits;
        int length, cursor;
        Sequence(byte[] sps) {
            bits = new byte[sps.length];
            int zeros = 0;
            for (int i=5;i<sps.length;i++) {
                if (zeros >= 2 && sps[i] == 3) { zeros = 0; continue; }
                zeros = sps[i] == 0 ? zeros+1 : 0;
                bits[length++] = sps[i];
            }
        }
        int read(int count) throws IOException {
            if (cursor+count > length*8) throw new IOException("Incomplete SPS");
            int value = 0;
            for (int n=0;n<count;n++,cursor++) value = (value<<1) | ((bits[cursor/8]>>(7-cursor%8))&1);
            return value;
        }
        int ue() throws IOException {
            int zeros = 0;
            while (read(1)==0) if (++zeros>20) throw new IOException("SPS value");
            return (1<<zeros)-1+read(zeros);
        }
        int signed() throws IOException {
            int n = ue();
            return (n&1)==1 ? (n+1)/2 : -n/2;
        }
        void scaling(int count) throws IOException {
            int last=8, next=8;
            for (int i=0;i<count;i++) {
                if (next != 0) next = (last+signed())&255;
                if (next != 0) last = next;
            }
        }
        int[] dimensions() throws IOException {
            int profile = read(8);
            read(16); ue();
            if (profile == 100 || profile == 110 || profile == 122 || profile == 244) {
                if (ue()!=1 || ue()!=0 || ue()!=0) throw new IOException("Requires 8-bit 4:2:0");
                read(1);
                if (read(1)==1) for (int i=0;i<8;i++) if (read(1)==1) scaling(i<6 ? 16 : 64);
            } else if (profile != 66 && profile != 77 && profile != 88) throw new IOException("AVC profile");
            ue();
            int order = ue();
            if (order == 0) ue();
            else if (order == 1) {
                read(1); signed(); signed();
                int count = ue();
                if (count>255) throw new IOException("AVC offsets");
                for (int i=0;i<count;i++) signed();
            } else if (order != 2) throw new IOException("AVC order");
            ue(); read(1);
            int width = (ue()+1)*16, height = (ue()+1)*16;
            if (read(1)!=1 || width>3840 || height>3840) throw new IOException("AVC size");
            read(1);
            if (read(1)==1) {
                width -= (ue()+ue())*2;
                height -= (ue()+ue())*2;
            }
            if (width<2 || height<2 || (long)width*height>12_000_000L) throw new IOException("AVC crop");
            return new int[]{width,height};
        }
    }
}

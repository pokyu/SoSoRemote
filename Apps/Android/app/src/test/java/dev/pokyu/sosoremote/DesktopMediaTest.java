package dev.pokyu.sosoremote;

import org.junit.Test;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.ArrayDeque;
import static org.junit.Assert.*;

public final class DesktopMediaTest {
    final DesktopMedia media = new DesktopMedia();
    final ArrayDeque<byte[]> packets = new ArrayDeque<>();
    DesktopMedia.Frame frame(int marker,byte[] data) throws Exception {
        packets.add(ByteBuffer.allocate(4).putInt(marker|data.length).array());
        packets.add(data);
        return media.read(packets::remove);
    }
    private static byte[] delta(int prefix,int suffix,int size,int... bytes) {
        ByteBuffer data = ByteBuffer.allocate(12+bytes.length).putInt(prefix).putInt(suffix).putInt(size);
        for (int b:bytes) data.put((byte)b);
        return data.array();
    }
    @Test public void compactFramesWithoutAppleCompressionAndLegacy() throws Exception {
        assertEquals(0,frame(0,new byte[]{1,2}).receipt());
        var first = frame(0x80000000,delta(0,0,4,1,2,3,4));
        assertFalse(first.video());
        assertEquals(1,first.receipt());
        var next = frame(0x80000000,delta(1,1,2,9,8));
        assertArrayEquals(new byte[]{1,9,8,4},next.bytes());
        assertEquals(2,next.receipt());
        assertArrayEquals(next.bytes(),frame(0x80000000,delta(4,0,0)).bytes());
        assertThrows(DesktopMedia.LegacyRequired.class,()->frame(0x80000000,delta(0,0,19,3,4)));
        assertThrows(IOException.class,()->frame(0x80000000,delta(10,0,0)));
        assertThrows(IOException.class,()->frame(0x80000000,delta(Integer.MAX_VALUE,4,2,1,2)));
        assertThrows(IOException.class,()->frame(0xC0000000,new byte[]{2}));
    }
    @Test public void videoAnnexBAndDimensions() throws Exception {
        // AVC baseline profile, 80x45 macroblocks, no crop. Media itself is synthetic.
        byte[] sps = new byte[]{0x67,0x42,0,0x1f,(byte)0xf4,2,(byte)0x80,0x2d,(byte)0xc8};
        byte[] pps = new byte[]{0x68,(byte)0xce,6};
        byte[] packet = ByteBuffer.allocate(25).put((byte)1).putShort((short)sps.length).put(sps)
                .putShort((short)pps.length).put(pps).putInt(4).putInt(0x65020304).array();
        var encoded = frame(0x40000000,packet);
        assertTrue(encoded.video());
        var unit = AvcUnit.parse(encoded.bytes());
        assertEquals(1280,unit.width());
        assertEquals(720,unit.height());
        assertArrayEquals(new byte[]{0,0,0,1,0x65,2,3,4},unit.sample());
        packet[17]=127;
        assertThrows(IOException.class,()->AvcUnit.parse(packet));
        assertThrows(IOException.class,()->AvcUnit.parse(new byte[]{1,0,2}));
    }
}

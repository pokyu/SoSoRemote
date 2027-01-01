package dev.pokyu.sosoremote;

import org.junit.Test;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.UUID;
import static org.junit.Assert.*;

public final class DesktopRelayTest {
    @Test public void websocketCanSplitOrJoinRecords() throws Exception {
        DesktopSocket socket = new DesktopSocket();
        socket.append(new byte[]{1});
        socket.append(new byte[]{2,3,4,5,6});
        assertArrayEquals(new byte[]{1,2,3},socket.read(3));
        assertArrayEquals(new byte[]{4,5},socket.read(2));
        socket.close();
        assertThrows(IOException.class,()->socket.read(1));
        assertThrows(IOException.class,()->socket.read(70000));
    }

    @Test public void recordsInteroperateAcrossChunksAndIgnoreKeepalives() throws Exception {
        byte[] key = new byte[32];
        DesktopSocket socket = new DesktopSocket();
        DesktopRelay relay = new DesktopRelay(socket,key,key);
        socket.append(relay.seal(new byte[0]));
        byte[] full = new byte[65536];
        Arrays.fill(full,(byte)42);
        byte[] record = relay.seal(full);
        assertEquals(65556,record.length);
        socket.append(Arrays.copyOf(record,8));
        socket.append(Arrays.copyOfRange(record,8,record.length));
        assertArrayEquals(full,relay.read());
        socket.append(ByteBuffer.allocate(4).putInt(65537).array());
        assertThrows(IOException.class,relay::read);
        assertThrows(IOException.class,()->relay.seal(new byte[65537]));
    }

    @Test public void desktopDocumentUsesSwiftUUIDOrderAndCasing() throws Exception {
        UUID a=UUID.randomUUID(), r=UUID.randomUUID(), g=UUID.randomUUID(), h=UUID.randomUUID(), v=UUID.randomUUID();
        assertEquals(("SoSoRemote/1/"+a+"/"+r+"/"+g+"/"+h+"/"+v).toUpperCase(java.util.Locale.ROOT)
                .replace("SOSOREMOTE","SoSoRemote"),new DesktopRelay.Grant(a,r,g,h,v).context());
        assertEquals(32,DesktopRelay.publicKey(new byte[32]).length);
    }
}

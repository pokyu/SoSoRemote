package dev.pokyu.sosoremote;

import org.junit.Test;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;

import static org.junit.Assert.*;

public final class DesktopWindowTest {
    final ArrayDeque<byte[]> relay = new ArrayDeque<>();
    final List<byte[]> received = new ArrayList<>(), udp = new ArrayList<>();
    final DesktopWindow path = new DesktopWindow(received::add,udp::add,relay::add);
    byte[] part(int id,int index,int total,int... bytes) {
        var data = ByteBuffer.allocate(13+bytes.length).put((byte)3).putInt(id).putInt(index).putInt(total);
        for (int value:bytes) data.put((byte)value);
        return data.array();
    }

    @Test public void recoverOutOfOrderFragmentsAndAcknowledgeOnlyContiguousFrames() throws Exception {
        path.receive(part(2,0,1,0,8));
        path.receive(part(1,1,2,3,4,5));
        assertTrue(received.isEmpty());
        assertArrayEquals(new byte[]{4,0,0,0,1,0},udp.get(udp.size()-1));
        path.receive(part(1,0,2,4,1,2));
        path.receive(part(1,0,2,4,1,2));
        assertEquals(3,received.size());
        assertArrayEquals(new byte[]{1,2,3,4},received.get(0));
        assertArrayEquals(new byte[]{5},received.get(1));
        assertArrayEquals(new byte[]{8},received.get(2));
        assertArrayEquals(new byte[]{2,0,0,0,2},udp.get(udp.size()-1));
    }
    @Test public void fallbackAfterLostAckDeliversEachInputOnce() throws Exception {
        path.send(new byte[]{31},0);
        path.send(new byte[]{32},0);
        path.send(new byte[]{33},0);
        path.receive(udp.get(0));
        path.receive(udp.get(3)); // ack for the first message
        path.receive(udp.get(1)); // second was delivered, but its ACK is lost
        path.tick(66);
        path.tick(190);
        path.tick(420);
        assertFalse(path.direct());
        assertEquals(6,relay.size());
        path.recover(relay.remove(),relay::remove);
        assertEquals(3,received.size());
        for (int i=0;i<3;++i) assertEquals(31+i,received.get(i)[0]);
        path.receive(udp.get(2));
        assertEquals(3,received.size());
        assertTrue(relay.isEmpty());
        path.send(new byte[]{34},500);
        assertArrayEquals(new byte[]{34},relay.remove());
    }
    @Test public void boundedWindowAndInvalidRecoveryFailClosed() throws Exception {
        for (int i=0;i<8;i++) path.send(new byte[]{4},0);
        assertTrue(path.full());
        path.receive(new byte[]{2,0,0,0,9});
        assertTrue(path.full());
        path.receive(new byte[]{2,0,0,0,8});
        assertFalse(path.full());
        assertThrows(IOException.class,()->path.recover(DesktopWindow.marker(2,0),relay::remove));
        assertThrows(IOException.class,()->path.recover(new byte[12],relay::remove));
    }

    @Test public void noDirectPathTransitionsBothDirections() throws Exception {
        path.switchToRelay();
        path.switchToRelay();
        assertEquals(1,relay.size());
        assertArrayEquals(DesktopWindow.marker(0,0),relay.getFirst());
        path.recover(relay.remove(),relay::remove);
        assertTrue(relay.isEmpty());
        assertFalse(path.direct());
    }
}

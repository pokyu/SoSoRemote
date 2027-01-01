package dev.pokyu.sosoremote;

import org.junit.Test;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import static org.junit.Assert.*;

public final class DesktopEventsTest {
    private static JSONObject next(DesktopEvents events) throws Exception {
        return new JSONObject(new String(events.takePacket().data(),StandardCharsets.UTF_8));
    }
    @Test public void viewOnlyAndNoFirstFrameDropUserEventsButKeepMediaFeedback() throws Exception {
        DesktopEvents events = new DesktopEvents(true);
        events.submit(DesktopInput.tap(36,0));
        events.feedback(1,1.3);
        assertEquals("ack1",next(events).getString("frameControl"));
        events.shown();
        events.submit(DesktopInput.tap(36,0));
        events.feedback(2,1.4);
        assertEquals(2,next(events).getInt("frameID"));
        events.close();
        assertNull(events.takePacket());
    }
    @Test public void releaseInvalidatesQueuedInputButKeepsMediaReceipts() throws Exception {
        var events = new DesktopEvents(false);
        events.shown();
        events.submit(DesktopInput.tap(48,0));
        var pending = events.takePacket();
        events.feedback(1,0.1);
        events.submit(DesktopInput.text("queued"));
        events.submit(java.util.List.of(DesktopInput.release()));
        assertFalse(events.current(pending));
        assertEquals("ack1",next(events).getString("frameControl"));
        assertEquals("release",next(events).getString("kind"));
        events.submit(DesktopInput.text("new"));
        assertEquals("new",next(events).getString("characters"));
    }

    @Test public void mergeOnlyAdjacentPointerMotionAndPreserveEveryTap() throws Exception {
        DesktopEvents events = new DesktopEvents(false);
        events.submit(DesktopInput.tap(0,0));
        events.shown();
        for (int i=0;i<=1000;i++) events.submit(java.util.List.of(DesktopInput.mouse("drag",i/1000.0,.1,0,1,0)));
        events.submit(DesktopInput.tap(48,0));
        assertEquals(1,next(events).getDouble("x"),0);
        assertEquals("keyDown",next(events).getString("kind"));
        assertEquals("keyUp",next(events).getString("kind"));
        events.close();
        events.submit(DesktopInput.tap(53,0));
        assertNull(events.takePacket());
    }
}

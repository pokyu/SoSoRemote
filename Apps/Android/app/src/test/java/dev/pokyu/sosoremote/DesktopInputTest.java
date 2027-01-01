package dev.pokyu.sosoremote;

import org.json.JSONObject;
import java.util.List;
import org.junit.Test;
import java.nio.charset.StandardCharsets;
import static org.junit.Assert.*;

public final class DesktopInputTest {
    @Test public void compositionCommitIsUnicodeNotRomanKeys() throws Exception {
        String text = "1234567890123456789😀中文👩‍💻你好";
        StringBuilder typed = new StringBuilder();
        int returns = 0;
        for (var event:DesktopInput.text(text)) {
            var json = new JSONObject(new String(event.bytes(),StandardCharsets.UTF_8));
            if (json.has("characters")) {
                assertEquals("keyDown",json.getString("kind"));
                assertEquals(255,json.getInt("code"));
                String fragment = json.getString("characters");
                assertTrue(fragment.length() <= 20);
                assertFalse(Character.isLowSurrogate(fragment.charAt(0)));
                assertFalse(Character.isHighSurrogate(fragment.charAt(fragment.length()-1)));
                typed.append(fragment);
            } else if (json.getString("kind").equals("keyDown")) {
                assertEquals(36,json.getInt("code"));
                assertTrue(json.getBoolean("momentary"));
                returns++;
            }
        }
        assertEquals(text.trim(),typed.toString());
        assertEquals(0,returns);
    }

    @Test public void pastedTextCannotInjectActionsOrOverflowTheSender() {
        for (String rejected:List.of("text\nnext","line\r\n","x\tvalue","\n".repeat(129),"bad\u2028text","x".repeat(1025))) {
            assertTrue(DesktopInput.text(rejected).isEmpty());
        }
        assertEquals(52,DesktopInput.text("t".repeat(1024)).size());
    }

    @Test public void normalizedCoordinatesAndTapPair() throws Exception {
        assertThrows(IllegalArgumentException.class,()->DesktopInput.mouse("down",-.2,0,0,1,0));
        assertThrows(IllegalArgumentException.class,()->DesktopInput.mouse("drag",Double.NaN,0,0,1,0));
        assertThrows(IllegalArgumentException.class,()->DesktopInput.mouse("up",0,.2,2,1,0));
        assertEquals(2,DesktopInput.tap(0,DesktopInput.COMMAND).size());
        assertEquals(1,DesktopInput.text("🙂").size());
        assertTrue(DesktopInput.text("").isEmpty());
        var event = DesktopInput.mouse("down",.125,.875,1,2,0);
        JSONObject json = new JSONObject(new String(event.bytes(),StandardCharsets.UTF_8));
        assertEquals(2,json.getInt("count"));
        assertEquals(.875,json.getDouble("y"),0);
        assertEquals(0,json.getInt("flags"));
        assertEquals(1,json.getInt("code"));
        assertEquals("down",json.getString("kind"));
        assertFalse(event.replaceable());
    }
}

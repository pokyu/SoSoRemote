package dev.pokyu.sosoremote;

import org.json.JSONException;
import org.json.JSONObject;

import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;

/** Freshness is measured on the sharer's monotonic clock, never the viewer's clock. */
final class TouchPolicy {
    static final long MAX_AGE_MS = 2500;
    // Keep the revision positive and compatible with earlier viewers.
    // The host also enforces this flag independently of viewer behavior.
    static final int VIEW_ONLY = 1 << 30;

    static boolean acceptsInput(int revision) {
        return revision > 0 && (revision & VIEW_ONLY) == 0;
    }
    private final Map<Long, Long> frames = new LinkedHashMap<>();
    private int revision;
    private long lastInput = -1;

    synchronized void reset(int revision) {
        this.revision = revision;
        frames.clear();
        lastInput = -1;
    }

    synchronized void delivered(long frame, int revision, long captured) {
        if (!acceptsInput(revision) || revision != this.revision || captured < 0) return;
        frames.put(frame, captured);
        while (frames.size() > 40) frames.remove(frames.keySet().iterator().next());
    }

    record Touch(float x, float y, float toX, float toY, int ms, int revision, long frame) {
        boolean valid() {
            return x >= 0 && x <= 1 && toX >= 0 && toX <= 1 && y >= 0 && y <= 1 && toY >= 0 && toY <= 1
                    && ms >= 40 && ms <= 700 && revision > 0 && frame > 0;
        }
        byte[] encode() throws JSONException {
            if (!valid()) throw new JSONException("Gesture outside image");
            return new JSONObject().put("x",x).put("y",y).put("toX",toX).put("toY",toY)
                    .put("ms",ms).put("revision",revision).put("frame",frame)
                    .toString().getBytes(StandardCharsets.UTF_8);
        }
        static Touch decode(byte[] body) throws JSONException {
            JSONObject json = new JSONObject(new String(body, StandardCharsets.UTF_8));
            if (json.length() != 7) throw new JSONException("Unexpected gesture fields");
            return new Touch((float)json.getDouble("x"),(float)json.getDouble("y"),
                    (float)json.getDouble("toX"),(float)json.getDouble("toY"),
                    json.getInt("ms"),json.getInt("revision"),json.getLong("frame"));
        }
    }

    synchronized boolean allowed(Touch touch, long now) {
        if (!touch.valid() || touch.revision() != revision) return false;
        Long captured = frames.get(touch.frame());
        if (captured == null || captured > now || now - captured > MAX_AGE_MS) return false;
        if (lastInput >= 0 && now - lastInput < 65) return false;
        lastInput = now;
        return true;
    }
    // API 29 reports display size excluding persistent system decor, but
    // not its side. Reserve both edges so either landscape rotation is safe.
    static int legacySideInset(int width, int height, int usableWidth, int fallback) {
        if (usableWidth <= 0 || usableWidth > width) return width;
        return Math.max(width - usableWidth, width > height ? fallback : 0);
    }

    static boolean sensitive(String name) {
        if (name == null || name.isEmpty() || name.equals("android") || name.equals("dev.pokyu.sosoremote")) return true;
        for (String part : new String[]{".systemui", ".settings", ".permissioncontroller", ".packageinstaller",
                ".keyguard", ".securitycenter", ".inputmethod", ".credentialmanager", ".installerservice",
                ".vending", ".managedprovisioning", ".incallui"}) {
            if (name.contains(part)) return true;
        }
        return false;
    }
}

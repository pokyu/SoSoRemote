package dev.pokyu.sosoremote;

import org.json.JSONException;
import org.json.JSONObject;

import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;

/** Freshness is measured on the sharer's monotonic clock, never the viewer's clock. */
final class TouchPolicy {
    static final long MAX_AGE_MS = 2500;
    static final long VIEWER_MAX_AGE_MS = 1800;
    // Keep the revision positive and compatible with earlier viewers.
    // The host also enforces this flag independently of viewer behavior.
    static final int VIEW_ONLY = 1 << 30;

    static boolean acceptsInput(int revision) {
        return revision > 0 && (revision & VIEW_ONLY) == 0;
    }
    // A bitrate change can resize the bitmap without moving the fitted image.
    // Any actual change in the window, permission or image aspect cancels input.
    static boolean sameInputArea(int first, int width, int height, int next, int w, int h) {
        if (first != next || !acceptsInput(next) || width <= 0 || height <= 0 || w <= 0 || h <= 0 ||
                (width > height) != (w > h)) return false;
        // Each encoding may round its short edge by up to half a pixel.
        long difference = Math.abs((long)width * h - (long)height * w);
        return difference <= ((long)Math.max(width,height) + Math.max(w,h)) / 2;
    }

    // Keep metadata for the last draw, not an extra bitmap. A decode can
    // arrive before the next draw, but cannot refresh an older image's age.
    record Picture(int revision, long sequence, int width, int height, long shown) {
        boolean usable(Picture latest, long now) {
            return latest != null && sequence > 0 && sequence <= latest.sequence &&
                    shown >= 0 && shown <= latest.shown && latest.shown <= now && now - shown < VIEWER_MAX_AGE_MS &&
                    sameInputArea(revision,width,height,latest.revision,latest.width,latest.height);
        }
    }

    record Press(Picture picture, float x, float y) {
        Touch finish(float endX, float endY, int duration) {
            return new Touch(x,y,endX,endY,duration,picture.revision(),picture.sequence());
        }
    }
    // A real window event always invalidates the frames. A later safety check
    // only needs a new surface when the window has gained or lost eligibility.
    static int windowRevision(int previous, boolean ready, boolean event) {
        if (!event && previous != 0 && acceptsInput(previous) == ready) return previous;
        int next = (previous & (VIEW_ONLY - 1)) + 1;
        if (next == VIEW_ONLY) next = 1;
        return ready ? next : next | VIEW_ONLY;
    }

    // Some devices report removal and immediate re-addition of the very same
    // window on rotation, without another window-state event. Only remember its
    // numeric id. Any new foreground state, including a sensitive one, wins.
    static final class WindowTarget {
        private static final long TRANSITION_MS = 1500;
        private int target = -1, candidate = -1;
        private long removedAt;
        private boolean returned;

        void clear() { target = candidate = -1; returned = false; }
        void focused(int id, String application, boolean fullScreen) {
            if (id < 0 || sensitive(application)) {
                clear();
                return;
            }
            // A pane or transient message can send a state event with its own
            // id immediately after the activity resumes. It cannot select a
            // new input target or revive one removed during a rotation.
            if (!fullScreen && target >= 0) return;
            clear();
            if (fullScreen) target = id;
        }
        void removed(int id, long now) {
            if (id < 0) return;
            if (id == candidate) clear();
            if (id != target) return;
            candidate = target;
            target = -1;
            removedAt = now;
            returned = false;
        }
        void added(int id, long now) {
            if (candidate >= 0 && id == candidate && now >= removedAt && now - removedAt <= TRANSITION_MS)
                returned = true;
        }
        int current(long now, long rotationAt) {
            if (candidate >= 0 && (now < removedAt || now - removedAt > TRANSITION_MS)) clear();
            if (returned && rotationAt >= 0 && rotationAt <= now && now - rotationAt <= TRANSITION_MS) {
                target = candidate;
                candidate = -1;
                returned = false;
            }
            return target;
        }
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

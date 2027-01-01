package dev.pokyu.sosoremote;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * A bounded sliding window covers the relay round trip. A patch uses an
 * acknowledged anchor and covers every change since that anchor. A lost
 * intermediate frame is harmless; older readers get independent images.
 */
final class FramePacer {
    private static final int[] WIDTH = {1280,1080,900,760,640,520};
    private static final int[] QUALITY = {82,76,70,65,59,53};
    private static final int[] GAP = {65,85,115,150,230,320};
    private static final int MAX_IN_FLIGHT_BYTES = 96*1024;
    private record Flight(long sent, int bytes, FrameRegion damage) {}
    private final Map<Long,Flight> pending = new LinkedHashMap<>();
    private long next, confirmed;
    private int tier = 4, stable, window = 1, buffered;
    private boolean direct, cumulative;
    private long smoothed, lastReduction = -10000;
    private int smallRun, lateRun;

    int dimension() { return WIDTH[tier]; }
    int quality() { return QUALITY[tier]; }
    long base() { return pending.isEmpty() ? confirmed : 0; }
    boolean awaiting() { return !pending.isEmpty(); }
    void enableRegions() { cumulative = true; }
    long anchor() { return confirmed; }

    // Keep only rectangles for unacknowledged changes. Their union covers
    // the previous image regardless of which intermediate frames arrived.
    // A size or window change is a barrier until a new full image is confirmed.
    FrameRegion covering(FrameRegion next) {
        if (confirmed == 0 || next == null || (awaiting() && !cumulative)) return null;
        for (Flight flight : pending.values()) {
            if (flight.damage() == null) return null;
            next = next.union(flight.damage());
        }
        return next;
    }
    void invalidate() {
        pending.clear();
        buffered = 0;
        confirmed = next = 0;
    }
    void path(boolean direct) {
        if (this.direct == direct) return;
        this.direct = direct;
        window = 1;
        stable = 0;
        smoothed = 0;
        smallRun = lateRun = 0;
    }
    boolean available(long now) { return available(now,false); }
    boolean available(long now, boolean interactive) {
        if (now < next) return false;
        if (pending.isEmpty()) return true;
        long age = now-pending.values().iterator().next().sent();
        if (age >= 6500) {
            // Recover using a full image and ignore later, stale ACKs.
            invalidate();
            tier = WIDTH.length-1;
            window = 1;
            smallRun = lateRun = stable = 0;
            return true;
        }
        if (direct || age >= 1350 || buffered >= MAX_IN_FLIGHT_BYTES) return false;
        if (interactive && cumulative && smoothed >= 480) {
            // On a slow control relay a burst of overlapping tiles can leave
            // the next capture waiting behind its entire round trip. Bound
            // that burst. With just one small update still outstanding we
            // may sample again without waiting past the input deadline.
            if (pending.size() == 1 && confirmed != 0 && age >= 620 && buffered <= 12 * 1024) return true;
            if (buffered >= 8 * 1024 || (pending.size() >= 2 && buffered >= 5 * 1024)) return false;
        }
        if (pending.size() >= window) return false;
        // Avoid a burst of large images while the first image at a new
        // resolution is still unconfirmed.
        return pending.size() < 2 || !cumulative || pending.values().iterator().next().damage() != null;
    }
    void sent(long sequence, long now, boolean changed, int bytes, FrameRegion damage) {
        // Still frames refer only to a confirmed image and do not block motion.
        if (changed) {
            pending.put(sequence,new Flight(now,bytes,damage));
            buffered += bytes;
            next = now + GAP[tier];
        }
    }
    long acknowledged(long sequence, long now) {
        Flight reply = pending.get(sequence);
        if (reply == null || now < reply.sent()) return -1;
        // ACK of a later full frame also retires dropped intermediate frames.
        var entries = pending.entrySet().iterator();
        while (entries.hasNext()) {
            var entry = entries.next();
            if (entry.getKey() > sequence) break;
            buffered -= entry.getValue().bytes();
            entries.remove();
        }
        long delay = now - reply.sent();
        confirmed = sequence;
        boolean rising = smoothed > 0 && delay > smoothed + Math.max(220,smoothed/2);
        smoothed = smoothed == 0 ? delay : (7*smoothed+delay)/8;
        lateRun = delay >= 1050 ? lateRun+1 : 0;
        if (reply.bytes() <= 5*1024) smallRun = Math.min(smallRun+1,8);
        else if (reply.bytes() > 20*1024) smallRun = 0;

        if (delay >= 1400 || lateRun >= 3 || (rising && reply.bytes()>24*1024)) {
            // A train of late acknowledgements represents one stall. Repeated
            // resolution changes would keep forcing expensive full frames.
            if (now-lastReduction >= 1400) {
                tier = Math.min(WIDTH.length-1,tier+1);
                lastReduction = now;
            }
            stable = 0;
            window = Math.max(1,window/2);
        } else if (rising || delay >= 1000) {
            stable = 0;
            window = Math.max(1,window-1);
        } else {
            boolean light = cumulative && smallRun >= 3 && smoothed < 950;
            if (!direct) {
                int target = Math.min(light ? 12 : 5,Math.max(1,(int)(smoothed/GAP[tier])+1));
                window = Math.min(target,window+1);
            }
            if (++stable >= 6 && now-lastReduction >= 2600) {
                int floor = smoothed < 330 || light ? 0 : 1;
                if (tier > floor) tier--;
                stable = 0;
            }
        }
        return delay;
    }
}

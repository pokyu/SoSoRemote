package dev.pokyu.sosoremote;

/**
 * One unacknowledged change at a time. Once an image is displayed, later
 * records may refer to those exact pixels. Never chain from a dropped image.
 * A stalled link gets a new independent image, not a queue of stale changes.
 */
final class FramePacer {
    private static final int[] WIDTH = {1280,1080,900,760,640,520};
    private static final int[] QUALITY = {82,76,70,65,59,53};
    private static final int[] GAP = {65,85,115,150,230,320};
    private long next, sentAt, awaiting, confirmed;
    private int tier = 4, stable;

    int dimension() { return WIDTH[tier]; }
    int quality() { return QUALITY[tier]; }
    long base() { return confirmed; }
    boolean available(long now) {
        if (now < next) return false;
        if (awaiting == 0) return true;
        if (now - sentAt < 6500) return false;
        // Recover from a lost acknowledgement by starting with a full image.
        confirmed = awaiting = 0;
        tier = WIDTH.length-1;
        stable = 0;
        return true;
    }
    void sent(long sequence, long now, boolean changed) {
        // A 73-byte "still" only refers to an already confirmed image.
        // Missing its ACK must never hold up the next visible change.
        if (changed) {
            awaiting = sequence;
            sentAt = now;
            next = now + GAP[tier];
        }
    }
    long acknowledged(long sequence, long now) {
        if (sequence <= 0 || sequence != awaiting || now < sentAt) return -1;
        awaiting = 0;
        long delay = now-sentAt;
        confirmed = sequence;
        if (delay > 1300) {
            tier = Math.min(WIDTH.length-1,tier+1);
            stable = 0;
        } else if (delay < 950 && ++stable >= 5) {
            tier = Math.max(delay < 330 ? 0 : 1,tier-1);
            stable = 0;
        }
        return delay;
    }
}

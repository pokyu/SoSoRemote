package dev.pokyu.sosoremote;

/** Only an actual image from the current window may extend input freshness. */
final class CaptureAge {
    private int revision;
    private long time = -1;
    void observe(int rev, long captured) {
        revision = rev;
        time = captured;
    }
    long captured(int rev) { return revision == rev ? time : -1; }
    // Input can spend another full network round trip in transit. On a
    // static screen, only one heartbeat may use a newly sampled frame.
    boolean canConfirm(int rev, long sent, long now) {
        long last = captured(rev);
        return last >= 0 && last > sent && last <= now && now-last <= 250;
    }
}

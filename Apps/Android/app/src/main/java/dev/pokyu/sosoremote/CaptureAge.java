package dev.pokyu.sosoremote;

/** Only an actual image from the current window may extend input freshness. */
final class CaptureAge {
    static final long STILL_INTERVAL_MS = 520;
    private int revision;
    private long time = -1;
    private long requestedAt;

    // Only the encoder thread binds and requests a refresh. Ignore a
    // callback from a previous window even if no new image has arrived.
    void bind(int rev, long now) {
        revision = rev;
        time = -1;
        requestedAt = now;
    }
    boolean request(int rev, long now) {
        if (rev != revision) return false;
        requestedAt = now;
        return true;
    }
    boolean needsRefresh(int rev, boolean hasBase, long sent, long now) {
        if (rev != revision || now-requestedAt < 500) return false;
        // A missed first callback must be recoverable, even in view-only mode.
        return !hasBase || (TouchPolicy.acceptsInput(rev) && now-sent >= STILL_INTERVAL_MS &&
                !canConfirm(rev,sent,now));
    }
    void observe(int rev, long captured) {
        if (revision == rev) time = captured;
    }
    long captured(int rev) { return revision == rev ? time : -1; }
    static boolean recent(long captured, long now) {
        return captured >= 0 && captured <= now && now - captured <= 250;
    }
    // Input can spend another full network round trip in transit. On a
    // static screen, only one heartbeat may use a newly sampled frame.
    boolean canConfirm(int rev, long sent, long now) {
        long last = captured(rev);
        return last > sent && recent(last,now);
    }
}

package dev.pokyu.sosoremote;

import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.security.SecureRandom;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.LockSupport;

/**
 * Optional acceleration of a consented session. The directory connection
 * stays open and authoritative. No record is sent until a round-trip proof.
 * A missing image acknowledgement falls back to the SAME encrypted record.
 * Gestures are never queued for retry over a stalled link.
 */
final class DirectAssist {
    interface Events {
        void offer(String hint);
        void received(byte[] sealed);
        void displayed(long sequence);
        void relay(byte[] sealed);
        void status(boolean direct);
        void stopped();
        void fallback();
        void debug(String message);
    }
    private final AssistCipher.DatagramKeys keys;
    private final boolean host;
    private final Events events;
    private final CountDownLatch resolved = new CountDownLatch(1);
    private final ArrayBlockingQueue<byte[]> queue = new ArrayBlockingQueue<>(4);
    private final DatagramRecords records;
    private volatile String hint;
    private volatile boolean direct, stopped, relayOnly;
    private volatile long lastLease = now();
    private volatile long displayed;
    private long lastShown;
    private byte[] pending;
    private long due;
    private int attempts;
    private DatagramSocket socket;

    DirectAssist(AssistCipher.DatagramKeys keys, boolean host, Events events) {
        this.keys = keys;
        this.host = host;
        this.events = events;
        records = new DatagramRecords(host ? AssistCipher.INPUT_LIMIT : AssistCipher.FRAME_LIMIT);
    }
    void start() { new Thread(this::connect,"SoSo public path").start(); }
    void accept(String candidate) {
        if (candidate == null || candidate.length() != 48 || hint != null) return;
        hint = candidate;
        resolved.countDown();
    }
    void renew() { lastLease = now(); }
    synchronized boolean send(byte[] sealed) {
        return direct && !relayOnly && !stopped && now()-lastLease < 9000 && queue.offer(sealed);
    }
    void displayed(long sequence) { displayed = sequence; }
    void useRelay() { relayOnly = true; resolved.countDown(); }
    void close() { stopped = true; resolved.countDown(); }

    private static long now() { return System.nanoTime()/1_000_000; }
    private void sendPacket(byte[] body) throws Exception {
        byte[] signed = keys.sign(body);
        socket.send(new DatagramPacket(signed,signed.length));
    }
    private void sendRecord(byte[] data) throws Exception {
        long seq = AssistCipher.sequence(data);
        for (int i=0; i*DatagramRecords.PART < data.length && !stopped && !relayOnly; i++) {
            sendPacket(DatagramRecords.chunk(data,seq,i));
            if ((i&7) == 7) LockSupport.parkNanos(1_000_000);
        }
    }
    private void connect() {
        try (DatagramSocket link = new DatagramSocket()) {
            socket = link;
            socket.setReceiveBufferSize(1<<20);
            PublicMapping local = PublicMapping.discover(socket);
            if (stopped || relayOnly) return;
            if (local == null) { events.debug("Public mapping unavailable"); return; }
            events.offer(keys.sealHint(local.bytes()));
            if (!resolved.await(14,TimeUnit.SECONDS) || stopped || relayOnly) return;
            PublicMapping remote = PublicMapping.read(keys.openHint(hint));
            if (remote == null) return;
            events.debug("Public mapping received");
            socket.connect(remote.address());
            exchange(socket);
        } catch (Exception failure) {
            if (!stopped) events.debug("Path unavailable "+failure.getClass().getSimpleName());
        } finally {
            if (!stopped && socket != null && !socket.isConnected()) events.status(false);
        }
    }

    // Discovery has already selected a validated public peer. Packet exchange
    // owns neither the socket lifetime nor the account connection.
    void exchange(DatagramSocket connected) throws Exception {
        socket = connected;
        try {
            socket.setSoTimeout(12);
            pump();
        } finally {
            boolean wasDirect;
            synchronized (this) { wasDirect = direct; direct = false; }
            if (wasDirect) {
                try {
                    byte[] last = DatagramRecords.header(stopped ? DatagramRecords.STOP : DatagramRecords.FALLBACK,1);
                    sendPacket(last);
                    sendPacket(last);
                } catch (Exception ignored) { /* Independent notification below. */ }
            }
            if (!stopped) {
                if (wasDirect && !relayOnly) events.fallback();
                events.status(false);
                // Frames are idempotent. Never replay a queued touch on another path.
                if (host) {
                    if (pending != null) events.relay(pending);
                    byte[] message;
                    while ((message = queue.poll()) != null) events.relay(message);
                }
            }
            queue.clear();
        }
    }

    private void pump() throws Exception {
        boolean inbound = false;
        long next = 0, deadline = now()+12000, challenge = 0;
        byte[] data = new byte[DatagramRecords.MAX+1];
        DatagramPacket input = new DatagramPacket(data,data.length);
        while (!stopped && !relayOnly) {
            long time = now();
            if (time > deadline || time-lastLease > 9000) return;
            if (time >= next) {
                if (challenge == 0) challenge = new SecureRandom().nextLong() | 1L;
                sendPacket(DatagramRecords.header(DatagramRecords.PROBE,challenge));
                next = time+(direct ? 1200 : 390);
            }
            if (direct) {
                if (!host && displayed > lastShown) {
                    lastShown = displayed;
                    sendPacket(DatagramRecords.header(DatagramRecords.SHOWN,lastShown));
                    sendPacket(DatagramRecords.header(DatagramRecords.SHOWN,lastShown));
                }
                if (pending != null && time >= due) {
                    if (++attempts > 1) return;
                    sendRecord(pending);
                    due = now()+420;
                }
                if (pending == null) {
                    byte[] record = queue.poll();
                    if (record != null) {
                        if (host) {
                            pending = record;
                            attempts = 0;
                            due = time+200;
                        }
                        sendRecord(record);
                        if (!host) sendRecord(record);
                    }
                }
            }
            input.setLength(data.length);
            try { socket.receive(input); } catch (SocketTimeoutException unused) { continue; }
            int length = input.getLength();
            if (length < DatagramRecords.HEADER+DatagramRecords.TAG || length > DatagramRecords.MAX ||
                    !keys.verified(data,length)) continue;
            if (!inbound) { inbound = true; events.debug("Peer datagram received"); }
            long number = ByteBuffer.wrap(data).getLong(1);
            if (data[0] == DatagramRecords.CHUNK) {
                if (!direct) continue;
                if (!host && lastShown > 0 && number == lastShown) {
                    if (ByteBuffer.wrap(data).getShort(13) == 0)
                        sendPacket(DatagramRecords.header(DatagramRecords.SHOWN,lastShown));
                    continue;
                }
                byte[] complete = records.add(data,length);
                if (complete != null) events.received(complete);
                continue;
            }
            if (length != DatagramRecords.HEADER+DatagramRecords.TAG) continue;
            switch (data[0]) {
                case DatagramRecords.PROBE -> sendPacket(DatagramRecords.header(DatagramRecords.ECHO,number));
                case DatagramRecords.ECHO -> {
                    if (challenge == 0 || number != challenge) continue;
                    challenge = 0;
                    deadline = now()+4300;
                    if (!direct && !stopped && !relayOnly) {
                        direct = true;
                        events.status(true);
                    }
                }
                case DatagramRecords.SHOWN -> {
                    if (direct && host && pending != null && number == AssistCipher.sequence(pending)) {
                        pending = null;
                        events.displayed(number);
                    }
                }
                case DatagramRecords.FALLBACK -> { useRelay(); return; }
                case DatagramRecords.STOP -> { if (direct) { stopped = true; events.stopped(); return; } }
                default -> { }
            }
        }
    }
}

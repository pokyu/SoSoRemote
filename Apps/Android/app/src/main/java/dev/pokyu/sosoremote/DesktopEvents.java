package dev.pokyu.sosoremote;

import java.io.IOException;
import java.util.ArrayDeque;
import java.util.List;

/** Never build a growing backlog of gestures, or drop one half of a key press. */
final class DesktopEvents {
    private record Record(DesktopInput input,long receipt,double arrival) {}
    record Packet(byte[] data,long epoch) {}
    private long epoch;
    private final ArrayDeque<Record> queue = new ArrayDeque<>();
    private boolean viewing;
    private boolean shown, closed;
    DesktopEvents(boolean viewOnly) { viewing = viewOnly; }
    synchronized void shown() { shown = true; }

    synchronized void setViewing(boolean value) throws IOException {
        if (closed || value==viewing) return;
        // Clear unsent input and release held modifiers before closing the gate.
        // Media feedback must keep flowing while the user only watches.
        if (value && shown) submit(List.of(DesktopInput.release()));
        viewing = value;
    }

    synchronized void submit(List<DesktopInput> events) throws IOException {
        if (closed || viewing || !shown) return;
        if (events.size()==1 && events.get(0).kind().equals("release")) {
            epoch++;
            queue.removeIf(record->record.input()!=null);
        }
        if (events.size()+queue.size()>256) throw new IOException("Input queue full");
        for (DesktopInput input:events) {
            if (input.replaceable() && !queue.isEmpty()) {
                DesktopInput prev = queue.getLast().input();
                if (prev != null && input.kind().equals(prev.kind()) && input.code() == prev.code() &&
                        input.flags() == prev.flags()) queue.removeLast();
            }
            queue.add(new Record(input,0,0));
        }
        notifyAll();
    }

    synchronized void feedback(long id,double arrival) throws IOException {
        if (closed) return;
        if (queue.size() >= 256) throw new IOException("Control channel stalled");
        queue.add(new Record(null,id,arrival));
        notifyAll();
    }

    Packet takePacket() throws Exception {
        Record next;
        long stamp;
        synchronized (this) {
            while (queue.isEmpty() && !closed) wait();
            if (closed) return null;
            next = queue.removeFirst();
            stamp = next.input()==null ? -1 : epoch;
        }
        return new Packet(next.input()!=null ? next.input().bytes() : DesktopInput.ack(next.receipt(),next.arrival()),stamp);
    }

    synchronized boolean current(Packet packet) {
        return !closed && (packet.epoch()==-1 || packet.epoch()==epoch);
    }

    synchronized void close() { closed = true; queue.clear(); notifyAll(); }
}

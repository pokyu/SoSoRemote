package dev.pokyu.sosoremote;

import java.io.IOException;
import java.io.InterruptedIOException;
import java.util.UUID;
import java.util.concurrent.TimeUnit;
import okhttp3.Response;
import okhttp3.WebSocket;
import okhttp3.WebSocketListener;
import okio.Buffer;
import okio.ByteString;

/** WebSocket is a byte stream here. The gateway may coalesce or split records. */
final class DesktopSocket extends WebSocketListener implements AutoCloseable {
    private final Buffer buffer = new Buffer();
    private WebSocket socket;
    private boolean closed;

    void open(Directory directory, AccountStore.Login login, UUID relayID) throws IOException {
        synchronized (this) {
            if (closed || socket != null) throw new IOException("Connection closed");
            socket = directory.relay(login,relayID,this);
        }
        if (read(1)[0] != 1) throw new IOException("Relay unavailable");
    }

    synchronized void append(byte[] bytes) {
        if (closed) return;
        if (bytes.length > 262144 || buffer.size()+bytes.length > 8*1024*1024) {
            close();
            return;
        }
        buffer.write(bytes);
        notifyAll();
    }

    synchronized byte[] read(int length) throws IOException {
        if (length < 1 || length > 65536+16) throw new IOException("Invalid record");
        long deadline = System.nanoTime()+TimeUnit.SECONDS.toNanos(60);
        while (!closed && buffer.size() < length) {
            long left = deadline-System.nanoTime();
            if (left <= 0) throw new IOException("Relay timed out");
            try { TimeUnit.NANOSECONDS.timedWait(this,left); }
            catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                throw new InterruptedIOException();
            }
        }
        if (closed) throw new IOException("Relay disconnected");
        return buffer.readByteArray(length);
    }

    synchronized void write(byte[] bytes) throws IOException {
        if (closed || socket == null || socket.queueSize() > 262144 || !socket.send(ByteString.of(bytes)))
            throw new IOException("Relay unavailable");
    }

    @Override public void onMessage(WebSocket ws,ByteString data) { append(data.toByteArray()); }
    @Override public void onMessage(WebSocket ws,String text) { close(); }
    @Override public void onClosing(WebSocket ws,int code,String reason) { close(); }
    @Override public void onClosed(WebSocket ws,int code,String reason) { close(); }
    @Override public void onFailure(WebSocket ws,Throwable failure,Response response) { close(); }

    @Override public synchronized void close() {
        if (closed) return;
        closed = true;
        buffer.clear();
        notifyAll();
        if (socket != null) socket.cancel();
    }
}

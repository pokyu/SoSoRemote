package dev.pokyu.sosoremote;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.MediaCodec;
import android.media.MediaFormat;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.view.Surface;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/** Decode on the media reader / codec thread. No queue of full bitmaps on the UI thread. */
final class DesktopPlayer implements AutoCloseable {
    interface Display {
        void image(int width,int height,Bitmap jpeg);
        void unsupported();
    }
    private final Handler main = new Handler(android.os.Looper.getMainLooper());
    private final Surface surface;
    private final Display display;
    private final AtomicReference<Bitmap> newest = new AtomicReference<>();
    private volatile Decoder decoder;
    private volatile boolean closed;

    DesktopPlayer(Surface surface,Display display) {
        this.surface = surface;
        this.display = display;
    }

    void frame(DesktopMedia.Frame frame) throws Exception {
        if (closed) return;
        if (frame.video()) {
            try {
                AvcUnit unit = AvcUnit.parse(frame.bytes());
                Decoder active = decoder;
                if (active==null || !Arrays.equals(unit.sps(),active.sps) || !Arrays.equals(unit.pps(),active.pps)) {
                    active = replace(unit);
                }
                if (active != null) active.put(unit.sample());
            } catch (IOException | RuntimeException unsupported) { throw new DesktopMedia.LegacyRequired(); }
            return;
        }
        if (decoder!=null) replace(null);
        BitmapFactory.Options opts = new BitmapFactory.Options();
        opts.inJustDecodeBounds = true;
        byte[] bytes = frame.bytes();
        BitmapFactory.decodeByteArray(bytes,0,bytes.length,opts);
        if (opts.outWidth<1 || opts.outHeight<1 || opts.outWidth>3840 || opts.outHeight>3840 ||
                (long)opts.outWidth*opts.outHeight>12_000_000L) throw new IOException("Image bounds");
        opts.inJustDecodeBounds = false;
        if (Runtime.getRuntime().maxMemory()<200L*1024*1024 && opts.outWidth*opts.outHeight > 5000000)
            opts.inSampleSize = 2;
        Bitmap picture = BitmapFactory.decodeByteArray(bytes,0,bytes.length,opts);
        if (picture==null) throw new IOException("Invalid picture");
        Bitmap old = newest.getAndSet(picture);
        if (old == null) main.post(()->{
            Bitmap last = newest.getAndSet(null);
            if (last!=null && !closed && decoder==null)
                display.image(last.getWidth(),last.getHeight(),last);
        });
        else old.recycle();
    }

    private synchronized Decoder replace(AvcUnit unit) throws IOException {
        if (decoder!=null) decoder.close();
        decoder = null;
        if (closed || unit==null) return null;
        Decoder next = new Decoder(unit);
        decoder = next;
        try {
            next.start();
            return next;
        } catch (RuntimeException failure) {
            decoder = null;
            next.close();
            throw failure;
        }
    }

    // A queued output is not yet visible. Enable input only when the
    // TextureView has acquired a real frame from this particular decoder.
    void onTextureUpdated() {
        Decoder current = decoder;
        if (!closed && current!=null && current.hasOutput && !current.visible) {
            current.visible = true;
            display.image(current.width,current.height,null);
        }
    }

    @Override public synchronized void close() {
        if (closed) return;
        closed = true;
        if (decoder!=null) decoder.close();
        decoder = null;
        newest.set(null);
        main.removeCallbacksAndMessages(null);
        surface.release();
    }

    private final class Decoder extends MediaCodec.Callback {
        private final byte[] sps,pps;
        private final int width,height;
        private final MediaCodec codec;
        private final HandlerThread callbacks = new HandlerThread("Desktop AVC");
        private final ArrayBlockingQueue<Integer> slots = new ArrayBlockingQueue<>(64);
        private volatile boolean stopped,hasOutput,visible;
        private long stamp;

        Decoder(AvcUnit unit) throws IOException {
            sps=unit.sps(); pps=unit.pps();
            width=unit.width(); height=unit.height();
            codec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC);
        }

        void start() {
            MediaFormat format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC,width,height);
            format.setByteBuffer("csd-0",ByteBuffer.wrap(sps));
            format.setByteBuffer("csd-1",ByteBuffer.wrap(pps));
            format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE,DesktopMedia.LIMIT);
            if (Build.VERSION.SDK_INT>=30) format.setInteger(MediaFormat.KEY_LOW_LATENCY,1);
            callbacks.start();
            codec.setCallback(this,new Handler(callbacks.getLooper()));
            codec.configure(format,surface,null,0);
            codec.start();
            main.postDelayed(()->{ if (live() && !visible) display.unsupported(); },4500);
        }

        private boolean live() { return !closed && !stopped && decoder==this; }

        void put(byte[] sample) throws Exception {
            Integer index = slots.poll(1200,TimeUnit.MILLISECONDS);
            if (!live()) return;
            if (index==null) throw new IOException("Decoder stalled");
            ByteBuffer input = codec.getInputBuffer(index);
            if (input==null || input.capacity()<sample.length) throw new IOException("Codec input");
            input.clear();
            input.put(sample);
            stamp = Math.max(stamp+1,System.nanoTime()/1000);
            codec.queueInputBuffer(index,0,sample.length,stamp,0);
        }

        @Override public void onInputBufferAvailable(MediaCodec codec,int index) {
            if (live() && !slots.offer(index)) display.unsupported();
        }
        @Override public void onOutputBufferAvailable(MediaCodec codec,int index,MediaCodec.BufferInfo info) {
            if (!live()) return;
            try {
                boolean frame = info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG)==0;
                if (frame) hasOutput = true;
                codec.releaseOutputBuffer(index,frame);
            } catch (IllegalStateException invalid) { if (live()) display.unsupported(); }
        }
        @Override public void onError(MediaCodec codec,MediaCodec.CodecException e) {
            if (live()) display.unsupported();
        }
        @Override public void onOutputFormatChanged(MediaCodec codec,MediaFormat format) { }

        void close() {
            stopped = true;
            try { codec.release(); }
            finally { callbacks.quitSafely(); }
        }
    }
}

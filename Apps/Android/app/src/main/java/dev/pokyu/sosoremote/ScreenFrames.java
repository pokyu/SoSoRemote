package dev.pokyu.sosoremote;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.media.Image;
import android.os.Build;
import android.os.SystemClock;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;

/** The full image format is also used by the iOS broadcast extension. */
final class ScreenFrames {
    private ScreenFrames() {}
    private static Bitmap capture(Image frame, int edge) {
        Image.Plane plane = frame.getPlanes()[0];
        int width = frame.getWidth(), height = frame.getHeight();
        if (plane.getPixelStride() != 4) throw new IllegalStateException("Pixel format");
        ByteBuffer pixels = plane.getBuffer();
        int stride = plane.getRowStride();
        if (stride != width*4) {
            ByteBuffer tight = ByteBuffer.allocateDirect(width*height*4);
            for (int row=0;row<height;row++) {
                pixels.limit(row*stride + width*4).position(row*stride);
                tight.put(pixels);
            }
            tight.flip();
            pixels = tight;
        }
        Bitmap image = Bitmap.createBitmap(width,height,Bitmap.Config.ARGB_8888);
        image.copyPixelsFromBuffer(pixels);
        float ratio = Math.min(1f,(float)edge/Math.max(width,height));
        if (ratio >= 1) return image;
        Bitmap scaled = Bitmap.createScaledBitmap(image,Math.max(1,Math.round(width*ratio)),
                Math.max(1,Math.round(height*ratio)),true);
        if (image != scaled) image.recycle();
        return scaled;
    }

    record Pixels(int width,int height,int revision,int[] data) {}
    record Update(byte[] bytes,Pixels pixels,FrameRegion damage) {}
    static byte[] still(int revision, long base) {
        return ByteBuffer.allocate(13).putInt(revision).put((byte)FrameRegion.STILL).putLong(base).array();
    }
    static Update encode(Image frame, int rev, FramePacer pace, Pixels last) {
        Bitmap image = capture(frame,pace.dimension());
        try {
            int w = image.getWidth(), h = image.getHeight();
            Pixels current = new Pixels(w,h,rev,new int[w*h]);
            image.getPixels(current.data,0,w,0,0,w,h);
            FrameRegion patch = null, damage = null;
            if ((pace.awaiting() || pace.base() > 0) && last != null && rev == last.revision &&
                    last.width == w && last.height == h) {
                damage = FrameRegion.changes(last.data,current.data,w,h);
                if (damage == null) return null;
                FrameRegion area = pace.covering(damage);
                if (area != null && area.width()*area.height()*5 < w*h*4) patch = area;
            }
            if (patch != null) {
                Bitmap crop = Bitmap.createBitmap(image,patch.x(),patch.y(),patch.width(),patch.height());
                if (image != crop) image.recycle();
                image = crop;
            }
            ByteArrayOutputStream compressed = new ByteArrayOutputStream(16384);
            int header = patch == null ? 4 : 17;
            for (int quality : new int[]{pace.quality(),40,24}) {
                compressed.reset();
                Bitmap.CompressFormat format = Build.VERSION.SDK_INT >= 30 ?
                        Bitmap.CompressFormat.WEBP_LOSSY : Bitmap.CompressFormat.WEBP;
                if (image.compress(format,quality,compressed) &&
                        compressed.size() <= AssistCipher.FRAME_LIMIT-60-header) {
                    ByteBuffer body = ByteBuffer.allocate(header+compressed.size()).putInt(rev);
                    if (patch != null) body.put((byte)(pace.awaiting() ? FrameRegion.CUMULATIVE : FrameRegion.PATCH))
                            .putLong(pace.anchor())
                            .putShort((short)patch.x()).putShort((short)patch.y());
                    return new Update(body.put(compressed.toByteArray()).array(),current,damage);
                }
            }
            throw new IllegalStateException("Frame too large");
        } finally { image.recycle(); }
    }

    static SoSoRemote.Image decode(byte[] data, long sequence, SoSoRemote.Image previous) {
        ByteBuffer body = ByteBuffer.wrap(data);
        int revision = body.getInt(), offset = 4;
        if (revision <= 0 || data.length < 6) throw new IllegalArgumentException("Invalid image");
        int x = 0, y = 0;
        if (data[4] == FrameRegion.STILL || data[4] == FrameRegion.PATCH || data[4] == FrameRegion.CUMULATIVE) {
            body.get();
            if (previous == null || previous.revision() != revision || previous.sequence() >= sequence ||
                    !FrameRegion.matches(data[4],body.getLong(),previous.base()))
                throw new IllegalArgumentException("Invalid reference image");
            if (data[4] == FrameRegion.STILL) {
                if (body.hasRemaining()) throw new IllegalArgumentException("Invalid refresh");
                return new SoSoRemote.Image(previous.bitmap(),revision,sequence,previous.base(),SystemClock.elapsedRealtime());
            }
            x = body.getShort() & 65535;
            y = body.getShort() & 65535;
            offset = body.position();
        }
        boolean jpeg = data.length > offset+2 && data[offset] == -1 && data[offset+1] == (byte)0xd8;
        boolean webp = data.length > offset+12 && body.getInt(offset) == 0x52494646 && body.getInt(offset+8) == 0x57454250;
        if (!jpeg && !webp) throw new IllegalArgumentException("Invalid image");
        BitmapFactory.Options options = new BitmapFactory.Options();
        options.inJustDecodeBounds = true;
        BitmapFactory.decodeByteArray(data,offset,data.length-offset,options);
        int w = options.outWidth, h = options.outHeight;
        FrameRegion area = new FrameRegion(x,y,w,h);
        if (!area.inside(1600,1600) || (offset != 4 &&
                !area.inside(previous.bitmap().getWidth(),previous.bitmap().getHeight())))
            throw new IllegalArgumentException("Invalid region");
        Bitmap image = BitmapFactory.decodeByteArray(data,offset,data.length-offset);
        if (image == null || image.getWidth() != w || image.getHeight() != h)
            throw new IllegalArgumentException("Invalid pixels");
        if (offset != 4) {
            Bitmap canvas = previous.bitmap().copy(Bitmap.Config.ARGB_8888,true);
            new Canvas(canvas).drawBitmap(image,x,y,null);
            image.recycle();
            image = canvas;
        }
        return new SoSoRemote.Image(image,revision,sequence,sequence,SystemClock.elapsedRealtime());
    }
}

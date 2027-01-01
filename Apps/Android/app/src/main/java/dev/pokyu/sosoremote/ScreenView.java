package dev.pokyu.sosoremote;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.os.SystemClock;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;

/** Map only the actual fitted photo. Bars, multi-touch and a changed screen cancel the gesture. */
final class ScreenView extends View {
    private final Paint pixels = new Paint(Paint.FILTER_BITMAP_FLAG);
    private final Paint dot = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final RectF image = new RectF();
    private final int slop;
    private final SoSoRemote app;
    private SoSoRemote.Image frame;
    private TouchPolicy.Picture latest, drawn;
    private float x, y, downX, downY;
    private long started;
    private TouchPolicy.Press press;
    private long mark;

    public ScreenView(Context context) { this(context,(SoSoRemote)context.getApplicationContext()); }
    ScreenView(Context context, SoSoRemote app) {
        super(context);
        this.app = app;
        slop = ViewConfiguration.get(context).getScaledTouchSlop();
        setBackgroundColor(Color.BLACK);
        setContentDescription(app.control ? "对方屏幕，可点按或滑动" : "对方屏幕，仅观看");
    }
    void clear() {
        press = null;
        mark = 0;
        frame = null;
        latest = drawn = null;
        image.setEmpty();
        invalidate();
    }
    void update(SoSoRemote.Image next) {
        long now = SystemClock.elapsedRealtime();
        latest = new TouchPolicy.Picture(next.revision(),next.sequence(),next.bitmap().getWidth(),
                next.bitmap().getHeight(),next.shown());
        if (drawn != null && !drawn.usable(latest,now)) drawn = null;
        if (press != null && !press.picture().usable(latest,now)) press = null;
        frame = next;
        invalidate();
    }
    private void fit() {
        if (frame == null) return;
        float w = frame.bitmap().getWidth(), h = frame.bitmap().getHeight();
        float scale = Math.min(getWidth()/w,getHeight()/h);
        float dx = (getWidth()-w*scale)*0.5f, dy = (getHeight()-h*scale)*0.5f;
        image.set(dx,dy,dx+w*scale,dy+h*scale);
    }
    @Override protected void onSizeChanged(int w,int h,int oldW,int oldH) {
        press = null;
        drawn = null;
        image.setEmpty();
    }
    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        if (frame != null) {
            fit();
            canvas.drawBitmap(frame.bitmap(),null,image,pixels);
            drawn = latest;
        }
        float amount = (SystemClock.elapsedRealtime()-mark)/300f;
        boolean tracking = press != null;
        if (tracking || amount < 1) {
            dot.setColor(0xff40d5ff);
            dot.setAlpha(tracking ? 160 : Math.max(0,(int)(155*(1-amount))));
            canvas.drawCircle(x,y,getResources().getDisplayMetrics().density*(tracking ? 10 : 12+8*amount),dot);
            if (!tracking) postInvalidateOnAnimation();
        }
    }
    // A synthetic accessibility click must not create a remote touch at an arbitrary coordinate.
    @Override public boolean performClick() { return super.performClick(); }
    @Override public boolean onTouchEvent(MotionEvent event) {
        long now = SystemClock.elapsedRealtime();
        if (!app.control || drawn == null || !drawn.usable(latest,now)) {
            press = null;
            invalidate();
            return false;
        }
        x = event.getX();
        y = event.getY();
        if (event.getPointerCount() != 1 || !image.contains(x,y) || event.getActionMasked() == MotionEvent.ACTION_CANCEL) {
            press = null;
            invalidate();
            return true;
        }
        if (event.getActionMasked() == MotionEvent.ACTION_DOWN) {
            started = event.getEventTime();
            downX = x;
            downY = y;
            press = new TouchPolicy.Press(drawn,(x-image.left)/image.width(),(y-image.top)/image.height());
        } else if (event.getActionMasked() == MotionEvent.ACTION_UP && press != null) {
            TouchPolicy.Press start = press;
            press = null;
            long elapsed = event.getEventTime()-started;
            if (elapsed >= 0 && elapsed <= 1200 && start.picture().usable(latest,now)) {
                boolean tap = Math.hypot(x-downX,y-downY) < slop;
                app.gesture(start.finish(tap ? start.x() : (x-image.left)/image.width(),
                        tap ? start.y() : (y-image.top)/image.height(),tap ? 65 : (int)Math.max(100,Math.min(700,elapsed))));
                if (tap) performClick();
                mark = SystemClock.elapsedRealtime();
            }
        }
        invalidate();
        return true;
    }
}

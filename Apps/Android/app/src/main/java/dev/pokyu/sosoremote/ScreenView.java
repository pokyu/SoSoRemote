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
    private float x, y, downX, downY;
    private long started;
    private int revision;
    private boolean tracking;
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
        tracking = false;
        mark = 0;
        frame = null;
        image.setEmpty();
        removeCallbacks(check);
        invalidate();
    }
    void update(SoSoRemote.Image next) {
        if (frame == null || next.revision() != frame.revision() ||
                next.bitmap().getWidth() != frame.bitmap().getWidth() || next.bitmap().getHeight() != frame.bitmap().getHeight()) {
            tracking = false;
        }
        frame = next;
        if (app.control) {
            removeCallbacks(check);
            postDelayed(check,1850);
        }
        fit();
        invalidate();
    }
    private final Runnable check = this::invalidate;
    @Override protected void onDetachedFromWindow() {
        removeCallbacks(check);
        super.onDetachedFromWindow();
    }
    private void fit() {
        if (frame == null) return;
        float w = frame.bitmap().getWidth(), h = frame.bitmap().getHeight();
        float scale = Math.min(getWidth()/w,getHeight()/h);
        float dx = (getWidth()-w*scale)*0.5f, dy = (getHeight()-h*scale)*0.5f;
        image.set(dx,dy,dx+w*scale,dy+h*scale);
    }
    @Override protected void onSizeChanged(int w,int h,int oldW,int oldH) {
        tracking = false;
        fit();
    }
    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        if (frame != null) canvas.drawBitmap(frame.bitmap(),null,image,pixels);
        boolean stale = frame != null && SystemClock.elapsedRealtime()-frame.shown() > 1800;
        if (app.control && frame != null && (stale || !TouchPolicy.acceptsInput(frame.revision()))) {
            float density = getResources().getDisplayMetrics().density;
            dot.setColor(0xdc182638);
            float w = Math.min(getWidth()/2f,102*density), mid = getWidth()/2f;
            canvas.drawRoundRect(mid-w,10*density,mid+w,44*density,17*density,17*density,dot);
            dot.setColor(Color.WHITE);
            dot.setTextSize(13*density);
            dot.setTextAlign(Paint.Align.CENTER);
            canvas.drawText(stale ? "正在刷新画面，操作已暂停" : "仅观看，请对方打开全屏应用",mid,32*density,dot);
            return;
        }
        float amount = (SystemClock.elapsedRealtime()-mark)/300f;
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
        if (frame == null || !app.control || !TouchPolicy.acceptsInput(frame.revision())
                || SystemClock.elapsedRealtime()-frame.shown() > 1800) { tracking = false; return false; }
        x = event.getX();
        y = event.getY();
        if (event.getPointerCount() != 1 || !image.contains(x,y) || event.getActionMasked() == MotionEvent.ACTION_CANCEL) {
            tracking = false;
            invalidate();
            return true;
        }
        if (event.getActionMasked() == MotionEvent.ACTION_DOWN) {
            started = event.getEventTime();
            tracking = true;
            downX = x;
            downY = y;
            revision = frame.revision();
        } else if (event.getActionMasked() == MotionEvent.ACTION_UP && tracking && revision == frame.revision()) {
            tracking = false;
            long elapsed = event.getEventTime()-started;
            if (elapsed <= 1200) {
                boolean tap = Math.hypot(x-downX,y-downY) < slop;
                float x0 = (downX-image.left)/image.width(), y0 = (downY-image.top)/image.height();
                app.gesture(new TouchPolicy.Touch(x0,y0,tap ? x0 : (x-image.left)/image.width(),
                        tap ? y0 : (y-image.top)/image.height(),tap ? 65 : (int)Math.max(100,Math.min(700,elapsed)),
                        revision,frame.sequence()));
                if (tap) performClick();
                mark = SystemClock.elapsedRealtime();
            }
        }
        invalidate();
        return true;
    }
}

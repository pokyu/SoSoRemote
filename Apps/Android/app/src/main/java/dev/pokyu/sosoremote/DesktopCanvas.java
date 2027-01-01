package dev.pokyu.sosoremote;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.graphics.RectF;
import android.view.HapticFeedbackConstants;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.TextureView;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import java.util.List;
import java.util.function.Consumer;

/** Transparent input layer above the decoder, also paints the portable JPEG path. */
final class DesktopCanvas extends View {
    private final DesktopViewport view = new DesktopViewport();
    private final TextureView video;
    private final DesktopKeyboard keyboard;
    private boolean viewing, focused;
    private final Consumer<List<DesktopInput>> send;
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG|Paint.FILTER_BITMAP_FLAG);
    private final RectF dest = new RectF();
    private final int slop;
    private Bitmap image;
    private int pixelsWide, pixelsHigh;
    private boolean active, dragging, moving, multi, zooming, scrolling, twoTap;
    private float startX,startY,x,y,span,focusX,focusY,priorX,priorY;
    private long lastTap;
    private int clicks, mouseButton=-1;
    private DesktopViewport.Point origin, last;
    private final Runnable hold = ()->{
        if (!canInput() || multi || moving || origin==null) return;
        dragging = true;
        performHapticFeedback(HapticFeedbackConstants.LONG_PRESS);
        pointer("down",origin,0,1,0);
    };

    DesktopCanvas(Context context,TextureView video,boolean viewing,Consumer<List<DesktopInput>> output) {
        super(context);
        this.video = video;
        this.viewing = viewing;
        send = output;
        keyboard = new DesktopKeyboard(this::input,()->android.widget.Toast.makeText(context,
                "请分段输入单行文字，换行请按回车键",android.widget.Toast.LENGTH_SHORT).show());
        slop = ViewConfiguration.get(context).getScaledTouchSlop();
        setFilterTouchesWhenObscured(true);
        setFocusable(true);
        setFocusableInTouchMode(true);
        describeMode();
    }

    private void describeMode() {
        setContentDescription(viewing ? "远程桌面，仅观看" : "远程桌面，点按操作，双指滚动或缩放");
    }
    void setViewing(boolean value) {
        if (viewing==value) return;
        releasePointer();
        keyboard.cancel();
        lastTap=0;
        viewing=value;
        describeMode();
        if (!viewing) restartEditor();
    }
    void focusChanged(boolean focus) {
        if (focused==focus) return;
        focused=focus;
        if (focus) restartEditor();
        else release();
    }
    void restartEditor() {
        if (!canInput()) return;
        requestFocus();
        getContext().getSystemService(InputMethodManager.class).restartInput(this);
    }
    void shortcut(int code,int flags) {
        if (!canInput()) return;
        requestFocus();
        keyboard.moveInsertionPoint(this);
        input(DesktopInput.tap(code,flags));
    }
    void show(int w,int h,Bitmap bitmap) {
        if (pixelsWide!=w || pixelsHigh!=h) {
            release();
            pixelsWide=w;
            pixelsHigh=h;
            view.layout(getWidth(),getHeight(),w,h);
            transform();
            restartEditor();
        }
        image = bitmap;
        video.setAlpha(bitmap==null ? 1f : 0f);
        if (!active) {
            active = true;
            restartEditor();
        }
        invalidate();
    }
    void clear() {
        release();
        active=false;
        image=null;
        video.setAlpha(0);
        invalidate();
    }
    void fit() { view.fit(); transform(); }
    private void transform() {
        if (getWidth()>0 && getHeight()>0 && view.width>0 && view.height>0) {
            Matrix matrix = new Matrix();
            matrix.setScale(view.width/getWidth(),view.height/getHeight());
            matrix.postTranslate(view.left,view.top);
            video.setTransform(matrix);
        }
        invalidate();
    }
    @Override protected void onSizeChanged(int w,int h,int oldw,int oldh) {
        super.onSizeChanged(w,h,oldw,oldh);
        releasePointer();
        view.layout(w,h,pixelsWide,pixelsHigh);
        transform();
    }
    @Override protected void onDraw(Canvas canvas) {
        if (image!=null) {
            dest.set(view.left,view.top,view.left+view.width,view.top+view.height);
            canvas.drawBitmap(image,null,dest,paint);
        }
    }

    private boolean canInput() { return active && focused && !viewing && hasWindowFocus(); }
    private void input(List<DesktopInput> events) { if (canInput()) send.accept(events); }
    private void pointer(String kind,DesktopViewport.Point at,int button,int count,int flags) {
        if (at == null) return;
        if (kind.equals("down")) keyboard.moveInsertionPoint(this);
        input(List.of(DesktopInput.mouse(kind,at.x(),at.y(),button,count,flags)));
    }
    private void releasePointer() {
        removeCallbacks(hold);
        if (active && !viewing && (dragging || mouseButton>=0)) send.accept(List.of(DesktopInput.release()));
        dragging=moving=multi=zooming=scrolling=twoTap=false;
        mouseButton=-1;
        origin=last=null;
    }
    void release() {
        releasePointer();
        keyboard.cancel();
        if (active && !viewing) send.accept(List.of(DesktopInput.release()));
    }
    void toggleKeyboard() {
        if (!canInput()) return;
        requestFocus();
        InputMethodManager manager = getContext().getSystemService(InputMethodManager.class);
        manager.restartInput(this);
        manager.showSoftInput(this,InputMethodManager.SHOW_IMPLICIT);
    }
    @Override public boolean onCheckIsTextEditor() { return active && !viewing; }
    @Override public InputConnection onCreateInputConnection(EditorInfo info) {
        return canInput() ? keyboard.open(this,info) : null;
    }
    @Override public boolean dispatchKeyEvent(KeyEvent event) {
        return canInput() && keyboard.hardware(event) || super.dispatchKeyEvent(event);
    }

    private void click(DesktopViewport.Point point,int code,long time,float tx,float ty) {
        if (!canInput() || point==null) return;
        keyboard.moveInsertionPoint(this);
        if (code==0) view.focus(point);
        countClick(code,time,tx,ty);
        input(List.of(DesktopInput.mouse("down",point.x(),point.y(),code,clicks,0),
                DesktopInput.mouse("up",point.x(),point.y(),code,clicks,0)));
        performClick();
    }
    private void countClick(int code,long time,float tx,float ty) {
        if (code==0 && lastTap!=0 && time-lastTap<=ViewConfiguration.getDoubleTapTimeout() &&
                Math.hypot(tx-priorX,ty-priorY)<slop*2) clicks = Math.min(clicks+1,3);
        else clicks = 1;
        priorX=tx; priorY=ty;
        lastTap=code==0 ? time : 0;
    }
    @Override public boolean performClick() { super.performClick(); return true; }

    private void twoFingers(MotionEvent e,boolean begin) {
        float midX = (e.getX(0)+e.getX(1))/2, midY = (e.getY(0)+e.getY(1))/2;
        float distance = (float)Math.hypot(e.getX(0)-e.getX(1),e.getY(0)-e.getY(1));
        if (begin) {
            focusX=midX; focusY=midY; span=distance;
            twoTap = !moving && !dragging && origin!=null;
            return;
        }
        float dx=midX-focusX, dy=midY-focusY;
        if (!zooming && !scrolling) {
            if (Math.abs(distance-span)>slop*1.4f) zooming=true;
            else if (Math.hypot(dx,dy)>slop) scrolling=true;
            else return;
        }
        twoTap=false;
        if (zooming && span>0) {
            view.magnify(distance/span,focusX,focusY);
            view.pan(dx,dy);
            transform();
        } else if (viewing) {
            view.pan(dx,dy);
            transform();
        } else if (scrolling && origin!=null && view.position(midX,midY)!=null) {
            if (last==null) {
                last=origin;
                pointer("move",origin,0,1,0);
            }
            double scale = Math.min(4,pixelsHigh/Math.max(1,view.height));
            input(List.of(DesktopInput.scroll(dx*scale,dy*scale)));
        }
        focusX=midX; focusY=midY; span=distance;
    }

    @Override public boolean onTouchEvent(MotionEvent event) {
        if (!active) return false;
        if (event.isFromSource(InputDevice.SOURCE_MOUSE)) return mouse(event);
        float tx=event.getX(), ty=event.getY();
        DesktopViewport.Point at=view.position(tx,ty);
        switch (event.getActionMasked()) {
            case MotionEvent.ACTION_DOWN -> {
                releasePointer();
                requestFocus();
                startX=x=tx; startY=y=ty;
                origin=at;
                if (!viewing && origin!=null) postDelayed(hold,ViewConfiguration.getLongPressTimeout());
            }
            case MotionEvent.ACTION_POINTER_DOWN -> {
                removeCallbacks(hold);
                if (!multi && event.getPointerCount()==2) twoFingers(event,true);
                else twoTap=false;
                if (dragging) {
                    send.accept(List.of(DesktopInput.release()));
                    dragging=false;
                }
                multi=true;
            }
            case MotionEvent.ACTION_MOVE -> {
                if (multi) {
                    if (event.getPointerCount()==2) twoFingers(event,false);
                    return true;
                }
                if (!moving && Math.hypot(tx-startX,ty-startY)>slop) {
                    moving=true;
                    removeCallbacks(hold);
                    if (!viewing && !dragging && origin!=null && view.zoom<=1.01f) {
                        dragging=true;
                        pointer("down",origin,0,1,0);
                    }
                }
                if (dragging && at!=null) {
                    last=at;
                    pointer("drag",at,0,1,0);
                } else if (moving && !dragging) {
                    view.pan(tx-x,ty-y);
                    transform();
                }
                x=tx; y=ty;
            }
            case MotionEvent.ACTION_POINTER_UP -> {
                if (twoTap && event.getEventTime()-event.getDownTime()<350)
                    click(origin,1,event.getEventTime(),startX,startY);
                twoTap=false;
            }
            case MotionEvent.ACTION_UP -> {
                removeCallbacks(hold);
                if (dragging) {
                    pointer("up",at!=null ? at : last!=null ? last : origin,0,1,0);
                    dragging=false;
                } else if (!multi && !moving && at!=null && origin!=null)
                    click(at,0,event.getEventTime(),tx,ty);
                releasePointer();
            }
            case MotionEvent.ACTION_CANCEL -> { release(); restartEditor(); }
        }
        return true;
    }

    private boolean mouse(MotionEvent event) {
        if (!canInput()) return true;
        DesktopViewport.Point pos = view.position(event.getX(),event.getY());
        int flags = DesktopKeyboard.flags(event.getMetaState());
        switch (event.getActionMasked()) {
            case MotionEvent.ACTION_DOWN, MotionEvent.ACTION_BUTTON_PRESS -> {
                if (pos==null || mouseButton>=0) return true;
                int button = event.getActionMasked()==MotionEvent.ACTION_BUTTON_PRESS ?
                        event.getActionButton() : event.getButtonState();
                if (button!=MotionEvent.BUTTON_PRIMARY && button!=MotionEvent.BUTTON_SECONDARY) return true;
                requestFocus();
                mouseButton=button==MotionEvent.BUTTON_SECONDARY ? 1 : 0;
                last=pos;
                if (mouseButton==0) view.focus(pos);
                countClick(mouseButton,event.getEventTime(),event.getX(),event.getY());
                pointer("down",pos,mouseButton,clicks,flags);
            }
            case MotionEvent.ACTION_BUTTON_RELEASE, MotionEvent.ACTION_UP -> {
                if (mouseButton<0) return true;
                int held = mouseButton==0 ? MotionEvent.BUTTON_PRIMARY : MotionEvent.BUTTON_SECONDARY;
                if (event.getActionMasked()==MotionEvent.ACTION_BUTTON_RELEASE && event.getActionButton()!=held)
                    return true;
                if ((event.getButtonState()&held)!=0) return true;
                pointer("up",pos!=null ? pos : last,mouseButton,clicks,flags);
                mouseButton=-1;
            }
            case MotionEvent.ACTION_SCROLL -> {
                if (pos!=null) {
                    pointer("move",pos,0,1,flags);
                    input(List.of(DesktopInput.scroll(event.getAxisValue(MotionEvent.AXIS_HSCROLL)*48,
                            event.getAxisValue(MotionEvent.AXIS_VSCROLL)*48)));
                }
            }
            case MotionEvent.ACTION_MOVE, MotionEvent.ACTION_HOVER_MOVE -> {
                if (pos!=null) last=pos;
                pointer(mouseButton>=0 ? "drag":"move",pos,Math.max(0,mouseButton),1,flags);
            }
            case MotionEvent.ACTION_CANCEL -> { release(); restartEditor(); }
            default -> { return false; }
        }
        return true;
    }
    @Override public boolean onGenericMotionEvent(MotionEvent e) {
        return e.isFromSource(InputDevice.SOURCE_MOUSE) && mouse(e) || super.onGenericMotionEvent(e);
    }
    @Override public boolean onHoverEvent(MotionEvent e) {
        return e.isFromSource(InputDevice.SOURCE_MOUSE) && mouse(e) || super.onHoverEvent(e);
    }
}

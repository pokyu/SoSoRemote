package dev.pokyu.sosoremote;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.Intent;
import android.os.Bundle;
import android.os.SystemClock;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.widget.EditText;
import android.widget.TextView;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Supplier;

/** Instrumentation for the isolated fixture APK only. Never enters the shipping project. */
public final class DesktopCheck extends Instrumentation {
    private Bundle options;
    @Override public void onCreate(Bundle args) { options=args; start(); }
    private <T> T main(Supplier<T> action) {
        AtomicReference<T> result = new AtomicReference<>();
        AtomicReference<Throwable> failed = new AtomicReference<>();
        runOnMainSync(()->{
            try { result.set(action.get()); } catch (Throwable error) { failed.set(error); }
        });
        if (failed.get()!=null) throw new AssertionError(failed.get());
        return result.get();
    }
    private static View find(View view,String name) {
        if (!view.isShown()) return null;
        if (name.contentEquals(String.valueOf(view.getContentDescription())) ||
                (view instanceof TextView t && name.contentEquals(t.getText())) ||
                (view instanceof EditText e && name.contentEquals(e.getHint()))) return view;
        if (view instanceof ViewGroup parent) for (int i=0;i<parent.getChildCount();i++) {
            View child=find(parent.getChildAt(i),name);
            if (child!=null) return child;
        }
        return null;
    }
    // A fresh emulator can recreate the launcher during its first hardware
    // configuration update. Follow the actual resumed activity, never its old views.
    private View visible(Activity page,String name) {
        if (page instanceof MainActivity) {
            SoSoRemote app=(SoSoRemote)page.getApplication();
            if (!(app.observer instanceof MainActivity current)) return null;
            page=current;
        }
        if (page.isFinishing() || page.isDestroyed()) return null;
        return find(page.getWindow().getDecorView(),name);
    }
    private View await(Activity page,String name) {
        for (int i=0;i<400;i++) {
            View view=main(()->visible(page,name));
            if (view!=null && main(view::hasWindowFocus)) return view;
            SystemClock.sleep(100);
        }
        throw new AssertionError("Missing "+name);
    }
    private void button(Activity page,String name) {
        View target=await(page,name);
        main(target::performClick);
    }
    private Activity open(Activity home,boolean watch) {
        String name=options.getString("host","Studio Mac");
        ActivityMonitor monitor=addMonitor(DesktopActivity.class.getName(),null,false);
        button(home,(watch?"仅观看 ":"进入桌面 ")+name);
        Activity screen=waitForMonitorWithTimeout(monitor,5000);
        removeMonitor(monitor);
        if (screen==null) throw new AssertionError("Missing desktop activity");
        await(screen,"手势");
        waitForIdleSync();
        return screen;
    }
    private void interruptDesktop(Activity screen,boolean sleep) {
        if (sleep) {
            if (!getTargetContext().getPackageName().equals("dev.pokyu.sosoremote.lab"))
                throw new AssertionError("Only for the ephemeral fixture");
            command("input keyevent KEYCODE_SLEEP");
        } else if (!main(()->screen.moveTaskToBack(true))) throw new AssertionError("Background failed");
        for (int i=0;i<80 && main(screen::hasWindowFocus);i++) SystemClock.sleep(100);
        SystemClock.sleep(1200);
        if (main(screen::isFinishing) || main(screen::isDestroyed))
            throw new AssertionError("Desktop discarded on interruption");
        if (sleep) {
            if (screen.getSystemService(android.os.PowerManager.class).isInteractive())
                throw new AssertionError("Display not asleep");
            command("input keyevent KEYCODE_WAKEUP");
        }
        screen.getSystemService(android.app.ActivityManager.class).getAppTasks().get(0).moveToFront();
        await(screen,"继续连接");
        if (main(()->visible(screen,"键盘")!=null)) throw new AssertionError("Controls visible before resumption");
        button(screen,"继续连接");
        await(screen,"手势");
    }
    private void command(String command) {
        try (var pipe=new android.os.ParcelFileDescriptor.AutoCloseInputStream(
                getUiAutomation().executeShellCommand(command))) { while(pipe.read()!=-1) {} }
        catch (java.io.IOException e) { throw new AssertionError(e); }
    }
    private void touch(View view,int action,float u,float v) {
        main(()->{
            long now=SystemClock.uptimeMillis();
            MotionEvent e=MotionEvent.obtain(now,now,action,view.getWidth()*u,view.getHeight()*v,0);
            try { return view.dispatchTouchEvent(e); } finally { e.recycle(); }
        });
    }
    private void tap(View view,float u,float v) {
        touch(view,MotionEvent.ACTION_DOWN,u,v);
        touch(view,MotionEvent.ACTION_UP,u,v);
    }
    private void key(View view,int action,int code) {
        main(()->view.dispatchKeyEvent(new KeyEvent(action,code)));
    }
    private void mouse(View view,int button) {
        main(()->{
            var properties=new MotionEvent.PointerProperties();
            properties.id=0; properties.toolType=MotionEvent.TOOL_TYPE_MOUSE;
            var point=new MotionEvent.PointerCoords();
            point.x=view.getWidth()/2f; point.y=view.getHeight()/2f;
            for (int action:new int[]{MotionEvent.ACTION_DOWN,MotionEvent.ACTION_UP}) {
                long now=SystemClock.uptimeMillis();
                var event=MotionEvent.obtain(now,now,action,1,new MotionEvent.PointerProperties[]{properties},
                        new MotionEvent.PointerCoords[]{point},0,action==MotionEvent.ACTION_DOWN?button:0,
                        1,1,0,0,InputDevice.SOURCE_MOUSE,0);
                try { view.dispatchTouchEvent(event); } finally { event.recycle(); }
            }
            return true;
        });
    }
    private void two(View view,int action,float x1,float x2,float y) {
        main(()->{
            var props=new MotionEvent.PointerProperties[2];
            var positions=new MotionEvent.PointerCoords[2];
            for (int i=0;i<2;i++) {
                props[i]=new MotionEvent.PointerProperties();
                props[i].id=i; props[i].toolType=MotionEvent.TOOL_TYPE_FINGER;
                positions[i]=new MotionEvent.PointerCoords();
                positions[i].x=(i==0?x1:x2)*view.getWidth();
                positions[i].y=y*view.getHeight();
            }
            long now=SystemClock.uptimeMillis();
            var event=MotionEvent.obtain(now,now,action,2,props,positions,0,0,1,1,0,0,InputDevice.SOURCE_TOUCHSCREEN,0);
            try { return view.dispatchTouchEvent(event); } finally { event.recycle(); }
        });
    }
    private InputConnection compose(View target) {
        return main(()->{
            InputConnection old=target.onCreateInputConnection(new EditorInfo());
            if (old==null || !old.setComposingText("ni",1)) throw new AssertionError("Missing editor");
            return old;
        });
    }
    private void invalidated(InputConnection editor,String step) {
        if (main(()->editor.commitText("stale",1) || editor.deleteSurroundingText(1,0) ||
                editor.finishComposingText() || editor.performEditorAction(EditorInfo.IME_ACTION_GO) ||
                editor.sendKeyEvent(new KeyEvent(KeyEvent.ACTION_DOWN,KeyEvent.KEYCODE_ENTER))))
            throw new AssertionError("Stale IME after "+step);
    }
    private void check() {
        if (!"dev.pokyu.sosoremote.lab".equals(getTargetContext().getPackageName()))
            throw new AssertionError("Requires a disposable fixture app");
        Activity home=startActivitySync(new Intent(getTargetContext(),MainActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK|Intent.FLAG_ACTIVITY_CLEAR_TASK));
        if (options.containsKey("fixture")) {
            waitForIdleSync();
            await(home,"登录");
            boolean submitted=main(()->{
                EditText name=(EditText)visible(home,"用户名");
                EditText password=(EditText)visible(home,"密码");
                View submit=visible(home,"登录");
                if (name==null || password==null || submit==null || !submit.hasWindowFocus()) return false;
                name.setText("fixture");
                password.setText(options.getString("fixture"));
                return submit.performClick();
            });
            if (!submitted) throw new AssertionError("Login not ready");
            await(home,"我的设备");
        }
        button(home,"手机与平板");
        if (main(()->visible(home,"进入桌面 Studio Mac")!=null)) throw new AssertionError("Filter");
        button(home,"电脑");
        Activity screen=open(home,false);
        View desktop=await(screen,"远程桌面，点按操作，双指滚动或缩放");
        tap(desktop,.5f,.01f); // Portrait letterboxing.
        tap(desktop,.5f,.5f);
        key(desktop,KeyEvent.ACTION_DOWN,KeyEvent.KEYCODE_DPAD_LEFT);
        InputConnection old=main(()->desktop.onCreateInputConnection(new EditorInfo()));
        key(desktop,KeyEvent.ACTION_UP,KeyEvent.KEYCODE_DPAD_LEFT);
        main(()->old.setComposingText("discard",1));
        tap(desktop,.67f,.5f);
        if (main(()->old.commitText("stale",1))) throw new AssertionError("Stale editor");
        main(()->{
            InputConnection editor=desktop.onCreateInputConnection(new EditorInfo());
            editor.setComposingText("ni",1);
            editor.setComposingText("nihao",1);
            editor.commitText("你好",1);
            editor.finishComposingText();
            editor.commitText("not\na command",1);
            return true;
        });
        mouse(desktop,MotionEvent.BUTTON_TERTIARY);
        mouse(desktop,MotionEvent.BUTTON_BACK);
        mouse(desktop,MotionEvent.BUTTON_SECONDARY);
        touch(desktop,MotionEvent.ACTION_DOWN,.41f,.50f);
        touch(desktop,MotionEvent.ACTION_MOVE,.48f,.50f);
        touch(desktop,MotionEvent.ACTION_UP,.56f,.50f);
        touch(desktop,MotionEvent.ACTION_DOWN,.45f,.50f);
        two(desktop,MotionEvent.ACTION_POINTER_DOWN|256,.45f,.55f,.50f);
        two(desktop,MotionEvent.ACTION_MOVE,.45f,.55f,.55f);
        two(desktop,MotionEvent.ACTION_POINTER_UP|256,.45f,.55f,.55f);
        touch(desktop,MotionEvent.ACTION_UP,.45f,.55f);
        touch(desktop,MotionEvent.ACTION_DOWN,.45f,.5f);
        two(desktop,MotionEvent.ACTION_POINTER_DOWN|256,.45f,.55f,.50f);
        two(desktop,MotionEvent.ACTION_MOVE,.35f,.65f,.50f);
        two(desktop,MotionEvent.ACTION_POINTER_UP|256,.35f,.65f,.50f);
        touch(desktop,MotionEvent.ACTION_UP,.35f,.5f);
        SystemClock.sleep(1200);
        button(screen,"适应");
        InputConnection beforeTab=compose(desktop);
        button(screen,"Tab");
        invalidated(beforeTab,"toolbar Tab");
        SystemClock.sleep(450);
        InputConnection beforePhysicalTab=compose(desktop);
        key(desktop,KeyEvent.ACTION_DOWN,KeyEvent.KEYCODE_TAB);
        key(desktop,KeyEvent.ACTION_UP,KeyEvent.KEYCODE_TAB);
        invalidated(beforePhysicalTab,"physical Tab");
        SystemClock.sleep(450);
        InputConnection beforeLoss=compose(desktop);
        main(()->{
            screen.onWindowFocusChanged(false);
            screen.onWindowFocusChanged(true);
            return true;
        });
        invalidated(beforeLoss,"window focus change");
        InputConnection beforeFull=compose(desktop);
        button(screen,"全屏");
        invalidated(beforeFull,"entering full screen");
        await(screen,"键盘");
        SystemClock.sleep(350);
        InputConnection beforeRestore=compose(desktop);
        button(screen,"退出全屏");
        invalidated(beforeRestore,"restoring controls");
        SystemClock.sleep(350);
        InputConnection beforePause=compose(desktop);
        button(screen,"仅观看");
        invalidated(beforePause,"pausing");
        View watching=await(screen,"远程桌面，仅观看");
        button(screen,"全屏");
        if (main(()->visible(screen,"键盘")!=null)) throw new AssertionError("Viewer keyboard");
        button(screen,"退出全屏");
        tap(watching,.58f,.54f);
        mouse(watching,MotionEvent.BUTTON_PRIMARY);
        key(watching,KeyEvent.ACTION_DOWN,KeyEvent.KEYCODE_ENTER);
        key(watching,KeyEvent.ACTION_UP,KeyEvent.KEYCODE_ENTER);
        if (main(()->watching.onCreateInputConnection(new EditorInfo())!=null ||
                visible(screen,"键盘")!=null || visible(screen,"回车")!=null))
            throw new AssertionError("Input exposed while paused");
        long heldBefore=SystemClock.uptimeMillis();
        main(()->watching.dispatchKeyEvent(new KeyEvent(heldBefore,heldBefore,KeyEvent.ACTION_DOWN,
                KeyEvent.KEYCODE_DEL,0)));
        button(screen,"开始操作");
        await(screen,"键盘");
        main(()->desktop.dispatchKeyEvent(new KeyEvent(heldBefore,SystemClock.uptimeMillis(),
                KeyEvent.ACTION_DOWN,KeyEvent.KEYCODE_DEL,1)));
        key(desktop,KeyEvent.ACTION_UP,KeyEvent.KEYCODE_DEL);
        long heldAfter=SystemClock.uptimeMillis();
        main(()->desktop.dispatchKeyEvent(new KeyEvent(heldAfter,heldAfter,KeyEvent.ACTION_DOWN,
                KeyEvent.KEYCODE_DPAD_RIGHT,0)));
        main(()->desktop.dispatchKeyEvent(new KeyEvent(heldAfter,heldAfter+30,KeyEvent.ACTION_DOWN,
                KeyEvent.KEYCODE_DPAD_RIGHT,1)));
        key(desktop,KeyEvent.ACTION_UP,KeyEvent.KEYCODE_DPAD_RIGHT);
        invalidated(beforePause,"resuming");
        tap(desktop,.58f,.54f);
        SystemClock.sleep(650);
        InputConnection stale=compose(desktop);
        interruptDesktop(screen,false);
        invalidated(stale,"background");
        tap(desktop,.58f,.54f);
        SystemClock.sleep(650);
        button(screen,"结束");
        SystemClock.sleep(1000);
        Activity read=open(home,true);
        View surface=await(read,"远程桌面，仅观看");
        if (main(()->surface.onCreateInputConnection(new EditorInfo()))!=null)
            throw new AssertionError("View only exposed an editor");
        tap(surface,.5f,.5f);
        key(surface,KeyEvent.ACTION_DOWN,KeyEvent.KEYCODE_ENTER);
        key(surface,KeyEvent.ACTION_UP,KeyEvent.KEYCODE_ENTER);
        mouse(surface,MotionEvent.BUTTON_PRIMARY);
        SystemClock.sleep(500);
        interruptDesktop(read,true);
        tap(await(read,"远程桌面，仅观看"),.5f,.5f);
        if (main(()->visible(read,"键盘")!=null)) throw new AssertionError("Watch mode lost on wake");
        SystemClock.sleep(400);
        button(read,"结束");
        await(home,"我的设备");
    }
    @Override public void onStart() {
        Bundle result=new Bundle();
        try {
            check();
            result.putString("check","PASS Android controller and view-only");
            finish(Activity.RESULT_OK,result);
        } catch (Throwable error) {
            result.putString("check","FAIL "+error.getClass().getSimpleName()+" "+error.getMessage());
            finish(Activity.RESULT_CANCELED,result);
        }
    }
}

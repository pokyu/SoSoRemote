package dev.pokyu.sosoremote;

import android.accessibilityservice.AccessibilityService;
import android.accessibilityservice.GestureDescription;
import android.app.KeyguardManager;
import android.content.Intent;
import android.graphics.Path;
import android.os.PowerManager;
import android.view.accessibility.AccessibilityEvent;

/**
 * Optional output for human gestures. No node queries, text collection, global actions,
 * overlay, automatic setup, or input while the owner is deciding or the screen is locked.
 * All state is confined to the main looper.
 */
public final class TouchAccess extends AccessibilityService {
    private static TouchAccess instance;
    private boolean blocked = true;
    private boolean dispatching;

    static boolean enabled() { return instance != null; }

    @Override protected void onServiceConnected() {
        instance = this;
        ((SoSoRemote)getApplication()).changed();
    }

    @Override public void onAccessibilityEvent(AccessibilityEvent event) {
        if (event.getEventType() != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return;
        CharSequence app = event.getPackageName();
        boolean next = TouchPolicy.sensitive(app == null ? null : app.toString());
        // Any new window invalidates in-flight input addressed to the previous one.
        if (instance == this) ((SoSoRemote)getApplication()).windowChanged();
        blocked = next;
    }
    @Override public void onInterrupt() {
        // Android interrupts accessibility feedback on ordinary window transitions,
        // including the system capture picker. Only unbinding revokes the service.
        ((SoSoRemote)getApplication()).windowChanged();
    }
    private void disconnected() {
        if (instance != this) return;
        instance = null;
        ((SoSoRemote)getApplication()).controlLost();
    }
    @Override public boolean onUnbind(Intent intent) { disconnected(); return super.onUnbind(intent); }
    @Override public void onDestroy() { disconnected(); super.onDestroy(); }

    static void perform(ShareService owner, TouchPolicy.Touch touch, int width, int height) {
        TouchAccess service = instance;
        if (service != null && service.blocked) ((SoSoRemote)service.getApplication()).networkEvent("Protected window");
        if (service == null || service.blocked || service.dispatching ||
                !owner.confirm(touch, width, height) ||
                service.getSystemService(KeyguardManager.class).isDeviceLocked() ||
                !service.getSystemService(PowerManager.class).isInteractive()) return;
        float x = touch.x()*(width-1), y = touch.y()*(height-1);
        float endX = touch.toX()*(width-1), endY = touch.toY()*(height-1);
        // Never open the notification shade, quick settings or navigation bar.
        if (!owner.inAppBounds(x,y) || !owner.inAppBounds(endX,endY)) return;
        Path line = new Path();
        line.moveTo(x,y);
        if (Math.hypot(endX-x,endY-y) > 2) line.lineTo(endX,endY);
        GestureDescription gesture = new GestureDescription.Builder()
                .addStroke(new GestureDescription.StrokeDescription(line,0,touch.ms())).build();
        GestureResultCallback callback = new GestureResultCallback() {
            @Override public void onCompleted(GestureDescription g) {
                service.dispatching = false;
                ((SoSoRemote)service.getApplication()).networkEvent("Gesture completed");
            }
            @Override public void onCancelled(GestureDescription g) { service.dispatching = false; }
        };
        try { service.dispatching = service.dispatchGesture(gesture,callback,null); }
        catch (RuntimeException failure) {
            service.blocked = true;
            ((SoSoRemote)service.getApplication()).controlLost();
        }
    }
}

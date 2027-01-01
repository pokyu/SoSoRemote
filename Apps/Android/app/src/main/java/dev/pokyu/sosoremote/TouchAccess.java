package dev.pokyu.sosoremote;

import android.accessibilityservice.AccessibilityService;
import android.accessibilityservice.AccessibilityServiceInfo;
import android.accessibilityservice.GestureDescription;
import android.app.KeyguardManager;
import android.content.Intent;
import android.graphics.Path;
import android.graphics.Rect;
import android.os.Build;
import android.os.SystemClock;
import android.view.Display;
import android.view.accessibility.AccessibilityWindowInfo;
import android.os.PowerManager;
import android.view.accessibility.AccessibilityEvent;

/**
 * Optional output for human gestures. No node queries, text collection, global actions,
 * overlay, automatic setup, or input while the owner is deciding or the screen is locked.
 * All state is confined to the main looper.
 */
public final class TouchAccess extends AccessibilityService {
    private static TouchAccess instance;
    private ShareService session;
    private final TouchPolicy.WindowTarget target = new TouchPolicy.WindowTarget();
    private boolean dispatching;

    static boolean enabled() { return instance != null; }

    @Override protected void onServiceConnected() {
        instance = this;
        ((SoSoRemote)getApplication()).changed();
    }

    // Android requires the window-content capability even for getWindows().
    // Subscribe to window geometry only during an approved control session.
    // No application nodes, window titles or view text are read.
    static boolean begin(ShareService owner) {
        TouchAccess service = instance;
        if (service == null || service.session != null) return false;
        try {
            AccessibilityServiceInfo info = service.getServiceInfo();
            if (info == null || (info.getCapabilities() & AccessibilityServiceInfo.CAPABILITY_CAN_RETRIEVE_WINDOW_CONTENT) == 0)
                return false;
            service.target.clear();
            info.flags |= AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS;
            service.setServiceInfo(info);
            service.session = owner;
            return true;
        } catch (RuntimeException failure) { return false; }
    }
    static void end(ShareService owner) {
        TouchAccess service = instance;
        if (service == null || service.session != owner) return;
        service.session = null;
        service.target.clear();
        try {
            AccessibilityServiceInfo info = service.getServiceInfo();
            if (info == null) return;
            info.flags &= ~AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS;
            service.setServiceInfo(info);
        } catch (RuntimeException ignored) { /* Session has already been cleared. */ }
    }
    @Override public void onAccessibilityEvent(AccessibilityEvent event) {
        if (session == null || instance != this) return;
        if (event.getEventType() == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            CharSequence app = event.getPackageName();
            target.focused(event.getWindowId(),app == null ? null : app.toString(),event.isFullScreen());
        } else if (event.getEventType() == AccessibilityEvent.TYPE_WINDOWS_CHANGED) {
            int changes = event.getWindowChanges();
            if ((changes & (AccessibilityEvent.WINDOWS_CHANGE_ADDED | AccessibilityEvent.WINDOWS_CHANGE_REMOVED |
                    AccessibilityEvent.WINDOWS_CHANGE_BOUNDS | AccessibilityEvent.WINDOWS_CHANGE_ACTIVE |
                    AccessibilityEvent.WINDOWS_CHANGE_FOCUSED | AccessibilityEvent.WINDOWS_CHANGE_LAYER |
                    AccessibilityEvent.WINDOWS_CHANGE_PIP)) == 0) return;
            long now = SystemClock.elapsedRealtime();
            if ((changes & AccessibilityEvent.WINDOWS_CHANGE_REMOVED) != 0) target.removed(event.getWindowId(),now);
            else if ((changes & AccessibilityEvent.WINDOWS_CHANGE_ADDED) != 0) target.added(event.getWindowId(),now);
        } else return;
        session.windowChanged();
    }

    static boolean allowed(ShareService owner, Rect content) {
        TouchAccess service = instance;
        if (service == null || service.session != owner || content.isEmpty()) return false;
        int current = service.target.current(SystemClock.elapsedRealtime(),owner.lastRotationAt());
        if (current < 0) return false;
        try {
            Rect bounds = new Rect();
            int count = 0;
            for (AccessibilityWindowInfo window : service.getWindows()) {
                if (Build.VERSION.SDK_INT >= 33 && window.getDisplayId() != Display.DEFAULT_DISPLAY) continue;
                window.getBoundsInScreen(bounds);
                if (!Rect.intersects(content,bounds)) continue;
                if (++count != 1 || window.getId() != current ||
                        window.getType() != AccessibilityWindowInfo.TYPE_APPLICATION ||
                        !window.isActive() || !window.isFocused() || window.isInPictureInPictureMode() ||
                        !bounds.contains(content)) return false;
            }
            return count == 1;
        } catch (RuntimeException failure) { return false; }
    }
    @Override public void onInterrupt() {
        // Android interrupts accessibility feedback on ordinary window transitions,
        // including the system capture picker. Only unbinding revokes the service.
        if (session != null) session.windowChanged();
    }
    private void disconnected() {
        if (instance != this) return;
        session = null;
        target.clear();
        instance = null;
        ((SoSoRemote)getApplication()).controlLost();
    }
    @Override public boolean onUnbind(Intent intent) { disconnected(); return super.onUnbind(intent); }
    @Override public void onDestroy() { disconnected(); super.onDestroy(); }

    static void perform(ShareService owner, TouchPolicy.Touch touch, int width, int height) {
        TouchAccess service = instance;
        if (service == null || service.session != owner || service.dispatching ||
                service.getSystemService(KeyguardManager.class).isDeviceLocked() ||
                !service.getSystemService(PowerManager.class).isInteractive()) return;
        float x = touch.x()*(width-1), y = touch.y()*(height-1);
        float endX = touch.toX()*(width-1), endY = touch.toY()*(height-1);
        // Never open the notification shade, quick settings or navigation bar.
        if (!owner.inAppBounds(x,y) || !owner.inAppBounds(endX,endY)) return;
        // Rejected touches outside the app must not consume the input rate limit.
        if (!owner.confirm(touch, width, height)) return;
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
            service.target.clear();
            ((SoSoRemote)service.getApplication()).controlLost();
        }
    }
}

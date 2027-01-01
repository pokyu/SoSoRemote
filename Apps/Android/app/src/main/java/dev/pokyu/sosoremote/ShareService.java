package dev.pokyu.sosoremote;

import android.app.KeyguardManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.ServiceInfo;
import android.content.res.Configuration;
import android.graphics.Insets;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.media.Image;
import android.media.ImageReader;
import android.media.projection.MediaProjection;
import android.media.projection.MediaProjectionManager;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;
import android.util.DisplayMetrics;
import android.view.Display;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.WindowMetrics;

import java.util.UUID;

import okhttp3.WebSocket;

/** One Android MediaProjection, one OS confirmation and one visible Stop action per request. */
public final class ShareService extends Service {
    private static final int NOTIFICATION = 214;
    // A second system-bar layout can arrive ~600ms after a turn. Avoid
    // advertising a transient, soon-invalid touch region as interactive.
    private static final long ROTATION_SETTLE_MS = 720;
    // Some Android compositors coalesce a detach and reattach in the same
    // traversal, so a static display never returns a fresh buffer.
    private static final long SURFACE_SETTLE_MS = 40;
    private static final String CHANNEL = "live_share";
    private static final String STOP = "dev.pokyu.sosoremote.STOP";
    private final Handler main = new Handler(Looper.getMainLooper());
    private final TouchPolicy touches = new TouchPolicy();
    private SoSoRemote app;
    private MediaProjection projection;
    private VirtualDisplay display;
    private HandlerThread encoder;
    private Handler worker;
    private UUID session;
    private boolean receiverRegistered;
    private volatile ImageReader reader;
    private volatile boolean stopped;
    private volatile int revision;
    private volatile boolean visible = true;
    private volatile WebSocket socket;
    private volatile AssistCipher crypto;
    private int originalWidth, originalHeight, rotation;
    private int sourceWidth, sourceHeight;
    private final Rect content = new Rect();
    private final FramePacer pace = new FramePacer();
    private ScreenFrames.Pixels reference;
    private long lastSent;
    private final Runnable replaceSurface = this::bindSurface;
    private long rebindAfter, rotationAt = -1;
    long lastRotationAt() { return rotationAt; }
    private volatile boolean pathReady;
    private long startBy;

    void pathChanged(boolean active) {
        pathReady = true;
        if (stopped || worker == null) return;
        worker.post(()->{
            pace.path(active);
            // A path change must never revive an older window. Start the
            // direct stream with a fresh independent image.
            if (active && !stopped && visible && socket != null) {
                pace.invalidate();
                reference = null;
                if (pending == null || pendingRevision != revision) requestFreshFrame(revision);
            }
            sendLatest();
        });
    }
    private int missed;
    private Image pending;
    private int pendingRevision;
    private long pendingTime;
    private final CaptureAge freshness = new CaptureAge();
    private boolean scheduled;
    private final Runnable render = () -> {
        scheduled = false;
        sendLatest();
    };
    private final Runnable refreshFrame = new Runnable() {
        @Override public void run() {
            if (stopped) return;
            sendLatest();
            if (!stopped) worker.postDelayed(this,180);
        }
    };
    private DisplayManager watchedDisplay;
    private final DisplayManager.DisplayListener displayUpdates = new DisplayManager.DisplayListener() {
        @Override public void onDisplayAdded(int displayId) { }
        @Override public void onDisplayRemoved(int displayId) {
            if (displayId == Display.DEFAULT_DISPLAY) stopSharing("屏幕不可用，共享已停止");
        }
        @Override public void onDisplayChanged(int displayId) {
            if (displayId == Display.DEFAULT_DISPLAY) refreshDisplay(false);
        }
    };
    private final BroadcastReceiver locked = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) { stopSharing("屏幕已关闭，共享已停止"); }
    };
    private final MediaProjection.Callback callback = new MediaProjection.Callback() {
        @Override public void onStop() { stopSharing("已停止屏幕共享"); }
        @Override public void onCapturedContentResize(int width, int height) {
            if (stopped || width <= 0 || height <= 0) return;
            try {
                boolean moved = metrics();
                resizeCapture(width,height,moved);
            } catch (RuntimeException failure) { stopSharing("无法同步屏幕尺寸，请重新连接"); }
        }
        @Override public void onCapturedContentVisibilityChanged(boolean shown) {
            if (visible == shown) return;
            visible = shown;
            windowChanged();
        }
    };

    static boolean notificationsAllowed(Context context) {
        NotificationManager manager = context.getSystemService(NotificationManager.class);
        NotificationChannel channel = manager.getNotificationChannel(CHANNEL);
        return manager.areNotificationsEnabled() && (channel == null || channel.getImportance() != NotificationManager.IMPORTANCE_NONE);
    }
    @Override public IBinder onBind(Intent intent) { return null; }

    @Override public int onStartCommand(Intent intent,int flags,int startId) {
        app = (SoSoRemote)getApplication();
        if (intent == null || STOP.equals(intent.getAction())) {
            if (session != null && intent != null && session.toString().equals(intent.getStringExtra("session")))
                stopSharing("已停止屏幕共享");
            else if (session == null) stopSelf();
            return START_NOT_STICKY;
        }
        if (session != null || stopped) return START_NOT_STICKY;
        try {
            session = UUID.fromString(intent.getStringExtra("session"));
            Intent data = Build.VERSION.SDK_INT >= 33 ? intent.getParcelableExtra("projection",Intent.class)
                    : intent.getParcelableExtra("projection");
            if (data == null || !app.canShare(session) || !notificationsAllowed(this)) {
                stopSharing("请先允许持续显示共享通知");
                return START_NOT_STICKY;
            }
            startForeground(NOTIFICATION,notification(),ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION);
            projection = getSystemService(MediaProjectionManager.class).getMediaProjection(android.app.Activity.RESULT_OK,data);
            if (projection == null) throw new IllegalStateException("Missing projection");
            projection.registerCallback(callback,main);
            IntentFilter filter = new IntentFilter(Intent.ACTION_SCREEN_OFF);
            if (Build.VERSION.SDK_INT >= 33) registerReceiver(locked,filter,RECEIVER_NOT_EXPORTED);
            else registerReceiver(locked,filter);
            receiverRegistered = true;
            encoder = new HandlerThread("SoSo screen encoder");
            encoder.start();
            worker = new Handler(encoder.getLooper());
            watchedDisplay = getSystemService(DisplayManager.class);
            watchedDisplay.registerDisplayListener(displayUpdates,main);
            metrics();
            resizeCapture(originalWidth,originalHeight,true);
            if (!stopped) {
                app.begin(this,session);
                main.postDelayed(safety,1000);
            }
        } catch (RuntimeException failure) { stopSharing("系统未能启动共享，请重新确认"); }
        return START_NOT_STICKY;
    }

    private Notification notification() {
        NotificationManager manager = getSystemService(NotificationManager.class);
        manager.createNotificationChannel(new NotificationChannel(CHANNEL,"正在共享屏幕",NotificationManager.IMPORTANCE_LOW));
        int flags = PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE;
        Intent action = new Intent(this,ShareService.class).setAction(STOP).putExtra("session",session.toString());
        PendingIntent stop = PendingIntent.getService(this,session.hashCode(),action,flags);
        PendingIntent show = PendingIntent.getActivity(this,0,new Intent(this,MainActivity.class),flags);
        Notification.Builder builder = new Notification.Builder(this,CHANNEL)
                .setSmallIcon(R.drawable.ic_sharing).setContentIntent(show).setOngoing(true)
                .setCategory(Notification.CATEGORY_SERVICE).setVisibility(Notification.VISIBILITY_PRIVATE)
                .setContentTitle(app.control ? "正在共享屏幕与操作权限" : "正在共享屏幕 · 仅观看")
                .setContentText(app.peer.name()+" 正在连接，点此返回")
                .addAction(new Notification.Action.Builder(null,"停止共享",stop).build());
        if (Build.VERSION.SDK_INT >= 31) builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        return builder.build();
    }

    private final Runnable safety = new Runnable() {
        @Override public void run() {
            if (stopped) return;
            if (!notificationsAllowed(ShareService.this) || getSystemService(KeyguardManager.class).isKeyguardLocked()
                    || !getSystemService(PowerManager.class).isInteractive()) {
                stopSharing("锁屏或通知已关闭，共享已停止");
                return;
            }
            // A 180-degree flip can move the navigation bar without a
            // configuration or capture-size callback. Recheck stable insets too.
            refreshDisplay(false);
            // The final rotation callback may observe a transition window.
            // Android need not notify us when that overlay finishes animating.
            if (!stopped && visible && app.controls(ShareService.this) &&
                    SystemClock.elapsedRealtime() >= rebindAfter) updateWindow(false);
            if (!stopped) main.postDelayed(this,1000);
        }
    };

    private int rotation() { return getSystemService(DisplayManager.class).getDisplay(Display.DEFAULT_DISPLAY).getRotation(); }
    private boolean metrics() {
        int previousRotation = rotation, previousWidth = originalWidth, previousHeight = originalHeight;
        Rect previous = new Rect(content);
        WindowManager manager = getSystemService(WindowManager.class);
        rotation = rotation();
        if (Build.VERSION.SDK_INT >= 30) {
            WindowMetrics metrics = manager.getMaximumWindowMetrics();
            Rect bounds = metrics.getBounds();
            originalWidth = bounds.width();
            originalHeight = bounds.height();
            Insets bars = metrics.getWindowInsets().getInsetsIgnoringVisibility(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
            content.set(bars.left,bars.top,originalWidth-bars.right,originalHeight-bars.bottom);
        } else {
            DisplayMetrics metrics = new DisplayMetrics();
            Display device = manager.getDefaultDisplay();
            device.getRealMetrics(metrics);
            originalWidth = metrics.widthPixels;
            originalHeight = metrics.heightPixels;
            int inset = (int)Math.ceil(metrics.density*48);
            device.getMetrics(metrics);
            int side = TouchPolicy.legacySideInset(originalWidth,originalHeight,metrics.widthPixels,inset);
            content.set(side,inset,originalWidth-side,originalHeight-inset);
        }
        boolean turned = previousRotation != rotation || previousWidth != originalWidth ||
                previousHeight != originalHeight;
        if (turned && previousWidth > 0) {
            // Rotation generates several window and system-bar animations.
            // Invalidate input immediately but skip transitional full images,
            // which otherwise queue in front of the first usable picture.
            long settle = app.control ? ROTATION_SETTLE_MS : (app.direct ? 150 : 480);
            long now = SystemClock.elapsedRealtime();
            if (rotation != previousRotation) rotationAt = now;
            rebindAfter = now + settle;
        }
        return turned || !previous.equals(content);
    }
    @Override public void onConfigurationChanged(Configuration configuration) {
        super.onConfigurationChanged(configuration);
        refreshDisplay(true);
    }

    private void refreshDisplay(boolean force) {
        if (stopped || display == null) return;
        try {
            boolean changed = metrics();
            if (!force && !changed) return;
            // From API 34 the projection callback owns the captured size.
            // Never substitute the display size for a selected single app.
            if (Build.VERSION.SDK_INT >= 34) windowChanged();
            else resizeCapture(originalWidth,originalHeight,true);
        } catch (RuntimeException error) { stopSharing("无法同步屏幕尺寸，请重新连接"); }
    }

    private void resizeCapture(int width, int height, boolean moved) {
        if (stopped || projection == null || width < 1 || height < 1) return;
        if (display != null && sourceWidth == width && sourceHeight == height) {
            // Invalidate old gestures after a flip, but not after an identical
            // resize callback triggered by reattaching a static surface.
            if (moved) windowChanged();
            return;
        }
        sourceWidth = width;
        sourceHeight = height;
        windowChanged();
        scheduleSurface(0);
    }

    private void scheduleSurface(long minimumDelay) {
        main.removeCallbacks(replaceSurface);
        long delay = Math.max(minimumDelay,rebindAfter - SystemClock.elapsedRealtime());
        if (delay > 0) main.postDelayed(replaceSurface,delay);
        else bindSurface();
    }

    // Bind the revision to the producer, never to the time at which the
    // worker dequeues a buffer. A queued image from another window cannot
    // grant a touch or become a patch for the new window.
    private void bindSurface() {
        if (stopped || projection == null || !visible) return;
        int epoch = revision, width = sourceWidth, height = sourceHeight;
        if (width < 1 || height < 1) return;
        try {
            double factor = Math.min(1.0,1280.0/Math.max(width,height));
            int w = Math.max(2,(int)Math.round(width*factor)), h = Math.max(2,(int)Math.round(height*factor));
            int dpi = getResources().getDisplayMetrics().densityDpi;
            ImageReader old = reader;
            ImageReader next = ImageReader.newInstance(w,h,PixelFormat.RGBA_8888,4);
            boolean resizing = old != null && (old.getWidth() != w || old.getHeight() != h);
            reader = next;
            try {
                if (old != null) old.setOnImageAvailableListener(null,null);
                worker.post(()->{
                    releasePending();
                    freshness.bind(epoch,SystemClock.elapsedRealtime());
                    reference = null;
                    pace.invalidate();
                });
                // During a size change this reader only establishes geometry.
                // Queued buffers from the old transform must not authorize input.
                if (!resizing) next.setOnImageAvailableListener(source -> acquire(source,epoch),worker);
                if (display == null) {
                    display = projection.createVirtualDisplay("SoSoRemote",w,h,dpi,
                            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,next.getSurface(),null,main);
                    if (display == null) throw new IllegalStateException("Display");
                } else {
                    // Android can sample the attached surface size on the resize
                    // notification. Publish the new surface before notifying it.
                    display.setSurface(next.getSurface());
                    display.resize(w,h,dpi);
                    if (resizing) scheduleSurface(SURFACE_SETTLE_MS);
                }
            } finally {
                if (old != null) worker.post(old::close);
            }
        } catch (RuntimeException error) { stopSharing("无法同步屏幕尺寸，请重新连接"); }
    }
    void stream(AssistCipher key, WebSocket channel) {
        startBy = SystemClock.elapsedRealtime()+730;
        crypto = key;
        socket = channel;
        windowChanged();
        worker.post(refreshFrame);
    }
    void displayed(long sequence,boolean regions) {
        if (stopped || worker == null) return;
        worker.post(()->{
            long now = SystemClock.elapsedRealtime();
            if (regions) pace.enableRegions();
            long ms = pace.acknowledged(sequence,now);
            if (sequence <= 3 || sequence%12 == 0 || ms > 1600)
                app.networkEvent("Frame " + sequence + " return ms " + ms + " long edge " + pace.dimension());
            sendLatest();
        });
    }
    void windowChanged() { updateWindow(true); }

    private void updateWindow(boolean event) {
        if (stopped) return;
        boolean ready = app != null && app.controls(this) && visible &&
                sourceWidth == originalWidth && sourceHeight == originalHeight && TouchAccess.allowed(this,content);
        int next = TouchPolicy.windowRevision(revision,ready,event);
        if (next == revision) return;
        revision = next;
        touches.reset(next);
        if (app != null) app.networkEvent("New window " + (next & (TouchPolicy.VIEW_ONLY - 1)) + " interactive " + ready);
        // Coalesce the group of window events during an app transition.
        // Keep the existing MediaProjection and change only its output.
        if (worker != null && socket != null && visible) scheduleSurface(90);
        else main.removeCallbacks(replaceSurface);
    }
    void touch(TouchPolicy.Touch gesture) {
        app.networkEvent("Input frame " + gesture.frame() + " revision " + gesture.revision() + "/" + revision
                + " size " + (sourceWidth == originalWidth && sourceHeight == originalHeight) + " visible " + visible);
        if (!stopped && visible && app.controls(this)) TouchAccess.perform(this,gesture,originalWidth,originalHeight);
    }
    boolean inAppBounds(float x,float y) { return content.contains((int)x,(int)y); }
    boolean confirm(TouchPolicy.Touch gesture, int width, int height) {
        boolean ok = !stopped && visible && app.controls(this) && width == sourceWidth && height == sourceHeight &&
                rotation == rotation() && TouchAccess.allowed(this,content) &&
                touches.allowed(gesture,SystemClock.elapsedRealtime());
        app.networkEvent("Current frame " + ok);
        return ok;
    }

    private void requestFreshFrame(int rev) {
        if (!freshness.request(rev,SystemClock.elapsedRealtime())) return;
        ImageReader source = reader;
        main.post(()->{
            if (stopped || !visible || rev != revision || display == null || source == null || source != reader) return;
            VirtualDisplay target = display;
            try {
                target.setSurface(null);
                // Keep the same approved projection. Never reattach after a
                // stop, a permission change, a rotation or a window switch.
                main.postDelayed(()->{
                    if (stopped || !visible || rev != revision || target != display || source != reader) return;
                    try { target.setSurface(source.getSurface()); }
                    catch (RuntimeException failure) { stopSharing("无法刷新屏幕，请重新连接"); }
                },SURFACE_SETTLE_MS);
            } catch (RuntimeException failure) { stopSharing("无法刷新屏幕，请重新连接"); }
        });
    }
    private void releasePending() {
        if (pending != null) pending.close();
        pending = null;
    }
    private void acquire(ImageReader owner, int rev) {
        if (stopped || owner != reader || rev != revision) return;
        Image frame = owner.acquireLatestImage();
        if (frame == null) return;
        if (!visible || socket == null || crypto == null || rev != revision) {
            frame.close();
            return;
        }
        releasePending();
        pending = frame;
        pendingRevision = rev;
        pendingTime = SystemClock.elapsedRealtime();
        sendLatest();
    }

    // Hold the last unencoded buffer only. A static screen may never supply
    // another callback, so a throttled change must also be flushed by timer.
    private void sendLatest() {
        WebSocket channel = socket;
        AssistCipher key = crypto;
        if (stopped || !visible || channel == null || key == null) return;
        int rev = revision;
        if (pending != null && pendingRevision != rev) releasePending();
        long now = SystemClock.elapsedRealtime();
        // A stationary virtual display may stop issuing callbacks. Obtain
        // another real capture before a human can act on stale pixels.
        boolean hasBase = reference != null && reference.revision() == rev;
        if (pending == null && freshness.needsRefresh(rev,hasBase,lastSent,now)) {
            requestFreshFrame(rev);
        }
        if ((!pathReady && now < startBy) || !pace.available(now,TouchPolicy.acceptsInput(rev)) ||
                channel.queueSize() > 128*1024) {
            if (pending != null && !scheduled) {
                scheduled = true;
                worker.postDelayed(render,65);
            }
            return;
        }
        // A changed image may have waited behind an unacknowledged frame.
        // Do not spend the gesture lifetime encoding pixels that already sat
        // in the send queue. Only a real recapture can replace that timestamp.
        if (pending != null && TouchPolicy.acceptsInput(rev) && !CaptureAge.recent(pendingTime,now)) {
            releasePending();
            requestFreshFrame(rev);
            return;
        }
        try {
            ScreenFrames.Update update = null;
            if (pending != null) {
                try {
                    update = ScreenFrames.encode(pending,rev,pace,reference);
                    // A matching capture is fresh. Merely sending a heartbeat is not.
                    freshness.observe(rev,pendingTime);
                }
                finally { releasePending(); }
            }
            if (update == null) {
                if (reference == null || reference.revision() != rev || now-lastSent < CaptureAge.STILL_INTERVAL_MS) return;
                if (TouchPolicy.acceptsInput(rev) &&
                        !freshness.canConfirm(rev,lastSent,SystemClock.elapsedRealtime())) return;
                if (pace.awaiting()) return;
                if (pace.base() == 0) {
                    reference = null;
                    requestFreshFrame(rev);
                    return;
                }
            }
            if (stopped || !visible || rev != revision || channel != socket) return;
            byte[] payload = update == null ? ScreenFrames.still(rev,pace.base()) : update.bytes();
            byte[] sealed = key.seal(payload);
            if (stopped || !visible || rev != revision || channel != socket) return;
            if (!app.sendFrame(key,channel,sealed)) {
                main.post(()->stopSharing("连接已中断"));
                return;
            }
            if (update != null) reference = update.pixels();
            long sequence = AssistCipher.sequence(sealed);
            lastSent = SystemClock.elapsedRealtime();
            pace.sent(sequence,lastSent,update != null,sealed.length,update == null ? null : update.damage());
            touches.delivered(sequence,rev,freshness.captured(rev));
            if (sequence <= 3 || sequence%12 == 0) app.networkEvent("Frame sent " + sealed.length);
            missed = 0;
        } catch (Exception failure) {
            if (!stopped && ++missed >= 3) main.post(()->stopSharing("画面传输失败，已断开"));
            else requestFreshFrame(rev);
        }
    }

    private void stopSharing(String message) {
        if (stopped) return;
        if (session != null && session.equals(app.session)) app.end(message);
        shutdown();
    }
    void shutdown() {
        if (stopped) return;
        stopped = true;
        socket = null;
        crypto = null;
        touches.reset(0);
        TouchAccess.end(this);
        main.removeCallbacks(safety);
        main.removeCallbacks(replaceSurface);
        if (receiverRegistered) { unregisterReceiver(locked); receiverRegistered = false; }
        if (watchedDisplay != null) {
            watchedDisplay.unregisterDisplayListener(displayUpdates);
            watchedDisplay = null;
        }
        if (display != null) { display.release(); display = null; }
        if (projection != null) {
            projection.unregisterCallback(callback);
            projection.stop();
            projection = null;
        }
        ImageReader last = reader;
        reader = null;
        if (worker != null) {
            worker.removeCallbacks(refreshFrame);
            worker.removeCallbacks(render);
            worker.post(()->{ releasePending(); reference = null; if (last != null) last.close(); });
        }
        if (encoder != null) encoder.quitSafely();
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf();
    }
    @Override public void onDestroy() { stopSharing("已停止屏幕共享"); super.onDestroy(); }
}

package dev.pokyu.sosoremote;

import android.app.Activity;
import android.app.AlertDialog;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.SurfaceTexture;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Bundle;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.Surface;
import android.view.TextureView;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.util.List;

/** Private, single-use activity. No token, key, image or consent in an Intent or saved state. */
public final class DesktopActivity extends Activity implements TextureView.SurfaceTextureListener {
    private static final int MATCH=-1, WRAP=-2;
    private static final int PANEL=0xff111b2b, BLUE=0xff9bcaff, WHITE=0xfff2f6ff;
    private static final String[] LABELS={"均衡","流畅","高清"};
    private static final String[] SUFFIX={"","/saver","/sharp"};
    private SoSoRemote app;
    private SoSoRemote.Desktop target;
    private DesktopSession connection;
    private DesktopPlayer player;
    private DesktopCanvas desktop;
    private TextureView texture;
    private TextView status,feedback;
    private Button quality,keyboard;
    private LinearLayout overlay,controls;
    private Button retry,restore,quickKey;
    private LinearLayout floating;
    private LinearLayout top;
    private HorizontalScrollView bar;
    private boolean immersive,viewing,interrupted;
    private boolean started,resumed,done,ime,shown;
    private int serial,choice;
    private String route;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        app = (SoSoRemote)getApplication();
        target = app.desktop;
        if (target==null || target.login()!=app.login || state!=null) { leave(); return; }
        viewing = target.viewOnly();
        app.endDesktop = this::leave;
        if (Build.VERSION.SDK_INT>=33) {
            setRecentsScreenshotEnabled(false);
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                    android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT,this::back);
        } else getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        choice = getPreferences(MODE_PRIVATE).getInt("quality",0);
        if (choice<0 || choice>=LABELS.length) choice=0;
        build();
    }

    private int dp(int size) { return Math.round(getResources().getDisplayMetrics().density*size); }
    private LinearLayout group(boolean horizontal) {
        LinearLayout row=new LinearLayout(this);
        row.setOrientation(horizontal?LinearLayout.HORIZONTAL:LinearLayout.VERTICAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        return row;
    }
    private TextView label(String text,int size,int color) {
        TextView value=new TextView(this);
        value.setText(text);
        value.setTextSize(size);
        value.setTextColor(color);
        return value;
    }
    private Button button(String text,int ink,int color,Runnable run) {
        Button value = new Button(this,null,android.R.attr.borderlessButtonStyle);
        value.setText(text);
        value.setAllCaps(false);
        value.setTextSize(14);
        value.setTextColor(ink);
        value.setMinimumWidth(dp(46));
        value.setMinWidth(dp(46));
        value.setMinimumHeight(dp(44));
        value.setMinHeight(dp(44));
        value.setPadding(dp(12),dp(6),dp(12),dp(6));
        value.setFilterTouchesWhenObscured(true);
        GradientDrawable fill=new GradientDrawable();
        fill.setCornerRadius(dp(13));
        fill.setColor(color);
        value.setBackground(new android.graphics.drawable.RippleDrawable(
                android.content.res.ColorStateList.valueOf(0x40bfdcff),fill,null));
        value.setOnClickListener(v->run.run());
        return value;
    }
    private void tool(Button b) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(WRAP,WRAP);
        params.rightMargin = dp(6);
        controls.addView(b,params);
    }
    private void key(String text,int code,int flags) {
        tool(button(text,WHITE,0xff253449,()->{
            if (shown) desktop.shortcut(code,flags);
        }));
    }

    private void build() {
        LinearLayout layout=group(false);
        layout.setBackgroundColor(PANEL);
        setContentView(layout);
        if (Build.VERSION.SDK_INT>=30) {
            getWindow().setDecorFitsSystemWindows(false);
            getWindow().getInsetsController().setSystemBarsAppearance(0,
                    android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS |
                    android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS);
            layout.setOnApplyWindowInsetsListener((v,insets)->{
                var bars=insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
                v.setPadding(bars.left,bars.top,bars.right,bars.bottom);
                ime=insets.isVisible(WindowInsets.Type.ime());
                keyboardLabel();
                return insets;
            });
        } else {
            layout.setFitsSystemWindows(true);
            android.graphics.Rect visible=new android.graphics.Rect();
            layout.getViewTreeObserver().addOnGlobalLayoutListener(()->{
                layout.getWindowVisibleDisplayFrame(visible);
                boolean visibleIME=layout.getRootView().getHeight()-visible.bottom>dp(100);
                if (visibleIME!=ime) {
                    ime=visibleIME;
                    keyboardLabel();
                }
            });
        }
        top=group(true);
        top.setPadding(dp(14),dp(6),dp(8),dp(6));
        layout.addView(top,MATCH,WRAP);
        LinearLayout info=group(false);
        TextView title=label(target.target().name(),17,WHITE);
        title.setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));
        title.setSingleLine();
        title.setEllipsize(TextUtils.TruncateAt.END);
        status=label("连接中",12,0xff9cb5d4);
        info.addView(title,MATCH,WRAP);
        info.addView(status,MATCH,WRAP);
        top.addView(info,new LinearLayout.LayoutParams(0,WRAP,1));
        quality=button(LABELS[choice]+" ▾",BLUE,Color.TRANSPARENT,this::quality);
        quality.setContentDescription("选择画质");
        top.addView(quality,WRAP,WRAP);
        top.addView(button("结束",0xffffb8bd,0xff422432,this::leave),WRAP,WRAP);

        FrameLayout stage = new FrameLayout(this);
        stage.setBackgroundColor(0xff05090f);
        layout.addView(stage,new LinearLayout.LayoutParams(MATCH,0,1));
        texture = new TextureView(this);
        texture.setOpaque(false);
        texture.setSurfaceTextureListener(this);
        stage.addView(texture,MATCH,MATCH);
        desktop = new DesktopCanvas(this,texture,viewing,this::input);
        stage.addView(desktop,MATCH,MATCH);
        overlay=group(false);
        overlay.setGravity(Gravity.CENTER);
        overlay.setPadding(dp(24),dp(4),dp(24),dp(4));
        overlay.setBackgroundColor(0xff05090f);
        overlay.setClickable(true);
        feedback=label("正在连接 Mac…",16,WHITE);
        feedback.setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));
        feedback.setGravity(Gravity.CENTER);
        feedback.setPadding(0,0,0,dp(12));
        overlay.addView(feedback,MATCH,WRAP);
        retry=button("重新连接",WHITE,0xff175eca,()->{
            if (!resumed || !hasWindowFocus() || getSystemService(android.app.KeyguardManager.class).isDeviceLocked()) return;
            interrupted=false;
            connect(false);
        });
        retry.setVisibility(View.GONE);
        overlay.addView(retry,WRAP,WRAP);
        stage.addView(overlay,MATCH,MATCH);

        restore=button("还原",WHITE,0xc323334b,()->fullscreen(false));
        restore.setContentDescription("退出全屏");
        floating=group(true);
        quickKey=button("键盘",WHITE,0xe3175eca,this::keyboard);
        floating.addView(quickKey,WRAP,WRAP);
        floating.addView(restore,WRAP,WRAP);
        floating.setVisibility(View.GONE);
        FrameLayout.LayoutParams corner=new FrameLayout.LayoutParams(WRAP,WRAP,Gravity.END|Gravity.BOTTOM);
        corner.setMargins(dp(12),dp(8),dp(12),dp(8));
        stage.addView(floating,corner);

        bar=new HorizontalScrollView(this);
        bar.setHorizontalScrollBarEnabled(false);
        controls=group(true);
        controls.setVisibility(View.INVISIBLE);
        controls.setPadding(dp(8),dp(6),dp(4),dp(6));
        bar.addView(controls);
        layout.addView(bar,MATCH,WRAP);
        buildControls();
    }

    private void buildControls() {
        controls.removeAllViews();
        quickKey.setVisibility(viewing ? View.GONE : View.VISIBLE);
        restore.setText(viewing ? "仅观看 · 还原" : "还原");
        keyboard=null;
        if (viewing) {
            tool(button("开始操作",WHITE,0xff165bc4,()->switchViewing(false)));
        } else {
            keyboard=button("键盘",WHITE,0xff165bc4,this::keyboard);
            tool(keyboard);
            tool(button("仅观看",BLUE,0xff253449,()->switchViewing(true)));
            key("Esc",53,0);
            key("Tab",48,0);
        }
        tool(button("全屏",BLUE,0xff253449,()->fullscreen(true)));
        tool(button("适应",BLUE,0xff253449,desktop::fit));
        tool(button("手势",BLUE,0xff253449,this::help));
        if (!viewing) {
            key("⌘ A",0,DesktopInput.COMMAND);
            key("⌘ C",8,DesktopInput.COMMAND);
            key("⌘ V",9,DesktopInput.COMMAND);
            key("⌘ Z",6,DesktopInput.COMMAND);
            key("←",123,0); key("↑",126,0); key("↓",125,0); key("→",124,0);
            key("退格",51,0); key("回车",36,0);
        }
    }
    private void switchViewing(boolean value) {
        if (!shown || viewing==value || !resumed || !hasWindowFocus() || connection==null ||
                !connection.setViewing(value)) return;
        viewing=value;
        if (viewing) hideKeyboard();
        desktop.setViewing(value);
        buildControls();
        bar.scrollTo(0,0);
        updateStatus();
    }
    private void fullscreen(boolean value) {
        if (value && !shown || immersive==value) return;
        immersive=value;
        hideKeyboard();
        desktop.release();
        top.setVisibility(value ? View.GONE : View.VISIBLE);
        bar.setVisibility(value ? View.GONE : View.VISIBLE);
        floating.setVisibility(value ? View.VISIBLE : View.GONE);
        if (Build.VERSION.SDK_INT>=30 && getWindow().getInsetsController()!=null) {
            var system=getWindow().getInsetsController();
            if (value) {
                system.setSystemBarsBehavior(android.view.WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
                system.hide(WindowInsets.Type.systemBars());
            } else system.show(WindowInsets.Type.systemBars());
        }
        desktop.restartEditor();
    }

    private void keyboardLabel() {
        String title=ime ? "收起" : "键盘";
        if (keyboard!=null) keyboard.setText(title);
        if (quickKey!=null) quickKey.setText(title);
    }

    private void keyboard() {
        if (!shown) return;
        if (ime) hideKeyboard();
        else desktop.toggleKeyboard();
    }
    private void hideKeyboard() {
        getSystemService(InputMethodManager.class).hideSoftInputFromWindow(desktop.getWindowToken(),0);
    }
    private void help() {
        String tips = viewing ? "当前仅观看。双指缩放，放大后单指平移。点「开始操作」后，触控和键盘才会传给这台 Mac。"
                : "轻点左键，双击打开，双指轻点右键。\n\n单指拖动，双指滚动或缩放。放大后单指平移，长按后拖动。\n\n点「键盘」直接输入，横滑工具栏使用快捷键。复制和粘贴使用远端 Mac 的剪贴板。";
        new AlertDialog.Builder(this).setTitle("桌面手势").setMessage(tips)
                .setPositiveButton("知道了",null).show();
    }
    private void quality() {
        new AlertDialog.Builder(this).setTitle("选择画质，更改后重新连接")
                .setSingleChoiceItems(new String[]{"均衡 · 自动适应网络","流畅 · 节省流量","高清 · 查看文字和细节"},
                        choice,(dialog,value)->{
                            dialog.dismiss();
                            if (choice==value || done) return;
                            choice=value;
                            quality.setText(LABELS[choice]+" ▾");
                            getPreferences(MODE_PRIVATE).edit().putInt("quality",choice).apply();
                            connect(false);
                        }).setNegativeButton("取消",null).show();
    }
    private void input(List<DesktopInput> values) {
        if (connection!=null && !viewing && shown) connection.input(values);
    }

    private void connect(boolean legacy) {
        if (done || !started || interrupted || target!=app.desktop || !texture.isAvailable()) return;
        stop();
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        bar.setVisibility(View.VISIBLE);
        quality.setVisibility(View.VISIBLE);
        int current=serial;
        route="连接中";
        status.setText(route);
        status.setTextColor(0xff9cb5d4);
        overlay.setVisibility(View.VISIBLE);
        retry.setVisibility(View.GONE);
        controls.setVisibility(View.INVISIBLE);
        texture.setAlpha(1);
        feedback.setText(legacy ? "正在切换兼容画面…" : "正在连接 Mac…");
        player = new DesktopPlayer(new Surface(texture.getSurfaceTexture()),new DesktopPlayer.Display() {
            @Override public void image(int width,int height,Bitmap jpeg) {
                if (serial!=current || done || !started || connection==null) return;
                desktop.show(width,height,jpeg);
                if (!shown) {
                    shown=true;
                    overlay.setVisibility(View.GONE);
                    controls.setVisibility(View.VISIBLE);
                    status.setTextColor(0xff64dfc6);
                    connection.shown();
                    updateStatus();
                }
            }
            @Override public void unsupported() {
                runOnUiThread(()->{ if (serial==current && connection!=null) connection.codecFailed(); });
            }
        });
        DesktopPlayer sink=player;
        connection = app.createDesktop(target,viewing,SUFFIX[choice],legacy,new DesktopSession.Listener() {
            @Override public void status(String value) {
                runOnUiThread(()->{
                    if (current!=serial) return;
                    if (!shown) feedback.setText(value);
                    if (value.equals("公网直连") || value.equals("加密中继")) {
                        route=value;
                        updateStatus();
                        if (!shown) feedback.setText("正在显示桌面…");
                    }
                });
            }
            @Override public void frame(DesktopMedia.Frame frame) throws Exception { sink.frame(frame); }
            @Override public void ended(String reason,boolean expired,boolean tryLegacy) {
                runOnUiThread(()->{
                    if (current!=serial || done) return;
                    stop();
                    if (expired) {
                        if (target.login()==app.login) app.signOut(true);
                        leave();
                        return;
                    }
                    if (tryLegacy) { connect(true); return; }
                    getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                    interrupted=true;
                    quality.setVisibility(View.GONE);
                    retry.setText("重新连接");
                    status.setText("连接已结束");
                    status.setTextColor(0xffffb8bd);
                    feedback.setText(reason);
                    overlay.setVisibility(View.VISIBLE);
                    controls.setVisibility(View.INVISIBLE);
                    retry.setVisibility(View.VISIBLE);
                });
            }
        });
        connection.start();
    }
    private void updateStatus() {
        status.setText(route+(viewing ? " · 仅观看" : shown ? " · 可操作" : ""));
    }
    private void stop() {
        serial++;
        if (immersive) fullscreen(false);
        if (desktop!=null) { hideKeyboard(); desktop.clear(); }
        shown=false;
        if (connection!=null) connection.close();
        if (player!=null) player.close();
        connection=null;
        player=null;
    }
    private void leave() {
        if (done) return;
        done=true;
        stop();
        if (target!=null) app.leaveDesktop(target);
        finish();
    }
    private void back() { if (ime) hideKeyboard(); else if (immersive) fullscreen(false); else leave(); }
    @android.annotation.SuppressLint("GestureBackNavigation")
    @Override public void onBackPressed() { back(); }
    @Override protected void onStart() {
        super.onStart();
        started=true;
        if (!done && texture.isAvailable() && connection==null) connect(false);
    }
    @Override public void onWindowFocusChanged(boolean focus) {
        super.onWindowFocusChanged(focus);
        if (desktop!=null) desktop.focusChanged(focus && resumed);
    }
    @Override protected void onResume() {
        super.onResume();
        resumed=true;
        if (desktop!=null) desktop.focusChanged(hasWindowFocus());
    }
    @Override protected void onPause() {
        resumed=false;
        if (desktop!=null) desktop.focusChanged(false);
        super.onPause();
    }
    @Override protected void onStop() {
        started=false;
        if (!done && !interrupted && !isFinishing()) {
            // Release the transport, old frames and IME. Keep only the in-memory target.
            interrupted=true;
            stop();
            getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            status.setText("已暂停");
            status.setTextColor(0xffffd18a);
            feedback.setText(viewing ? "已隐藏桌面，继续后仅观看" : "已隐藏桌面，继续后可操作");
            retry.setText("继续连接");
            retry.setVisibility(View.VISIBLE);
            overlay.setVisibility(View.VISIBLE);
            controls.setVisibility(View.INVISIBLE);
            bar.setVisibility(View.GONE);
            quality.setVisibility(View.GONE);
        }
        super.onStop();
    }
    @Override protected void onDestroy() { leave(); super.onDestroy(); }
    @Override public void onSurfaceTextureAvailable(SurfaceTexture surface,int width,int height) {
        if (started && !done && connection==null) connect(false);
    }
    @Override public void onSurfaceTextureSizeChanged(SurfaceTexture surface,int width,int height) {}
    @Override public boolean onSurfaceTextureDestroyed(SurfaceTexture surface) { stop(); return true; }
    @Override public void onSurfaceTextureUpdated(SurfaceTexture surface) { if (player!=null) player.onTextureUpdated(); }
}

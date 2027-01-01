package dev.pokyu.sosoremote;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.media.projection.MediaProjectionConfig;
import android.media.projection.MediaProjectionManager;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.text.InputType;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.UUID;

/** Native, foreground-only contact list. Every incoming session has its own consent flow. */
public final class MainActivity extends Activity implements SoSoRemote.Observer {
    private static final int NOTIFY = 17, CAPTURE = 18;
    private static final int MATCH = ViewGroup.LayoutParams.MATCH_PARENT, WRAP = ViewGroup.LayoutParams.WRAP_CONTENT;
    private SoSoRemote app;
    private FrameLayout root;
    private boolean dark, registering, editingLogin, visitingSettings, resumed;
    private int bg, card, primary, muted, accent, soft, positive, danger, border;
    private LinearLayout page;
    private ScrollView currentScroll;
    private TextView error, waiting, mode, help;
    private final Runnable checkFreshness = this::updateMode;
    private Button submit;
    private EditText user, password, invitation;
    private ScreenView screen;
    private AlertDialog dialog;
    private UUID requested;
    private SoSoRemote.State last;
    private int category;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        app = (SoSoRemote)getApplication();
        root = new FrameLayout(this);
        setContentView(root);
        if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false);
        if (Build.VERSION.SDK_INT >= 30) {
            getWindow().setDecorFitsSystemWindows(false);
            root.setOnApplyWindowInsetsListener((v,insets)->{
                android.graphics.Insets bars = insets.getInsets(WindowInsets.Type.systemBars() |
                        WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
                v.setPadding(bars.left,bars.top,bars.right,bars.bottom);
                return insets;
            });
        }
        if (Build.VERSION.SDK_INT >= 33)
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT,this::goBack);
    }
    @Override protected void onStart() {
        super.onStart();
        visitingSettings = false;
        app.resume(this);
    }
    @Override protected void onPause() {
        resumed = false;
        concealScreen();
        super.onPause();
    }
    @Override protected void onResume() {
        super.onResume();
        resumed = true;
        if (app.state == SoSoRemote.State.VIEWER && app.image != null) frame(app.image);
    }
    private void concealScreen() {
        root.removeCallbacks(checkFreshness);
        if (screen != null) screen.clear();
    }
    @Override protected void onStop() {
        concealScreen();
        if (visitingSettings && app.state == SoSoRemote.State.INCOMING) app.awaitSettings(this);
        else app.pause(this);
        super.onStop();
    }
    // API 33+ uses the platform OnBackInvokedDispatcher registered above.
    @android.annotation.SuppressLint("GestureBackNavigation")
    @Override public void onBackPressed() { goBack(); }
    private void goBack() {
        if (app.login == null && registering) { showLogin(false); return; }
        if (app.state == SoSoRemote.State.HOST || app.state == SoSoRemote.State.IDLE) moveTaskToBack(true);
        else app.end("已结束协助");
    }
    @Override public void onConfigurationChanged(Configuration configuration) {
        super.onConfigurationChanged(configuration);
        if (app.login != null) refresh();
    }
    private void theme(boolean viewer) {
        dark = viewer || (getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
        bg = viewer ? 0xff090d14 : dark ? 0xff10151f : 0xfff3f6fb;
        card = dark ? 0xff1c2534 : Color.WHITE;
        primary = dark ? 0xfff0f5ff : 0xff142239;
        muted = dark ? 0xffaab9d0 : 0xff52647c;
        accent = dark ? 0xff8bbfff : 0xff115acd;
        soft = dark ? 0xff20395a : 0xffe3edff;
        border = dark ? 0xff324157 : 0xffdbe4f1;
        positive = dark ? 0xff53dfba : 0xff087c65;
        danger = dark ? 0xffffa6a6 : 0xffbc253e;
        root.setBackgroundColor(bg);
        if (Build.VERSION.SDK_INT >= 30) {
            int flags = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
            WindowInsetsController controller = getWindow().getInsetsController();
            if (controller != null) controller.setSystemBarsAppearance(dark ? 0 : flags,flags);
        }
    }
    private int dp(int value) { return Math.round(getResources().getDisplayMetrics().density*value); }
    private GradientDrawable fill(int color,int radius) {
        GradientDrawable drawable = new GradientDrawable();
        drawable.setColor(color);
        drawable.setCornerRadius(dp(radius));
        return drawable;
    }
    private LinearLayout stack(boolean row) {
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(row ? LinearLayout.HORIZONTAL : LinearLayout.VERTICAL);
        if (row) box.setGravity(Gravity.CENTER_VERTICAL);
        return box;
    }
    private <T extends View> T add(LinearLayout parent,T child,int top) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(MATCH,WRAP);
        params.topMargin = dp(top);
        parent.addView(child,params);
        return child;
    }
    private TextView text(String title,int sp,int color,boolean bold) {
        TextView label = new TextView(this);
        label.setText(title);
        label.setTextSize(sp);
        label.setTextColor(color);
        label.setLineSpacing(dp(2),1f);
        if (bold) label.setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));
        return label;
    }
    private Button action(String title, int background, int color, Runnable command) {
        Button b = new Button(this,null,android.R.attr.borderlessButtonStyle);
        b.setText(title);
        b.setAllCaps(false);
        b.setTextSize(15);
        b.setTextColor(color);
        b.setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));
        b.setMinimumWidth(0);
        b.setMinWidth(0);
        b.setMinHeight(dp(48));
        b.setMinimumHeight(dp(48));
        b.setPadding(dp(14),dp(9),dp(14),dp(9));
        b.setBackground(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(0x309bbcff),
                fill(background,15),null));
        b.setOnClickListener(v->command.run());
        b.setFilterTouchesWhenObscured(true);
        return b;
    }
    private Button call(String label,Runnable command) { return action(label,0xff1261de,Color.WHITE,command); }
    private LinearLayout panel() {
        LinearLayout box = stack(false);
        box.setPadding(dp(18),dp(19),dp(18),dp(18));
        box.setBackground(fill(card,22));
        return box;
    }
    private void scaffold(boolean login) {
        theme(false);
        root.removeAllViews();
        screen = null;
        int oldY = !login && currentScroll != null && app.state == SoSoRemote.State.IDLE
                ? currentScroll.getScrollY() : 0;
        ScrollView scroll = new ScrollView(this);
        currentScroll = login ? null : scroll;
        if (oldY > 0) scroll.post(()->scroll.scrollTo(0,oldY));
        scroll.setFillViewport(true);
        scroll.setVerticalScrollBarEnabled(false);
        FrameLayout layer = new FrameLayout(this);
        scroll.addView(layer,new ScrollView.LayoutParams(MATCH,WRAP));
        page = stack(false);
        page.setGravity(login ? Gravity.CENTER_VERTICAL : Gravity.TOP);
        page.setPadding(dp(20),dp(22),dp(20),dp(30));
        int w = Math.min(getResources().getDisplayMetrics().widthPixels,dp(login ? 488 : 620));
        layer.addView(page,new FrameLayout.LayoutParams(w,login ? MATCH : WRAP,Gravity.CENTER_HORIZONTAL));
        root.addView(scroll,new FrameLayout.LayoutParams(MATCH,MATCH));
    }
    private void brand(boolean account) {
        LinearLayout heading = add(page,stack(true),0);
        ImageView icon = new ImageView(this);
        icon.setImageResource(R.drawable.ic_app);
        heading.addView(icon,dp(38),dp(38));
        TextView name = text("SoSoRemote",19,primary,true);
        name.setPadding(dp(10),0,0,0);
        heading.addView(name,new LinearLayout.LayoutParams(0,WRAP,1));
        if (account) heading.addView(action("账号",card,accent,this::account),WRAP,WRAP);
    }
    private EditText field(String hint,int type) {
        EditText entry = new EditText(this);
        entry.setHint(hint);
        entry.setTextColor(primary);
        entry.setHintTextColor(muted);
        entry.setTextSize(16);
        entry.setSingleLine(true);
        entry.setInputType(type);
        entry.setImeOptions(EditorInfo.IME_ACTION_NEXT | EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
        entry.setPadding(dp(14),dp(15),dp(14),dp(15));
        GradientDrawable background = fill(card,14);
        background.setStroke(dp(1),border);
        entry.setBackground(background);
        return entry;
    }
    private void showLogin(boolean register) {
        category=0;
        registering = register;
        String previous = user == null ? "" : user.getText().toString();
        editingLogin = true;
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        scaffold(true);
        brand(false);
        add(page,text(register ? "创建账号" : "连接你的设备",31,primary,true),28);
        add(page,text("登录同一账号，就能从这里连接 Mac 或协助其他手机和平板。",15,muted,false),7);
        int type = InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS;
        user = add(page,field("用户名",type),24);
        user.setText(previous);
        user.setAutofillHints(View.AUTOFILL_HINT_USERNAME);
        password = add(page,field("密码",InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD),12);
        password.setAutofillHints(View.AUTOFILL_HINT_PASSWORD);
        invitation = register ? add(page,field("邀请码",type),12) : null;
        EditText finalField = register ? invitation : password;
        finalField.setImeOptions(EditorInfo.IME_ACTION_DONE | EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
        finalField.setOnEditorActionListener((v,id,event)->{ if (id == EditorInfo.IME_ACTION_DONE) { authenticate(); return true; } return false; });
        error = add(page,text(app.notice == null ? "" : app.notice,14,danger,false),9);
        submit = add(page,call(register ? "注册并登录":"登录",this::authenticate),6);
        submit.setEnabled(!app.authenticating);
        add(page,action(register ? "已有账号，返回登录":"使用邀请码注册",Color.TRANSPARENT,accent,
                ()->{ if (!app.authenticating) showLogin(!register); }),9);
    }
    private void authenticate() {
        if (app.authenticating) return;
        String name = user.getText().toString().trim(), secret = password.getText().toString();
        String code = invitation == null ? "" : invitation.getText().toString().trim();
        if (name.isEmpty() || secret.isEmpty() || (registering && code.isEmpty())) {
            error.setText(registering ? "请输入用户名、密码和邀请码" : "请输入用户名和密码"); return;
        }
        getSystemService(InputMethodManager.class).hideSoftInputFromWindow(password.getWindowToken(),0);
        submit.setText("正在连接…");
        submit.setEnabled(false);
        error.setText("");
        app.signIn(registering,name,secret,code);
    }
    @Override public void loginResult(String message) {
        if (message == null) return;
        submit.setEnabled(true);
        submit.setText(registering ? "注册并登录":"登录");
        error.setText(message);
    }
    @Override public void refresh() {
        if (isFinishing() || isDestroyed()) return;
        if (app.login == null) {
            if (dialog != null) dialog.dismiss();
            if (!editingLogin) showLogin(false);
            else if (!app.authenticating && !submit.isEnabled()) loginResult("请重新登录");
            return;
        }
        if (editingLogin) {
            editingLogin = false;
            password.setText("");
            user = null;
            password = null;
            invitation = null;
        }
        if (app.state == SoSoRemote.State.VIEWER && Build.VERSION.SDK_INT < 33)
            getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_SECURE);
        if (app.state != SoSoRemote.State.VIEWER) {
            concealScreen();
            screen = null;
        }
        if (last != app.state) {
            if (dialog != null) dialog.dismiss();
            last = app.state;
        }
        boolean awake = app.state == SoSoRemote.State.HOST || app.state == SoSoRemote.State.VIEWER;
        if (awake) getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        if (app.state == SoSoRemote.State.VIEWER) { viewer(); return; }
        scaffold(false);
        brand(app.state == SoSoRemote.State.IDLE);
        if (app.state == SoSoRemote.State.IDLE) home();
        else session();
    }

    private void account() {
        String[] options = {"修改本机名称",TouchAccess.enabled() ? "点按与滑动权限 · 已开启":"点按与滑动权限", "退出登录"};
        dialog = new AlertDialog.Builder(this).setTitle(app.login.user).setItems(options,(d,i)->{
            if (i==0) {
                EditText input = field("本机名称",InputType.TYPE_CLASS_TEXT);
                input.setText(app.localName);
                input.selectAll();
                dialog = new AlertDialog.Builder(this).setTitle("修改本机名称").setView(input)
                        .setPositiveButton("保存",(sheet,which)->{
                            String name = input.getText().toString().trim();
                            if (!name.isEmpty() && name.length() <= 80) app.rename(name);
                        }).setNegativeButton("取消",null).show();
            } else if (i==1) explain();
            else {
                dialog = new AlertDialog.Builder(this).setTitle("退出此设备？")
                        .setMessage("将清除本机的登录信息，并尝试从账号中移除本机。")
                        .setPositiveButton("退出登录",(sheet,which)->app.signOut(false)).setNegativeButton("取消",null).show();
            }
        }).setNegativeButton("完成",null).show();
    }
    private void openDesktop(Computer computer,boolean viewing) {
        if (!app.beginDesktop(computer,viewing)) return;
        try { startActivity(new Intent(this,DesktopActivity.class)); }
        catch (RuntimeException unavailable) {
            app.notice = "不能打开桌面，请重试";
            app.leaveDesktop(app.desktop);
        }
    }

    private void computer(Computer computer) {
        Computer.State status = computer.state(android.os.SystemClock.elapsedRealtime());
        boolean current = app.roster == SoSoRemote.Roster.CURRENT;
        boolean available = current && status == Computer.State.READY;
        LinearLayout box = add(page,panel(),11);
        LinearLayout top = add(box,stack(true),0);
        DeviceArt art = new DeviceArt(this,false,false,true);
        top.addView(art,dp(58),dp(58));
        LinearLayout info = stack(false);
        info.setPadding(dp(14),0,0,0);
        top.addView(info,new LinearLayout.LayoutParams(0,WRAP,1));
        TextView name = add(info,text(computer.name(),19,primary,true),0);
        name.setMaxLines(2);
        name.setEllipsize(TextUtils.TruncateAt.END);
        String state = !current ? "待刷新" : switch (status) {
            case READY -> "可连接";
            case DISABLED -> "未启用远控";
            case BUSY -> "使用中";
            case PREPARING -> "准备连接";
            case UNSUPPORTED -> "未启用互联网连接";
            case OFFLINE -> "离线";
        };
        String code = computer.id().toString().substring(0,6).toUpperCase(java.util.Locale.ROOT);
        add(info,text("Mac  ·  "+code+"  ·  "+state,14,available ? positive : muted,false),4);
        if (available) {
            LinearLayout actions = add(box,stack(true),16);
            Button watch = action("仅观看",soft,accent,()->openDesktop(computer,true));
            watch.setContentDescription("仅观看 "+computer.name());
            actions.addView(watch,new LinearLayout.LayoutParams(0,WRAP,1));
            Button connect = call("进入桌面",()->openDesktop(computer,false));
            connect.setContentDescription("进入桌面 "+computer.name());
            LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(0,WRAP,1);
            params.leftMargin = dp(10);
            actions.addView(connect,params);
        } else if (current) {
            String message = switch (status) {
                case DISABLED -> "在这台 Mac 上点「启用远控」，按提示完成首次授权。";
                case BUSY -> "其他设备正在连接，结束后可再试。";
                case PREPARING -> "正在等待 Mac 就绪，请稍后刷新。";
                case UNSUPPORTED -> "请在 Mac 上使用新版互联网客户端。";
                default -> "请确认 Mac 已联网并保持 SoSoRemote 运行。";
            };
            add(box,text(message,14,muted,false),13);
        }
    }

    private void home() {
        LinearLayout header = add(page,stack(true),18);
        header.addView(text("我的设备",29,primary,true),new LinearLayout.LayoutParams(0,WRAP,1));
        Button refresh = action("刷新",Color.TRANSPARENT,accent,()->{
            app.refreshDevices();
            android.widget.Toast.makeText(this,"正在刷新设备",android.widget.Toast.LENGTH_SHORT).show();
        });
        refresh.setContentDescription("刷新设备");
        header.addView(refresh,WRAP,WRAP);
        String own = "本机  " + app.localName + "  ·  " + app.login.device.toString().substring(0,6).toUpperCase(java.util.Locale.ROOT);
        add(page,text(own,14,muted,false),5);
        if (app.notice != null) {
            TextView message = add(page,text(app.notice,14,accent,true),13);
            message.setBackground(fill(soft,13));
            message.setPadding(dp(14),dp(12),dp(14),dp(12));
            message.setOnClickListener(v->{ app.notice = null; app.connect(); refresh(); });
        }
        LinearLayout filter=add(page,stack(true),16);
        filter.setPadding(dp(4),dp(4),dp(4),dp(4));
        filter.setBackground(fill(soft,18));
        String[] titles={"全部","电脑","手机与平板"};
        for (int i=0;i<titles.length;i++) {
            final int index=i;
            boolean selected=category==index;
            Button item=action(titles[i],selected ? card : Color.TRANSPARENT,
                    selected ? accent : muted,()->{
                if (category==index) return;
                category=index;
                currentScroll=null;
                refresh();
            });
            item.setSelected(selected);
            item.setPadding(dp(3),dp(5),dp(3),dp(5));
            item.setTextSize(14);
            filter.addView(item,new LinearLayout.LayoutParams(0,WRAP,i==2 ? 1.5f : 1f));
        }
        if (category!=2) computers();
        if (category!=1) phones();
        add(page,text("优先公网直连，双方可见公网地址。直连不可用时自动改用加密中继。",13,muted,false),18);
    }

    private void computers() {
        String caption = switch (app.roster) {
            case CURRENT -> app.computers.isEmpty() ? "电脑" : "电脑  "+app.computers.size();
            case LOADING -> "电脑  ·  正在查找…";
            case ERROR -> "暂时无法确认电脑状态，请刷新";
        };
        add(page,text(caption,15,app.roster == SoSoRemote.Roster.ERROR ? danger : muted,true),22);
        for (Computer item:app.computers) computer(item);
        if (app.computers.isEmpty() && app.roster == SoSoRemote.Roster.CURRENT) {
            LinearLayout guide = add(page,panel(),11);
            add(guide,text("连接你的 Mac",18,primary,true),0);
            add(guide,text("在 Mac 上登录同一账号，点「启用远控」。本机作为控制端无需录屏或点按权限。",15,muted,false),9);
        }
    }

    private void phones() {
        add(page,text(app.ready ? "手机与平板  "+app.phones.size() : "手机与平板  ·  正在连接…",15,muted,true),22);
        for (SoSoRemote.Peer p : app.phones) {
            LinearLayout box = add(page,panel(),11);
            LinearLayout top = add(box,stack(true),0);
            DeviceArt art = new DeviceArt(this,p.android(),p.platform().equals("iPad"),false);
            top.addView(art,dp(58),dp(58));
            LinearLayout info = stack(false);
            info.setPadding(dp(14),0,0,0);
            top.addView(info,new LinearLayout.LayoutParams(0,WRAP,1));
            TextView title = add(info,text(p.name(),19,primary,true),0);
            title.setMaxLines(2);
            title.setEllipsize(TextUtils.TruncateAt.END);
            add(info,text(p.label()+"  ·  "+p.code(),14,muted,false),4);
            if (p.busy()) { add(box,text("协助中，稍后再试",14,muted,false),14); continue; }
            LinearLayout actions = add(box,stack(true),16);
            Button view = action("查看屏幕",soft,accent,()->app.request(p,false));
            view.setContentDescription("查看屏幕 "+p.name());
            actions.addView(view,new LinearLayout.LayoutParams(0,WRAP,1));
            if (p.android()) {
                Button operate = call("请求操作",()->app.request(p,true));
                operate.setContentDescription("请求操作 "+p.name());
                LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(0,WRAP,1);
                params.leftMargin = dp(10);
                actions.addView(operate,params);
            } else add(box,text("Apple 设备可共享屏幕，由对方操作。",13,muted,false),12);
        }
        if (app.ready && app.phones.isEmpty()) {
            LinearLayout guide = add(page,panel(),12);
            add(guide,text("协助另一台手机或平板",18,primary,true),0);
            add(guide,text("对方打开 SoSoRemote 并登录同一账号后，会出现在这里。操作 Android 需机主同意，iPhone 和 iPad 支持观看。",15,muted,false),10);
        }
    }

    private void session() {
        boolean incoming = app.state == SoSoRemote.State.INCOMING;
        boolean waitingForPeer = app.state == SoSoRemote.State.WAITING;
        boolean active = app.state == SoSoRemote.State.HOST;
        String title = incoming ? "收到协助请求" : waitingForPeer ? "等待对方确认" : active ? "正在共享屏幕" : "准备共享屏幕";
        add(page,text(title,28,primary,true),30);
        LinearLayout box = add(page,panel(),19);
        add(box,text(app.peer.name(),22,primary,true),0);
        add(box,text(app.peer.label()+"  ·  "+app.peer.code(),14,muted,false),5);
        if (incoming) {
            add(box,text(app.control ? "对方想查看你的屏幕，并在本机点按和滑动。" :
                    "对方想查看你的屏幕，无法在本机操作。",17,primary,true),18);
            add(box,text("请核对设备编号并关闭敏感页面。分屏或无法确认操作窗口时仅观看。可通过通知随时停止。",14,muted,false),12);
            if (app.control) {
                if (TouchAccess.enabled()) add(box,call("允许本次操作",()->allow(true)),18);
                else {
                    add(box,call("了解并开启点按权限",this::explain),18);
                    add(box,text("首次操作需在系统中授权，返回后仍需你确认。",13,muted,false),8);
                }
            }
            add(box,action("仅共享画面",soft,accent,()->allow(false)),12);
            add(page,action("拒绝",card,danger,()->app.end("已拒绝请求")),16);
        } else if (waitingForPeer) {
            add(box,text(app.control ? "已请求点按和滑动。对方也可以只允许查看。" : "已请求查看对方的屏幕。",16,muted,false),18);
            add(page,action("取消请求",card,danger,()->app.end("已取消请求")),16);
        } else {
            add(box,text(app.control ? "允许点按和滑动" : "仅观看",17,active ? positive : primary,true),20);
            add(box,text(active ? "切换应用后继续共享。请避免显示密码、支付页面或敏感通知。锁屏或点击通知中的「停止共享」即可结束。" :
                    "请在系统窗口确认本次屏幕共享。",15,muted,false),13);
            add(page,action("停止共享",0xffc22945,Color.WHITE,()->app.end("已停止共享")),16);
        }
        add(page,text("本次协助最长 15 分钟。公网直连时，双方可见彼此的公网地址。",13,muted,false),18);
    }

    private void explain() {
        dialog = new AlertDialog.Builder(this).setTitle("授权远程点按和滑动")
                .setMessage("只有你在本机同意当次操作并开始共享后，对方才能点按和滑动。系统辅助功能需要读取窗口的权限。协助时只在本机核对应用名称、窗口编号、类型和位置，遇到分屏、遮挡或系统设置等界面会暂停操作。不读取控件文字，不记录应用历史。\n\n只需观看可跳过此步骤。要继续，请在系统辅助功能中选择「SoSoRemote · 远程点按与滑动」。")
                .setNegativeButton("取消",null)
                .setPositiveButton("前往系统设置",(d,which)->{
                    visitingSettings = true;
                    try { startActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)); }
                    catch (RuntimeException failure) { visitingSettings = false; app.end("请从系统设置中打开辅助功能"); }
                }).show();
    }
    private void allow(boolean control) {
        if (app.state != SoSoRemote.State.INCOMING || !app.consent(app.session,control)) return;
        requested = app.session;
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},NOTIFY);
        } else startProjection();
    }
    @Override public void onRequestPermissionsResult(int code,String[] permissions,int[] grants) {
        super.onRequestPermissionsResult(code,permissions,grants);
        if (code == NOTIFY) startProjection();
    }
    private void startProjection() {
        if (!app.canShare(requested)) return;
        if (!ShareService.notificationsAllowed(this)) {
            app.end("共享时需显示停止按钮，请在系统设置中允许通知");
            return;
        }
        try {
            MediaProjectionManager manager = getSystemService(MediaProjectionManager.class);
            Intent capture = Build.VERSION.SDK_INT >= 34 && app.control
                    ? manager.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
                    : manager.createScreenCaptureIntent();
            startActivityForResult(capture,CAPTURE);
        } catch (RuntimeException failure) { app.end("系统无法启动屏幕共享"); }
    }
    @Override protected void onActivityResult(int code,int result,Intent data) {
        super.onActivityResult(code,result,data);
        if (code != CAPTURE || requested == null || !requested.equals(app.session)) return;
        UUID id = requested;
        requested = null;
        if (result != RESULT_OK || data == null || !app.canShare(id)) {
            app.end("已取消屏幕共享");
            return;
        }
        try {
            startForegroundService(new Intent(this,ShareService.class).putExtra("session",id.toString()).putExtra("projection",data));
        } catch (RuntimeException failure) { app.end("无法保持共享，请重新发起"); }
    }
    private void viewer() {
        theme(true);
        concealScreen();
        root.removeAllViews();
        LinearLayout body = stack(false);
        root.addView(body,new FrameLayout.LayoutParams(MATCH,MATCH));
        LinearLayout top = add(body,stack(true),0);
        top.setPadding(dp(16),dp(6),dp(10),dp(6));
        LinearLayout identity = stack(false);
        top.addView(identity,new LinearLayout.LayoutParams(0,WRAP,1));
        TextView label = add(identity,text(app.peer.name(),17,primary,true),0);
        label.setMaxLines(1);
        label.setEllipsize(TextUtils.TruncateAt.END);
        mode = add(identity,text("",12,accent,true),1);
        top.addView(action("结束",card,danger,()->app.end("本次协助已结束")),WRAP,WRAP);
        FrameLayout stage = new FrameLayout(this);
        body.addView(stage,new LinearLayout.LayoutParams(MATCH,0,1));
        screen = new ScreenView(this,app);
        stage.addView(screen,MATCH,MATCH);
        waiting = text("正在接收画面…",16,muted,false);
        stage.addView(waiting,new FrameLayout.LayoutParams(WRAP,WRAP,Gravity.CENTER));
        help = null;
        if (getResources().getConfiguration().orientation == Configuration.ORIENTATION_PORTRAIT) {
            help = add(body,text("",14,muted,false),0);
            help.setPadding(dp(14),dp(12),dp(14),dp(12));
            help.setGravity(Gravity.CENTER);
        }
        updateMode();
        if (app.image != null) frame(app.image);
    }
    private void updateMode() {
        if (screen == null || app.state != SoSoRemote.State.VIEWER) return;
        SoSoRemote.Image current = app.image;
        boolean stale = current != null && android.os.SystemClock.elapsedRealtime()-current.shown() >= TouchPolicy.VIEWER_MAX_AGE_MS;
        boolean interactive = app.control && current != null && !stale && TouchPolicy.acceptsInput(current.revision());
        String title = !app.control ? "仅观看" : current == null ? "等待画面" :
                interactive ? "可操作" : stale ? "操作暂停 · 正在刷新" : "操作暂停 · 仅观看";
        title += app.direct ? "  ·  公网直连" : "  ·  加密中继";
        if (title.contentEquals(mode.getText())) return;
        mode.setText(title);
        mode.setTextColor(interactive ? positive : app.control && current != null ? 0xffffc66d : accent);
        screen.setContentDescription(interactive ? "对方屏幕，可点按或滑动" : "对方屏幕，仅观看");
        if (help != null) help.setText(!app.control ? "由对方在设备上操作" :
                current == null ? "正在连接对方设备" : stale ? "画面更新后可继续操作" :
                interactive ? "在画面中点按或滑动" : "请对方打开可操作的全屏应用");
    }
    @Override public void frame(SoSoRemote.Image frame) {
        if (!resumed || screen == null || app.state != SoSoRemote.State.VIEWER) return;
        waiting.setVisibility(View.GONE);
        screen.update(frame);
        updateMode();
        root.removeCallbacks(checkFreshness);
        if (app.control) root.postDelayed(checkFreshness,Math.max(10,1810-(android.os.SystemClock.elapsedRealtime()-frame.shown())));
    }

    private static final class DeviceArt extends View {
        private final android.graphics.Paint paint = new android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG);
        private final boolean tablet,mac;
        DeviceArt(Activity parent,boolean robot,boolean tablet,boolean mac) {
            super(parent);
            this.tablet = tablet;
            this.mac = mac;
            GradientDrawable background = new GradientDrawable(GradientDrawable.Orientation.TL_BR,
                    mac ? new int[]{0xff459ef4,0xff2152c4} : robot ? new int[]{0xff36bea6,0xff047382} : new int[]{0xff6caaff,0xff4a54c7});
            background.setCornerRadius(parent.getResources().getDisplayMetrics().density*17);
            setBackground(background);
        }
        @Override protected void onDraw(android.graphics.Canvas c) {
            super.onDraw(c);
            c.scale(getWidth()/58f,getHeight()/58f);
            paint.setColor(Color.WHITE);
            paint.setStyle(android.graphics.Paint.Style.STROKE);
            paint.setStrokeWidth(2.4f);
            if (mac) {
                c.drawRoundRect(11,14,47,38,3,3,paint);
                paint.setStrokeCap(android.graphics.Paint.Cap.ROUND);
                c.drawLine(29,38,29,44,paint);
                c.drawLine(22,44,36,44,paint);
                return;
            }
            c.drawRoundRect(tablet ? 16 : 19,12,tablet ? 42 : 39,46,4,4,paint);
            paint.setStrokeCap(android.graphics.Paint.Cap.ROUND);
            c.drawLine(26,41.8f,32,41.8f,paint);
        }
    }
}

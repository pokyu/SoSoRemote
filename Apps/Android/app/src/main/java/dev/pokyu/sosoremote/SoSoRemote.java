package dev.pokyu.sosoremote;

import android.app.Application;
import android.app.KeyguardManager;
import android.graphics.Bitmap;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import okhttp3.Response;
import okhttp3.WebSocket;
import okhttp3.WebSocketListener;
import okio.ByteString;

/** One visible invitation or session per signed-in device. State transitions run on the main looper. */
public final class SoSoRemote extends Application {
    enum State { IDLE, WAITING, INCOMING, CONSENT, STARTING, VIEWER, HOST }
    record Peer(UUID id, String name, String platform, boolean busy) {
        static Peer read(JSONObject value) throws JSONException { return read(value,false); }
        // Macs may send an invitation, never appear as a phone to control.
        static Peer read(JSONObject value, boolean viewer) throws JSONException {
            String platform = value.getString("platform");
            if (!List.of("android","iPhone","iPad").contains(platform) &&
                    !(viewer && platform.equals("mac"))) throw new JSONException("Platform");
            String name = value.getString("name").replaceAll("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]"," ").trim();
            return new Peer(UUID.fromString(value.getString("id")),name.isEmpty() ? platform : name,platform,
                    value.optBoolean("busy"));
        }
        boolean android() { return platform.equals("android"); }
        String label() { return android() ? "Android" : platform.equals("mac") ? "Mac" : platform; }
        String code() { return id.toString().substring(0,6).toUpperCase(Locale.ROOT); }
    }
    record Image(Bitmap bitmap, int revision, long sequence, long base, long shown) {}
    interface Observer {
        void refresh();
        void frame(Image frame);
        void loginResult(String error);
    }

    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService requests = Executors.newSingleThreadExecutor();
    private final ExecutorService decoder = Executors.newSingleThreadExecutor();
    private final Directory directory = new Directory();
    private AccountStore store;
    AccountStore.Login login;
    Observer observer;
    State state = State.IDLE;
    boolean ready, authenticating, foreground;
    List<Peer> phones = new ArrayList<>();
    List<Computer> computers = List.of();
    enum Roster { LOADING, CURRENT, ERROR }
    Roster roster = Roster.LOADING;
    record Desktop(Computer target,AccountStore.Login login,boolean viewOnly) {}
    Desktop desktop;
    Runnable endDesktop;
    private final Runnable expireComputers = this::expireComputers;
    private void expireComputers() {
        if (desktop == null && state == State.IDLE && foreground) changed();
        scheduleExpiry();
    }
    private void scheduleExpiry() {
        main.removeCallbacks(expireComputers);
        if (!shouldConnect()) return;
        long now = SystemClock.elapsedRealtime(), next = Long.MAX_VALUE;
        for (Computer c:computers) if (c.expires()>now) next = Math.min(next,c.expires());
        if (next != Long.MAX_VALUE) main.postDelayed(expireComputers,next-now+1);
    }
    boolean beginDesktop(Computer target,boolean viewOnly) {
        Computer latest = null;
        for (Computer computer:computers)
            if (computer.account().equals(target.account()) && computer.id().equals(target.id())) latest = computer;
        if (!foreground || login == null || state != State.IDLE || desktop != null || latest == null ||
                roster != Roster.CURRENT || latest.state(SystemClock.elapsedRealtime()) != Computer.State.READY) {
            refreshDevices();
            return false;
        }
        desktop = new Desktop(latest,login,viewOnly);
        disconnect();
        return true;
    }
    void leaveDesktop(Desktop prior) {
        if (prior == null || desktop != prior) return;
        desktop = null;
        endDesktop = null;
        if (foreground) { connect(); changed(); }
    }
    DesktopSession createDesktop(Desktop target,boolean viewing,String quality,boolean legacy,DesktopSession.Listener listener) {
        if (target != desktop || login != target.login()) throw new IllegalStateException("Account changed");
        return new DesktopSession(store,login,target.target(),quality,viewing,legacy,listener);
    }
    void refreshDevices() {
        if (!shouldConnect()) return;
        if (socket == null) connect();
        else heartbeat();
    }
    String notice;
    String localName;
    Peer peer;
    UUID session;
    boolean control;
    Image image;
    private WebSocket socket;
    private int failures;
    private volatile DirectAssist path;
    boolean direct;
    private long receivedSequence;
    private void accelerate(boolean host) {
        AssistCipher owner = cipher;
        path = new DirectAssist(owner.datagrams,host,new DirectAssist.Events() {
            private void current(Runnable operation) {
                main.post(()->{ if (cipher == owner && socket != null) operation.run(); });
            }
            public void offer(String hint) { current(()->{
                networkEvent("Public mapping available");
                try { send(new JSONObject().put("type","candidate").put("canFallback",true).put("id",session.toString()).put("hint",hint)); }
                catch (JSONException ignored) { }
                if (service != null) service.pathChanged(false);
            }); }
            public void received(byte[] packet) { current(()->receive(ByteString.of(packet))); }
            public void displayed(long seq) { current(()->{ if (service != null) service.displayed(seq,false); }); }
            public void relay(byte[] record) { current(()->{
                if (!socket.send(ByteString.of(record))) end("网络中断，协助已结束");
            }); }
            public void status(boolean active) { current(()->{
                networkEvent(active ? "Public path confirmed" : "Using relay");
                if (service != null) service.pathChanged(active);
                if (direct != active) { direct = active; changed(); }
            }); }
            public void fallback() { current(()->{
                try { send(new JSONObject().put("type","fallback").put("id",session.toString())); }
                catch (JSONException failure) { end("无法切换网络，协助已结束"); }
            }); }
            public void stopped() { current(()->end("对方已结束协助")); }
            public void debug(String message) { networkEvent(message); }
        });
        path.start();
    }
    boolean sendFrame(AssistCipher owner, WebSocket channel, byte[] sealed) {
        DirectAssist fast = path;
        return (fast != null && cipher == owner && fast.send(sealed)) || channel.send(ByteString.of(sealed));
    }
    private String incomingKey;
    private AssistCipher.Offer offer;
    private volatile AssistCipher cipher;
    private ShareService service;
    private boolean heartbeatActive;
    private boolean canPauseForSettings, returningFromSettings;
    void networkEvent(String value) {
        if ((getApplicationInfo().flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0)
            android.util.Log.d("AssistTransport",value);
    }
    private final Runnable retry = this::connect;
    private final Runnable watch = this::heartbeat;
    private final Runnable timeout = ()->end("对方没有回应，已结束请求");
    private final Runnable stale = ()->end("画面长时间未更新，已停止协助");
    private final Runnable expiry = ()->end("本次协助已满 15 分钟，可重新发起");

    @Override public void onCreate() {
        super.onCreate();
        store = new AccountStore(this);
        login = store.read();
        localName = Build.MODEL;
    }
    void changed() { if (observer != null) observer.refresh(); }
    void resume(Observer view) {
        foreground = true;
        observer = view;
        connect();
        observeDevices();
        changed();
    }
    void awaitSettings(Observer view) {
        if (observer != view) return;
        foreground = false;
        observer = null;
        if (state != State.INCOMING || !control || !canPauseForSettings || session == null) return;
        // The OS may freeze background apps before the owner returns.
        // Leave only the unanswered invitation on a compatible gateway.
        // Clear all local consent state. A return must authenticate afresh
        // and display a new prompt, never automatically start projection.
        returningFromSettings = true;
        try {
            if (socket != null)
                socket.send(new JSONObject().put("type","settings").put("id",session.toString()).toString());
        } catch (JSONException ignored) { }
        clear(null);
    }
    void pause(Observer view) {
        if (observer != view) return;
        foreground = false;
        observer = null;
        stopObserving();
        if (!hosting() && state != State.CONSENT) {
            if (state != State.IDLE) end("已离开协助页面，连接已停止");
            disconnect();
        }
    }
    private boolean hosting() { return state == State.HOST || state == State.STARTING; }
    private boolean shouldConnect() {
        return login != null && desktop == null && (foreground || hosting() || state == State.CONSENT);
    }
    void signIn(boolean register, String name, String password, String invite) {
        if (authenticating || login != null) return;
        authenticating = true;
        final String installation = store.installation();
        requests.execute(()->{
            AccountStore.Login account = null;
            try {
                JSONObject fields = new JSONObject().put("email",name).put("password",password)
                        .put("name",Build.MODEL).put("installation",installation).put("platform","android");
                if (register) fields.put("invitation",invite);
                JSONObject result = directory.call(register ? "register":"login",null,fields);
                account = new AccountStore.Login(name,result.getString("token"),result.getString("deviceID"));
                store.save(account);
                AccountStore.Login success = account;
                main.post(()->{
                    authenticating = false;
                    login = success;
                    notice = null;
                    if (observer != null) observer.loginResult(null);
                    connect();
                    changed();
                });
            } catch (Exception failure) {
                if (account != null) revoke(account);
                String error = failure instanceof Directory.Error e ? switch (e.status) {
                    case 400 -> "请检查账号或密码格式";
                    case 401 -> "账号或密码不正确";
                    case 403 -> "请检查邀请码是否有效";
                    case 409 -> "该账号已经注册，请登录";
                    case 429 -> "尝试次数过多，请稍后再试";
                    default -> "账号服务暂时不可用";
                } : "无法登录，请检查网络或设备安全设置";
                main.post(()->{
                    authenticating = false;
                    if (observer != null) observer.loginResult(error);
                });
            }
        });
    }
    private void revoke(AccountStore.Login user) {
        try { directory.call("devices/"+user.device,user,null); } catch (Exception ignored) { }
    }
    void signOut(boolean expired) {
        AccountStore.Login old = login;
        if (old == null) return;
        end(null);
        login = null;
        computers = List.of();
        revision = -1;
        roster = Roster.LOADING;
        if (endDesktop != null) endDesktop.run();
        desktop = null;
        endDesktop = null;
        returningFromSettings = false;
        disconnect();
        localName = Build.MODEL;
        store.clear();
        if (!expired) requests.execute(()->revoke(old));
        notice = expired ? "登录已失效，请重新登录" : null;
        changed();
    }

    void rename(String text) {
        AccountStore.Login user = login;
        if (user == null || state != State.IDLE) return;
        requests.execute(()->{
            try {
                directory.call("devices/"+user.device,user,new JSONObject().put("name",text));
                main.post(()->{ if (login == user) { localName = text; changed(); } });
            } catch (Exception e) {
                main.post(()->{ if (login == user) { notice = "修改失败，请稍后重试"; changed(); } });
            }
        });
    }
    private boolean sameComputers(List<Computer> list) {
        if (computers.size() != list.size()) return false;
        long now = SystemClock.elapsedRealtime();
        for (int i=0;i<list.size();i++) {
            Computer old = computers.get(i), fresh = list.get(i);
            if (!old.id().equals(fresh.id()) || !old.name().equals(fresh.name()) ||
                    !old.account().equals(fresh.account()) || old.state(now) != fresh.state(now)) return false;
        }
        return true;
    }

    // Defer long polling until the first authenticated snapshot. A phone
    // socket reconnect must not suspend discovery of computers.
    private final ExecutorService rosterWorker = Executors.newSingleThreadExecutor();
    private final Directory rosterDirectory = new Directory();
    private long revision = -1;
    private Object observation;
    private final Runnable observe = this::observeDevices;

    private void updateRoster(AccountStore.Login user,JSONObject snapshot,Object request) throws Exception {
        List<Computer> list = Computer.list(snapshot,user.device,SystemClock.elapsedRealtime());
        long version = snapshot.getLong("revision");
        JSONArray members = snapshot.getJSONArray("devices");
        for (int i=0;i<members.length();i++) {
            JSONObject device = members.getJSONObject(i);
            if (!device.getString("id").equals(user.device.toString())) continue;
            String name = device.getString("name");
            main.post(()->{
                if (login != user || !shouldConnect() || version<revision ||
                        (request!=null && observation!=request)) return;
                boolean update = roster != Roster.CURRENT || !localName.equals(name) || !sameComputers(list);
                revision = version;
                localName = name;
                computers = list;
                roster = Roster.CURRENT;
                scheduleExpiry();
                if (update && state == State.IDLE) changed();
                if (request==null) observeDevices();
            });
            break;
        }
    }

    private void observeDevices() {
        main.removeCallbacks(observe);
        if (revision<0 || observation!=null || !foreground || !shouldConnect()) return;
        AccountStore.Login user=login;
        Object request=new Object();
        observation=request;
        long current=revision;
        rosterWorker.execute(()->{
            boolean failed=false;
            try {
                JSONObject snapshot=rosterDirectory.changes(user,current);
                if (snapshot!=null) updateRoster(user,snapshot,request);
            } catch (Exception error) {
                failed=true;
                if (error instanceof Directory.Error status && status.status==401)
                    main.post(()->{ if (login==user) signOut(true); });
            } finally {
                long delay=failed ? 3000 : 200;
                main.post(()->{
                    if (observation!=request) return;
                    observation=null;
                    main.postDelayed(observe,delay);
                });
            }
        });
    }

    private void stopObserving() {
        main.removeCallbacks(observe);
        observation=null;
        rosterDirectory.cancel();
    }

    private void heartbeat() {
        main.removeCallbacks(watch);
        if (!shouldConnect()) return;
        main.postDelayed(watch,15000);
        if (heartbeatActive) return;
        heartbeatActive = true;
        AccountStore.Login user = login;
        requests.execute(()->{
            try {
                JSONObject snapshot = directory.call("heartbeat",user,new JSONObject().put("canHost",false));
                updateRoster(user,snapshot,null);
            } catch (Exception error) {
                main.post(()->{
                    if (login != user) return;
                    if (error instanceof Directory.Error status && status.status == 401) signOut(true);
                    else if (roster != Roster.ERROR && shouldConnect()) {
                        roster = Roster.ERROR;
                        if (state == State.IDLE) changed();
                    }
                });
            } finally { main.post(()->heartbeatActive = false); }
        });
    }
    void connect() {
        main.removeCallbacks(retry);
        if (!shouldConnect() || socket != null) return;
        heartbeat();
        socket = directory.connect(login,new WebSocketListener() {
            @Override public void onOpen(WebSocket ws,Response response) {
                networkEvent("Connected");
            }
            @Override public void onMessage(WebSocket ws,String text) {
                main.post(()->{
                    if (socket != ws) return;
                    try { signal(new JSONObject(text)); } catch (Exception invalid) { end("连接信息有误，请重试"); }
                });
            }
            @Override public void onMessage(WebSocket ws,ByteString data) {
                if (data.size() > AssistCipher.FRAME_LIMIT) { ws.cancel(); return; }
                main.post(()->{ if (socket == ws) receive(data); });
            }
            @Override public void onFailure(WebSocket ws, Throwable failure, Response response) {
                networkEvent("Disconnected " + (response == null ? 0 : response.code()) + " " + failure.getClass().getSimpleName() +
                        (String.valueOf(failure.getMessage()).contains("ping") ? " ping" : ""));
                main.post(()->lost(ws,0));
            }
            @Override public void onClosing(WebSocket ws, int code, String reason) {
                networkEvent("Closing " + code);
                ws.close(1000,"");
                main.post(()->lost(ws,code));
            }
        });
    }
    private void disconnect() {
        if (!shouldConnect()) stopObserving();
        main.removeCallbacks(retry);
        main.removeCallbacks(watch);
        main.removeCallbacks(expireComputers);
        WebSocket old = socket;
        socket = null;
        if (old != null) old.close(1000,"");
        ready = false;
        phones = new ArrayList<>();
    }
    private void lost(WebSocket ws, int code) {
        if (ws != socket) return;
        disconnect();
        if (code == 4001) { signOut(true); return; }
        if (state != State.IDLE) clear("网络连接中断，本次协助已停止");
        else notice = "未连上协助服务，轻点重试";
        changed();
        if (shouldConnect()) {
            main.postDelayed(retry,Math.min(30000,1500L << Math.min(failures++,4)));
            main.postDelayed(watch,15000);
            scheduleExpiry();
        }
    }
    private boolean send(JSONObject message) {
        if (socket != null && socket.send(message.toString())) return true;
        if (socket != null) lost(socket,0);
        return false;
    }
    void request(Peer target, boolean operate) {
        if (state != State.IDLE || !ready || !foreground || !phones.contains(target) || target.busy()
                || (operate && !target.android()) || login == null || target.id().equals(login.device)) return;
        try {
            offer = new AssistCipher.Offer();
            peer = target;
            control = operate;
            notice = null;
            state = State.WAITING;
            // The invitation window is 90 s. An Apple sharer may then take
            // up to 60 s to confirm in the system broadcast panel.
            main.postDelayed(timeout,target.android() ? 100000 : 160000);
            send(new JSONObject().put("type","request").put("key",offer.publicKey())
                    .put("mode",operate ? "control":"view").put("target",peer.id().toString()));
            changed();
        } catch (Exception e) { end("无法发起安全连接"); }
    }
    private boolean matches(JSONObject message) {
        return session != null && session.toString().equals(message.optString("id"));
    }
    private void signal(JSONObject msg) throws Exception {
        String type = msg.getString("type");
        switch (type) {
            case "roster" -> {
                List<Peer> list = new ArrayList<>();
                JSONArray members = msg.getJSONArray("peers");
                for (int i=0;i<members.length();i++) {
                    Peer p = Peer.read(members.getJSONObject(i));
                    if (!p.id().equals(login.device)) list.add(p);
                }
                boolean start = !ready;
                if (returningFromSettings) {
                    returningFromSettings = false;
                    if (state == State.IDLE) notice = "原请求已结束，请对方重新发起协助";
                }
                if (!ready && failures > 0 && state == State.IDLE && "未连上协助服务，轻点重试".equals(notice)) notice = null;
                failures = 0;
                ready = true;
                if (start || !list.equals(phones)) {
                    phones = list;
                    if (state == State.IDLE) changed();
                }
            }
            case "pending" -> {
                if (state != State.WAITING || session != null || !peer.id().equals(Peer.read(msg.getJSONObject("peer")).id()))
                    throw new JSONException("Wrong peer");
                session = UUID.fromString(msg.getString("id"));
            }
            case "incoming" -> {
                if (state != State.IDLE || !foreground || getSystemService(KeyguardManager.class).isDeviceLocked()) {
                    send(new JSONObject().put("type","end").put("id",msg.getString("id")));
                    return;
                }
                peer = Peer.read(msg.getJSONObject("peer"),true);
                if (peer.id().equals(login.device)) throw new JSONException("Self");
                session = UUID.fromString(msg.getString("id"));
                incomingKey = msg.getString("key");
                control = "control".equals(msg.getString("mode"));
                canPauseForSettings = control && msg.optBoolean("canPauseForSettings");
                returningFromSettings = false;
                notice = null;
                state = State.INCOMING;
                main.postDelayed(timeout,94000);
                changed();
            }
            case "unavailable" -> {
                if (state == State.WAITING) clear(switch (msg.optString("reason")) {
                    case "slow" -> "请求太频繁，请稍后再试";
                    case "busy" -> "对方正在协助中";
                    default -> "对方已离线，请重新打开应用";
                });
            }
            case "connected" -> {
                boolean host = state == State.STARTING;
                if (!matches(msg) || !(state == State.WAITING || host)) throw new JSONException("Session");
                Peer remote = Peer.read(msg.getJSONObject("peer"),host);
                if (!peer.id().equals(remote.id()) || !peer.platform().equals(remote.platform()))
                    throw new JSONException("Peer");
                String mode = msg.getString("mode");
                if (!mode.equals("view") && !mode.equals("control")) throw new JSONException("Mode");
                if (("control".equals(mode) && !control) || (host && (!incomingKey.equals(msg.getString("key"))
                        || service == null || control != mode.equals("control")))) throw new JSONException("Consent");
                if (!host && !foreground) { end(null); return; }
                control = mode.equals("control");
                cipher = new AssistCipher(offer,msg.getString("key"),session,
                        host ? peer.id() : login.device,host ? login.device : peer.id(),mode,host);
                offer = null;
                main.removeCallbacks(timeout);
                main.postDelayed(expiry,900000);
                state = host ? State.HOST : State.VIEWER;
                if (!host) main.postDelayed(stale,25000);
                accelerate(host);
                if (host) service.stream(cipher,socket);
                changed();
            }
            case "candidate" -> {
                if (matches(msg) && path != null) path.accept(msg.optString("hint"));
            }
            case "fallback" -> {
                if (matches(msg) && path != null) path.useRelay();
            }
            case "lease" -> {
                if (matches(msg) && path != null) path.renew();
            }
            case "displayed" -> {
                if (matches(msg) && state == State.HOST && service != null) service.displayed(msg.getLong("frame"),msg.optInt("regions")==1);
            }
            case "ended" -> {
                if (matches(msg)) clear(switch (msg.optString("reason")) {
                    case "timeout" -> "协助已超时，可重新发起";
                    case "declined" -> "对方拒绝了请求";
                    case "revoked" -> "有设备已从账号移除";
                    case "disconnected" -> "对方已离开，本次协助结束";
                    case "cancelled" -> "对方已取消请求";
                    default -> "本次协助已结束";
                });
            }
            default -> throw new JSONException("Unknown signal");
        }
    }

    boolean consent(UUID id, boolean operate) {
        if (state != State.INCOMING || session == null || !session.equals(id) || !foreground
                || (operate && (!control || !TouchAccess.enabled()))) return false;
        control = operate;
        state = State.CONSENT;
        changed();
        return true;
    }
    boolean canShare(UUID id) {
        return state == State.CONSENT && id != null && id.equals(session) && service == null
                && socket != null && ready && (!control || TouchAccess.enabled())
                && !getSystemService(KeyguardManager.class).isDeviceLocked();
    }
    void begin(ShareService source, UUID id) {
        if (!canShare(id)) { source.shutdown(); return; }
        service = source;
        if (control && !TouchAccess.begin(source)) {
            end("无法确认操作窗口。请重新授权点按与滑动，或选择仅共享画面。");
            return;
        }
        state = State.STARTING;
        try {
            offer = new AssistCipher.Offer();
            send(new JSONObject().put("type","accept").put("id",session.toString()).put("key",offer.publicKey())
                    .put("mode",control ? "control":"view"));
            changed();
        } catch (Exception e) { end("无法开始屏幕共享"); }
    }
    boolean controls(ShareService source) {
        return state == State.HOST && service == source && control && cipher != null;
    }
    void controlLost() {
        if ((hosting() || state == State.CONSENT) && control) end("点按服务中断，共享已停止。请检查辅助功能后重试");
        else changed();
    }
    void end(String message) {
        if (state == State.IDLE) return;
        boolean unbound = state == State.WAITING && session == null;
        if (socket != null && session != null) {
            try { socket.send(new JSONObject().put("type","end").put("id",session.toString()).toString()); }
            catch (JSONException ignored) { }
        }
        if (unbound) disconnect();
        clear(message);
        if (unbound) connect();
    }
    private void clear(String message) {
        main.removeCallbacks(timeout);
        main.removeCallbacks(expiry);
        main.removeCallbacks(stale);
        ShareService old = service;
        service = null;
        state = State.IDLE;
        session = null;
        offer = null;
        if (path != null) path.close();
        path = null;
        direct = false;
        receivedSequence = 0;
        cipher = null;
        peer = null;
        incomingKey = null;
        image = null;
        control = false;
        canPauseForSettings = false;
        pending = null;
        notice = message;
        if (old != null) old.shutdown();
        if (!foreground) disconnect();
        changed();
    }
    void gesture(TouchPolicy.Touch gesture) {
        if (!foreground || state != State.VIEWER || !control || !gesture.valid() || socket == null ||
                image == null || image.revision() != gesture.revision() || socket.queueSize() > 4096 ||
                SystemClock.elapsedRealtime()-image.shown() >= TouchPolicy.VIEWER_MAX_AGE_MS) return;
        networkEvent("Gesture frame " + gesture.frame());
        try {
            byte[] sealed = cipher.seal(gesture.encode());
            if (path != null && path.send(sealed)) return;
            if (!socket.send(ByteString.of(sealed))) end("操作未送达，已断开");
        } catch (Exception invalid) { end("无法发送本次操作"); }
    }
    private void acknowledge(long seq) {
        if (path != null) path.displayed(seq);
        try {
            send(new JSONObject().put("type","displayed").put("id",session.toString()).put("frame",seq).put("regions",1));
        } catch (JSONException failure) { end("连接已停止"); }
    }
    private ByteString pending;
    private boolean decoding;
    private void receive(ByteString bytes) {
        // A timeout may deliver an identical record through the other path.
        // Never re-apply it. The cipher still authenticates every newer packet.
        if (bytes.size() < 61 || cipher == null) return;
        long number = bytes.asByteBuffer().getLong(36);
        if (number <= receivedSequence) {
            if (state == State.VIEWER && image != null && number == image.sequence()) acknowledge(number);
            return;
        }
        receivedSequence = number;
        if (state == State.HOST && control && service != null && bytes.size() <= AssistCipher.INPUT_LIMIT) {
            try {
                service.touch(TouchPolicy.Touch.decode(cipher.open(bytes.toByteArray())));
            } catch (Exception invalid) { end("操作校验失败，已停止共享"); }
        } else if (state == State.VIEWER && foreground) {
            pending = bytes;
            decodeNext();
        }
    }
    // A patch can reference only an image the viewer has already acknowledged.
    private void decodeNext() {
        if (decoding || pending == null || cipher == null || state != State.VIEWER) return;
        ByteString bytes = pending;
        pending = null;
        decoding = true;
        AssistCipher owner = cipher;
        Image previous = image;
        decoder.execute(()->{
            Image decoded = null;
            try {
                byte[] packet = bytes.toByteArray();
                byte[] data = owner.open(packet);
                decoded = ScreenFrames.decode(data,AssistCipher.sequence(packet),previous);
            } catch (Exception ignored) { }
            Image result = decoded;
            main.post(()->{
                decoding = false;
                if (cipher == owner && state == State.VIEWER && foreground) {
                    if (result == null) end("画面校验失败，已断开");
                    else {
                        image = result;
                        main.removeCallbacks(stale);
                        main.postDelayed(stale,25000);
                        if (observer != null) observer.frame(result);
                        if (result.sequence() <= 5 || result.sequence()%10 == 0) networkEvent("Display " + result.sequence());
                        acknowledge(result.sequence());
                    }
                }
                decodeNext();
            });
        });
    }
}

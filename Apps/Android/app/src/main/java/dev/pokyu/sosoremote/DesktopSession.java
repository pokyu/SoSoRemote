package dev.pokyu.sosoremote;

import org.json.JSONObject;
import java.io.IOException;
import java.io.InterruptedIOException;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import java.util.Base64;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/** One foreground desktop admission. A retry always requests a new grant. */
final class DesktopSession implements AutoCloseable {
    interface Listener {
        void status(String status);
        void frame(DesktopMedia.Frame frame) throws Exception;
        void ended(String reason,boolean expired,boolean tryLegacy);
    }
    private final AccountStore store;
    private final AccountStore.Login user;
    private final Computer target;
    private final String quality;
    private final boolean legacy;
    private final Listener listener;
    private final Directory directory = new Directory();
    private final ExecutorService workers = Executors.newCachedThreadPool();
    private final ScheduledExecutorService timer = Executors.newScheduledThreadPool(2);
    private final DesktopSocket socket = new DesktopSocket();
    private final DesktopPath path = new DesktopPath(socket,workers);
    private final DesktopEvents events;
    private final AtomicBoolean closed = new AtomicBoolean();
    private volatile boolean shown, direct;
    private volatile long lastVerified;
    private UUID generation;

    DesktopSession(AccountStore store,AccountStore.Login user,Computer target,String quality,
                   boolean viewing,boolean legacy,Listener listener) {
        this.store = store;
        this.user = user;
        this.target = target;
        this.quality = quality;
        this.legacy = legacy;
        this.listener = listener;
        events = new DesktopEvents(viewing);
    }

    void start() {
        timer.schedule(()->{
            if (!shown) fail("等待画面超时，请检查 Mac 的远控权限和网络",false,false);
        },35,TimeUnit.SECONDS);
        workers.execute(()->run(this::connect));
    }
    void shown() {
        shown = true;
        events.shown();
    }
    boolean setViewing(boolean viewing) {
        if (!shown || closed.get()) return false;
        try { events.setViewing(viewing); return !closed.get(); }
        catch (IOException stalled) {
            fail("连接暂时无法释放按键，已停止连接",false,false);
            return false;
        }
    }
    void input(List<DesktopInput> inputs) {
        try { events.submit(inputs); }
        catch (IOException stalled) { fail("操作积压，已停止连接，请重新进入桌面",false,false); }
    }

    private void check() throws InterruptedIOException {
        if (closed.get() || Thread.currentThread().isInterrupted()) throw new InterruptedIOException();
    }
    private JSONObject host() throws Exception { return new JSONObject().put("deviceID",target.id().toString()); }
    private JSONObject request(String route,JSONObject fields) throws Exception {
        check();
        JSONObject response = directory.call(route,user,fields);
        check();
        return response;
    }

    private void heartbeat() throws Exception {
        JSONObject snapshot = request("heartbeat",new JSONObject().put("canHost",false));
        if (!target.account().equals(Computer.uuid(snapshot,"accountID")) || target.id().equals(user.device))
            throw new GeneralSecurityException("Account changed");
        for (Computer computer:Computer.list(snapshot,user.device,0)) {
            if (target.id().equals(computer.id()) &&
                    (computer.state(0)==Computer.State.READY || computer.state(0)==Computer.State.BUSY ||
                            computer.state(0)==Computer.State.PREPARING)) return;
        }
        throw new Directory.Error(404);
    }

    private UUID admission() throws Exception {
        JSONObject fields = host().put("generation",generation.toString()).put("relay",true);
        for (int retry=0;;retry++) {
            try {
                return target.checkGrant(request("tickets/confirm",fields),user.device,generation);
            } catch (Directory.Error error) {
                // The Mac's long poll may be renewing, particularly after a codec fallback.
                if (error.status != 409 || retry >= (legacy ? 10 : 4)) throw error;
                Thread.sleep(250);
            }
        }
    }

    private DesktopRelay authenticate() throws Exception {
        byte[] seed = store.desktopSeed(user,target.account());
        try {
            String key = Base64.getEncoder().encodeToString(DesktopRelay.publicKey(seed));
            JSONObject identity = request("identity",host().put("publicKey",key));
            if (!Computer.uuid(identity,"deviceID").equals(target.id()) || identity.isNull("publicKey"))
                throw new GeneralSecurityException("Missing Mac identity");
            byte[] peer = Base64.getDecoder().decode(identity.getString("publicKey"));
            store.checkPeer(user,target.account(),target.id(),peer,false);
            UUID relayID = admission();
            check();
            socket.open(directory,user,relayID);
            DesktopRelay relay = DesktopRelay.authenticate(socket,
                    new DesktopRelay.Grant(target.account(),relayID,generation,target.id(),user.device),seed,peer);
            check();
            store.checkPeer(user,target.account(),target.id(),peer,true);
            return relay;
        } finally { Arrays.fill(seed,(byte)0); }
    }

    private void connect() throws Exception {
        listener.status(legacy ? "正在切换兼容画面…" : "正在连接 Mac…");
        heartbeat();
        generation = target.checkHost(request("resolve",host()));
        path.discover();
        DesktopRelay relay = authenticate();
        listener.status("正在接收桌面…");
        lastVerified = System.nanoTime();
        workers.execute(()->run(this::watch));
        timer.scheduleWithFixedDelay(()->run(()->relay.write(new byte[0])),15,15,TimeUnit.SECONDS);
        timer.scheduleWithFixedDelay(()->run(this::heartbeat),15,15,TimeUnit.SECONDS);
        path.start(relay,quality,!legacy,1);
        check();
        direct = path.direct();
        route();
        timer.scheduleWithFixedDelay(()->run(()->{
            if (System.nanoTime()-lastVerified > TimeUnit.SECONDS.toNanos(20))
                throw new IOException("Authorization timed out");
            path.tick();
            if (direct && !path.direct()) { direct = false; route(); }
        }),20,20,TimeUnit.MILLISECONDS);
        workers.execute(()->run(this::send));
        DesktopMedia media = new DesktopMedia();
        while (!closed.get()) {
            DesktopMedia.Frame frame = media.read(path::read);
            check();
            if (frame.receipt() != 0) events.feedback(frame.receipt(),frame.arrival());
            listener.frame(frame);
        }
    }

    private void route() { listener.status(direct ? "公网直连" : "加密中继"); }

    private void watch() throws Exception {
        JSONObject watch = host().put("watchGeneration",generation.toString());
        while (!closed.get()) {
            try {
                if (!target.checkHost(request("resolve",watch)).equals(generation)) throw new Directory.Error(404);
                lastVerified = System.nanoTime();
            } catch (Directory.Error definitive) { throw definitive; }
            catch (IOException transientFailure) {
                if (System.nanoTime()-lastVerified > TimeUnit.SECONDS.toNanos(15)) throw transientFailure;
                Thread.sleep(800);
            }
        }
    }

    private void send() throws Exception {
        for (;;) {
            DesktopEvents.Packet packet = events.takePacket();
            if (packet == null) return;
            check();
            path.send(packet.data(),()->events.current(packet));
        }
    }

    private interface Work { void perform() throws Exception; }
    private void run(Work work) {
        if (closed.get()) return;
        try { work.perform(); }
        catch (Directory.Error e) {
            String why = switch (e.status) {
                case 401 -> "登录已失效，请重新登录";
                case 403 -> "这台 Mac 未允许本设备连接";
                case 404 -> "Mac 已离线或停止远控，请刷新设备";
                case 409 -> "Mac 正在使用或准备远控，请稍后重试";
                default -> "Mac 暂时没有响应，请稍后重试";
            };
            fail(why,e.status == 401,false);
        } catch (GeneralSecurityException invalid) {
            fail("无法验证设备身份，已停止连接。请核对账号和设备",false,false);
        } catch (DesktopMedia.LegacyRequired incompatible) { codecFailed(); }
        catch (Exception error) {
            fail(shown ? "连接已中断，请检查网络或 Mac 的远控状态" : "未能打开桌面，请检查 Mac 的远控权限和网络",false,false);
        }
    }

    void codecFailed() { fail("无法显示画面，请尝试流畅画质",false,!legacy); }
    private void fail(String reason,boolean expired,boolean tryLegacy) {
        if (stop()) listener.ended(reason,expired,tryLegacy);
    }
    private boolean stop() {
        if (!closed.compareAndSet(false,true)) return false;
        events.close();
        path.close();
        directory.cancel();
        timer.shutdownNow();
        workers.shutdownNow();
        return true;
    }
    @Override public void close() { stop(); }
}

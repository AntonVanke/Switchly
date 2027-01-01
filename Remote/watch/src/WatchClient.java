package com.antonvanke.switchly.watch;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Base64;
import okhttp3.OkHttp;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;
import okhttp3.WebSocket;
import okhttp3.WebSocketListener;
import okio.ByteString;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.TimeUnit;
import static com.antonvanke.switchly.watch.WatchState.obj;

final class WatchClient {
    interface Reply { void finish(JSONObject result, String error); }
    private interface Completion { void finish(JSONObject result, String error, boolean uncertain); }

    private static WatchClient instance;
    static WatchClient get(Context context) {
        if (instance == null) instance = new WatchClient(context.getApplicationContext());
        return instance;
    }

    boolean paired, online, pairing, background;
    String host = "switchly.antonvanke.com", code = "", verify = "", status = "尚未配对", error = "", selected = "";
    JSONObject overview = new JSONObject(), draft = new JSONObject(), receipt;

    private final Context app;
    private final WatchVault vault;
    private final OkHttpClient http;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final Map<String,Pending> requests = new HashMap<>();
    private final String resume = WatchWire.hex(WatchWire.randomBytes());
    private final Runnable retry = this::connect, poll = this::refresh, check = this::recheck;
    private final Runnable timedOut = () -> disconnected("连接超时");
    private final Runnable expired = () -> failPair("配对码已过期，请重新配对");
    private final Runnable sleep = () -> { if (!active()) close(); };
    private final Runnable finishLink = () -> { linking = false; sleep.run(); };
    private WatchState.Alerts alerts = new WatchState.Alerts();
    private WatchWire.Pairing exchange;
    private WatchWire wire;
    private byte[] root;
    private long expires;
    private WebSocket socket;
    private Runnable listener;
    private int attempts, lookups;
    private boolean joined, fetching, refreshAgain, checking, unlinking, speedVisible, linking, synchronizedOverview;

    private WatchClient(Context context) {
        app = context;
        OkHttp.INSTANCE.initialize(app);
        http = new OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
                .connectTimeout(12,TimeUnit.SECONDS).pingInterval(30,TimeUnit.SECONDS).build();
        vault = new WatchVault(app);
        try {
            JSONObject saved = vault.read("pair");
            if (saved == null) return;
            host = WatchState.relay(saved.getString("host"));
            root = Base64.decode(saved.getString("key"),Base64.NO_WRAP);
            if (root.length != 32) throw new GeneralSecurityException();
            paired = true;
            background = WatchService.enabled(app);
            status = "未连接";
            receipt = vault.read("receipt");
            JSONObject storedDraft = vault.read("draft");
            if (storedDraft != null) draft = storedDraft;
        } catch (Exception e) {
            error = paired ? "本地记录读取失败，请在 Mac 核对任务" : "配对记录不可用，请重新配对";
        }
    }

    void attach(Runnable changed) {
        listener = changed;
        ui.removeCallbacks(sleep);
        if (background && !WatchService.enable(app,true)) background = false;
        if (paired && socket == null) connect();
        else if (online) refresh();
        changed();
    }

    void detach() {
        listener = null;
        ui.removeCallbacks(sleep);
        ui.postDelayed(sleep, 20000);
    }

    boolean setBackground(boolean enabled) {
        background = WatchService.enable(app,enabled && paired);
        if (!background) alerts = new WatchState.Alerts();
        changed();
        return background;
    }

    void serviceRunning(boolean running) {
        background = running && paired;
        if (background && socket == null) connect();
        if (background && online) refresh();
        if (!active()) close();
        changed();
    }

    private boolean active() { return listener != null || background || pairing || linking; }
    private void changed() { if (listener != null) listener.run(); }

    void pair(String address) {
        if (paired) return;
        cancelPair();
        try { host = WatchState.relay(address); }
        catch (IllegalArgumentException invalid) { error = "请填写有效的中继域名"; changed(); return; }
        exchange = new WatchWire.Pairing();
        pairing = true;
        code = exchange.code;
        error = "";
        expires = SystemClock.elapsedRealtime() + 300000;
        ui.postDelayed(expired,300000);
        connect();
    }

    void cancelPair() { if (pairing) failPair(""); }

    private void endPair() {
        ui.removeCallbacks(expired);
        pairing = false;
        exchange = null;
        code = verify = "";
        close();
    }

    private void failPair(String reason) {
        endPair();
        status = "尚未配对";
        error = reason;
        changed();
    }

    private void paired() throws GeneralSecurityException {
        byte[] secret = exchange.confirmedKey();
        endPair();
        vault.clear();
        if (!vault.write("pair",obj("host",host,"key",Base64.encodeToString(secret,Base64.NO_WRAP)))) {
            failPair("无法保存配对信息，请检查手表存储");
            return;
        }
        paired = true;
        // Finish the normal authenticated connection even if the display sleeps during confirmation.
        linking = true;
        ui.postDelayed(finishLink,45000);
        root = secret;
        attempts = 0;
        connect();
    }

    void unlink() {
        if (unlinking) return;
        if (!online) { forget("请同时在 Mac 移除手表"); return; }
        unlinking = true;
        rpc("unlink", new JSONObject(), 6000, (data,problem,uncertain) ->
                forget(problem.isEmpty() ? "" : "请同时在 Mac 移除手表"));
    }

    private void forget(String message) {
        paired = linking = false;
        ui.removeCallbacks(finishLink);
        background = false;
        unlinking = false;
        root = null;
        close();
        WatchService.enable(app,false);
        vault.clear();
        receipt = null;
        checking = false;
        selected = "";
        overview = new JSONObject();
        draft = new JSONObject();
        alerts = new WatchState.Alerts();
        status = "尚未配对";
        error = message;
        changed();
    }

    void reconnect() {
        if (pairing) { cancelPair(); pair(host); return; }
        if (!paired) return;
        close();
        attempts = 0;
        connect();
    }

    private void connect() {
        ui.removeCallbacks(retry);
        if (socket != null || !active() || (!pairing && !paired)) return;
        status = "正在连接中继…";
        try {
            socket = http.newWebSocket(new Request.Builder().url("wss://" + host + "/ws").build(), new Listener());
        } catch (IllegalArgumentException invalid) {
            if (pairing) failPair("请检查中继地址");
            else { status = "中继地址不可用"; changed(); }
            return;
        }
        ui.postDelayed(timedOut,16000);
        changed();
    }

    private void invalidate() {
        ui.removeCallbacks(timedOut);
        ui.removeCallbacks(soon);
        refreshScheduled = false;
        ui.removeCallbacks(poll);
        ui.removeCallbacks(check);
        if (online) WatchWidget.render(app,null);
        online = false;
        synchronizedOverview = false;
        joined = false;
        wire = null;
        fetching = refreshAgain = false;
        for (Pending pending : new ArrayList<>(requests.values())) pending.finish(null,"等待重新连接 Mac",true);
    }

    private void close() {
        ui.removeCallbacks(retry);
        WebSocket old = socket;
        socket = null;
        if (old != null) old.cancel();
        invalidate();
    }

    private void disconnected(String reason) {
        if (pairing) { failPair(reason + "，请重新配对"); return; }
        close();
        if (!paired) return;
        status = reason;
        if (active()) ui.postDelayed(retry, Math.min(30000,1000 << Math.min(5,attempts++)));
        changed();
    }

    private final class Listener extends WebSocketListener {
        private void dispatch(WebSocket ws, Action action) {
            ui.post(() -> {
                if (socket != ws) return;
                try { action.run(); }
                catch (Exception e) { disconnected("设备验证失败"); }
            });
        }
        @Override public void onOpen(WebSocket ws, Response response) {
            dispatch(ws, () -> {
                String channel = pairing ? exchange.channel() : new WatchWire(root).channel();
                JSONObject hello = obj("role","phone","channel",channel);
                if (pairing) hello.put("watchPair",1);
                else hello.put("resume",resume);
                if (!ws.send(hello.toString())) disconnected("中继连接中断");
            });
        }
        @Override public void onMessage(WebSocket ws, String text) {
            dispatch(ws, () -> {
                JSONObject msg = new JSONObject(text);
                if (!"peer".equals(msg.getString("type"))) throw new GeneralSecurityException();
                if (pairing && joined) { failPair("配对连接已中断，请重新配对"); return; }
                invalidate();
                if (socket != ws) return;
                joined = msg.getBoolean("online");
                if (pairing) status = joined ? "正在验证 Mac…" : "请在 Mac 输入配对码";
                else if (joined) {
                    status = "正在验证 Mac…";
                    wire = new WatchWire(root);
                    ui.postDelayed(timedOut,15000);
                } else status = "等待 Mac 上线";
                changed();
            });
        }
        @Override public void onMessage(WebSocket ws, ByteString bytes) {
            dispatch(ws, () -> receive(bytes.toByteArray()));
        }
        @Override public void onClosing(WebSocket ws, int code, String reason) {
            dispatch(ws, () -> disconnected(code == 4009 ? "配对已被占用" : "连接已断开"));
        }
        @Override public void onClosed(WebSocket ws, int code, String reason) {
            dispatch(ws, () -> disconnected("连接已断开"));
        }
        @Override public void onFailure(WebSocket ws, Throwable failure, Response response) {
            dispatch(ws, () -> disconnected("无法连接中继"));
        }
    }

    private interface Action { void run() throws Exception; }

    private void receive(byte[] bytes) throws Exception {
        if (!joined) throw new GeneralSecurityException();
        if (pairing) {
            if (SystemClock.elapsedRealtime() >= expires) { expired.run(); return; }
            byte[] reply = exchange.receive(bytes);
            if (reply != null && !socket.send(ByteString.of(reply))) throw new GeneralSecurityException();
            if (exchange.confirmed()) { paired(); return; }
            verify = exchange.check();
            if (!verify.isEmpty()) status = "核对两端数字，在 Mac 确认";
            changed();
            return;
        }
        if (!wire.authenticated()) {
            if (!socket.send(ByteString.of(wire.authenticate(bytes)))) throw new GeneralSecurityException();
            return;
        }
        JSONObject msg = new JSONObject(new String(wire.open(bytes),StandardCharsets.UTF_8));
        switch (msg.optString("event")) {
            case "ready":
                ui.removeCallbacks(timedOut);
                attempts = lookups = 0;
                online = true;
                if (linking) {
                    linking = false;
                    ui.removeCallbacks(finishLink);
                    if (!active()) ui.postDelayed(sleep,5000);
                }
                status = "已连接";
                error = "";
                refresh();
                recheck();
                changed();
                break;
            case "watch.changed":
                if (!refreshScheduled) { refreshScheduled = true; ui.postDelayed(soon,listener == null ? 3500 : 800); }
                break;
            case "revoked": forget("Mac 已移除此手表"); break;
            default:
                Pending pending = requests.get(msg.optString("id"));
                if (pending != null) pending.finish(msg.optJSONObject("result"),msg.optString("error"),msg.optBoolean("uncertain"));
        }
    }

    private boolean refreshScheduled;
    private final Runnable soon = () -> { refreshScheduled = false; refresh(); };

    private final class Pending implements Runnable {
        final String id = UUID.randomUUID().toString();
        final Completion callback;
        Pending(Completion callback) { this.callback = callback; }
        void finish(JSONObject response, String problem, boolean uncertain) {
            if (requests.remove(id) != this) return;
            ui.removeCallbacks(this);
            callback.finish(response,problem,uncertain);
        }
        @Override public void run() { finish(null,"等待 Mac 回执超时",true); }
    }

    void request(String method, JSONObject params, Reply reply) {
        if (online && !synchronizedOverview) { reply.finish(null,"请等待本次同步完成"); return; }
        rpc(method,params,45000,(data,issue,uncertain) -> reply.finish(data,issue));
    }

    private void rpc(String method, JSONObject params, int timeout, Completion callback) {
        if (!online) { callback.finish(null,"Mac 未连接",true); return; }
        Pending pending = new Pending(callback);
        requests.put(pending.id,pending);
        ui.postDelayed(pending,timeout);
        byte[] payload = obj("id",pending.id,"method",method,"params",params).toString().getBytes(StandardCharsets.UTF_8);
        try {
            if (!socket.send(ByteString.of(wire.seal(payload)))) disconnected("中继连接中断");
        } catch (GeneralSecurityException e) { disconnected("发送失败"); }
    }

    void setSpeedVisible(boolean visible) {
        if (speedVisible == visible) return;
        speedVisible = visible;
        if (visible) ui.post(poll);
    }

    void select(String task) {
        if (selected.equals(task)) return;
        selected = task;
        if (!task.isEmpty() && !task.equals(overview.optString("threadId"))) synchronizedOverview = false;
        refresh();
    }

    void refresh() {
        ui.removeCallbacks(poll);
        if (!online) return;
        if (fetching) { refreshAgain = true; return; }
        fetching = true;
        String target = selected;
        JSONObject params = obj("threadId",target.isEmpty()?null:target, "speed",listener != null && speedVisible);
        rpc("watch.overview",params,16000,(result,problem,uncertain) -> {
            fetching = false;
            if (!online) return;
            if (target.equals(selected)) {
                synchronizedOverview = result != null;
                if (result != null) {
                    overview = result;
                    error = "";
                    if (background) alerts.update(result,(id,phase) -> WatchService.alert(app,id,phase));
                    WatchWidget.render(app,result);
                } else error = problem;
            }
            ui.postDelayed(poll,refreshAgain ? 100 : listener == null ? 30000 : 5000);
            refreshAgain = false;
            changed();
        });
    }

    boolean saveDraft(JSONObject value) {
        if (!paired || !vault.write("draft",value)) return false;
        draft = value == null ? new JSONObject() : value;
        return true;
    }

    boolean submit(String method, JSONObject params) {
        if (!online || WatchState.outstanding(receipt)) return false;
        if (!synchronizedOverview) { error = "请等待本次同步完成"; changed(); return false; }
        JSONObject ticket = WatchState.ticket(method,params);
        if (!vault.write("receipt",ticket)) { error = "无法保存回执，请检查手表存储"; changed(); return false; }
        receipt = ticket;
        lookups = 0;
        checking = true;
        rpc(method,ticket.optJSONObject("params"),8500,(result,issue,uncertain) ->
                settle(ticket,result,issue,uncertain));
        changed();
        return true;
    }

    void recheck() {
        ui.removeCallbacks(check);
        if (!online || checking || !WatchState.outstanding(receipt)) return;
        JSONObject ticket = receipt;
        String method = ticket.optString("method");
        String name = WatchState.idName(method);
        JSONObject query = obj(name,ticket.optJSONObject("params").optString(name));
        checking = true;
        rpc("answer".equals(method) ? "answerStatus" : "sendStatus",query,6500,
                (result,issue,uncertain) -> settle(ticket,result,issue,uncertain || !issue.isEmpty()));
    }

    private void settle(JSONObject ticket, JSONObject result, String problem, boolean uncertain) {
        if (ticket != receipt) return;
        checking = false;
        receipt = WatchState.settle(ticket,result,problem,uncertain);
        if (!vault.write("receipt",receipt)) error = "回执保存失败，请核对原任务";
        if (WatchState.outstanding(receipt)) {
            if (online && (receipt.optString("state").equals("pending") || lookups < 3)) {
                ui.postDelayed(check,Math.min(10000,700 << Math.min(4,lookups++)));
            }
        } else refresh();
        changed();
    }

    void dismissReceipt() {
        ui.removeCallbacks(check);
        checking = false;
        receipt = null;
        vault.write("receipt",null);
        changed();
    }
}

package com.antonvanke.switchly;

import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.Handler;
import android.os.Looper;
import android.webkit.WebMessage;
import android.webkit.WebMessagePort;
import com.xiaomi.xms.wearable.Wearable;
import com.xiaomi.xms.wearable.auth.AuthApi;
import com.xiaomi.xms.wearable.auth.Permission;
import com.xiaomi.xms.wearable.exception.AppNotInstalledException;
import com.xiaomi.xms.wearable.exception.DeviceDisconnectedException;
import com.xiaomi.xms.wearable.exception.PermissionDeniedException;
import com.xiaomi.xms.wearable.exception.SignatureVerifyFailedException;
import com.xiaomi.xms.wearable.message.MessageApi;
import com.xiaomi.xms.wearable.node.DataItem;
import com.xiaomi.xms.wearable.node.DataSubscribeResult;
import com.xiaomi.xms.wearable.node.Node;
import com.xiaomi.xms.wearable.node.NodeApi;
import com.xiaomi.xms.wearable.service.OnServiceConnectionListener;
import com.xiaomi.xms.wearable.service.ServiceApi;
import com.xiaomi.xms.wearable.tasks.Task;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.function.Consumer;
import org.json.JSONException;
import org.json.JSONObject;

final class S3Bridge {
    private final MainActivity app;
    private final SharedPreferences preferences;
    private final Handler main = new Handler(Looper.getMainLooper());
    private WebMessagePort port;
    private Session current;
    private boolean active;
    private String status = "未开启";
    private long sequence = System.currentTimeMillis();
    private final Runnable retry = this::reconnect;

    S3Bridge(MainActivity app) {
        this.app = app;
        preferences = app.getSharedPreferences("switchly-s3", Context.MODE_PRIVATE);
    }

    private boolean enabled() { return preferences.getBoolean("enabled", false); }

    String state() {
        return "{enabled:" + enabled() + ",ready:" + (current != null && current.ready)
                + ",installed:" + (current == null ? null : current.installed)
                + ",launching:" + (current != null && current.launching)
                + ",status:" + JSONObject.quote(status) + "}";
    }

    void attach(WebMessagePort channel) {
        port = channel;
        reconnect();
    }

    void resume() {
        active = true;
        if (current != null && current.ready) current.checkInstall();
        else reconnect();
    }

    void openWatch() {
        if (current != null && current.ready && Boolean.TRUE.equals(current.installed))
            current.launch();
        else show("请先连接手表并检查安装状态");
    }

    private void reconnect() {
        if (active && enabled() && port != null && current == null) connect(false);
    }

    void toggle(boolean enable) {
        if (enable) {
            preferences.edit().putBoolean("enabled", true).apply();
            connect(true);
        } else {
            preferences.edit().clear().apply();
            disconnect();
            show("未开启");
        }
    }

    void pause() {
        active = false;
        // The Xiaomi permission sheet may temporarily take focus from Switchly.
        if (current == null || !current.requesting) disconnect();
    }

    private void disconnect() {
        main.removeCallbacks(retry);
        if (current != null) {
            Session old = current;
            current = null;
            old.close();
        }
    }

    void detach() {
        disconnect();
        port = null;
    }

    void reply(String json) {
        if (current != null && current.ready) current.send(json);
    }

    private void show(String text) {
        status = text;
        app.publishUpdate();
    }

    private void connect(boolean authorize) {
        disconnect();
        if (!available("com.mi.health") && !available("com.xiaomi.wearable")) {
            show("请先安装并打开小米运动健康");
            return;
        }
        show("正在查找手表");
        current = new Session();
        current.start(authorize);
    }

    private boolean available(String name) {
        try { return app.getPackageManager().getApplicationInfo(name, 0).enabled; }
        catch (PackageManager.NameNotFoundException missing) { return false; }
    }

    private static String requestId(String json) {
        try { return new JSONObject(json).optString("id", ""); }
        catch (JSONException e) { return ""; }
    }

    private final class Session implements OnServiceConnectionListener {
        private final Context context = app.getApplicationContext();
        private final ServiceApi services = Wearable.getServiceApi(context);
        private final NodeApi nodes = Wearable.getNodeApi(context);
        private final AuthApi auth = Wearable.getAuthApi(context);
        private final MessageApi messages = Wearable.getMessageApi(context);
        private final ArrayDeque<byte[]> outgoing = new ArrayDeque<>();
        private final LinkedHashSet<String> pending = new LinkedHashSet<>();
        private final Runnable timeout = () -> fail("连接超时，请检查小米运动健康", true);
        private String device;
        private boolean listening, ready, mayPrompt, requesting, launching;
        private Boolean installed;
        private int checkId, launchId;
        private final Runnable launchTimeout = () -> {
            launching = false;
            show("未收到打开结果，请在手表上打开");
        };

        private <T> void await(Task<T> task, Consumer<T> done) {
            task.addOnSuccessListener(context.getMainExecutor(), value -> {
                if (current == this) done.accept(value);
            }).addOnFailureListener(context.getMainExecutor(), this::failed);
        }

        void start(boolean authorize) {
            services.registerServiceConnectionListener(this);
            mayPrompt = authorize;
            main.postDelayed(timeout, 20000);
            await(nodes.getConnectedNodes(), this::find);
        }

        private void find(List<Node> list) {
            if (list.isEmpty()) {
                fail("请在小米运动健康中连接手表", true);
                return;
            }
            String previous = preferences.getString("watch", null);
            for (Node node : list) {
                if (node.id.equals(previous)) {
                    device = node.id;
                    break;
                }
                if (previous == null && (list.size() == 1 ||
                        String.valueOf(node.name).toLowerCase(Locale.ROOT).contains("s3"))) device = node.id;
            }
            if (device == null) {
                fail("请连接原手表，换表请先关闭再开启", false);
                return;
            }
            await(auth.checkPermission(device, Permission.DEVICE_MANAGER), granted -> {
                if (granted) listen();
                else requestAccess();
            });
        }

        private void requestAccess() {
            if (!mayPrompt) {
                fail("点重试以授权设备管理", false);
                return;
            }
            mayPrompt = false;
            requesting = true;
            main.removeCallbacks(timeout);
            main.postDelayed(timeout, 120000);
            show("请在小米运动健康中允许设备管理");
            await(auth.requestPermission(device, Permission.DEVICE_MANAGER), permissions -> {
                requesting = false;
                if (!active) {
                    disconnect();
                    return;
                }
                for (Permission permission : permissions) {
                    if (Permission.DEVICE_MANAGER.getName().equals(permission.getName())) {
                        main.removeCallbacks(timeout);
                        main.postDelayed(timeout, 20000);
                        listen();
                        return;
                    }
                }
                fail("未获得设备管理权限", false);
            });
        }

        private void checkInstall() {
            int id = ++checkId;
            nodes.isWearAppInstalled(device).addOnSuccessListener(context.getMainExecutor(), found -> {
                if (current != this || id != checkId) return;
                installed = found;
                if (!found) show("手表上未检测到 Switchly");
                else if (ready && !"已与手表通信".equals(status)) show("手表已安装 Switchly");
                else app.publishUpdate();
            }).addOnFailureListener(context.getMainExecutor(), error -> {
                if (current != this || id != checkId) return;
                installed = null;
                if (ready) show("暂时无法检测，请在手表上打开");
            });
        }

        private void launch() {
            if (launching) return;
            int id = ++launchId;
            launching = true;
            show("正在打开手表端 Switchly");
            main.postDelayed(launchTimeout, 15000);
            nodes.launchWearApp(device, "/pages/index").addOnSuccessListener(context.getMainExecutor(), ignored -> {
                if (current != this || id != launchId || !launching) return;
                main.removeCallbacks(launchTimeout);
                launching = false;
                show("已发送打开请求，请查看手表");
            }).addOnFailureListener(context.getMainExecutor(), error -> {
                if (current != this || id != launchId || !launching) return;
                main.removeCallbacks(launchTimeout);
                launching = false;
                show("请在手表应用列表打开 Switchly");
            });
        }

        private void listen() {
            listening = true;
            checkInstall();
            await(messages.addListener(device, (from, bytes) -> {
                if (device.equals(from)) main.post(() -> receive(bytes));
            }), ignored -> {
                main.removeCallbacks(timeout);
                ready = true;
                preferences.edit().putString("watch", device).apply();
                show(installed == null ? "手机已就绪，请打开手表端 Switchly"
                        : installed ? "手表已安装 Switchly" : "手表上未检测到 Switchly");
                nodes.subscribe(device, DataItem.ITEM_CONNECTION, (id, item, data) -> {
                    if (device.equals(id) && data.getConnectedStatus() != DataSubscribeResult.RESULT_CONNECTION_CONNECTED)
                        main.post(() -> fail("手表连接已断开", true));
                });
            });
        }

        private void receive(byte[] bytes) {
            if (current != this || !ready || bytes.length > 2048) return;
            String json = new String(bytes, StandardCharsets.UTF_8);
            String id = requestId(json);
            if (!id.matches("[a-zA-Z0-9]{1,30}") || pending.contains(id)) return;
            checkId++;
            installed = true;
            launching = false;
            main.removeCallbacks(launchTimeout);
            if (pending.size() == 16) pending.remove(pending.iterator().next());
            pending.add(id);
            port.postMessage(new WebMessage("s3:" + json));
        }

        void send(String json) {
            if (!pending.remove(requestId(json))) return;
            boolean idle = outgoing.isEmpty();
            outgoing.addAll(S3Frames.encode(json, ++sequence));
            if (idle) next();
        }

        private void next() {
            main.postDelayed(timeout, 15000);
            await(messages.sendMessage(device, outgoing.element()), ignored -> {
                main.removeCallbacks(timeout);
                outgoing.remove();
                if (!outgoing.isEmpty()) next();
                else if (!"已与手表通信".equals(status)) show("已与手表通信");
            });
        }

        private void failed(Exception error) {
            if (current != this) return;
            if (error instanceof PermissionDeniedException && device != null && !listening && mayPrompt) requestAccess();
            else if (error instanceof PermissionDeniedException) fail("未获得设备管理权限，请重试", false);
            else if (error instanceof SignatureVerifyFailedException) fail("请安装同一来源的手机和手表安装包", false);
            else if (error instanceof AppNotInstalledException) fail("请检查小米运动健康和手表端安装状态", false);
            else if (error instanceof DeviceDisconnectedException) fail("手表连接已断开", true);
            else fail("通信失败，请检查小米运动健康", true);
        }

        private void fail(String text, boolean reconnect) {
            if (current != this) return;
            disconnect();
            show(text);
            if (reconnect && active) main.postDelayed(retry, 10000);
        }

        void close() {
            main.removeCallbacks(timeout);
            main.removeCallbacks(launchTimeout);
            services.unregisterServiceConnectionListener(this);
            if (listening) {
                messages.removeListener(device);
                nodes.unsubscribe(device, DataItem.ITEM_CONNECTION);
            }
            pending.clear();
            outgoing.clear();
        }

        @Override public void onServiceConnected() {}
        @Override public void onServiceDisconnected() {
            main.post(() -> fail("小米运动健康已断开", true));
        }
    }
}

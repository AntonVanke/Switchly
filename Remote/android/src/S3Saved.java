package com.antonvanke.switchly;

import android.os.Handler;
import android.os.Looper;
import java.io.IOException;
import java.util.concurrent.Executor;
import java.util.concurrent.Executors;
import java.util.function.Consumer;

// Serialize the vault's reads and writes across activity recreation.
final class S3Saved {
    private static final Executor FILES = Executors.newSingleThreadExecutor(r -> new Thread(r, "Switchly-S3-store"));
    private final Handler main = new Handler(Looper.getMainLooper());
    private final MainActivity app;
    private final S3Installer owner;
    private volatile int generation;
    private int count;
    private boolean busy, inspected, failed;

    S3Saved(MainActivity app, S3Installer owner) {
        this.app = app;
        this.owner = owner;
    }

    boolean busy() { return busy; }
    int count() { return count; }
    boolean failed() { return failed; }

    void detach() {
        generation++;
        inspected = false;
        busy = false;
    }

    void inspect() {
        if (!inspected && !busy) read(null);
    }

    // On launch retain only the count. Unlock the records again when the user opens the picker.
    void read(Consumer<S3DeviceList> select) {
        int id = ++generation;
        busy = true;
        app.publishUpdate();
        FILES.execute(() -> {
            try {
                S3DeviceList devices = new S3Vault(app).load();
                int n = devices.entries().size();
                if (select == null || n == 0) devices.close();
                main.post(() -> {
                    if (generation != id) { devices.close(); return; }
                    busy = false;
                    inspected = true;
                    failed = false;
                    count = n;
                    if (select != null && n > 0) select.accept(devices);
                    else app.publishUpdate();
                });
            } catch (IOException | RuntimeException e) {
                main.post(() -> {
                    if (generation != id) return;
                    busy = false;
                    inspected = true;
                    failed = true;
                    count = 0;
                    app.publishUpdate();
                });
            }
        });
    }

    void save(String account, S3DeviceList devices, Consumer<String> finished) {
        int id = ++generation;
        busy = true;
        app.publishUpdate();
        FILES.execute(() -> {
            int authorized = 0;
            for (S3DeviceList.Entry entry : devices.entries()) if (entry.authorized()) authorized++;
            String problem = "";
            try {
                S3Vault vault = new S3Vault(app);
                if (!vault.belongsTo(account)) {
                    problem = "本机保存了另一个小米账号的手表。切换账号前，请先移除本地手表。";
                } else if (authorized == 0 && vault.exists()) {
                    problem = "未同步到可用授权，已保留本机手表。";
                } else if (authorized > 0 && id == generation) {
                    vault.save(account, devices);
                }
            } catch (IOException | RuntimeException e) {
                problem = "无法安全保存手表，请检查本机存储后重试。";
            }
            int size = authorized;
            String message = problem;
            main.post(() -> {
                if (generation != id) { devices.close(); return; }
                busy = false;
                if (message.isEmpty()) {
                    count = size;
                    inspected = true;
                    failed = false;
                }
                finished.accept(message);
            });
        });
    }

    void clear() {
        int id = ++generation;
        busy = true;
        app.publishUpdate();
        FILES.execute(() -> {
            try {
                new S3Vault(app).clear();
                main.post(() -> {
                    if (generation != id) return;
                    busy = false;
                    inspected = true;
                    count = 0;
                    failed = false;
                    owner.update("已移除本机保存的手表和设备密钥");
                });
            } catch (IOException | RuntimeException e) {
                main.post(() -> {
                    if (generation != id) return;
                    busy = false;
                    failed = true;
                    count = 0;
                    owner.update("未能完整移除本地手表，请重试");
                });
            }
        });
    }
}

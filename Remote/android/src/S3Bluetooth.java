package com.antonvanke.switchly;

import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothSocket;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelUuid;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.Arrays;
import java.util.UUID;

final class S3Bluetooth extends Thread {
    private static final UUID SPP = UUID.fromString("00001101-0000-1000-8000-00805f9b34fb");
    private final MainActivity app;
    private final S3Installer owner;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final BluetoothDevice device;
    private final byte[] key;
    private volatile BluetoothSocket socket;
    volatile boolean sent;
    private boolean session;

    S3Bluetooth(MainActivity app, S3Installer owner, BluetoothDevice device, byte[] key) {
        super("Switchly-S3-install");
        this.app = app;
        this.owner = owner;
        this.device = device;
        this.key = key;
    }

    private UUID cachedService() {
        ParcelUuid[] ids = device.getUuids();
        if (ids != null) {
            for (ParcelUuid id : ids) {
                if (id.getUuid().toString().startsWith("00001101")) return id.getUuid();
            }
        }
        return null;
    }

    private UUID service() throws InterruptedException {
        UUID id = cachedService();
        if (id == null && device.fetchUuidsWithSdp()) {
            for (int i = 0; i < 12 && id == null; i++) {
                Thread.sleep(250);
                id = cachedService();
            }
        }
        return id == null ? SPP : id;
    }

    private byte[] readPackage() throws IOException {
        try (InputStream in = app.getAssets().open(S3Installer.ASSET)) {
            ByteArrayOutputStream file = new ByteArrayOutputStream();
            byte[] chunk = new byte[8192];
            int n;
            while ((n = in.read(chunk)) != -1) file.write(chunk, 0, n);
            return file.toByteArray();
        }
    }

    private void report(int percent, String message, boolean done) {
        ui.post(() -> owner.report(this, percent, message, done));
    }

    private void progress(int percent) {
        if (percent >= 100 || percent == -1) sent = true;
        String message = percent < 0 ? "传输完成，等待手表确认安装…" :
                percent == 0 ? "等待手表接收安装包…" : "正在传输安装包 · " + percent + "%";
        report(percent, message, false);
    }

    private void transfer(byte[] rpk) throws IOException, InterruptedException {
        UUID id = service();
        try (BluetoothSocket connection = device.createRfcommSocketToServiceRecord(id)) {
            socket = connection;
            if (isInterrupted()) throw new InterruptedException();
            Runnable timeout = this::disconnect;
            ui.postDelayed(timeout, 18_000L);
            try { connection.connect(); }
            finally { ui.removeCallbacks(timeout); }
            session = true;
            report(-1, "正在验证手表授权…", false);
            try (S3Link link = new S3Link(connection.getInputStream(), connection.getOutputStream())) {
                link.start();
                S3Session.install(link, key, rpk, BuildInfo.CODE, this::progress);
            }
        } finally { socket = null; }
    }

    @Override public void run() {
        String message;
        try {
            byte[] rpk;
            try { rpk = readPackage(); }
            catch (IOException e) { report(-1, "无法读取内置安装包", true); return; }
            transfer(rpk);
            message = "手表已确认安装 Switchly " + BuildInfo.VERSION + "。请重新连接小米运动健康。";
        } catch (SecurityException e) {
            message = "请在系统设置中允许 Switchly 连接附近设备";
        } catch (InterruptedException e) {
            interrupt();
            return;
        } catch (IOException e) {
            message = session && e.getMessage() != null ? e.getMessage()
                    : "未能连接手表。请确认已配对，并暂时断开小米运动健康的连接。";
        } catch (RuntimeException e) {
            message = "手机未能完成手表通信，请检查蓝牙状态";
        } finally {
            Arrays.fill(key, (byte)0);
            disconnect();
        }
        report(-1, message, true);
    }

    private void disconnect() {
        BluetoothSocket current = socket;
        if (current != null) {
            try { current.close(); }
            catch (IOException ignored) {}
        }
    }

    void cancel() {
        interrupt();
        disconnect();
    }
}

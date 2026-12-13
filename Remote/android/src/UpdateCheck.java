package com.antonvanke.switchly;

import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.provider.Settings;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.IOException;
import java.net.HttpURLConnection;
import java.net.SocketTimeoutException;
import java.net.URL;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

final class UpdateCheck {
    private static final String VERSION = BuildInfo.VERSION;
    private static final long INTERVAL = 12 * 60 * 60 * 1000L;
    private final MainActivity app;
    private final SharedPreferences prefs;
    private final ExecutorService queue = Executors.newSingleThreadExecutor();
    private long attempted;
    private boolean busy, foreground, pending;
    private volatile boolean closed;
    private volatile HttpURLConnection transfer;
    private String phase = "idle";
    private long bytes, size;

    UpdateCheck(MainActivity app) {
        this.app = app;
        prefs = app.getPreferences(MainActivity.MODE_PRIVATE);
        if (available().isEmpty()) InstallPackage.file(app).delete();
    }

    String available() {
        AndroidRelease release = AndroidRelease.forVersion(prefs.getString("androidRelease", null));
        return release != null && release.newerThan(VERSION) ? release.version : "";
    }

    String state() {
        return "{phase:'"+phase+"',bytes:"+bytes+",size:"+size+"}";
    }

    private void show(String next) {
        phase = next;
        app.publishUpdate();
    }

    void resume() {
        foreground = true;
        if (pending && (!"permission".equals(phase) || app.getPackageManager().canRequestPackageInstalls())) { install(); return; }
        if (!pending && !"ready".equals(phase)) check(false);
    }
    void pause() { foreground = false; }

    void check(boolean manual) {
        long now = System.currentTimeMillis();
        long since = now - prefs.getLong("androidLastCheck", 0);
        if (busy || (!manual && ((since >= 0 && since < INTERVAL) || (now >= attempted && now - attempted < 300_000)))) return;
        if ("ready".equals(phase) || pending) { app.publishUpdate(); return; }
        busy = true;
        attempted = now;
        show("checking");
        queue.execute(() -> {
            try {
                AndroidRelease release = AndroidRelease.check(VERSION);
                app.runOnUiThread(() -> finish(release));
            } catch (IOException | RuntimeException e) {
                app.runOnUiThread(() -> finish(null));
            }
        });
    }

    private void finish(AndroidRelease release) {
        busy = false;
        if (closed || app.isFinishing() || app.isDestroyed()) return;
        if (release != null) {
            prefs.edit().putString("androidRelease", release.version)
                    .putLong("androidLastCheck", System.currentTimeMillis()).apply();
            show(available().isEmpty() ? "current" : "available");
        } else show("error");
    }

    void download() {
        if (busy) return;
        AndroidRelease release = AndroidRelease.forVersion(available());
        if (release == null) { check(true); return; }
        busy = true;
        bytes = size = 0;
        show("downloading");
        queue.execute(() -> {
            File target = InstallPackage.file(app);
            File part = new File(app.getCacheDir(),"Switchly-download.part.apk");
            String result = "ready";
            try {
                if (!target.exists() || !InstallPackage.verified(app, target, release.version)) {
                    for (int attempt=0; ; attempt++) {
                        try { fetch(release, part); break; }
                        catch (SocketTimeoutException e) { if (attempt>=2 || closed) throw e; }
                    }
                    if (closed) return;
                    app.runOnUiThread(() -> show("verifying"));
                    if (!InstallPackage.verified(app, part, release.version)) result = "invalid";
                    else if (!part.renameTo(target)) throw new IOException();
                }
            } catch (IOException | RuntimeException e) { result = "failed"; }
            finally { part.delete(); }
            final String state = result;
            app.runOnUiThread(() -> {
                busy = false;
                if (closed) return;
                show(state);
                if ("ready".equals(state)) {
                    pending = true;
                    if (foreground) install();
                }
            });
        });
    }

    private void fetch(AndroidRelease release, File part) throws IOException {
        URL url = new URL(release.download);
        for (int hop=0; hop<4 && !closed; hop++) {
            if (!"https".equals(url.getProtocol()) || url.getUserInfo()!=null
                    || !("github.com".equals(url.getHost()) || "release-assets.githubusercontent.com".equals(url.getHost())))
                throw new IOException();
            HttpURLConnection request = (HttpURLConnection)url.openConnection();
            transfer = request;
            request.setInstanceFollowRedirects(false);
            request.setConnectTimeout(10000);
            request.setReadTimeout(16000);
            request.setRequestProperty("User-Agent", "SwitchlyAndroid/" + VERSION);
            request.setRequestProperty("Accept-Encoding","identity");
            try {
                int status = request.getResponseCode();
                if (status==301 || status==302 || status==303 || status==307 || status==308) {
                    url = new URL(url, request.getHeaderField("Location"));
                    continue;
                }
                if (status!=200) throw new IOException();
                final long total = request.getContentLengthLong();
                long count = 0, last = 0;
                try (InputStream input = request.getInputStream(); FileOutputStream out = new FileOutputStream(part)) {
                    byte[] buffer = new byte[65536];
                    int n;
                    while ((n=input.read(buffer))!=-1) {
                        if (closed) throw new IOException();
                        out.write(buffer,0,n);
                        count+=n;
                        long now=android.os.SystemClock.elapsedRealtime();
                        if (now-last>=100 || count==total) {
                            last=now;
                            final long done=count;
                            app.runOnUiThread(() -> { bytes=done; size=total; app.publishUpdate(); });
                        }
                    }
                    out.getFD().sync();
                }
                if (count==0 || total>0 && count!=total) throw new IOException();
                return;
            } finally { request.disconnect(); transfer = null; }
        }
        throw new IOException();
    }

    private void install() {
        if (!pending || closed || !foreground) return;
        try {
            if (!app.getPackageManager().canRequestPackageInstalls()) {
                show("permission");
                app.startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:"+app.getPackageName())));
                return;
            }
            pending = false;
            show("ready");
            app.startActivity(new Intent(Intent.ACTION_VIEW).setDataAndType(InstallPackage.URI,InstallPackage.MIME)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION));
        } catch (RuntimeException e) { pending = false; show("installFailed"); }
    }

    void close() {
        closed = true;
        HttpURLConnection request = transfer;
        if (request != null) request.disconnect();
        queue.shutdownNow();
    }
}

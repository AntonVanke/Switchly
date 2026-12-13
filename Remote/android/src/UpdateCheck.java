package com.antonvanke.switchly;

import android.app.AlertDialog;
import android.content.SharedPreferences;
import android.net.Uri;
import java.io.IOException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

final class UpdateCheck {
    private static final String VERSION = BuildInfo.VERSION;
    private static final long INTERVAL = 12 * 60 * 60 * 1000L;
    private final MainActivity app;
    private final SharedPreferences prefs;
    private final ExecutorService queue = Executors.newSingleThreadExecutor();
    private AlertDialog checking;
    private boolean busy;
    private long attempted;

    UpdateCheck(MainActivity app) {
        this.app = app;
        prefs = app.getPreferences(MainActivity.MODE_PRIVATE);
    }

    String available() {
        AndroidRelease release = AndroidRelease.forVersion(prefs.getString("androidRelease", null));
        return release != null && release.newerThan(VERSION) ? release.version : "";
    }

    void check(boolean manual) {
        long now = System.currentTimeMillis();
        long since = now - prefs.getLong("androidLastCheck", 0);
        if (!manual && ((since >= 0 && since < INTERVAL) || (now >= attempted && now - attempted < 300_000))) return;
        if (manual && checking == null) {
            checking = new AlertDialog.Builder(app).setTitle("正在检查更新")
                    .setMessage("当前版本 " + VERSION)
                    .setNegativeButton("取消", (dialog, which) -> checking = null)
                    .setOnCancelListener(dialog -> checking = null).show();
        }
        if (busy) return;
        busy = true;
        attempted = now;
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
        if (app.isFinishing() || app.isDestroyed()) return;
        if (release != null) {
            prefs.edit().putString("androidRelease", release.version)
                    .putLong("androidLastCheck", System.currentTimeMillis()).apply();
            app.publishUpdate();
        }
        if (checking == null) return;
        checking.dismiss();
        checking = null;
        AlertDialog.Builder result = new AlertDialog.Builder(app);
        if (release == null) {
            result.setTitle("无法检查更新").setMessage("未能从 GitHub 获取最新安装包。")
                    .setNegativeButton("取消", null).setNeutralButton("发布页", (dialog, which) ->
                            app.browse(Uri.parse(AndroidRelease.RELEASES + "/latest")))
                    .setPositiveButton("重试", (dialog, which) -> check(true));
        } else if (release.newerThan(VERSION)) {
            result.setTitle("Switchly " + release.version + " 可用").setMessage("当前版本 " + VERSION)
                    .setNegativeButton("稍后", null).setNeutralButton("更新内容", (dialog, which) ->
                            app.browse(Uri.parse(AndroidRelease.RELEASES + "/tag/v" + release.version)))
                    .setPositiveButton("下载更新", (dialog, which) -> app.browse(Uri.parse(release.download)));
        } else {
            result.setTitle("已是最新版本").setMessage("Switchly " + VERSION).setPositiveButton("好", null);
        }
        result.show();
    }

    void close() {
        if (checking != null) checking.dismiss();
        queue.shutdownNow();
    }
}

package com.antonvanke.switchly;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import org.json.JSONObject;

final class S3Installer {
    static final int SAVE = 19;
    static final String NAME = "Switchly-S3.rpk";
    static final String MIME = "application/zip";
    static final Uri URI = Uri.parse("content://com.antonvanke.switchly.update/watch/" + BuildInfo.VERSION + "/" + NAME);
    private static final String ASSET = "watch/" + NAME;
    private static final String ASTROBOX = "moe.astralsight.astrobox";

    private final MainActivity app;
    private boolean canSend, busy;
    private Intent fitness;
    private String result = "";

    S3Installer(MainActivity app) { this.app = app; }

    static File file(Context app) {
        return new File(app.getCacheDir(), "s3-" + BuildInfo.VERSION + ".rpk");
    }

    private Intent installIntent() {
        Intent send = new Intent(Intent.ACTION_SEND).setPackage(ASTROBOX).setType(MIME)
                .putExtra(Intent.EXTRA_STREAM, URI).putExtra(Intent.EXTRA_TITLE, NAME)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        send.setClipData(ClipData.newRawUri(NAME, URI));
        return send;
    }

    void refresh() {
        canSend = installIntent().resolveActivity(app.getPackageManager()) != null;
        fitness = app.getPackageManager().getLaunchIntentForPackage("com.mi.health");
        if (fitness == null) fitness = app.getPackageManager().getLaunchIntentForPackage("com.xiaomi.wearable");
    }

    String state() {
        return "{astrobox:" + canSend + ",fitness:" + (fitness != null) + ",busy:" + busy
                + ",result:" + JSONObject.quote(result) + "}";
    }

    private void update(String message) {
        result = message;
        app.publishUpdate();
    }

    void install() {
        if (busy) return;
        refresh();
        if (!canSend) {
            update("请先安装或更新 AstroBox");
            return;
        }
        busy = true;
        update("正在准备手表安装包");
        File target = file(app);
        new Thread(() -> {
            try (InputStream input = app.getAssets().open(ASSET)) {
                File temp = File.createTempFile("s3-", ".tmp", app.getCacheDir());
                try {
                    Files.copy(input, temp.toPath(), StandardCopyOption.REPLACE_EXISTING);
                    Files.move(temp.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE);
                } finally { temp.delete(); }
                app.runOnUiThread(() -> {
                    busy = false;
                    if (app.isDestroyed() || app.isFinishing()) return;
                    if (!app.hasWindowFocus()) {
                        update("请回到 Switchly 再点一次安装");
                        return;
                    }
                    try {
                        app.startActivity(installIntent());
                        update("请在 AstroBox 查看安装结果。完成后连回小米运动健康。");
                    } catch (ActivityNotFoundException | SecurityException error) {
                        refresh();
                        update("无法打开 AstroBox，请保存安装包后手动导入");
                    }
                });
            } catch (IOException error) {
                app.runOnUiThread(() -> {
                    busy = false;
                    update("无法读取手表安装包，请重试");
                });
            }
        }, "Switchly-S3-install").start();
    }

    void save() {
        Intent picker = new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType("application/octet-stream").putExtra(Intent.EXTRA_TITLE, NAME);
        try { app.startActivityForResult(picker, SAVE); }
        catch (ActivityNotFoundException error) { update("未找到文件选择器"); }
    }

    void write(Uri uri) {
        if (uri == null || !"content".equals(uri.getScheme())) return;
        busy = true;
        update("正在保存安装包");
        new Thread(() -> {
            try (InputStream input = app.getAssets().open(ASSET);
                 OutputStream output = app.getContentResolver().openOutputStream(uri, "wt")) {
                if (output == null) throw new IOException();
                byte[] buffer = new byte[8192];
                int count;
                while ((count = input.read(buffer)) != -1) output.write(buffer, 0, count);
            } catch (IOException | SecurityException error) {
                app.runOnUiThread(() -> { busy = false; update("保存失败，请重新选择位置"); });
                return;
            }
            app.runOnUiThread(() -> { busy = false; update("已保存 " + NAME + "，可在安装工具中选择此文件"); });
        }, "Switchly-S3-export").start();
    }

    void openFitness() {
        refresh();
        if (fitness != null) {
            try { app.startActivity(fitness); return; }
            catch (ActivityNotFoundException | SecurityException ignored) {}
        }
        update("请在手机上打开小米运动健康");
    }
}

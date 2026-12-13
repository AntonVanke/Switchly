package com.antonvanke.switchly;

import android.Manifest;
import android.app.Activity;
import android.content.ClipData;
import android.content.ContentUris;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.graphics.Bitmap;
import android.graphics.Rect;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.MediaStore;
import android.util.Base64;
import android.util.Size;
import android.view.PixelCopy;
import android.webkit.WebResourceResponse;
import android.webkit.WebView;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import org.json.JSONArray;
import org.json.JSONObject;

final class PhonePhotos {
    static final int ACCESS = 10, CAMERA = 11, CAPTURE = 12;
    private final Activity app;
    private final WebView page;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final Map<String,Uri> photos = new ConcurrentHashMap<>();
    private int generation;
    private boolean visible, gallery, chat;
    private Runnable stopCapture;

    PhonePhotos(Activity app, WebView page) { this.app = app; this.page = page; }

    void start() {
        visible = true;
        chatVisible(chat);
    }

    void chatVisible(boolean value) {
        chat = value;
        if (visible && chat && Build.VERSION.SDK_INT >= 34) {
            if (stopCapture == null) stopCapture = Screenshots.listen(app, this::screenshot);
        } else if (stopCapture != null) {
            stopCapture.run();
            stopCapture = null;
        }
    }

    void stop() {
        visible = false;
        chatVisible(chat);
    }

    void closeGallery() {
        generation++;
        gallery = false;
        photos.clear();
        PhotoOutput.clear(app);
    }

    void destroy() {
        closeGallery();
        worker.shutdownNow();
    }

    private static final class Screenshots {
        static Runnable listen(Activity app, Runnable action) {
            Activity.ScreenCaptureCallback callback = action::run;
            app.registerScreenCaptureCallback(app.getMainExecutor(), callback);
            return () -> app.unregisterScreenCaptureCallback(callback);
        }
    }

    // The system reports a screenshot without providing its pixels. Copy just the chat surface.
    private void screenshot() {
        if (!visible || !chat) return;
        page.evaluateJavascript("!document.querySelector('dialog[open]') && document.querySelector('[data-shot]')?.dataset.shot", id -> {
            if (!visible || id == null || !id.matches("\"[0-9a-f-]{36}\"") || page.getWidth()==0 || page.getHeight()==0) return;
            int[] top = new int[2];
            page.getLocationInWindow(top);
            int width = page.getWidth(), height = page.getHeight();
            float scale = Math.min(1f, 2304f / Math.max(width, height));
            Rect rect = new Rect(top[0], top[1], top[0] + width, top[1] + height);
            Bitmap copy = Bitmap.createBitmap(Math.max(1,Math.round(width*scale)), Math.max(1,Math.round(height*scale)), Bitmap.Config.ARGB_8888);
            try {
                PixelCopy.request(app.getWindow(), rect, copy, status -> {
                    if (status != PixelCopy.SUCCESS || !visible) { copy.recycle(); return; }
                    worker.execute(() -> {
                        ByteArrayOutputStream data = new ByteArrayOutputStream();
                        copy.compress(Bitmap.CompressFormat.JPEG, 94, data);
                        copy.recycle();
                        String image = Base64.encodeToString(data.toByteArray(),Base64.NO_WRAP);
                        ui.post(() -> {
                            if (visible && !app.isDestroyed()) page.evaluateJavascript(
                                "window.dispatchEvent(new CustomEvent('switchly:screenshot',{detail:{chat:"+id+",jpeg:'"+image+"'}}))",null);
                        });
                    });
                },ui);
            } catch (IllegalArgumentException ignored) { copy.recycle(); }
        });
    }

    private boolean granted(String permission) {
        return app.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
    }

    void openGallery(boolean ask) {
        closeGallery();
        gallery = true;
        if (Build.VERSION.SDK_INT < 33) { publish("[]"); return; }
        boolean access = granted(Manifest.permission.READ_MEDIA_IMAGES) ||
                (Build.VERSION.SDK_INT >= 34 && granted(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED));
        if (!access && ask && !app.getPreferences(Activity.MODE_PRIVATE).getBoolean("askedPhotos",false)) {
            app.getPreferences(Activity.MODE_PRIVATE).edit().putBoolean("askedPhotos",true).apply();
            app.requestPermissions(Build.VERSION.SDK_INT >= 34 ? new String[]{
                Manifest.permission.READ_MEDIA_IMAGES,Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED
            }:new String[]{Manifest.permission.READ_MEDIA_IMAGES},ACCESS);
            return;
        }
        if (!access) { publish("[]"); return; }
        int request = generation;
        worker.execute(() -> {
            Map<String,Uri> result = new HashMap<>();
            JSONArray keys = new JSONArray();
            Uri root = MediaStore.Images.Media.EXTERNAL_CONTENT_URI;
            Bundle args = new Bundle();
            args.putStringArray(android.content.ContentResolver.QUERY_ARG_SORT_COLUMNS, new String[]{MediaStore.Images.Media.DATE_ADDED,MediaStore.Images.Media._ID});
            args.putInt(android.content.ContentResolver.QUERY_ARG_SORT_DIRECTION,android.content.ContentResolver.QUERY_SORT_DIRECTION_DESCENDING);
            args.putInt(android.content.ContentResolver.QUERY_ARG_LIMIT,60);
            try (Cursor cursor = app.getContentResolver().query(root,new String[]{MediaStore.Images.Media._ID},args,null)) {
                while (cursor != null && cursor.moveToNext() && keys.length() < 60) {
                    String token = UUID.randomUUID().toString();
                    result.put(token,ContentUris.withAppendedId(root,cursor.getLong(0)));
                    keys.put(token);
                }
            } catch (RuntimeException ignored) { result.clear(); }
            ui.post(() -> {
                if (request != generation || app.isDestroyed()) return;
                photos.putAll(result);
                publish(result.isEmpty()?"[]":keys.toString());
            });
        });
    }

    private void publish(String keys) {
        if (gallery) page.evaluateJavascript("window.dispatchEvent(new CustomEvent('switchly:photos',{detail:"+keys+"}))",null);
    }

    void takePhoto() {
        if (!gallery || !chat) return;
        if (!granted(Manifest.permission.CAMERA)) {
            app.requestPermissions(new String[]{Manifest.permission.CAMERA},CAMERA);
            return;
        }
        try {
            Uri target = PhotoOutput.create(app);
            Intent intent = new Intent(MediaStore.ACTION_IMAGE_CAPTURE).putExtra(MediaStore.EXTRA_OUTPUT,target)
                    .addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION | Intent.FLAG_GRANT_READ_URI_PERMISSION);
            intent.setClipData(ClipData.newRawUri("photo",target));
            app.startActivityForResult(intent,CAPTURE);
        } catch (IOException | RuntimeException e) {
            captured(false);
            page.evaluateJavascript("window.dispatchEvent(new Event('switchly:camera-error'))",null);
        }
    }

    void captured(boolean success) {
        if (!gallery) return;
        Uri uri = PhotoOutput.take(app);
        if (success && uri != null) {
            String token = UUID.randomUUID().toString();
            photos.put(token,uri);
            page.evaluateJavascript("window.dispatchEvent(new CustomEvent('switchly:photo',{detail:"+JSONObject.quote(token)+"}))",null);
        } else if (success) {
            page.evaluateJavascript("window.dispatchEvent(new Event('switchly:camera-error'))", null);
        }
    }

    // Per-sheet IDs are minted above. Never use URL input as a file or MediaStore path.
    WebResourceResponse image(String path) {
        String token = path.substring(path.lastIndexOf('/')+1);
        Uri uri = photos.get(token);
        if (uri == null) return null;
        try {
            boolean camera = "file".equals(uri.getScheme());
            String type = camera ? "image/jpeg" : app.getContentResolver().getType(uri);
            if (type == null || !type.startsWith("image/") || type.contains("svg")) return null;
            InputStream body;
            if (path.startsWith("/local-photo/thumb/") && !camera && Build.VERSION.SDK_INT >= 29) {
                Bitmap thumb = app.getContentResolver().loadThumbnail(uri,new Size(400,400),null);
                ByteArrayOutputStream data = new ByteArrayOutputStream();
                thumb.compress(Bitmap.CompressFormat.JPEG,85,data);
                thumb.recycle();
                body = new ByteArrayInputStream(data.toByteArray());
                type = "image/jpeg";
            } else {
                body = app.getContentResolver().openInputStream(uri);
            }
            if (body == null) return null;
            Map<String,String> headers = new HashMap<>();
            headers.put("Cache-Control","no-store");
            headers.put("X-Content-Type-Options","nosniff");
            return new WebResourceResponse(type,null,200,"OK",headers,body);
        } catch (RuntimeException | IOException e) { return null; }
    }
}

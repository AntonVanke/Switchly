package com.antonvanke.switchly;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.util.Base64;
import android.webkit.WebMessage;
import android.webkit.WebMessagePort;
import android.webkit.WebView;
import android.widget.Toast;
import java.io.IOException;
import java.io.OutputStream;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

// A user gesture opens the system picker. Only its returned content URI
// can receive bytes from the paired page, one bounded chunk at a time.
final class ImageExport extends WebMessagePort.WebMessageCallback {
    static final int SAVE = 13;
    private final Activity app;
    private final WebView page;
    private final Uri origin;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final Runnable timeout = () -> finish(false);
    private WebMessagePort channel;
    private String id;
    private int remaining;
    private Uri destination;
    private OutputStream stream;
    boolean closed;

    ImageExport(Activity app, WebView page, String host) {
        this.app = app;
        this.page = page;
        origin = Uri.parse("https://" + host);
    }

    void pick(Uri request) {
        id = request.getLastPathSegment();
        String name = request.getQueryParameter("name");
        try { remaining = Integer.parseInt(request.getQueryParameter("size")); }
        catch (NumberFormatException invalid) { finish(false); return; }
        if (id==null || !id.matches("[a-f0-9-]{36}") || name==null || name.length()>255 ||
                !name.matches("(?i)[^/\\\\\\p{Cntrl}]+\\.(png|jpe?g|webp|gif|svg)") ||
                remaining<=0 || remaining>(40<<20)) {
            finish(false);
            return;
        }
        String ext = name.substring(name.lastIndexOf('.')+1).toLowerCase(Locale.ROOT);
        String mime = "image/" + (ext.equals("svg") ? "svg+xml" : ext.equals("jpg") ? "jpeg" : ext);
        Intent save = new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType(mime).putExtra(Intent.EXTRA_TITLE,name);
        try { app.startActivityForResult(save,SAVE); }
        catch (ActivityNotFoundException missing) { finish(false); }
    }

    void write(Uri uri) {
        if (closed || channel!=null) return;
        if (uri==null || !"content".equals(uri.getScheme())) { close(); return; }
        destination = uri;
        WebMessagePort[] ports = page.createWebMessageChannel();
        channel = ports[0];
        channel.setWebMessageCallback(this);
        page.postWebMessage(new WebMessage("switchly:save/"+id,new WebMessagePort[]{ports[1]}),origin);
        readNext();
    }

    private void readNext() {
        if (closed) return;
        ui.removeCallbacks(timeout);
        ui.postDelayed(timeout,30000);
        channel.postMessage(new WebMessage("next"));
    }

    @Override public void onMessage(WebMessagePort port, WebMessage message) {
        if (closed || port!=channel) return;
        String data = message.getData();
        if (data==null || data.isEmpty() || data.length()>256*1024) { finish(false); return; }
        worker.execute(() -> {
            try {
                byte[] bytes = Base64.decode(data,Base64.NO_WRAP);
                if (bytes.length!=Math.min(remaining,192*1024)) throw new IOException();
                if (stream==null) stream=app.getContentResolver().openOutputStream(destination,"wt");
                if (stream==null) throw new IOException();
                stream.write(bytes);
                remaining-=bytes.length;
                if (remaining==0) {
                    stream.close();
                    stream=null;
                    ui.post(() -> finish(true));
                } else ui.post(this::readNext);
            } catch (IOException | RuntimeException error) { ui.post(() -> finish(false)); }
        });
    }

    private void finish(boolean success) {
        if (closed) return;
        close();
        Toast.makeText(app,success ? "图片已保存" : "图片保存失败，请重试",Toast.LENGTH_SHORT).show();
    }

    void close() {
        if (closed) return;
        closed=true;
        ui.removeCallbacks(timeout);
        if (channel!=null) channel.close();
        worker.execute(() -> { if (stream!=null) try { stream.close(); } catch (IOException ignored) {} });
        worker.shutdown();
    }
}

package com.antonvanke.switchly;

import android.content.res.AssetManager;
import android.net.Uri;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import java.io.IOException;
import java.io.InputStream;
import java.util.HashMap;

final class LocalPage extends WebViewClient {
    private final MainActivity app;
    private final AssetManager assets;
    private final String host;
    private boolean first = true;

    LocalPage(MainActivity app, String host) {
        this.app = app;
        this.assets = app.getAssets();
        this.host = host;
    }

    @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
        Uri uri = request.getUrl();
        if (!request.isForMainFrame()) return !("https://" + host + "/preview.html").equals(uri.toString());
        if ("switchly://theme/dark".equals(uri.toString()) || "switchly://theme/light".equals(uri.toString())) {
            app.updateBars("/dark".equals(uri.getPath()));
            return true;
        }
        if ("switchly://unpaired".equals(uri.toString())) {
            app.forget();
            return true;
        }
        if ("switchly://chat-open".equals(uri.toString()) || "switchly://chat-close".equals(uri.toString())) {
            app.photos.chatVisible("chat-open".equals(uri.getHost()));
            return true;
        }
        if ("switchly://photos-close".equals(uri.toString())) {
            app.photos.closeGallery();
            return true;
        }
        if (!request.hasGesture()) return true;
        if ("switchly".equals(uri.getScheme()) && "save-image".equals(uri.getHost())) {
            app.saveImage(uri,host);
            return true;
        }
        if ("switchly://photos".equals(uri.toString())) {
            app.photos.openGallery(true);
            return true;
        }
        if ("switchly://camera".equals(uri.toString())) {
            app.photos.takePhoto();
            return true;
        }
        if ("switchly://updates".equals(uri.toString())) {
            app.checkForUpdates();
        } else if ("switchly://install".equals(uri.toString())) {
            app.downloadUpdate();
        } else if ("switchly://alerts/on".equals(uri.toString()) || "switchly://alerts/off".equals(uri.toString())) {
            app.changeAlerts("/on".equals(uri.getPath()));
        } else if ("switchly://s3/on".equals(uri.toString()) || "switchly://s3/retry".equals(uri.toString())) {
            app.changeS3(true);
        } else if ("switchly://s3/off".equals(uri.toString())) {
            app.changeS3(false);
        } else if ("switchly".equals(uri.getScheme()) && "s3".equals(uri.getHost()) && uri.getPath() != null) {
            app.manageS3(uri.getPath());
        } else if ("switchly://permissions".equals(uri.toString())) {
            app.showPermissions();
        } else if ("switchly://relink".equals(uri.toString())) {
            app.scan(true);
        } else if ("switchly://pair".equals(uri.buildUpon().fragment(null).build().toString())) {
            if (uri.getFragment() == null) app.scan(false);
            else app.confirm(uri.getFragment());
        } else if ("https".equals(uri.getScheme()) && uri.getHost() != null
                && uri.getUserInfo() == null && !uri.toString().contains("#pair=") && !uri.toString().contains("#relink=")) {
            app.browse(uri);
        }
        return true;
    }

    // Serve only packaged files. The HTTPS origin scopes IndexedDB and the relay's WebSocket.
    @Override public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
        Uri uri = request.getUrl();
        String path = uri.getEncodedPath();
        if (!"https".equals(uri.getScheme()) || !host.equals(uri.getEncodedAuthority())
                || !"GET".equals(request.getMethod()) || path == null) return missing();
        String type;
        if (!request.isForMainFrame() && path.matches("/local-photo/(thumb|full)/[0-9a-f-]{36}")) {
            WebResourceResponse photo = app.photos.image(path);
            return photo != null ? photo : missing();
        }
        if (path.equals("/")) {
            path = "/index.html";
            type = "text/html";
        } else if (path.equals("/preview.html") && !request.isForMainFrame()) {
            type = "text/html";
        } else if (path.matches("/assets/[a-zA-Z0-9_-]+\\.(js|css)")) {
            type = path.endsWith(".js") ? "text/javascript" : "text/css";
        } else if (path.equals("/icon-192.png") || path.equals("/icon-512.png")) {
            type = "image/png";
        } else if (path.equals("/manifest.webmanifest")) {
            type = "application/manifest+json";
        } else return missing();

        try {
            InputStream content = assets.open("web" + path);
            HashMap<String, String> headers = new HashMap<>();
            String policy = "default-src 'none'; frame-src 'self'; script-src 'self'; "
                    + "style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; manifest-src 'self'; "
                    + "base-uri 'none'; form-action 'none'; frame-ancestors 'none'; connect-src wss://" + host + "/ws https://" + host + "/local-photo/";
            if (path.equals("/preview.html")) {
                policy = "sandbox allow-scripts; frame-ancestors https://" + host + "; default-src 'none'; "
                        + "script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; "
                        + "font-src data:; media-src data: blob:; base-uri 'none'; form-action 'none'; connect-src 'none'";
            }
            headers.put("Content-Security-Policy", policy);
            headers.put("Referrer-Policy", "no-referrer");
            headers.put("Cache-Control", "no-store");
            headers.put("X-Content-Type-Options", "nosniff");
            return new WebResourceResponse(type, "utf-8", 200, "OK", headers, content);
        } catch (IOException missingFile) {
            return missing();
        }
    }

    private WebResourceResponse missing() {
        return new WebResourceResponse("text/plain", "utf-8", 404, "Not Found", null, null);
    }

    @Override public void onPageFinished(WebView view, String url) {
        if (first) { view.clearHistory(); first = false; }
        app.publishUpdate();
        app.connectEvents(host);
    }
}

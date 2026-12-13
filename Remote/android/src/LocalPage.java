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
        if (!request.isForMainFrame()) return true;
        Uri uri = request.getUrl();
        if ("switchly://theme/dark".equals(uri.toString()) || "switchly://theme/light".equals(uri.toString())) {
            app.updateBars("/dark".equals(uri.getPath()));
            return true;
        }
        if ("switchly://unpaired".equals(uri.toString())) {
            app.forget();
            return true;
        }
        if (!request.hasGesture()) return true;
        if ("switchly://pair".equals(uri.buildUpon().fragment(null).build().toString())) {
            if (uri.getFragment() == null) app.scan();
            else app.confirm(uri.getFragment());
        } else if ("https".equals(uri.getScheme()) && uri.getHost() != null
                && uri.getUserInfo() == null && !uri.toString().contains("#pair=")) {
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
        if (path.equals("/")) {
            path = "/index.html";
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
            headers.put("Content-Security-Policy", "default-src 'none'; script-src 'self'; "
                    + "style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; manifest-src 'self'; "
                    + "base-uri 'none'; form-action 'none'; frame-ancestors 'none'; connect-src wss://" + host + "/ws");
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
    }
}

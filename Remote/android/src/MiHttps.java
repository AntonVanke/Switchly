package com.antonvanke.switchly;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InterruptedIOException;
import java.io.OutputStream;
import java.net.SocketTimeoutException;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import javax.net.ssl.HttpsURLConnection;

// Each exchange is independent. No WebView cookie jar, automatic redirects or disk cache.
final class MiHttps implements MiAccount.Transport {
    private volatile HttpsURLConnection current;
    private volatile boolean closed;

    @Override public MiAccount.Response request(String url, String cookie, String form, int timeoutMs)
            throws IOException {
        HttpsURLConnection call = (HttpsURLConnection)new URL(url).openConnection();
        current = call;
        try {
            if (closed) throw new InterruptedIOException();
            call.setInstanceFollowRedirects(false);
            call.setConnectTimeout(15000);
            call.setReadTimeout(timeoutMs);
            call.setUseCaches(false);
            call.setRequestProperty("Cache-Control", "no-store");
            call.setRequestProperty("User-Agent", "Switchly/" + BuildInfo.VERSION + " (Android)");
            call.setRequestProperty("Cookie", cookie);
            call.setRequestProperty("Accept-Encoding", "identity");
            if (form != null) {
                call.setDoOutput(true);
                call.setRequestMethod("POST");
                call.setRequestProperty("HandleParams", "true");
                call.setRequestProperty("region_tag", "cn");
                call.setRequestProperty("Content-Type", "application/x-www-form-urlencoded");
                byte[] body = form.getBytes(StandardCharsets.UTF_8);
                call.setFixedLengthStreamingMode(body.length);
                try (OutputStream out = call.getOutputStream()) { out.write(body); }
            }
            int status = call.getResponseCode();
            Map<String, String> values = new HashMap<>();
            for (Map.Entry<String, List<String>> header : call.getHeaderFields().entrySet()) {
                if (!"Set-Cookie".equalsIgnoreCase(header.getKey())) continue;
                for (String raw : header.getValue()) {
                    String pair = raw.split(";", 2)[0];
                    int eq = pair.indexOf('=');
                    if (eq < 1) continue;
                    String name = pair.substring(0, eq).trim();
                    if ("userId".equals(name) || "cUserId".equals(name) || "serviceToken".equals(name)
                            || "miothealth_serviceToken".equals(name))
                        values.put(name, pair.substring(eq + 1).trim());
                }
            }
            String body = "";
            if (status == 200 && !"sts-hlth.io.mi.com".equals(call.getURL().getHost())) {
                try (InputStream in = call.getInputStream()) {
                    ByteArrayOutputStream buffer = new ByteArrayOutputStream();
                    byte[] chunk = new byte[8192];
                    for (int n; (n = in.read(chunk)) != -1;) {
                        if (buffer.size() + n > 1_048_576 || closed) throw new IOException();
                        buffer.write(chunk, 0, n);
                    }
                    body = buffer.toString("UTF-8");
                }
            }
            return new MiAccount.Response(status, body, call.getHeaderField("Extension-Pragma"), values);
        } catch (SocketTimeoutException e) {
            throw new IOException("小米服务响应超时，请重新登录");
        } catch (IOException | RuntimeException e) {
            // Never propagate URLs, HTTP headers, response bodies or cookie values into installer status.
            throw new IOException("无法连接小米服务，请检查网络后重试");
        } finally {
            current = null;
            call.disconnect();
        }
    }

    @Override public void cancel() {
        closed = true;
        HttpsURLConnection call = current;
        if (call != null) new Thread(call::disconnect, "Switchly-Mi-disconnect").start();
    }
}

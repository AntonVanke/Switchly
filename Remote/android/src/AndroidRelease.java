package com.antonvanke.switchly;

import java.io.IOException;
import java.net.HttpURLConnection;
import java.net.SocketTimeoutException;
import java.net.URL;
import java.util.regex.Pattern;

final class AndroidRelease {
    static final String RELEASES = "https://github.com/AntonVanke/Switchly/releases";
    private static final String TAG = RELEASES + "/tag/v";
    private static final Pattern VERSION = Pattern.compile("(?:0|[1-9][0-9]{0,8})(?:\\.(?:0|[1-9][0-9]{0,8})){2}");
    final String version;
    final String download;

    private AndroidRelease(String version) {
        this.version = version;
        this.download = RELEASES + "/download/v" + version + "/Switchly.apk";
    }

    static AndroidRelease forVersion(String version) {
        return version != null && VERSION.matcher(version).matches() ? new AndroidRelease(version) : null;
    }

    static AndroidRelease fromRedirect(String url) {
        return url != null && url.startsWith(TAG) ? forVersion(url.substring(TAG.length())) : null;
    }

    boolean newerThan(String installed) {
        if (!VERSION.matcher(installed).matches()) return false;
        String[] next = version.split("\\."), current = installed.split("\\.");
        for (int i = 0; i < next.length; i++) {
            int delta = Integer.parseInt(next[i]) - Integer.parseInt(current[i]);
            if (delta != 0) return delta > 0;
        }
        return false;
    }

    private static String redirect(String url, String current) throws IOException {
        HttpURLConnection request = (HttpURLConnection)new URL(url).openConnection();
        request.setRequestMethod("HEAD");
        request.setConnectTimeout(5500);
        request.setReadTimeout(6500);
        request.setInstanceFollowRedirects(false);
        request.setUseCaches(false);
        request.setRequestProperty("User-Agent", "SwitchlyAndroid/" + current);
        try {
            int status = request.getResponseCode();
            if (status != 302 && status != 301 && status != 307 && status != 308) throw new IOException();
            return request.getHeaderField("Location");
        } finally {
            request.disconnect();
        }
    }

    static AndroidRelease check(String current) throws IOException {
        return check(current, true);
    }

    static AndroidRelease check(String current, boolean retry) throws IOException {
        for (int attempt = 0; ; attempt++) {
            try {
                AndroidRelease release = fromRedirect(redirect(RELEASES + "/latest", current));
                if (release == null) throw new IOException();
                if (release.newerThan(current)) {
                    String asset = redirect(release.download, current);
                    if (asset == null || !asset.startsWith("https://release-assets.githubusercontent.com/")) {
                        throw new IOException();
                    }
                }
                return release;
            } catch (SocketTimeoutException timeout) {
                if (!retry || attempt > 0) throw timeout;
            }
        }
    }
}

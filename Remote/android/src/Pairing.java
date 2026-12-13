package com.antonvanke.switchly;

import java.net.URI;
import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

final class Pairing {
    private static final Pattern LINK = Pattern.compile(
            "https://([a-zA-Z0-9.-]{1,253})(?::([1-9][0-9]{0,4}))?/?#pair=([a-fA-F0-9]{64})");
    final String host;
    final String key;

    private Pairing(String host, String key) {
        this.host = host;
        this.key = key;
    }

    static Pairing parse(String value) {
        Matcher match = LINK.matcher(value);
        if (!match.matches()) return null;
        URI uri = URI.create(value);
        String name = uri.getHost();
        if (name == null || name.endsWith(".") || uri.getPort() > 65535) return null;
        String port = uri.getPort() == -1 || uri.getPort() == 443 ? "" : ":" + uri.getPort();
        return new Pairing(name.toLowerCase(Locale.ROOT) + port, match.group(3));
    }
}

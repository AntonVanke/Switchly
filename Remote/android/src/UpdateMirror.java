package com.antonvanke.switchly;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URI;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.PublicKey;
import java.security.Signature;
import java.security.cert.CertificateFactory;
import java.util.Base64;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

final class UpdateMirror {
    static final int MAX_BYTES = 128 * 1024 * 1024;
    private static final Pattern AUTHORITY = Pattern.compile("[A-Za-z0-9.-]{1,253}(?::[1-9][0-9]{0,4})?");
    private static final Pattern APK = Pattern.compile("Switchly\\.apk ([1-9][0-9]{0,8}) ([0-9a-f]{64})");
    final String root;

    private UpdateMirror(String host) { root = "https://" + host + "/updates/"; }

    static UpdateMirror fromHost(String host) {
        if (host == null || !AUTHORITY.matcher(host).matches()) return null;
        URI uri = URI.create("https://" + host);
        if (uri.getHost() == null || uri.getHost().endsWith(".") || uri.getPort() > 65535 ||
                "switchly.invalid".equalsIgnoreCase(uri.getHost())) return null;
        return new UpdateMirror(host);
    }

    interface Request<T> { T run() throws IOException; }

    static <T> T preferGitHub(UpdateMirror mirror, Request<T> github, Request<T> backup) throws IOException {
        try { return github.run(); }
        catch (IOException failure) {
            if (mirror == null || Thread.currentThread().isInterrupted()) throw failure;
            return backup.run();
        }
    }

    static final class Package {
        final AndroidRelease release;
        final String download;
        final int bytes;
        final byte[] digest;

        Package(AndroidRelease release, String download, int bytes, String hex) {
            this.release = release;
            this.download = download;
            this.bytes = bytes;
            digest = new byte[32];
            for (int i = 0; i < digest.length; i++) digest[i] = (byte)Integer.parseInt(hex.substring(i*2, i*2+2), 16);
        }

        boolean matches(long size, byte[] hash) {
            return size == bytes && MessageDigest.isEqual(digest, hash);
        }
    }

    Package manifest(AndroidRelease expected, InputStream certificate) throws IOException {
        String path = expected == null ? "latest.txt" : "v" + expected.version + "/release.txt";
        HttpURLConnection connection = (HttpURLConnection)new URL(root + path).openConnection();
        connection.setInstanceFollowRedirects(false);
        connection.setUseCaches(false);
        connection.setConnectTimeout(5500);
        connection.setReadTimeout(6500);
        connection.setRequestProperty("User-Agent", "SwitchlyAndroid");
        try {
            if (connection.getResponseCode() != 200 || connection.getContentLengthLong() > 4096) throw new IOException();
            try (InputStream in = connection.getInputStream()) {
                ByteArrayOutputStream data = new ByteArrayOutputStream();
                byte[] buffer = new byte[1024];
                int n;
                while ((n = in.read(buffer)) != -1) {
                    if (data.size() + n > 4096) throw new IOException();
                    data.write(buffer, 0, n);
                }
                return parse(data.toByteArray(), certificate, expected);
            }
        } finally { connection.disconnect(); }
    }

    Package parse(byte[] data, InputStream certificate, AndroidRelease expected) throws IOException {
        if (data.length > 4096) throw new IOException();
        String[] lines = new String(data, StandardCharsets.US_ASCII).split("\n", -1);
        if (lines.length != 5 || !lines[4].isEmpty() || !lines[0].startsWith("Switchly 1 ")) throw new IOException();
        try {
            PublicKey key = CertificateFactory.getInstance("X.509").generateCertificate(certificate).getPublicKey();
            Signature signature = Signature.getInstance("SHA256withRSA");
            signature.initVerify(key);
            int signedLength = data.length - lines[3].length() - 1;
            signature.update(data, 0, signedLength);
            if (!signature.verify(Base64.getDecoder().decode(lines[3]))) throw new IOException();
        } catch (GeneralSecurityException | IllegalArgumentException failure) { throw new IOException(failure); }
        AndroidRelease release = AndroidRelease.forVersion(lines[0].substring("Switchly 1 ".length()));
        Matcher apk = APK.matcher(lines[2]);
        if (release == null || expected != null && !expected.version.equals(release.version) || !apk.matches()) throw new IOException();
        int size = Integer.parseInt(apk.group(1));
        if (size > MAX_BYTES) throw new IOException();
        return new Package(release, root + "v" + release.version + "/Switchly.apk", size, apk.group(2));
    }
}

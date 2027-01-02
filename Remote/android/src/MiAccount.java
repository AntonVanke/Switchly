package com.antonvanke.switchly;

import java.io.Closeable;
import java.io.IOException;
import java.io.InterruptedIOException;
import java.net.URI;
import java.net.URLEncoder;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.Base64;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.bouncycastle.crypto.engines.RC4Engine;
import org.bouncycastle.crypto.params.KeyParameter;
import org.json.JSONException;
import org.json.JSONObject;

import static java.nio.charset.StandardCharsets.UTF_8;

// Short-lived, mainland China Mi Fitness session. No password or refresh credential is needed.
final class MiAccount implements Closeable {
    // The response format flag also affects the browser redirect. Use Xiaomi's HTML sign-in page.
    private static final String START = "https://account.xiaomi.com/longPolling/loginUrl?sid=miothealth";
    private static final String PATH = "/app/v1/source/get_source_list";
    private static final String LIST = "https://hlth.io.mi.com" + PATH;
    private static final String QUERY = "{\"page_size\":50,\"status\":1}";
    private static final int NORMAL_MS = 20000;
    private static final Pattern INTEGER_NONCE = Pattern.compile("\"nonce\"\\s*:\\s*(-?[0-9]{1,20})\\s*([,}])");

    interface Transport {
        Response request(String url, String cookie, String form, int timeoutMs) throws IOException;
        void cancel();
    }

    static final class Response {
        final int status;
        final String body, pragma;
        final Map<String, String> cookies;

        Response(int status, String body, String pragma, Map<String, String> cookies) {
            this.status = status;
            this.body = body;
            this.pragma = pragma;
            this.cookies = cookies;
        }

        String cookie(String name) { return cookies.getOrDefault(name, ""); }
    }

    static final class Challenge {
        final String url;
        final int seconds;
        private final String poll;
        private final long deadline;

        private Challenge(String url, String poll, int seconds) {
            this.url = url;
            this.poll = poll;
            this.seconds = seconds;
            deadline = System.nanoTime() + seconds * 1_000_000_000L;
        }
    }

    static final class Verification extends IOException {
        final String url;
        Verification(String url) {
            super("请先在小米账号页面完成安全验证，再重新登录");
            this.url = url;
        }
    }

    static final class Expired extends IOException {
        Expired() { super("小米登录已失效，请重新登录"); }
    }

    private final SecureRandom random = new SecureRandom();
    private final Transport http;
    private final String device;
    private boolean closed;
    private Challenge pending;
    private byte[] secret;
    private char[] credentials;
    private String owner;

    MiAccount(Transport http) {
        this.http = http;
        byte[] id = new byte[8];
        random.nextBytes(id);
        StringBuilder hex = new StringBuilder();
        for (byte b : id) {
            hex.append("0123456789ABCDEF".charAt((b & 255) >> 4));
            hex.append("0123456789ABCDEF".charAt(b & 15));
        }
        device = "deviceId=" + hex;
    }

    private synchronized void active() throws IOException {
        if (closed || Thread.currentThread().isInterrupted()) throw new InterruptedIOException("已取消登录");
    }

    private static JSONObject json(String text) throws IOException {
        String body = text.trim();
        if (body.startsWith("&&&START&&&")) body = body.substring("&&&START&&&".length());
        // Android's JSON reader otherwise rounds integer nonces outside the signed long range.
        Matcher n = INTEGER_NONCE.matcher(body);
        if (n.find()) body = n.replaceFirst("\"nonce\":\"$1\"$2");
        try { return new JSONObject(body); }
        catch (JSONException e) { throw new IOException("小米服务返回的数据格式有变化"); }
    }

    private static String field(JSONObject object, String key) {
        return object.isNull(key) ? "" : object.optString(key, "").trim();
    }

    private static String headerPart(String value) throws IOException {
        if (value.isEmpty() || value.length() > 8192 || !value.matches("[a-zA-Z0-9~_.+/%=:@-]+"))
            throw new IOException("小米账号授权信息不完整，请重新登录");
        return value;
    }

    private static URI endpoint(String raw, String hosts, String paths) throws IOException {
        try {
            URI uri = URI.create(raw);
            if ("https".equals(uri.getScheme()) && uri.getHost() != null && uri.getHost().matches(hosts)
                    && uri.getRawAuthority().equals(uri.getHost()) && uri.getRawFragment() == null
                    && uri.getRawPath().matches(paths) && uri.getRawQuery() != null) return uri;
        } catch (IllegalArgumentException ignored) {}
        throw new IOException("小米登录地址无效，请重新登录");
    }

    private static JSONObject accountResponse(Response reply) throws IOException {
        if (reply.status != 200) throw new IOException("小米登录服务暂时不可用");
        JSONObject data = json(reply.body);
        if (data.optInt("code", -1) == 70016)
            throw new IOException("小米账号验证失败（70016），请重新登录或用另一台设备扫码");
        if (data.optInt("securityStatus", 0) != 0) {
            String url = field(data, "notificationUrl");
            if (url.startsWith("/") && !url.startsWith("//")) url = "https://account.xiaomi.com" + url;
            if (url.isEmpty()) throw new IOException("请先完成小米账号安全验证，再重新登录");
            throw new Verification(endpoint(url, "([a-z0-9-]+\\.)?account\\.xiaomi\\.com",
                    "/(pass|identity|security)/[a-zA-Z0-9/_-]+").toString());
        }
        if (data.optInt("code", -1) != 0) throw new IOException("小米账号未确认登录，请重新登录");
        return data;
    }

    Challenge begin() throws IOException {
        active();
        JSONObject info = accountResponse(http.request(START, device, null, NORMAL_MS));
        URI show = endpoint(field(info, "loginUrl"), "([a-z0-9-]+\\.)?account\\.xiaomi\\.com", "/longPolling/login");
        if (!show.getRawQuery().matches("(?:.*&)?sid=miothealth(?:&.*)?"))
            throw new IOException("请使用小米运动健康账号登录");
        URI poll = endpoint(field(info, "lp"), "([a-z0-9-]+\\.)?(lp\\.)?account\\.xiaomi\\.com", "/lp/s");
        int seconds = Math.min(300, info.optInt("timeout", 120));
        if (seconds < 1) throw new Expired();
        synchronized (this) {
            active();
            if (secret != null) throw new IOException("请先退出当前小米账号");
            pending = new Challenge(show.toString(), poll.toString(), seconds);
            return pending;
        }
    }

    void approve(Challenge challenge) throws IOException {
        synchronized (this) {
            active();
            if (challenge == null || challenge != pending) throw new Expired();
            pending = null;
        }
        long remaining = (challenge.deadline - System.nanoTime()) / 1_000_000L;
        if (remaining <= 0) throw new Expired();
        Response reply = http.request(challenge.poll, device, null, (int)remaining);
        active();
        if (System.nanoTime() >= challenge.deadline) throw new Expired();
        JSONObject verified = accountResponse(reply);
        String seed = field(verified, "ssecurity"), nonce = field(verified, "nonce");
        if ((seed.isEmpty() || nonce.isEmpty()) && reply.pragma != null && !reply.pragma.isEmpty()) {
            JSONObject extension = json(reply.pragma);
            if (seed.isEmpty()) seed = field(extension, "ssecurity");
            if (nonce.isEmpty()) nonce = field(extension, "nonce");
        }
        String uid = field(verified, "userId"), cuid = field(verified, "cUserId");
        if (uid.isEmpty()) uid = reply.cookie("userId");
        if (cuid.isEmpty()) cuid = reply.cookie("cUserId");
        if (!nonce.matches("-?[0-9]{1,20}") || seed.isEmpty() || !uid.matches("[0-9]{1,24}"))
            throw new IOException("登录未完成，请在小米账号页面确认");
        String location = endpoint(field(verified, "location"), "sts-hlth\\.io\\.mi\\.com",
                "/healthapp/sts").toString();
        String proof = digest("nonce=" + nonce + "&" + seed);
        active();
        Response granted = http.request(location + "&clientSign=" + encoded(proof)
                + "&_userIdNeedEncrypt=true", device, null, NORMAL_MS);
        if (granted.status != 200 && granted.status != 302) throw new Expired();
        String service = granted.cookie("miothealth_serviceToken");
        if (service.isEmpty()) service = granted.cookie("serviceToken");
        if (cuid.isEmpty()) cuid = granted.cookie("cUserId");
        String session = device + "; locale=zh_cn; userId=" + uid + "; cUserId=" + headerPart(cuid)
                + "; serviceToken=" + headerPart(service);
        synchronized (this) {
            active();
            secret = decode(seed);
            credentials = session.toCharArray();
            owner = base64(hash("SHA-256").digest(("Switchly-S3/CN/" + uid).getBytes(UTF_8)));
        }
    }

    synchronized String owner() throws IOException {
        active();
        if (owner == null) throw new Expired();
        return owner;
    }

    private static MessageDigest hash(String name) throws IOException {
        try { return MessageDigest.getInstance(name); }
        catch (NoSuchAlgorithmException e) { throw new IOException("设备不支持小米服务认证"); }
    }

    private static String base64(byte[] bytes) { return Base64.getEncoder().encodeToString(bytes); }

    private static byte[] decode(String value) throws IOException {
        try { return Base64.getDecoder().decode(value); }
        catch (IllegalArgumentException e) { throw new IOException("小米服务响应无效，请重新登录"); }
    }

    private static String digest(String value) throws IOException {
        return base64(hash("SHA-1").digest(value.getBytes(UTF_8)));
    }

    private static String encoded(String value) throws IOException {
        return URLEncoder.encode(value, StandardCharsets.UTF_8.name());
    }

    // Mi Fitness's application payload format runs inside HTTPS.
    private static RC4Engine stream(byte[] sessionKey) {
        RC4Engine engine = new RC4Engine();
        engine.init(true, new KeyParameter(sessionKey));
        byte[] skip = new byte[1024];
        engine.processBytes(skip, 0, skip.length, skip, 0);
        Arrays.fill(skip, (byte)0);
        return engine;
    }

    private static String encrypt(RC4Engine engine, String value) {
        byte[] text = value.getBytes(UTF_8);
        engine.processBytes(text, 0, text.length, text, 0);
        return base64(text);
    }

    S3DeviceList sync() throws IOException {
        byte[] nonce = new byte[12];
        random.nextBytes(nonce);
        ByteBuffer.wrap(nonce).putInt(8, (int)(System.currentTimeMillis() / 60000));
        String cookie;
        byte[] key;
        synchronized (this) {
            active();
            if (secret == null) throw new Expired();
            MessageDigest sha = hash("SHA-256");
            sha.update(secret);
            key = sha.digest(nonce);
            cookie = new String(credentials);
        }
        try {
            String suffix = "&" + base64(key), prefix = "POST&" + PATH + "&data=";
            RC4Engine cipher = stream(key);
            String data = encrypt(cipher, QUERY);
            String stamp = encrypt(cipher, digest(prefix + QUERY + suffix));
            String signature = digest(prefix + data + "&rc4_hash__=" + stamp + suffix);
            String form = "data=" + encoded(data) + "&rc4_hash__=" + encoded(stamp)
                    + "&signature=" + encoded(signature) + "&_nonce=" + encoded(base64(nonce));
            Response reply = http.request(LIST, cookie, form, NORMAL_MS);
            active();
            if (reply.status == 401 || reply.status == 403) throw new Expired();
            if (reply.status != 200) throw new IOException("小米设备同步失败，请稍后重试");
            String text = reply.body.trim();
            if (text.startsWith("{")) throw new IOException("小米服务拒绝了同步请求，请确认账号与地区");
            if (text.length() >= 2 && text.startsWith("\"") && text.endsWith("\""))
                text = text.substring(1, text.length() - 1);
            byte[] response = decode(text);
            try {
                stream(key).processBytes(response, 0, response.length, response, 0);
                JSONObject devices = json(new String(response, UTF_8));
                if (devices.optInt("code", -1) != 0) throw new IOException("未能同步手表，请确认小米账号与地区");
                synchronized (this) {
                    active();
                    return S3DeviceList.parse(devices);
                }
            } finally { Arrays.fill(response, (byte)0); }
        } finally { Arrays.fill(key, (byte)0); }
    }

    @Override public synchronized void close() {
        if (closed) return;
        closed = true;
        pending = null;
        if (secret != null) Arrays.fill(secret, (byte)0);
        if (credentials != null) Arrays.fill(credentials, '\0');
        secret = null;
        credentials = null;
        owner = null;
        http.cancel();
    }
}

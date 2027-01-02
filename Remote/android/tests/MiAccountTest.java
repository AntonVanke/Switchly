package com.antonvanke.switchly;

import java.io.IOException;
import java.net.SocketTimeoutException;
import java.net.URLDecoder;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;
import java.util.Base64;
import java.util.HashMap;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import org.bouncycastle.crypto.engines.RC4Engine;
import org.bouncycastle.crypto.params.KeyParameter;
import org.json.JSONArray;
import org.json.JSONObject;

import static java.nio.charset.StandardCharsets.UTF_8;

public final class MiAccountTest {
    private static final String BEGIN = "https://account.xiaomi.com/longPolling/loginUrl?";
    private static final String LOGIN = "https://c3.account.xiaomi.com/longPolling/login?ticket=fake&sid=miothealth";
    private static final String POLL = "https://c3.lp.account.xiaomi.com/lp/s?k=fake";
    private static final String STS = "https://sts-hlth.io.mi.com/healthapp/sts?ticket=fake";
    private static final String DEVICES = "https://hlth.io.mi.com/app/v1/source/get_source_list";
    private static final String SERVICE = "synthetic-service-cookie";
    private static final String PRIVATE = "private-fixture-text";
    private static final String ADDRESS = "02:00:00:00:00:31";
    private static final String KEY = "000102030405060708090a0b0c0d0e0f";
    private static final byte[] SESSION = "synthetic-qr-123".getBytes(UTF_8);
    private static final String SECURITY = Base64.getEncoder().encodeToString(SESSION);
    private static final String HEADER_NONCE = "18446744073709551615";

    private static Map<String,String> params(String query) {
        Map<String,String> parsed = new HashMap<>();
        for (String pair : query.split("&")) {
            String[] parts = pair.split("=", 2);
            parsed.put(parts[0], URLDecoder.decode(parts[1], UTF_8));
        }
        return parsed;
    }

    private static MessageDigest digest(String name) {
        try { return MessageDigest.getInstance(name); }
        catch (NoSuchAlgorithmException e) { throw new AssertionError(e); }
    }

    // Synthetic server-side fixture. Use the transport library with this request's own nonce.
    private static byte[] wire(byte[] data, String nonce) {
        MessageDigest digest = digest("SHA-256");
        digest.update(SESSION);
        RC4Engine stream = new RC4Engine();
        stream.init(true, new KeyParameter(digest.digest(Base64.getDecoder().decode(nonce))));
        byte[] padding = new byte[1024], out = new byte[data.length];
        stream.processBytes(padding, 0, padding.length, padding, 0);
        stream.processBytes(data, 0, data.length, out, 0);
        return out;
    }

    private static JSONObject devices() {
        JSONObject detail = new JSONObject().put("mac", ADDRESS).put("encrypt_key", KEY);
        JSONObject watch = new JSONObject().put("model", "M2313W1").put("name", "Xiaomi Watch S3")
                .put("status", 1).put("identifier", ADDRESS).put("sid", "synthetic").put("detail", detail);
        JSONObject result = new JSONObject().put("list", new JSONArray().put(watch));
        return new JSONObject().put("code", 0).put("result", result);
    }

    private enum Case { LOGIN_FAILED, ALLOW, HEADER, DENY, EXPIRED, TIMEOUT, PENDING, NO_TOKEN, HTTP_ERROR, DEVICE_ERROR, INVALID }

    private static final class Fake implements MiAccount.Transport {
        final Case scenario;
        final CountDownLatch polling = new CountDownLatch(1), stopped = new CountDownLatch(1);
        int calls;
        String device;

        Fake(Case scenario) { this.scenario = scenario; }

        @Override public void cancel() { stopped.countDown(); }

        private MiAccount.Response json(JSONObject data) {
            return new MiAccount.Response(200, "&&&START&&&" + data, "", Map.of());
        }

        @Override public MiAccount.Response request(String url, String cookie, String form, int timeoutMs)
                throws IOException {
            assert timeoutMs > 0;
            assert !url.contains(SECURITY) && !url.contains(SERVICE);
            assert (form == null) == !url.equals(DEVICES);
            if (cookie == null) cookie = "";
            assert !cookie.contains(SECURITY) && !cookie.contains(PRIVATE);
            if (!url.equals(DEVICES)) assert !cookie.contains(SERVICE);
            switch (++calls) {
                case 1:
                    assert url.startsWith(BEGIN);
                    Map<String,String> query = params(url.substring(BEGIN.length()));
                    assert "miothealth".equals(query.get("sid"));
                    assert !query.containsKey("_json") : "Browser sign-in must not redirect to a JSON response";
                    assert cookie.startsWith("deviceId=") && !cookie.contains("userId=");
                    device = cookie;
                    return json(new JSONObject().put("code", 0).put("loginUrl", LOGIN)
                            .put("lp", POLL).put("timeout", scenario == Case.EXPIRED ? 0 : 90));
                case 2:
                    assert url.equals(POLL) && device.equals(cookie) && timeoutMs <= 90_000;
                    polling.countDown();
                    if (scenario == Case.PENDING) {
                        // Deliver an approval after close() to exercise cancellation during the poll.
                        try {
                            if (!stopped.await(4, TimeUnit.SECONDS)) throw new AssertionError("poll not cancelled");
                        } catch (InterruptedException e) {
                            Thread.currentThread().interrupt();
                        }
                    }
                    if (scenario == Case.TIMEOUT) throw new SocketTimeoutException();
                    if (scenario == Case.LOGIN_FAILED) return json(new JSONObject().put("code", 70016).put("description", PRIVATE));
                    if (scenario == Case.DENY) return json(new JSONObject().put("code", 21317).put("desc", PRIVATE));
                    if (scenario == Case.HEADER) {
                        String body = new JSONObject().put("code", 0).put("location", STS).toString();
                        String pragma = "{\"nonce\":" + HEADER_NONCE + ",\"ssecurity\":\"" + SECURITY + "\"}";
                        return new MiAccount.Response(200, body, pragma,
                                Map.of("userId", "900000001", "cUserId", "synthetic-user"));
                    }
                    return json(new JSONObject().put("code", 0).put("securityStatus", 0)
                            .put("userId", 900000001).put("cUserId", "synthetic-user")
                            .put("passToken", PRIVATE).put("ssecurity", SECURITY)
                            .put("nonce", 123456789012345L).put("location", STS));
                case 3:
                    assert url.startsWith(STS + "&") && device.equals(cookie);
                    String number = scenario == Case.HEADER ? HEADER_NONCE : "123456789012345";
                    byte[] proof = digest("SHA-1").digest(("nonce=" + number + "&" + SECURITY).getBytes(UTF_8));
                    assert Base64.getEncoder().encodeToString(proof).equals(params(url.substring(STS.length()+1)).get("clientSign"));
                    if (scenario == Case.HEADER)
                        return new MiAccount.Response(302, "", "", Map.of("miothealth_serviceToken", SERVICE));
                    return new MiAccount.Response(200, "", "", scenario == Case.NO_TOKEN
                            ? Map.of() : Map.of("serviceToken", SERVICE));
                case 4:
                    assert url.equals(DEVICES) && cookie.contains("serviceToken=" + SERVICE);
                    assert cookie.contains(device) && cookie.contains("userId=900000001");
                    assert cookie.contains("cUserId=synthetic-user");
                    Map<String,String> fields = params(form);
                    assert fields.keySet().equals(Set.of("_nonce", "signature", "data", "rc4_hash__"));
                    String nonce = fields.get("_nonce");
                    byte[] payload = wire(Base64.getDecoder().decode(fields.get("data")), nonce);
                    JSONObject request = new JSONObject(new String(payload, UTF_8));
                    assert request.length() == 2 && request.getInt("page_size") == 50 && request.getInt("status") == 1;
                    if (scenario == Case.HTTP_ERROR) return new MiAccount.Response(401, PRIVATE, "", Map.of());
                    JSONObject body = scenario == Case.DEVICE_ERROR
                            ? new JSONObject().put("code", 1).put("message", PRIVATE) : devices();
                    String payloadText = scenario == Case.INVALID ? PRIVATE : body.toString();
                    String response = Base64.getEncoder().encodeToString(wire(payloadText.getBytes(UTF_8), nonce));
                    if (scenario == Case.HEADER) response = "\"" + response + "\"";
                    return new MiAccount.Response(200, response, "", Map.of());
                default:
                    throw new AssertionError("Unexpected additional request");
            }
        }
    }

    private interface Action { void run() throws IOException; }

    private static void rejected(Action action) {
        try {
            action.run();
            throw new AssertionError("Expected a rejected operation");
        } catch (IOException e) {
            for (Throwable t = e; t != null; t = t.getCause()) {
                for (String value : new String[]{PRIVATE, SERVICE, SECURITY, KEY, ADDRESS, LOGIN, POLL, STS,
                        "900000001", "synthetic-user", "ticket=fake"}) {
                    assert !t.toString().contains(value) : "Private data in an exception";
                }
            }
        }
    }

    private static String approved(Case scenario) throws IOException {
        Fake http = new Fake(scenario);
        MiAccount account = new MiAccount(http);
        try (account) {
            rejected(account::sync);
            assert http.calls == 0;
            MiAccount.Challenge challenge = account.begin();
            assert challenge.url.equals(LOGIN) && challenge.seconds == 90;
            assert !challenge.toString().contains("ticket=fake");
            account.approve(challenge);
            rejected(() -> account.approve(challenge));
            S3DeviceList.Entry item;
            try (S3DeviceList devices = account.sync()) {
                assert devices.entries().size() == 1;
                item = devices.entries().get(0);
                assert ADDRESS.equals(item.address) && item.name.contains("S3") && item.authorized();
                if (scenario == Case.ALLOW) {
                    byte[] key = item.takeKey();
                    assert key.length == 16;
                    for (int i = 0; i < key.length; i++) assert key[i] == (byte)i;
                    Arrays.fill(key, (byte)0);
                    assert !item.authorized();
                }
            }
            assert !item.authorized() && item.takeKey() == null;
            assert http.calls == 4;
        }
        rejected(account::begin);
        rejected(account::sync);
        assert http.calls == 4;
        return http.device;
    }

    private static void separateChallenges() throws IOException {
        Fake first = new Fake(Case.ALLOW), second = new Fake(Case.ALLOW);
        try (MiAccount a = new MiAccount(first); MiAccount b = new MiAccount(second)) {
            MiAccount.Challenge previous = a.begin();
            MiAccount.Challenge current = b.begin();
            rejected(() -> b.approve(previous));
            assert first.calls == 1 && second.calls == 1;
            b.approve(current);
            assert first.calls == 1 && second.calls == 3;
        }
    }

    private static void cancelled() throws Exception {
        Fake http = new Fake(Case.PENDING);
        MiAccount account = new MiAccount(http);
        MiAccount.Challenge challenge = account.begin();
        FutureTask<Void> poll = new FutureTask<>(() -> {
            rejected(() -> account.approve(challenge));
            return null;
        });
        Thread worker = new Thread(poll, "synthetic-login");
        worker.start();
        try {
            if (!http.polling.await(2, TimeUnit.SECONDS)) throw new AssertionError("Missing login request");
            account.close();
            poll.get(2, TimeUnit.SECONDS);
            assert http.stopped.getCount() == 0;
            rejected(account::sync);
            assert http.calls == 2;
        } finally {
            worker.interrupt();
            account.close();
        }
    }

    public static void main(String[] args) throws Exception {
        try (MiAccount account = new MiAccount(new Fake(Case.LOGIN_FAILED))) {
            try {
                account.approve(account.begin());
                throw new AssertionError("login denied");
            } catch (IOException error) {
                assert error.getMessage().contains("70016") && !error.getMessage().contains(PRIVATE);
            }
            rejected(() -> account.owner());
            rejected(() -> account.sync());
        }
        String first = approved(Case.ALLOW);
        separateChallenges();
        cancelled();
        Fake expired = new Fake(Case.EXPIRED);
        try (MiAccount account = new MiAccount(expired)) {
            rejected(account::begin);
            assert expired.calls == 1;
        }
        for (Case scenario : new Case[]{Case.DENY, Case.TIMEOUT, Case.NO_TOKEN, Case.HTTP_ERROR,
                Case.DEVICE_ERROR, Case.INVALID}) {
            Fake http = new Fake(scenario);
            try (MiAccount account = new MiAccount(http)) {
                MiAccount.Challenge challenge = account.begin();
                if (scenario == Case.HTTP_ERROR || scenario == Case.DEVICE_ERROR || scenario == Case.INVALID) {
                    account.approve(challenge);
                    rejected(account::sync);
                    assert http.calls == 4;
                } else {
                    rejected(() -> account.approve(challenge));
                    rejected(() -> account.approve(challenge));
                    rejected(account::sync);
                    assert http.calls == (scenario == Case.NO_TOKEN ? 3 : 2);
                }
            }
        }
        String second = approved(Case.HEADER);
        assert !first.equals(second);
    }
}

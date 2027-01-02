package com.antonvanke.switchly;

import java.io.Closeable;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;
import org.json.JSONArray;
import org.json.JSONObject;

final class S3DeviceList implements Closeable {
    private static final String WATCH = "Xiaomi Watch S3";
    private static final Pattern ADDRESS = Pattern.compile(
            "(?i)(?:[0-9a-f]{12}|[0-9a-f]{2}([: -])[0-9a-f]{2}(?:\\1[0-9a-f]{2}){4})");
    private static final Pattern MODEL = Pattern.compile("(?i)m2313w1|xmws3");
    private static final Pattern S3 = Pattern.compile(
            "(?i)(?:xiaomi|mi|小米)[ ._-]*(?:watch|手表)[ ._-]*s[ ._-]*3"
            + "(?:[ _-]*[（(]?(?:国行)?(?:蓝牙版?|标准版|bluetooth|bt)[）)]?)?"
            + "(?:[ _（(\\[-]+(?:[a-f0-9]{4}|[a-f0-9]{6}|[a-f0-9]{2}:[a-f0-9]{2})[）)\\]]?)?");
    private static final Pattern OTHER_DEVICE = Pattern.compile(
            "esim|global|international|intl|海外|国际|红米|redmi|huawei|华为|amazfit|oppo|vivo|garmin"
            + "|samsung|galaxy|applewatch|pixelwatch|band|buds|pods|手机|手环|耳机|phone|平板|tablet"
            + "|m[0-9]{4}[a-z][0-9]+|(?:watch|手表|xmw|xm|^)s(?!3$)[0-9]+"
            + "|(?:xm[bw]|rmw|rmb|watch|手表)[0-9]+|s3(?:pro|ultra|plus|active|sport)");

    static final class Entry {
        final String address, name;
        private byte[] key;

        private Entry(String address, String name, byte[] key) {
            this.address = address;
            this.name = name;
            this.key = key;
        }

        synchronized boolean authorized() { return key != null; }

        // Ownership passes to the caller, which clears it after the connection attempt.
        synchronized byte[] takeKey() {
            byte[] result = key;
            key = null;
            return result;
        }

        private synchronized void clear() {
            if (key != null) Arrays.fill(key, (byte) 0);
            key = null;
        }
    }

    private final List<Entry> devices;

    private S3DeviceList(List<Entry> devices) {
        this.devices = Collections.unmodifiableList(devices);
    }

    List<Entry> entries() { return devices; }

    static S3DeviceList empty() { return new S3DeviceList(Collections.emptyList()); }

    // Each saved row contains the display name, full address and raw device authorization.
    // The vault owns and wipes the destination buffer. Taking a key remains a separate action.
    void writeAuthorized(ByteBuffer target) throws IOException {
        int start = target.position(), count = 0;
        target.putShort((short) 0);
        for (Entry entry : devices) {
            synchronized (entry) {
                if (entry.key == null) continue;
                target.put((byte) entry.name.length());
                for (int i = 0; i < entry.name.length(); i++) target.putChar(entry.name.charAt(i));
                for (int i = 0; i < 17; i++) target.put((byte) entry.address.charAt(i));
                target.put(entry.key);
                count++;
            }
        }
        if (count == 0) throw new IOException("没有可保存的手表授权");
        target.putShort(start, (short) count);
    }

    static S3DeviceList readAuthorized(ByteBuffer source) throws IOException {
        List<Entry> restored = new ArrayList<>();
        Set<String> addresses = new HashSet<>();
        try {
            int count = source.getShort() & 0xffff;
            if (count == 0) throw new IOException();
            for (int i = 0; i < count; i++) {
                int length = source.get() & 255;
                if (length == 0 || length > 48 || source.remaining() < length * 2 + 33) throw new IOException();
                StringBuilder name = new StringBuilder(length);
                for (int j = 0; j < length; j++) name.append(source.getChar());
                StringBuilder mac = new StringBuilder(17);
                for (int j = 0; j < 17; j++) mac.append((char) (source.get() & 255));
                String address = mac.toString();
                if (!S3.matcher(name).matches() || !address.equals(normalize(address))
                        || !addresses.add(address)) throw new IOException();
                byte[] key = new byte[16];
                source.get(key);
                restored.add(new Entry(address, name.toString(), key));
            }
            if (source.hasRemaining()) throw new IOException();
            return new S3DeviceList(restored);
        } catch (IOException | RuntimeException damaged) {
            for (Entry entry : restored) entry.clear();
            throw new IOException("本机手表授权已损坏，请清除后重新同步");
        }
    }

    static S3DeviceList parse(JSONObject response) throws IOException {
        if (response == null || (response.has("code") && !"0".equals(response.optString("code"))))
            throw new IOException("读取小米设备列表失败");
        JSONObject result = response.optJSONObject("result");
        if (result != null && result.has("list") && result.isNull("list"))
            return empty();
        JSONArray rows = result == null ? null : result.optJSONArray("list");
        if (rows == null) throw new IOException("小米账号未返回设备列表");

        Map<String, JSONObject> byAddress = new LinkedHashMap<>();
        Map<String, String> owners = new HashMap<>();
        Set<String> conflicts = new HashSet<>();
        for (int i = 0; i < rows.length(); i++) {
            JSONObject row = rows.optJSONObject(i);
            if (row == null || (row.has("status") && !"1".equals(row.optString("status")))) continue;
            JSONObject detail = row.optJSONObject("detail");
            if (detail == null) continue;
            String address = normalize(text(detail, "mac"));
            if (address == null) continue;
            if ((!row.isNull("name") && !(row.opt("name") instanceof String))
                    || (!row.isNull("model") && !(row.opt("model") instanceof String)))
                conflicts.add(address);

            // Match the whole address, even for non-watch rows with conflicting metadata.
            String id = identifier(row);
            if (!id.isEmpty()) {
                String known = owners.putIfAbsent(id, address);
                if (known != null && !known.equals(address)) {
                    conflicts.add(known);
                    conflicts.add(address);
                }
            }
            JSONObject previous = byAddress.putIfAbsent(address, row);
            if (previous != null && !sameRecord(previous, row)) conflicts.add(address);
        }

        List<Entry> devices = new ArrayList<>();
        for (Map.Entry<String, JSONObject> candidate : byAddress.entrySet()) {
            if (conflicts.contains(candidate.getKey())) continue;
            JSONObject row = candidate.getValue();
            String name = clean(text(row, "name"));
            String model = clean(text(row, "model"));
            boolean named = S3.matcher(name).matches();
            boolean nameIdentifies = named || MODEL.matcher(name).matches();
            boolean modelIdentifies = MODEL.matcher(model).matches() || S3.matcher(model).matches();
            if (!nameIdentifies && !modelIdentifies) continue;
            if (!modelIdentifies && otherDevice(model)) continue;
            if (!nameIdentifies && otherDevice(name)) continue;
            String value = text(row.optJSONObject("detail"), "encrypt_key");
            String label = named && name.length() <= 48 ? name : WATCH;
            devices.add(new Entry(candidate.getKey(), label, S3Auth.parseKey(value)));
        }
        return new S3DeviceList(devices);
    }

    private static boolean sameRecord(JSONObject a, JSONObject b) {
        JSONObject left = a.optJSONObject("detail"), right = b.optJSONObject("detail");
        return identifier(a).equals(identifier(b))
                && text(a, "model").equalsIgnoreCase(text(b, "model"))
                && clean(text(a, "name")).equalsIgnoreCase(clean(text(b, "name")))
                && text(left, "sn").equals(text(right, "sn"))
                && text(left, "encrypt_key").equalsIgnoreCase(text(right, "encrypt_key"));
    }

    private static String text(JSONObject object, String key) {
        Object value = object.opt(key);
        return value instanceof String ? (String) value : "";
    }

    private static String identifier(JSONObject row) {
        Object id = row.opt("identifier");
        return id instanceof Number ? id.toString() : text(row, "identifier").trim();
    }

    private static String clean(String value) {
        return value.replaceAll("[\\p{C}\\p{Z}\\s]+", " ").trim();
    }

    private static boolean otherDevice(String value) {
        return OTHER_DEVICE.matcher(value.toLowerCase(Locale.ROOT).replaceAll("[ ._-]+", "")).find();
    }

    private static String normalize(String value) {
        String mac = value.trim();
        if (!ADDRESS.matcher(mac).matches()) return null;
        String hex = mac.replace(":", "").replace("-", "").replace(" ", "").toUpperCase(Locale.ROOT);
        if (hex.equals("000000000000") || hex.equals("FFFFFFFFFFFF") || hex.equals("020000000000")) return null;
        StringBuilder address = new StringBuilder(17);
        for (int i = 0; i < hex.length(); i += 2) {
            if (i > 0) address.append(':');
            address.append(hex, i, i + 2);
        }
        return address.toString();
    }

    @Override public void close() {
        for (Entry entry : devices) entry.clear();
    }
}

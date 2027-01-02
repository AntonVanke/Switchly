package com.antonvanke.switchly;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.List;
import org.json.JSONArray;
import org.json.JSONObject;

public final class S3DeviceListTest {
    private static final String MAC = "02:12:AB:34:CD:56";
    private static final String NAME = "Xiaomi Watch S3";

    private static JSONObject row(String address, String name, String model, int sample) {
        JSONObject detail = new JSONObject().put("mac", address);
        if (sample >= 0) detail.put("encrypt_key", Integer.toHexString(sample).repeat(32));
        return new JSONObject().put("name", name).put("model", model).put("status", 1).put("detail", detail);
    }

    private static S3DeviceList list(Object... records) throws IOException {
        JSONArray rows = new JSONArray();
        for (Object record : records) rows.put(record);
        return S3DeviceList.parse(new JSONObject().put("code", 0).put("result", new JSONObject().put("list", rows)));
    }

    private static void accepted(String name, String model) throws IOException {
        try (S3DeviceList result = list(row(MAC, name, model, 10))) {
            assert result.entries().size() == 1;
            S3DeviceList.Entry entry = result.entries().get(0);
            assert entry.address.equals(MAC) && entry.authorized();
            assert !entry.name.isEmpty() && entry.name.length() <= 48;
            assert entry.name.chars().noneMatch(c -> Character.isISOControl(c) || Character.getType(c) == Character.FORMAT);
        }
    }

    private static void rejected(String name, String model) throws IOException {
        try (S3DeviceList result = list(row(MAC, name, model, 10))) {
            assert result.entries().isEmpty();
        }
    }

    private static void identification() throws IOException {
        accepted(NAME, "M2313W1");
        accepted(" Xiaomi \t WaTch\u00a0S 3_cd56 ", "xMwS3");
        accepted("小米手表 S3 蓝牙版", null);
        accepted("小米 Watch S3（CD56）", "");
        accepted("MiWatchS3 (CD:56)", null);
        accepted("Xiaomi Watch S3 - CDEF01", "xiaomi.wear.xms3");
        accepted("Xiaomi Watch S3\u202e  ", "unverified.internal.id");
        accepted("Xiaomi Watch S3", "xiaomi.wear.xms3");
        accepted("S3", "M2313W1");
        accepted("M2313W1", "");
        accepted("", "XmWs3");
        accepted(null, "M2313W1");
        for (String alias : new String[]{"通勤表", "我\u0000的表\u202e", "腕表".repeat(150)}) {
            try (S3DeviceList result = list(row(MAC, alias, "m2313w1", 1))) {
                assert result.entries().get(0).name.equals(NAME);
            }
        }
        for (String bad : new String[]{"M2311W1", "M2323W1", "M2345B1", "xmws4", "xiaomi.wear.xms4",
                "Xiaomi Watch S3 eSIM", "小米手表 S3 国际版", "Mi Watch S3 Global", "Xiaomi Watch S3 Pro",
                "REDMI Watch S3", "小米手环 9", "Xiaomi Smart Band 9", "Xiaomi Buds 3", "Xiaomi Watch S30",
                "xiaomi.wear.xmb9", "Apple Watch", "Samsung Galaxy Watch S3", "Xiaomi Watch 3"}) {
            rejected(bad, "M2313W1");
            rejected(NAME, bad);
        }
        rejected("通勤表", "xiaomi.wear.xms3");
        rejected("Watch S3", "");
        rejected(null, null);
        rejected("Galaxy S3", "unknown");
        rejected("Xiaomi Watch S3 Ultra", null);
    }

    private static void addresses() throws IOException {
        for (String valid : new String[]{MAC, " 0212aB34CD56 ", "02-12-ab-34-cd-56", "02 12 ab 34 cd 56"}) {
            try (S3DeviceList result = list(row(valid, NAME, "M2313W1", 10))) {
                assert result.entries().get(0).address.equals(MAC);
            }
        }
        for (String invalid : new String[]{null, "", "02::12:AB:34:CD:56", "0212AB34CD5", "0212AB34CD560",
                "02:12:AB:34:CD:5G", "02:12-AB:34:CD:56", "02:00:00:00:00:00", "000000000000",
                "ff-ff-ff-ff-ff-ff", "123456789", "spoof" + MAC}) {
            try (S3DeviceList result = list(row(invalid, NAME, "M2313W1", 1))) {
                assert result.entries().isEmpty();
            }
        }
    }

    private static void duplicates() throws IOException {
        JSONObject first = row(MAC, NAME, "xmws3", 1).put("identifier", "one");
        String second = "02:FE:AB:34:CD:56";
        JSONObject valid = row(second, NAME, "xmws3", 2).put("identifier", "two");
        try (S3DeviceList result = list(first, first, valid)) {
            assert result.entries().size() == 2;
            assert result.entries().get(0).address.equals(MAC);
            assert result.entries().get(1).address.equals(second);
        }
        for (JSONObject conflict : new JSONObject[]{
                row("0212ab34cd56", NAME, "xmws3", 2).put("identifier", "one"),
                row(MAC, NAME, "xmws3", 1).put("identifier", "other"),
                row(MAC, "Xiaomi Watch S4", "xmws4", 1).put("identifier", "one"),
                row("02-12-AB-34-CD-56", NAME, "xmws3", -1).put("identifier", "one")}) {
            for (boolean reverse : new boolean[]{true, false}) {
                try (S3DeviceList result = list(reverse ? first : conflict, valid, reverse ? conflict : first, first)) {
                    assert result.entries().size() == 1;
                    assert result.entries().get(0).address.equals(second);
                }
            }
        }
        try (S3DeviceList result = list(first, valid.put("identifier", "one"))) {
            assert result.entries().isEmpty();
        }
        try (S3DeviceList result = list(first.put("identifier", 123), valid.put("identifier", "123"))) {
            assert result.entries().isEmpty();
        }
    }

    private static void lifecycle() throws IOException {
        JSONObject bad = row("02:33:00:FF:FF:FF", NAME, null, -1);
        bad.optJSONObject("detail").put("encrypt_key", "invalid").put("beaconkey", "7".repeat(32));
        S3DeviceList result = list(row(MAC, NAME, null, 10), row("02:22:00:FF:FF:FF", NAME, null, 2),
                bad, row("02:44:00:FF:FF:FF", NAME, null, -1));
        List<S3DeviceList.Entry> entries = result.entries();
        assert entries.size() == 4 && entries.get(0).authorized() && entries.get(1).authorized();
        assert !entries.get(2).authorized() && entries.get(2).takeKey() == null && !entries.get(3).authorized();
        try {
            entries.clear();
            throw new AssertionError();
        } catch (UnsupportedOperationException expected) {}
        byte[] owned = entries.get(0).takeKey();
        try {
            assert owned.length == 16 && !entries.get(0).authorized() && entries.get(0).takeKey() == null;
            result.close();
            result.close();
            for (S3DeviceList.Entry entry : entries) assert !entry.authorized() && entry.takeKey() == null;
            for (byte part : owned) assert part == (byte) 0xaa;
        } finally {
            Arrays.fill(owned, (byte) 0);
            result.close();
        }
    }

    private static void invalidResponses() throws IOException {
        try (S3DeviceList result = list(null, 4, "malformed", new JSONObject(),
                row(MAC, NAME, null, 1).put("status", 0), row(MAC, NAME, "xmws3", 1).put("status", 2),
                row(MAC, NAME, null, 1).put("model", new JSONObject()))) {
            assert result.entries().isEmpty();
        }
        try (S3DeviceList empty = S3DeviceList.parse(new JSONObject().put("code", 0)
                .put("result", new JSONObject().put("list", JSONObject.NULL)))) {
            assert empty.entries().isEmpty();
        }
        for (JSONObject bad : new JSONObject[]{null, new JSONObject(), new JSONObject().put("result", new JSONObject()),
                new JSONObject().put("code", 7).put("result", new JSONObject().put("list", new JSONArray()))}) {
            try (S3DeviceList result = S3DeviceList.parse(bad)) {
                throw new AssertionError(result.entries().size());
            } catch (IOException expected) {}
        }
    }

    private static void snapshots() throws IOException {
        ByteBuffer bytes = ByteBuffer.allocate(512);
        try (S3DeviceList source = list(row(MAC, NAME, "xmws3", 1),
                row("02:19:11:22:33:44", NAME, "xmws3", -1),
                row("02:12:AA:BB:CC:DD", "通勤表", "M2313W1", 2))) {
            source.writeAuthorized(bytes);
            bytes.flip();
            int size = bytes.remaining();
            try (S3DeviceList copy = S3DeviceList.readAuthorized(bytes.duplicate())) {
                assert copy.entries().size() == 2 && copy.entries().get(0).address.equals(MAC);
                assert copy.entries().get(1).address.equals("02:12:AA:BB:CC:DD");
                byte[] owned = copy.entries().get(1).takeKey();
                try {
                    assert owned.length == 16;
                    for (byte b : owned) assert b == 0x22;
                    assert source.entries().get(2).authorized();
                } finally {
                    Arrays.fill(owned, (byte) 0);
                }
            }
            for (int length : new int[]{0, 1, size - 1, size + 1}) {
                try (S3DeviceList copy = S3DeviceList.readAuthorized(bytes.duplicate().limit(length))) {
                    throw new AssertionError(copy.entries().size());
                } catch (IOException expected) {}
            }
            assert source.entries().get(0).authorized();
        } finally {
            Arrays.fill(bytes.array(), (byte) 0);
        }
    }

    public static void main(String[] args) throws IOException {
        if (!S3DeviceListTest.class.desiredAssertionStatus()) throw new AssertionError("Enable -ea");
        identification();
        addresses();
        duplicates();
        lifecycle();
        invalidResponses();
        snapshots();
        System.out.println("S3DeviceList tests passed");
    }
}

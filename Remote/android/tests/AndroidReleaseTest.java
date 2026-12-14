package com.antonvanke.switchly;

public final class AndroidReleaseTest {
    public static void main(String[] args) throws Exception {
        String base = AndroidRelease.RELEASES;
        AndroidRelease stable = AndroidRelease.fromRedirect(base + "/tag/v0.25.10");
        assert stable.version.equals("0.25.10");
        assert stable.download.equals(base + "/download/v0.25.10/Switchly.apk");
        assert stable.newerThan("0.9.0") && stable.newerThan("0.25.9");
        assert !stable.newerThan("0.25.10") && !stable.newerThan("1.0.0");
        assert AndroidRelease.fromRedirect("https://example.org/" + base + "/tag/v0.26.0") == null;
        for (String bad : new String[]{"", "0.26", "v1.0.0", "1.0.0-beta", "1.0.0?raw", "1.0.0/other", "1.01.3", "9999999999.0.0"}) {
            assert AndroidRelease.fromRedirect(base + "/tag/v" + bad) == null;
        }
        for (String bad : new String[]{null, "", "switchly.invalid", "http://relay.invalid", "user@host", "host/q", "host:65536"}) {
            assert UpdateMirror.fromHost(bad) == null;
        }
        UpdateMirror relay = UpdateMirror.fromHost("relay.invalid:9443");
        assert relay.root.equals("https://relay.invalid:9443/updates/");
        int[] calls = new int[]{0, 0};
        assert UpdateMirror.preferGitHub(relay, () -> ++calls[0], () -> ++calls[1]) == 1;
        assert calls[1] == 0;
        assert UpdateMirror.preferGitHub(relay, () -> { throw new java.net.SocketTimeoutException(); }, () -> ++calls[1]) == 1;
        assert calls[1] == 1;
        try {
            UpdateMirror.preferGitHub(null, () -> { throw new java.io.IOException(); }, () -> ++calls[1]);
            throw new AssertionError("Missing relay");
        } catch (java.io.IOException expected) { assert calls[1] == 1; }
        Thread.currentThread().interrupt();
        try {
            UpdateMirror.preferGitHub(relay, () -> { throw new java.io.IOException(); }, () -> ++calls[1]);
            throw new AssertionError("Interrupted");
        } catch (java.io.IOException expected) { assert calls[1] == 1; }
        finally { Thread.interrupted(); }
        if (args.length == 1) System.out.println("GitHub release: " + AndroidRelease.check(args[0]).version);
    }
}

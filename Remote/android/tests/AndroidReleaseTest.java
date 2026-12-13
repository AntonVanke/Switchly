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
        if (args.length == 1) System.out.println("GitHub release: " + AndroidRelease.check(args[0]).version);
    }
}

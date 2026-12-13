package com.antonvanke.switchly;

public final class PairingTest {
    public static void main(String[] args) {
        String key = "ab".repeat(32);
        String fragment = "/#pair=" + key;
        Pairing def = Pairing.parse("https://Relay.Example:443" + fragment);
        assert def.host.equals("relay.example") && def.key.equals(key);
        assert Pairing.parse("https://relay.example:8443" + fragment).host.equals("relay.example:8443");
        for (String invalid : new String[]{
                "http://relay.example", "file:///etc", "javascript:alert(1)", "intent://scan",
                "https://user@relay.example", "https://relay.example:0", "https://relay.example:65536",
                "https://relay.example/other", "https://relay.example?q=1", "https://relay.example#fragment",
                "https://relay.example\\@evil.example", "https://relay.example%2fevil", "https://relay..example",
                "https://.example", "https://relay.example.", "https://-relay.example"}) {
            assert Pairing.parse(invalid + fragment) == null : invalid;
        }
        String link = "https://relay.example" + fragment;
        assert Pairing.parse(link + "x") == null;
        assert Pairing.parse(link.substring(0, link.length()-1)) == null;
        assert Pairing.parse(key) == null;
    }
}

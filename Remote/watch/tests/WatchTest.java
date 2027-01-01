package com.antonvanke.switchly.watch;

import java.math.BigInteger;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.MessageDigest;
import java.security.interfaces.ECPublicKey;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.ECPoint;
import java.security.spec.ECPublicKeySpec;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import javax.crypto.Cipher;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import org.json.JSONArray;
import org.json.JSONObject;
import static com.antonvanke.switchly.watch.WatchState.obj;

public final class WatchTest {
    private interface Action { void run() throws Exception; }

    private static void rejects(Action invalid) throws Exception {
        try { invalid.run(); throw new AssertionError("Invalid input accepted"); }
        catch (GeneralSecurityException | IllegalArgumentException expected) {}
    }

    private static byte[] data(int tag, byte[]... parts) {
        ByteBuffer buf = ByteBuffer.allocate(512);
        if (tag >= 0) buf.put((byte)tag);
        for (byte[] bytes : parts) buf.put(bytes);
        return Arrays.copyOf(buf.array(),buf.position());
    }

    private static byte[] mac(byte[] key, int tag, byte[]... parts) throws Exception {
        Mac hmac = Mac.getInstance("HmacSHA256");
        hmac.init(new SecretKeySpec(key,"HmacSHA256"));
        return hmac.doFinal(data(tag,parts));
    }

    private static byte[] aes(byte[] key, int op, long n, byte[] bytes) throws Exception {
        Cipher aes = Cipher.getInstance("AES/GCM/NoPadding");
        aes.init(op,new SecretKeySpec(key,"AES"),new GCMParameterSpec(128, ByteBuffer.allocate(12).putInt(0).putLong(n).array()));
        return aes.doFinal(bytes);
    }

    private static void pair() throws Exception {
        WatchWire.Pairing watch = new WatchWire.Pairing();
        assert watch.code.matches("[0-9]{8}");
        byte[] info = ("switchly.watch.v1/"+watch.code).getBytes(StandardCharsets.UTF_8);
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        assert WatchWire.hex(sha.digest(info)).equals(watch.channel());
        KeyPairGenerator gen = KeyPairGenerator.getInstance("EC");
        gen.initialize(new ECGenParameterSpec("secp256r1"));
        KeyPair mac = gen.generateKeyPair();
        byte[] der = mac.getPublic().getEncoded();
        byte[] macPoint = Arrays.copyOfRange(der,der.length-65,der.length);
        byte[] salt = WatchWire.randomBytes();
        byte[] hello = data(0x11,sha.digest(data(-1,macPoint,salt)));
        byte[] response = watch.receive(hello);
        assert response.length == 66 && response[0] == 0x12 && response[1] == 4;
        assert watch.check().isEmpty();
        assert watch.receive(data(0x13,macPoint,salt)) == null;
        rejects(watch::confirmedKey);
        byte[] point = Arrays.copyOfRange(response,1,66);
        KeyAgreement agree = KeyAgreement.getInstance("ECDH");
        agree.init(mac.getPrivate());
        ECPoint p = new ECPoint(new BigInteger(1,point,1,32),new BigInteger(1,point,33,32));
        agree.doPhase(KeyFactory.getInstance("EC").generatePublic(new ECPublicKeySpec(p,((ECPublicKey)mac.getPublic()).getParams())),true);
        byte[] key = mac(mac(salt,-1,agree.generateSecret()),-1,info,macPoint,point,new byte[]{1});
        long sas = Integer.toUnsignedLong(ByteBuffer.wrap(mac(key,0x21)).getInt()) % 1000000;
        assert watch.check().equals(String.format(Locale.ROOT,"%06d",sas));
        assert !watch.confirmed();
        watch.receive(data(0x14,mac(key,0x22)));
        assert Arrays.equals(watch.confirmedKey(),key);
        rejects(() -> watch.receive(data(0x14,mac(key,0x22))));
        WatchWire.Pairing incomplete = new WatchWire.Pairing();
        incomplete.receive(hello);
        salt[0] ^= 1;
        rejects(() -> incomplete.receive(data(0x13,macPoint,salt)));
        rejects(incomplete::confirmedKey);
        WatchWire.Pairing denied = new WatchWire.Pairing();
        denied.receive(hello);
        salt[0] ^= 1;
        denied.receive(data(0x13,macPoint,salt));
        rejects(() -> denied.receive(data(0x14,new byte[32])));
        rejects(denied::confirmedKey);
    }

    private static void session() throws Exception {
        byte[] key=WatchWire.randomBytes(), challenge=WatchWire.randomBytes();
        WatchWire watch = new WatchWire(key);
        assert watch.channel().equals(WatchWire.hex(mac(key,0)));
        byte[] bad = new byte[65];
        bad[0] = 1;
        rejects(() -> watch.authenticate(bad));
        byte[] hello=data(1,challenge,mac(key,1,challenge));
        byte[] reply=watch.authenticate(hello);
        rejects(() -> watch.authenticate(hello));
        byte[] nonce=Arrays.copyOfRange(reply,1,33);
        assert Arrays.equals(reply,data(2,nonce,mac(key,2,challenge,nonce)));
        byte[] clear="回答 1🌿\n第二行".getBytes(StandardCharsets.UTF_8);
        byte[] out=mac(key,3,challenge,nonce), in=mac(key,4,challenge,nonce);
        for (int n=1;n<=5;n++) {
            assert Arrays.equals(aes(out,Cipher.DECRYPT_MODE,n,watch.seal(clear)),clear);
            byte[] frame=aes(in,Cipher.ENCRYPT_MODE,n,clear);
            assert Arrays.equals(watch.open(frame),clear);
            rejects(() -> watch.open(frame));
        }
    }

    private static void state() throws Exception {
        assert WatchState.relay("https://Example.com:443/").equals("example.com:443");
        for (String input : new String[]{"https://a.test/path","a.test@other.test","a.test:0","http://a.test","a.test?key=123","a.test#pair=123"})
            rejects(() -> WatchState.relay(input));
        JSONObject params = obj("threadId","a","requestId","r");
        JSONObject ticket = WatchState.ticket("answer",params);
        assert !params.has("clientAnswerId");
        assert WatchState.outstanding(ticket);
        assert "unknown".equals(WatchState.settle(ticket,null,"offline",true).optString("state"));
        assert "unknown".equals(WatchState.settle(ticket,obj("threadId","a","requestId","q"),"",false).optString("state"));
        assert "ok".equals(WatchState.settle(ticket,params,"",false).optString("state"));
        assert "failed".equals(WatchState.settle(ticket,obj("failed","拒绝"),"",false).optString("state"));
        JSONObject enqueue = WatchState.ticket("enqueue",params);
        assert WatchState.outstanding(WatchState.settle(enqueue,params,"",false));
        assert "ok".equals(WatchState.settle(enqueue,obj("threadId","a","queued","q"),"",false).optString("state"));
        JSONObject recovered = new JSONObject(ticket.toString());
        assert recovered.optJSONObject("params").optString("clientAnswerId").equals(
                ticket.optJSONObject("params").optString("clientAnswerId"));
        assert WatchState.outstanding(WatchState.settle(recovered,obj("threadId","other","requestId","r"),"",false));
        assert WatchState.outstanding(WatchState.settle(recovered,obj("pending",true),"",false));
        JSONObject msg = WatchState.ticket("send",obj("threadId","a","text","一二三🌿\n第二行"));
        assert WatchState.outstanding(WatchState.settle(msg,obj("unknown",true),"",false));
        assert "failed".equals(WatchState.settle(msg,obj("occupied",true),"",false).optString("state"));
        assert "ok".equals(WatchState.settle(msg,obj("threadId","a"),"",false).optString("state"));
        rejects(() -> WatchState.ticket("removeAccount",params));
        WatchState.Alerts alerts = new WatchState.Alerts();
        List<String> events = new ArrayList<>();
        for (String state : new String[]{"idle","running","waiting","waiting","running","idle","idle"}) {
            JSONObject item = obj("state",state,"id","a");
            alerts.update(obj("threads",new JSONArray().put(item)),(id,phase) -> events.add(phase));
        }
        assert events.equals(List.of("clear","waiting","clear","idle")) : events;
        events.clear();
        JSONObject alert = obj("threadId","a","threads",new JSONArray().put(obj("id","a","state","waiting")),
                "history",obj("state","approval"),"accounts",new JSONArray().put(obj("current",true,
                        "quotas",obj("5h",obj("remaining",0)))));
        alerts.update(alert,(id,phase) -> events.add(phase));
        alerts.update(alert,(id,phase) -> events.add(phase));
        assert events.equals(List.of("approval","exhausted")) : events;
    }

    public static void main(String[] args) throws Exception {
        pair(); session(); state();
        System.out.println("Watch pairing, wire, receipt and alert checks passed");
    }
}

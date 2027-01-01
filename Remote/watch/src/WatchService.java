package com.antonvanke.switchly.watch;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ServiceInfo;
import android.net.Uri;
import android.os.Build;
import android.os.IBinder;

public final class WatchService extends Service {
    private static final String LIVE = "connection", STOP = "stop";
    private static final int ONGOING = 71;
    private enum Alert {
        waiting("有问题等待回答",0,100,110,100),
        approval("需要在 Mac 审批",0,100,110,100),
        idle("任务已完成",0,90),
        failed("任务执行失败",0,460),
        paused("任务已暂停",0,360,100,90,90,90),
        exhausted("账号额度已用完",0,360,100,90,90,90);

        final String text;
        final long[] vibration;
        Alert(String text, long... vibration) { this.text=text; this.vibration=vibration; }
    }

    private static SharedPreferences preferences(Context app) {
        return app.getSharedPreferences("alerts",MODE_PRIVATE);
    }

    static boolean enabled(Context app) {
        return preferences(app).getBoolean("enabled",false) && app.getSystemService(NotificationManager.class).areNotificationsEnabled();
    }

    static boolean enable(Context app, boolean enabled) {
        NotificationManager manager = app.getSystemService(NotificationManager.class);
        Intent service = new Intent(app,WatchService.class);
        if (enabled && manager.areNotificationsEnabled()) {
            try {
                app.startForegroundService(service);
                preferences(app).edit().putBoolean("enabled",true).apply();
                return true;
            } catch (IllegalStateException | SecurityException unavailable) { enabled = false; }
        }
        preferences(app).edit().clear().apply();
        app.stopService(service);
        manager.cancelAll();
        return false;
    }

    static PendingIntent open(Context app, String id, boolean face) {
        Intent intent = new Intent(app,WatchActivity.class).setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        if (face) intent.putExtra("face",true).setData(Uri.parse("switchly:face"));
        if (id != null && !id.isEmpty()) intent.putExtra("task",id).setData(Uri.fromParts("switchly-task",id,null));
        return PendingIntent.getActivity(app,0,intent,PendingIntent.FLAG_UPDATE_CURRENT|PendingIntent.FLAG_IMMUTABLE);
    }

    static void alert(Context app, String id, String phase) {
        NotificationManager manager=app.getSystemService(NotificationManager.class);
        if ("clear".equals(phase)) { manager.cancel(id,1); return; }
        if (!enabled(app)) return;
        Alert alert = Alert.valueOf(phase);
        Notification message = new Notification.Builder(app,phase)
                .setSmallIcon(R.drawable.notice).setContentTitle("Switchly").setContentText(alert.text)
                .setContentIntent(open(app,id,false)).setAutoCancel(true)
                .setCategory(Notification.CATEGORY_MESSAGE).setVisibility(Notification.VISIBILITY_PRIVATE)
                .setLocalOnly(true).build();
        manager.notify(id,1,message);
    }

    @Override public void onCreate() {
        super.onCreate();
        NotificationManager manager = getSystemService(NotificationManager.class);
        manager.createNotificationChannel(new NotificationChannel(LIVE,"后台连接",NotificationManager.IMPORTANCE_LOW));
        for (Alert alert : Alert.values()) {
            NotificationChannel channel = new NotificationChannel(alert.name(),alert.text,NotificationManager.IMPORTANCE_HIGH);
            channel.setSound(null,null);
            channel.setVibrationPattern(alert.vibration);
            channel.enableVibration(true);
            manager.createNotificationChannel(channel);
        }
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if ((intent != null && STOP.equals(intent.getAction())) || !enabled(this)) {
            enable(this,false);
            stopForeground(STOP_FOREGROUND_REMOVE);
            return START_NOT_STICKY;
        }
        PendingIntent stop = PendingIntent.getService(this,0,new Intent(this,WatchService.class).setAction(STOP),PendingIntent.FLAG_IMMUTABLE);
        Notification message = new Notification.Builder(this,LIVE).setSmallIcon(R.drawable.notice)
                .setContentTitle("Switchly").setContentText("正在接收任务提醒")
                .setContentIntent(open(this,null,false)).setOngoing(true).setOnlyAlertOnce(true).setLocalOnly(true)
                .setCategory(Notification.CATEGORY_SERVICE).addAction(new Notification.Action.Builder(null,"停止",stop).build()).build();
        try {
            if (Build.VERSION.SDK_INT >= 34) startForeground(ONGOING,message,ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING);
            else startForeground(ONGOING,message);
        } catch (IllegalStateException | SecurityException unavailable) {
            enable(this,false);
            return START_NOT_STICKY;
        }
        WatchClient client = WatchClient.get(this);
        if (!client.paired) { enable(this,false); return START_NOT_STICKY; }
        client.serviceRunning(true);
        return START_STICKY;
    }

    @Override public void onDestroy() {
        WatchClient.get(this).serviceRunning(false);
        super.onDestroy();
    }

    @Override public IBinder onBind(Intent intent) { return null; }
}

package com.antonvanke.switchly;

import android.Manifest;
import android.app.Activity;
import android.app.NotificationManager;
import android.os.Handler;
import android.os.Looper;
import android.webkit.WebMessage;
import android.webkit.WebMessagePort;
import android.app.AlertDialog;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.database.ContentObserver;
import android.graphics.Insets;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebSettings;
import android.webkit.WebStorage;
import android.webkit.WebView;
import android.widget.FrameLayout;
import android.widget.Toast;
import android.window.OnBackInvokedDispatcher;
import java.util.ArrayList;

public final class MainActivity extends Activity {
    private static final int SCAN = 1, FILES = 2, INITIAL_CAMERA = 3, NOTIFICATIONS = 4, RELINK = 5;
    private final Handler background = new Handler(Looper.getMainLooper());
    private final ContentObserver animationScale = new ContentObserver(background) {
        @Override public void onChange(boolean selfChange) { syncMotion(); }
    };
    private WebMessagePort events;
    private S3Bridge s3;
    private final S3Installer installer = new S3Installer(this);
    private ImageExport export;
    private String openThread, openHandoff;
    private boolean resumed;
    private final Runnable keepAlive = new Runnable() {
        public void run() {
            if (isDestroyed() || resumed) return;
            if (!TaskService.enabled(MainActivity.this)) {
                s3.pause();
                page.onPause();
                return;
            }
            page.evaluateJavascript("window.dispatchEvent(new Event('switchly:heartbeat'))", null);
            background.postDelayed(this, 16000);
        }
    };
    private UpdateCheck updates;
    private WebView page;
    private int pageDensity;
    private final Runnable rebuildForDensity = () -> {
        if (!isFinishing() && !isDestroyed() && pageDensity != getResources().getConfiguration().densityDpi) {
            recreate();
        }
    };
    PhonePhotos photos;
    private Boolean pageDark;
    private ValueCallback<Uri[]> files;
    private final ConnectivityManager.NetworkCallback network = new ConnectivityManager.NetworkCallback() {
        @Override public void onAvailable(Network n) { runOnUiThread(MainActivity.this::resumeConnection); }
    };

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        FrameLayout root = new FrameLayout(this);
        if (Build.VERSION.SDK_INT >= 30) {
            getWindow().setDecorFitsSystemWindows(false);
            root.setOnApplyWindowInsetsListener((view, insets) -> {
                Insets edge = insets.getInsets(WindowInsets.Type.systemBars()
                        | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
                view.setPadding(edge.left, edge.top, edge.right, edge.bottom);
                return WindowInsets.CONSUMED;
            });
        }
        pageDensity = getResources().getConfiguration().densityDpi;
        page = new WebView(this);
        photos = new PhonePhotos(this,page);
        page.setSaveEnabled(false);
        page.setImportantForAutofill(WebView.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        WebSettings settings = page.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(false);
        settings.setAllowContentAccess(false);
        settings.setGeolocationEnabled(false);
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        settings.setUserAgentString(settings.getUserAgentString() + " SwitchlyAndroid/" + BuildInfo.VERSION);
        page.setWebChromeClient(new WebChromeClient() {
            @Override public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback, FileChooserParams params) {
                selectFiles(callback, params);
                return true;
            }
        });
        root.addView(page);
        setContentView(root);
        if (Build.VERSION.SDK_INT >= 33) {
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                    OnBackInvokedDispatcher.PRIORITY_DEFAULT, this::back);
        }
        updates = new UpdateCheck(this);
        s3 = new S3Bridge(this);
        openThread = getIntent().getStringExtra("task");
        openHandoff = getIntent().getStringExtra("handoff");
        open(getPreferences(MODE_PRIVATE).getString("relay", "switchly.invalid"), "");
        if (!getPreferences(MODE_PRIVATE).getBoolean("cameraRequested", false)) {
            getPreferences(MODE_PRIVATE).edit().putBoolean("cameraRequested", true).apply();
            if (hasCamera() && !canScan()) requestPermissions(new String[]{Manifest.permission.CAMERA}, INITIAL_CAMERA);
        }
    }

    void updateBars(Boolean preference) {
        pageDark = preference;
        int mode = getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK;
        boolean dark = preference != null ? preference : mode == Configuration.UI_MODE_NIGHT_YES;
        int color = dark ? 0xff191a1b : 0xffffffff;
        View decor = getWindow().getDecorView();
        decor.setBackgroundColor(color);
        page.setBackgroundColor(color);
        if (Build.VERSION.SDK_INT >= 29) getWindow().setNavigationBarContrastEnforced(false);
        if (Build.VERSION.SDK_INT < 35) {
            getWindow().setStatusBarColor(color);
            getWindow().setNavigationBarColor(color);
        }
        if (Build.VERSION.SDK_INT >= 30) {
            int light = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
                    | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
            getWindow().getInsetsController().setSystemBarsAppearance(dark ? 0 : light, light);
        } else {
            int light = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
            int flags = decor.getSystemUiVisibility();
            decor.setSystemUiVisibility(dark ? flags & ~light : flags | light);
        }
    }

    @Override public void onConfigurationChanged(Configuration config) {
        super.onConfigurationChanged(config);
        // A fold can switch display density. Wait for display metrics to settle
        // before creating the WebView so its drawing scale matches touch input.
        if (config.densityDpi != pageDensity) {
            page.removeCallbacks(rebuildForDensity);
            page.post(rebuildForDensity);
        }
        getWindow().getDecorView().requestApplyInsets();
        page.requestLayout();
        updateBars(pageDark);
    }

    private void open(String relay, String fragment) {
        installer.cancel();
        installer.close();
        s3.detach();
        if (events!=null) {events.close();events=null;}
        if (export!=null) export.close();
        photos.chatVisible(false);
        photos.closeGallery();
        updateBars(null);
        page.setWebViewClient(new LocalPage(this, relay));
        page.loadUrl("https://" + relay + "/" + fragment);
        if (resumed) installer.resume();
    }

    void forget() {
        s3.toggle(false);
        TaskService.toggle(this, false);
        getPreferences(MODE_PRIVATE).edit().remove("relay").apply();
        WebStorage.getInstance().deleteAllData();
        open("switchly.invalid", "");
    }

    void confirm(String link) {
        Pairing pairing = Pairing.parse(link);
        if (pairing == null) {
            notice("请使用 Mac 上的 Switchly 配对码");
            return;
        }
        new AlertDialog.Builder(this).setTitle("连接 Mac？")
                .setMessage("中继服务器　" + pairing.host)
                .setNegativeButton("取消", null)
                .setPositiveButton("连接", (dialog, which) -> {
                    getPreferences(MODE_PRIVATE).edit().putString("relay", pairing.host).apply();
                    open(pairing.host, "#pair=" + pairing.key);
                }).show();
    }

    private void relink(String link) {
        Pairing replacement = Pairing.parse(link);
        if (replacement == null || !replacement.relink) {
            notice("请扫描 Mac 上原设备的「重新配对」码");
            return;
        }
        if (!replacement.host.equals(getPreferences(MODE_PRIVATE).getString("relay", null))) {
            notice("请使用当前中继地址的重新配对码");
            return;
        }
        page.evaluateJavascript("window.dispatchEvent(new CustomEvent('switchly:relink',{detail:'#relink="
                + replacement.key + "'}))", null);
    }

    void browse(Uri uri) {
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE));
        } catch (ActivityNotFoundException e) {
            notice("未找到浏览器");
        }
    }

    void checkForUpdates() { updates.check(true); }
    void downloadUpdate() { updates.download(); }

    void saveImage(Uri request, String host) {
        if (export!=null && !export.closed) return;
        export = new ImageExport(this,page,host);
        export.pick(request);
    }

    void changeAlerts(boolean enabled) {
        if (enabled && Build.VERSION.SDK_INT>=33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},NOTIFICATIONS);
            return;
        }
        if (enabled && !getSystemService(NotificationManager.class).areNotificationsEnabled()) {
            showPermissions();
            return;
        }
        if (!TaskService.toggle(this,enabled) && enabled) notice("无法开启后台连接");
        publishUpdate();
    }

    void changeS3(boolean enabled) {
        if (!enabled) installer.cancel();
        if (!installer.installing()) s3.toggle(enabled);
    }

    boolean isResumedForInstall() { return resumed && !isFinishing() && !isDestroyed(); }

    void installingS3(boolean installing) {
        if (installing) s3.pause();
        else if (resumed) s3.resume();
    }

    void manageS3(String action) {
        switch (action) {
            case "/login": installer.login(false); break;
            case "/sync": installer.login(true); break;
            case "/devices": installer.devices(); break;
            case "/logout": installer.logout(); break;
            case "/forget": installer.forgetWatches(); break;
            case "/install": installer.install(); break;
            case "/cancel": installer.cancel(); break;
            case "/save": installer.save(); break;
            case "/fitness": installer.openFitness(); break;
            case "/launch": s3.openWatch(); break;
        }
    }

    void connectEvents(String host) {
        syncMotion();
        if (events!=null) events.close();
        WebMessagePort[] pair=page.createWebMessageChannel();
        events=pair[0];
        events.setWebMessageCallback(new WebMessagePort.WebMessageCallback(){
            @Override public void onMessage(WebMessagePort port,WebMessage msg) {
                if (port!=events || msg.getData()==null) return;
                String[] values=msg.getData().split(":",2);
                if (values.length != 2) return;
                if ("s3".equals(values[0])) s3.reply(values[1]);
                else TaskService.notifyTask(MainActivity.this, values[0],values[1]);
            }
        });
        page.postWebMessage(new WebMessage("switchly:events",new WebMessagePort[]{pair[1]}),Uri.parse("https://"+host));
        if (!"switchly.invalid".equals(host)) s3.attach(events);
        revealThread();
    }

    private void syncMotion() {
        boolean reduced = Settings.Global.getFloat(getContentResolver(), Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f;
        page.evaluateJavascript("document.documentElement.toggleAttribute('data-reduce-motion'," + reduced + ")", null);
    }

    private void revealThread() {
        if (events==null || (openThread==null && openHandoff==null)) return;
        boolean handoff=openHandoff!=null;
        String id=handoff?openHandoff:openThread;
        openThread=openHandoff=null;
        if (!id.matches("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")) return;
        String property=handoff?"switchlyHandoff":"switchlyThread";
        String event=handoff?"switchly:handoff":"switchly:open";
        page.evaluateJavascript("window."+property+"='"+id+"';window.dispatchEvent(new Event('"+event+"'))",null);
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        openThread=intent.getStringExtra("task");
        openHandoff=intent.getStringExtra("handoff");
        revealThread();
    }

    void publishUpdate() {
        if (updates == null || s3 == null || isDestroyed()) return;
        page.evaluateJavascript("window.switchlyUpdate='" + updates.available()
                + "';window.switchlyDownload="+updates.state()+";window.switchlyAlerts="+TaskService.enabled(this)
                + ";window.switchlyS3="+s3.state()
                + ";window.switchlyInstaller="+installer.state()
                + ";window.dispatchEvent(new Event('switchly:update'))", null);
    }

    private boolean hasCamera() {
        return getPackageManager().hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY);
    }

    private boolean canScan() {
        return checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED;
    }

    void showPermissions() {
        try {
            startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", getPackageName(), null)));
        } catch (ActivityNotFoundException missing) {
            notice("请在系统设置中打开 Switchly 的相机权限");
        }
    }

    void scan(boolean relink) {
        int request = relink ? RELINK : SCAN;
        if (!hasCamera()) {
            notice("未检测到相机，请粘贴配对链接");
        } else if (canScan()) {
            startActivityForResult(new Intent(this, ScannerActivity.class), request);
        } else if (shouldShowRequestPermissionRationale(Manifest.permission.CAMERA)) {
            requestPermissions(new String[]{Manifest.permission.CAMERA}, request);
        } else {
            new AlertDialog.Builder(this).setTitle("扫码需要相机权限")
                    .setNegativeButton("取消", null)
                    .setPositiveButton("打开设置", (dialog, which) -> showPermissions()).show();
        }
    }

    @Override public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(request, permissions, results);
        if (request == S3Installer.CONNECT) {
            installer.permissionResult(results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED);
            return;
        }
        if (request == NOTIFICATIONS) {
            if (results.length>0 && results[0]==PackageManager.PERMISSION_GRANTED) changeAlerts(true);
            else { notice("请在应用设置中允许通知"); publishUpdate(); }
            return;
        }
        if (request == PhonePhotos.ACCESS) { photos.openGallery(false); return; }
        if (request == PhonePhotos.CAMERA) {
            if (canScan()) photos.takePhoto();
            else notice("请在系统设置中允许相机权限");
            return;
        }
        if (request != SCAN && request != RELINK) return;
        if (results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED) scan(request == RELINK);
        else notice("未开启相机，可粘贴配对链接");
    }

    private void selectFiles(ValueCallback<Uri[]> callback, WebChromeClient.FileChooserParams params) {
        if (files != null) files.onReceiveValue(null);
        files = callback;
        String[] types = params.getAcceptTypes();
        Intent picker = new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType(types.length == 1 && types[0].contains("/") ? types[0] : "*/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, params.getMode() == WebChromeClient.FileChooserParams.MODE_OPEN_MULTIPLE);
        if (types.length > 1) picker.putExtra(Intent.EXTRA_MIME_TYPES, types);
        try {
            startActivityForResult(picker, FILES);
        } catch (ActivityNotFoundException e) {
            files = null;
            callback.onReceiveValue(null);
            notice("未找到文件选择器");
        }
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == S3Installer.SAVE) {
            if (result == RESULT_OK && data != null) installer.write(data.getData());
            return;
        }
        if (request == ImageExport.SAVE) {
            if (export!=null) export.write(result==RESULT_OK && data!=null ? data.getData() : null);
            return;
        }
        if (request == PhonePhotos.CAPTURE) { photos.captured(result == RESULT_OK); return; }
        if (request == SCAN && result == RESULT_OK) confirm(data.getStringExtra("link"));
        if (request == RELINK && result == RESULT_OK) relink(data.getStringExtra("link"));
        if (request != FILES || files == null) return;
        ArrayList<Uri> selected = new ArrayList<>();
        if (result == RESULT_OK && data != null) {
            ClipData clips = data.getClipData();
            if (clips != null) {
                for (int i = 0; i < clips.getItemCount(); i++) selected.add(clips.getItemAt(i).getUri());
            } else selected.add(data.getData());
            selected.removeIf(uri -> uri == null || !"content".equals(uri.getScheme()));
        }
        files.onReceiveValue(selected.isEmpty() ? null : selected.toArray(new Uri[0]));
        files = null;
    }

    private void notice(String message) {
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show();
    }

    private void back() {
        page.evaluateJavascript("(()=>{const dialogs=document.querySelectorAll('dialog[open]'),d=dialogs[dialogs.length-1];"
                + "if(d){d.dispatchEvent(new Event('cancel'));return true}"
                + "if(history.state?.chat){history.back();return true}return false})()",
                consumed -> { if (!"true".equals(consumed)) moveTaskToBack(true); });
    }

    @Override public void onBackPressed() { back(); }

    private void resumeConnection() {
        if (!isDestroyed()) page.evaluateJavascript("window.dispatchEvent(new Event('switchly:resume'))", null);
    }

    @Override protected void onStart() {
        super.onStart();
        photos.start();
        getSystemService(ConnectivityManager.class).registerDefaultNetworkCallback(network);
    }

    @Override protected void onResume() {
        super.onResume();
        page.onResume();
        getContentResolver().registerContentObserver(Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE),
                false, animationScale);
        syncMotion();
        resumed=true;
        installer.refresh();
        installer.resume();
        background.removeCallbacks(keepAlive);
        if (TaskService.enabled(this)) TaskService.toggle(this,true);
        if (!installer.installing()) s3.resume();
        updates.resume();
        publishUpdate();
        resumeConnection();
    }

    @Override protected void onPause() {
        getContentResolver().unregisterContentObserver(animationScale);
        resumed=false;
        updates.pause();
        if (TaskService.enabled(this)) background.postDelayed(keepAlive, 5000);
        else {
            s3.pause();
            page.onPause();
        }
        super.onPause();
    }

    @Override protected void onStop() {
        getSystemService(ConnectivityManager.class).unregisterNetworkCallback(network);
        photos.stop();
        super.onStop();
    }

    @Override protected void onDestroy() {
        installer.close();
        s3.detach();
        if (export!=null) export.close();
        page.removeCallbacks(rebuildForDensity);
        background.removeCallbacks(keepAlive);
        if (events!=null) events.close();
        if (!isChangingConfigurations()) stopService(new Intent(this,TaskService.class));
        photos.destroy();
        updates.close();
        if (files != null) files.onReceiveValue(null);
        ((FrameLayout)page.getParent()).removeView(page);
        page.destroy();
        super.onDestroy();
    }
}

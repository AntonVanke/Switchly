package com.antonvanke.switchly;

import android.app.AlertDialog;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;
import com.google.zxing.BarcodeFormat;
import com.google.zxing.WriterException;
import com.google.zxing.common.BitMatrix;
import com.google.zxing.qrcode.QRCodeWriter;
import java.io.IOException;

// Login URLs and the account's device list stay in the native activity.
final class MiLogin {
    private static final long LIFETIME = 15 * 60_000L;
    private final MainActivity app;
    private final S3Installer owner;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Runnable expiry = this::expire;
    final S3Saved saved;
    private MiAccount current;
    private S3DeviceList devices;
    private AlertDialog dialog;
    private Thread task;
    private long until;
    private boolean selectOnReturn;

    MiLogin(MainActivity app, S3Installer owner) {
        this.app = app;
        this.owner = owner;
        this.saved = new S3Saved(app, owner);
    }

    boolean running() { return task != null || saved.busy(); }
    boolean synced() { return current != null && until != 0; }
    int count() { return devices == null ? saved.count() : devices.entries().size(); }
    S3DeviceList watches() { return devices; }

    void openPicker() {
        if (running()) return;
        if (devices != null) { owner.chooseWatches(); return; }
        if (saved.count() == 0 && !saved.failed()) return;
        saved.read(local -> {
            devices = local;
            selectOnReturn = true;
            app.publishUpdate();
            resume();
        });
    }

    void releasePicker() {
        if (devices != null && (saved.count() > 0 || !synced())) {
            devices.close();
            devices = null;
            app.publishUpdate();
        }
    }

    void resume() {
        saved.inspect();
        if (current != null && until != 0 && SystemClock.elapsedRealtime() >= until) expire();
        if (selectOnReturn && app.isResumedForInstall()) {
            selectOnReturn = false;
            owner.devices();
        }
    }

    private void expire() {
        if (current == null) return;
        close();
        owner.accountClosed(saved.count() > 0 ? "" : "请重新登录小米账号以同步设备");
    }

    void close() {
        main.removeCallbacks(expiry);
        until = 0;
        selectOnReturn = false;
        if (current != null) current.close();
        current = null;
        if (task != null) task.interrupt();
        task = null;
        if (devices != null) devices.close();
        devices = null;
        if (dialog != null) { dialog.dismiss(); dialog = null; }
    }

    void begin(boolean refresh) {
        if (running() || (dialog != null && dialog.isShowing())) return;
        boolean signIn = !refresh || current == null;
        if (signIn) {
            close();
            current = new MiAccount(new MiHttps());
        }
        MiAccount account = current;
        Panel panel = new Panel();
        dialog = panel.window;
        if (!signIn) panel.syncing();
        task = new Thread(() -> {
            try {
                if (signIn) {
                    MiAccount.Challenge qr = account.begin();
                    Bitmap image = code(qr.url);
                    main.post(() -> {
                        if (account == current) panel.ready(qr, image);
                        else image.recycle();
                    });
                    account.approve(qr);
                    main.post(() -> { if (account == current) panel.syncing(); });
                }
                String accountId = account.owner();
                S3DeviceList result = account.sync();
                main.post(() -> {
                    if (account != current) { result.close(); return; }
                    panel.window.dismiss();
                    dialog = null;
                    task = null;
                    saved.save(accountId, result, message -> {
                        if (account != current) {
                            result.close();
                            app.publishUpdate();
                            return;
                        }
                        if (!message.isEmpty()) {
                            result.close();
                            close();
                            owner.accountClosed(message);
                            return;
                        }
                        if (devices != null) devices.close();
                        devices = result;
                        if (signIn) {
                            until = SystemClock.elapsedRealtime() + LIFETIME;
                            main.postDelayed(expiry, LIFETIME);
                        }
                        owner.update("");
                        selectOnReturn = count() > 0;
                        resume();
                    });
                });
            } catch (MiAccount.Verification verification) {
                main.post(() -> {
                    if (account != current) return;
                    close();
                    owner.update(verification.getMessage());
                    dialog = new AlertDialog.Builder(app).setTitle("小米账号安全验证")
                            .setMessage(verification.getMessage())
                            .setPositiveButton("去验证", (d, i) -> app.browse(Uri.parse(verification.url)))
                            .setNegativeButton("取消", null).show();
                });
            } catch (IOException | WriterException | RuntimeException error) {
                String message = error instanceof IOException ? error.getMessage() : "小米登录未完成，请重试";
                main.post(() -> {
                    if (account != current) return;
                    close();
                    owner.accountClosed(message);
                });
            }
        }, "Switchly-Mi-sync");
        owner.update("");
        task.start();
    }

    private static Bitmap code(String url) throws WriterException {
        BitMatrix matrix = new QRCodeWriter().encode(url, BarcodeFormat.QR_CODE, 660, 660);
        int w = matrix.getWidth(), h = matrix.getHeight();
        int[] pixels = new int[w * h];
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++)
            pixels[y * w + x] = matrix.get(x, y) ? Color.BLACK : Color.WHITE;
        return Bitmap.createBitmap(pixels, w, h, Bitmap.Config.ARGB_8888);
    }

    private final class Panel {
        final TextView help = new TextView(app);
        final TextView status = new TextView(app);
        final ProgressBar spinner = new ProgressBar(app);
        final ImageView image = new ImageView(app);
        final AlertDialog window;
        final Runnable timeout = () -> {
            if (current != null) {
                close();
                owner.accountClosed("登录二维码已过期，请重新登录");
            }
        };

        private int dp(int value) {
            return Math.round(app.getResources().getDisplayMetrics().density * value);
        }

        Panel() {
            LinearLayout box = new LinearLayout(app);
            box.setOrientation(LinearLayout.VERTICAL);
            box.setGravity(Gravity.CENTER_HORIZONTAL);
            box.setPadding(dp(20), dp(12), dp(20), dp(4));
            help.setTextSize(15);
            help.setLineSpacing(dp(3), 1);
            help.setText("在小米页面确认后，Switchly 会同步大陆区账号绑定的 S3，手表和设备密钥将加密保存在本机。下次可直接选择手表。");
            box.addView(help);
            image.setContentDescription("小米账号登录二维码");
            image.setVisibility(View.GONE);
            int size = Math.min(dp(206), app.getResources().getDisplayMetrics().heightPixels / 3);
            box.addView(image, size, size);
            spinner.setIndeterminate(true);
            box.addView(spinner, dp(38), dp(38));
            status.setGravity(Gravity.CENTER);
            status.setTextSize(14);
            status.setText("正在连接小米账号…");
            box.addView(status);
            android.widget.ScrollView scroll = new android.widget.ScrollView(app);
            scroll.addView(box);
            window = new AlertDialog.Builder(app).setTitle("登录小米账号")
                    .setView(scroll).setNegativeButton("取消", (d, i) -> cancel())
                    .setPositiveButton("在本机确认", null).create();
            window.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
            window.setCanceledOnTouchOutside(false);
            window.setOnCancelListener(d -> cancel());
            window.setOnDismissListener(d -> {
                main.removeCallbacks(timeout);
                image.setImageDrawable(null);
                window.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(null);
            });
            window.show();
            window.getButton(AlertDialog.BUTTON_POSITIVE).setEnabled(false);
        }

        void ready(MiAccount.Challenge qr, Bitmap bitmap) {
            main.postDelayed(timeout, qr.seconds * 1000L);
            spinner.setVisibility(View.GONE);
            image.setImageBitmap(bitmap);
            image.setVisibility(View.VISIBLE);
            status.setText("在本机登录，或用另一台设备扫码确认。完成后返回 Switchly。");
            window.getButton(AlertDialog.BUTTON_POSITIVE).setEnabled(true);
            window.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> app.browse(Uri.parse(qr.url)));
        }

        void syncing() {
            main.removeCallbacks(timeout);
            window.setTitle("同步手表");
            window.getButton(AlertDialog.BUTTON_POSITIVE).setVisibility(View.GONE);
            window.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(null);
            help.setVisibility(View.GONE);
            spinner.setVisibility(View.VISIBLE);
            image.setImageDrawable(null);
            image.setVisibility(View.GONE);
            status.setText("正在查找已绑定的 Xiaomi Watch S3…");
        }

        void cancel() {
            close();
            owner.accountClosed("已取消小米账号同步");
        }
    }
}

package com.antonvanke.switchly;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import java.io.File;
import java.io.FileNotFoundException;
import java.util.Arrays;

public final class InstallPackage extends ContentProvider {
    static final Uri URI = Uri.parse("content://com.antonvanke.switchly.update/Switchly.apk");
    static final String MIME = "application/vnd.android.package-archive";
    static File file(Context app) { return new File(app.getCacheDir(), "Switchly-update.apk"); }

    static boolean verified(Context app, File file, String version) {
        PackageManager pm = app.getPackageManager();
        try {
            PackageInfo current = pm.getPackageInfo(app.getPackageName(), PackageManager.GET_SIGNING_CERTIFICATES);
            PackageInfo apk = pm.getPackageArchiveInfo(file.getAbsolutePath(), PackageManager.GET_SIGNING_CERTIFICATES);
            if (apk == null || !app.getPackageName().equals(apk.packageName) || !version.equals(apk.versionName)
                    || apk.getLongVersionCode() <= current.getLongVersionCode() || apk.signingInfo == null
                    || current.signingInfo == null) return false;
            return Arrays.equals(current.signingInfo.getApkContentsSigners(), apk.signingInfo.getApkContentsSigners());
        } catch (PackageManager.NameNotFoundException | RuntimeException e) { return false; }
    }

    @Override public boolean onCreate() { return true; }
    @Override public String getType(Uri uri) {
        if (S3Installer.URI.equals(uri)) return S3Installer.MIME;
        return URI.equals(uri) ? MIME : null;
    }
    @Override public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (S3Installer.URI.equals(uri) && "r".equals(mode))
            return ParcelFileDescriptor.open(S3Installer.file(getContext()), ParcelFileDescriptor.MODE_READ_ONLY);
        if (!URI.equals(uri) || !"r".equals(mode)) throw new FileNotFoundException();
        return ParcelFileDescriptor.open(file(getContext()), ParcelFileDescriptor.MODE_READ_ONLY);
    }
    @Override public Cursor query(Uri uri, String[] columns, String selection, String[] args, String order) {
        boolean watch = S3Installer.URI.equals(uri);
        if (!watch && !URI.equals(uri)) return null;
        File source = watch ? S3Installer.file(getContext()) : file(getContext());
        if (columns == null) columns = new String[]{OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE};
        MatrixCursor result = new MatrixCursor(columns);
        MatrixCursor.RowBuilder row = result.newRow();
        for (String column : columns) {
            if (OpenableColumns.DISPLAY_NAME.equals(column)) row.add(watch ? S3Installer.NAME : "Switchly.apk");
            else if (OpenableColumns.SIZE.equals(column)) row.add(source.length());
            else row.add(null);
        }
        return result;
    }
    @Override public Uri insert(Uri uri, ContentValues values) { throw new UnsupportedOperationException(); }
    @Override public int delete(Uri uri,String where,String[] args) { throw new UnsupportedOperationException(); }
    @Override public int update(Uri uri,ContentValues values,String where,String[] args) { throw new UnsupportedOperationException(); }
}

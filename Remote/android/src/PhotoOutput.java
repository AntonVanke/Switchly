package com.antonvanke.switchly;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.util.UUID;

public final class PhotoOutput extends ContentProvider {
    private static Uri current;
    private static File target;
    private static File directory(Context app) { return new File(app.getCacheDir(),"camera"); }

    static synchronized Uri create(Context app) throws IOException {
        File dir = directory(app);
        if (!dir.exists() && !dir.mkdirs()) throw new IOException();
        target = File.createTempFile("shot-",".jpg",dir);
        current = Uri.parse("content://" + app.getPackageName() + ".camera/" + UUID.randomUUID());
        return current;
    }

    static synchronized Uri take(Context app) {
        if (current == null) return null;
        app.revokeUriPermission(current, Intent.FLAG_GRANT_READ_URI_PERMISSION|Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
        current = null;
        return target.length()>0 ? Uri.fromFile(target) : null;
    }

    static synchronized void clear(Context app) {
        take(app);
        File[] files = directory(app).listFiles();
        if (files!=null) for (File f:files) f.delete();
    }

    @Override public boolean onCreate() { return true; }
    @Override public String getType(Uri uri) { return "image/jpeg"; }

    @Override public ParcelFileDescriptor openFile(Uri uri,String mode) throws FileNotFoundException {
        synchronized (PhotoOutput.class) {
            if (!uri.equals(current)) throw new FileNotFoundException();
            return ParcelFileDescriptor.open(target,ParcelFileDescriptor.parseMode(mode));
        }
    }

    @Override public Cursor query(Uri uri,String[] columns,String selection,String[] args,String order) {
        synchronized (PhotoOutput.class) {
            if (!uri.equals(current)) return null;
            if (columns==null) columns = new String[]{OpenableColumns.DISPLAY_NAME,OpenableColumns.SIZE};
            MatrixCursor cursor = new MatrixCursor(columns);
            MatrixCursor.RowBuilder row = cursor.newRow();
            for (String column:columns) {
                if (OpenableColumns.SIZE.equals(column)) row.add(target.length());
                else if (OpenableColumns.DISPLAY_NAME.equals(column)) row.add(target.getName());
                else row.add(null);
            }
            return cursor;
        }
    }
    @Override public Uri insert(Uri uri,ContentValues value){ throw new UnsupportedOperationException(); }
    @Override public int delete(Uri uri,String where,String[] args){ throw new UnsupportedOperationException(); }
    @Override public int update(Uri uri,ContentValues values,String where,String[] args){ throw new UnsupportedOperationException(); }
}

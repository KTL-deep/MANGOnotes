package studio.folio.app;
import android.content.*;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import android.webkit.MimeTypeMap;
import java.io.*;

public class PreviewProvider extends ContentProvider {
  @Override public boolean onCreate(){return true;}
  private File file(Uri uri) throws FileNotFoundException {
    File root=new File(getContext().getCacheDir(),"preview");
    File file=new File(root,uri.getLastPathSegment());
    try {if(!file.getCanonicalFile().getParentFile().equals(root.getCanonicalFile()))throw new FileNotFoundException();}catch(IOException e){throw new FileNotFoundException();}
    return file;
  }
  @Override public ParcelFileDescriptor openFile(Uri uri,String mode)throws FileNotFoundException {
    File f=file(uri);
    if(mode!=null && mode.contains("w") && f.getName().startsWith("scan_")){
      File parent=f.getParentFile();
      if(parent!=null) parent.mkdirs();
      return ParcelFileDescriptor.open(f,ParcelFileDescriptor.MODE_READ_WRITE|ParcelFileDescriptor.MODE_CREATE|ParcelFileDescriptor.MODE_TRUNCATE);
    }
    return ParcelFileDescriptor.open(f,ParcelFileDescriptor.MODE_READ_ONLY);
  }
  @Override public String getType(Uri uri){String name=uri.getLastPathSegment();int dot=name.lastIndexOf('.');String mime=dot<0?null:MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substring(dot+1).toLowerCase());return mime==null?"application/octet-stream":mime;}
  @Override public Cursor query(Uri uri,String[] projection,String selection,String[] args,String sort){try{File f=file(uri);MatrixCursor c=new MatrixCursor(new String[]{OpenableColumns.DISPLAY_NAME,OpenableColumns.SIZE});c.addRow(new Object[]{f.getName(),f.length()});return c;}catch(Exception e){return null;}}
  @Override public Uri insert(Uri uri,ContentValues values){throw new UnsupportedOperationException();}
  @Override public int delete(Uri uri,String selection,String[] args){throw new UnsupportedOperationException();}
  @Override public int update(Uri uri,ContentValues values,String selection,String[] args){throw new UnsupportedOperationException();}
}

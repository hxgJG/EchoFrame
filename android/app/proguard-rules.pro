# Release 中用反射读取 Media3 的会话桥接对象，以便接管 Android 11/12
# 空发送方包名的媒体键兼容路径；只保留实际访问的成员名称。
-keepclassmembers class androidx.media3.session.MediaSession {
    private final androidx.media3.session.MediaSessionImpl impl;
}
-keepclassmembers class androidx.media3.session.MediaSessionImpl {
    private final androidx.media3.session.MediaSessionLegacyStub sessionLegacyStub;
}
-keepclassmembers class androidx.media3.session.MediaSessionLegacyStub {
    public androidx.media3.session.legacy.MediaSessionCompat getSessionCompat();
}
-keepclassmembers class androidx.media3.session.legacy.MediaSessionCompat {
    public java.lang.Object getMediaSession();
}

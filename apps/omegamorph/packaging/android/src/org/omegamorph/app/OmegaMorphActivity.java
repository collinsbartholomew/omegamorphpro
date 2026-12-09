// Packaged Qt activity subclass for OmegaMorph.
//
// The native payment/deep-link code in src/core/PlatformServices.cpp exposes the
// JNI entry point Java_org_omegamorph_app_OmegaMorphActivity_nativeUrlReceived.
// This class is the only caller contract for it: Android delivers a warm
// singleTop relaunch through onNewIntent, and the stock
// org.qtproject.qt.android.bindings.QtActivity has no hook a JNI function could
// receive. The manifest therefore declares this class, and Qt still loads the
// application through the inherited QtActivity/QtApplication binding.
//
// This file only forwards an already OS-delivered intent. It does not register
// a URL scheme at runtime, cannot add a scheme to an installed package, and is
// not by itself evidence that cold/warm delivery works on a device.
package org.omegamorph.app;

import android.content.Intent;
import android.net.Uri;
import android.util.Log;

public class OmegaMorphActivity extends org.qtproject.qt.android.bindings.QtActivity
{
    private static final String TAG = "OmegaMorph";

    // Implemented natively in src/core/PlatformServices.cpp. The native side
    // performs every strictness check (scheme, host, path, query); this class
    // forwards the raw URI string unmodified.
    private static native void nativeUrlReceived(String url);

    @Override
    public void onNewIntent(Intent intent)
    {
        super.onNewIntent(intent);
        // Keep getIntent() consistent for later native cold-start reads, then
        // forward warm VIEW deliveries to the native handler.
        setIntent(intent);
        forwardViewIntent(intent);
    }

    private void forwardViewIntent(Intent intent)
    {
        if (intent == null)
            return;
        if (!Intent.ACTION_VIEW.equals(intent.getAction()))
            return;
        final Uri data = intent.getData();
        if (data == null)
            return;
        final String url = data.toString();
        if (url.isEmpty())
            return;
        try {
            nativeUrlReceived(url);
        } catch (UnsatisfiedLinkError error) {
            // The native library loads during QtActivity.onCreate; a warm link
            // that arrives before that load is dropped and logged instead of
            // crashing the launcher. The user can retry the link.
            Log.w(TAG, "native deep-link receiver not loaded yet", error);
        }
    }
}

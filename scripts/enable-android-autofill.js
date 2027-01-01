const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
const javaDir = path.join(root, 'android', 'app', 'src', 'main', 'java', 'com', 'ethibingo', 'game');
fs.mkdirSync(javaDir, { recursive: true });

const activity = `package com.ethibingo.game;

import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.TextView;
import android.graphics.Typeface;
import android.webkit.WebView;
import android.graphics.Color;
import android.graphics.drawable.ColorDrawable;
import com.getcapacitor.BridgeActivity;

public class MainActivity extends BridgeActivity {
    @Override
    public void onCreate(Bundle savedInstanceState) {
        // Paint the native window before Capacitor/WebView starts to prevent white or
        // default-theme flashes before the Amharic welcome screen is rendered.
        getWindow().setBackgroundDrawable(new ColorDrawable(Color.rgb(36, 20, 82)));
        getWindow().setStatusBarColor(Color.rgb(36, 20, 82));
        getWindow().setNavigationBarColor(Color.rgb(36, 20, 82));
        registerPlugin(CredentialVaultPlugin.class);
        super.onCreate(savedInstanceState);
        getWindow().getDecorView().setBackgroundColor(Color.rgb(36, 20, 82));
        getWindow().getDecorView().setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_YES);

        // Show the Amharic welcome message as a native Android overlay while the
        // WebView initializes, instead of leaving a blank purple/white launch screen.
        ViewGroup content = findViewById(android.R.id.content);
        TextView welcome = new TextView(this);
        welcome.setText("እንኳን ወደ\\nኢትዮ-ቢንጎ\\nበደህና መጡ!");
        welcome.setTextColor(Color.rgb(255, 211, 105));
        welcome.setTextSize(34);
        welcome.setTypeface(Typeface.create("sans-serif", Typeface.BOLD));
        welcome.setGravity(Gravity.CENTER);
        welcome.setPadding(24, 24, 24, 24);
        welcome.setBackgroundColor(Color.rgb(36, 20, 82));
        FrameLayout.LayoutParams welcomeLayout = new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
                Gravity.CENTER);
        content.addView(welcome, welcomeLayout);
        WebView webView = getBridge().getWebView();
        if (webView != null) {
            webView.setBackgroundColor(Color.rgb(36, 20, 82));
            webView.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_YES);

            // Keep the native start-app welcome visible for at least five seconds,
            // and until the main WebView page is ready to appear underneath it.
            Handler handler = new Handler(Looper.getMainLooper());
            long welcomeStartedAt = android.os.SystemClock.elapsedRealtime();
            Runnable[] finishNativeWelcome = new Runnable[1];
            finishNativeWelcome[0] = () -> webView.evaluateJavascript(
                    "(document.readyState === 'complete')",
                    value -> {
                        long elapsed = android.os.SystemClock.elapsedRealtime() - welcomeStartedAt;
                        if ("true".equals(value) && elapsed >= 5000) {
                            if (welcome.getParent() == content) content.removeView(welcome);
                        } else {
                            handler.postDelayed(finishNativeWelcome[0], 100);
                        }
                    });
            webView.post(finishNativeWelcome[0]);
        }
    }
}
`;

const vault = `package com.ethibingo.game;

import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;
import org.json.JSONObject;

@CapacitorPlugin(name = "CredentialVault")
public class CredentialVaultPlugin extends Plugin {
    private static final String PREFS = "ethi_bingo_secure_credentials";
    private static final String ALIAS = "EthiBingoCredentialKey";

    private SecretKey getOrCreateKey() throws Exception {
        KeyStore store = KeyStore.getInstance("AndroidKeyStore");
        store.load(null);
        if (store.containsAlias(ALIAS)) {
            return ((KeyStore.SecretKeyEntry) store.getEntry(ALIAS, null)).getSecretKey();
        }
        KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        generator.init(new KeyGenParameterSpec.Builder(ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true)
                .build());
        return generator.generateKey();
    }

    @PluginMethod
    public void save(PluginCall call) {
        try {
            String phone = call.getString("phone");
            String password = call.getString("password");
            if (phone == null || password == null || phone.isEmpty() || password.isEmpty()) {
                call.reject("Phone and password are required");
                return;
            }
            JSONObject data = new JSONObject();
            data.put("phone", phone);
            data.put("password", password);
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey());
            byte[] encrypted = cipher.doFinal(data.toString().getBytes(StandardCharsets.UTF_8));
            SharedPreferences prefs = getContext().getSharedPreferences(PREFS, 0);
            prefs.edit()
                .putString("iv", Base64.encodeToString(cipher.getIV(), Base64.NO_WRAP))
                .putString("data", Base64.encodeToString(encrypted, Base64.NO_WRAP))
                .apply();
            call.resolve();
        } catch (Exception e) {
            call.reject("Could not securely save login details", e);
        }
    }

    @PluginMethod
    public void load(PluginCall call) {
        try {
            SharedPreferences prefs = getContext().getSharedPreferences(PREFS, 0);
            String ivText = prefs.getString("iv", null);
            String dataText = prefs.getString("data", null);
            if (ivText == null || dataText == null) {
                call.resolve(new JSObject());
                return;
            }
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(),
                    new GCMParameterSpec(128, Base64.decode(ivText, Base64.NO_WRAP)));
            byte[] clear = cipher.doFinal(Base64.decode(dataText, Base64.NO_WRAP));
            JSONObject data = new JSONObject(new String(clear, StandardCharsets.UTF_8));
            JSObject result = new JSObject();
            result.put("phone", data.optString("phone"));
            result.put("password", data.optString("password"));
            call.resolve(result);
        } catch (Exception e) {
            call.reject("Could not securely restore login details", e);
        }
    }

    @PluginMethod
    public void clear(PluginCall call) {
        getContext().getSharedPreferences(PREFS, 0).edit().clear().apply();
        call.resolve();
    }
}
`;

fs.writeFileSync(path.join(javaDir, 'MainActivity.java'), activity);
fs.writeFileSync(path.join(javaDir, 'CredentialVaultPlugin.java'), vault);
console.log('Generated Android Keystore encrypted credential storage plugin.');

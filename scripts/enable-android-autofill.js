const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
const javaDir = path.join(root, 'android', 'app', 'src', 'main', 'java', 'com', 'ethibingo', 'game');
fs.mkdirSync(javaDir, { recursive: true });
const activity = `package com.ethibingo.game;

import android.os.Bundle;
import android.view.View;
import android.webkit.WebView;
import com.getcapacitor.BridgeActivity;

public class MainActivity extends BridgeActivity {
    @Override
    public void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        getWindow().getDecorView().setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_YES);
        WebView webView = getBridge().getWebView();
        if (webView != null) {
            webView.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_YES);
        }
    }
}
`;
fs.writeFileSync(path.join(javaDir, 'MainActivity.java'), activity);
console.log('Enabled Android WebView Autofill for Ethi-Bingo login.');

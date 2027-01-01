const fs = require('node:fs');
const path = require('node:path');

const res = path.resolve(__dirname, '..', 'android', 'app', 'src', 'main', 'res');
const ensure = (dir) => fs.mkdirSync(dir, { recursive: true });

ensure(path.join(res, 'values'));
ensure(path.join(res, 'drawable'));
ensure(path.join(res, 'values-v31'));

const colorsPath = path.join(res, 'values', 'colors.xml');
let colors = fs.existsSync(colorsPath)
  ? fs.readFileSync(colorsPath, 'utf8')
  : '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n</resources>\n';
if (/<color name="ethi_bingo_splash_background">/.test(colors)) {
  colors = colors.replace(/<color name="ethi_bingo_splash_background">[^<]*<\\/color>/, '<color name="ethi_bingo_splash_background">#241452</color>');
} else {
  colors = colors.replace('</resources>', '    <color name="ethi_bingo_splash_background">#241452</color>\n</resources>');
}
fs.writeFileSync(colorsPath, colors);

const launchBackground = `<?xml version="1.0" encoding="utf-8"?>
<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item>
        <shape android:shape="rectangle">
            <solid android:color="@color/ethi_bingo_splash_background" />
        </shape>
    </item>
</layer-list>
`;
fs.writeFileSync(path.join(res, 'drawable', 'launch_background.xml'), launchBackground);

const transparentIcon = `<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path android:fillColor="#00000000" android:pathData="M0,0h108v108h-108z" />
</vector>
`;
fs.writeFileSync(path.join(res, 'drawable', 'ethi_bingo_splash_transparent.xml'), transparentIcon);

const v31StylesPath = path.join(res, 'values-v31', 'styles.xml');
let v31Styles = fs.existsSync(v31StylesPath)
  ? fs.readFileSync(v31StylesPath, 'utf8')
  : '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n</resources>\n';
if (!v31Styles.includes('name="AppTheme.NoActionBarLaunch"')) {
  v31Styles = v31Styles.replace('</resources>', '    <style name="AppTheme.NoActionBarLaunch" parent="Theme.SplashScreen">\n    </style>\n</resources>');
}
const launchStyle = /<style name="AppTheme\.NoActionBarLaunch"[^>]*>[\\s\\S]*?<\\/style>/;
const match = v31Styles.match(launchStyle);
if (!match) throw new Error('Could not locate Android 12 launch theme.');
const updatedStyle = match[0]
  .replace(/<item name="android:windowSplashScreenBackground">[\\s\\S]*?<\\/item>/g, '')
  .replace(/<item name="android:windowSplashScreenAnimatedIcon">[\\s\\S]*?<\\/item>/g, '')
  .replace(/<item name="android:windowSplashScreenBrandingImage">[\\s\\S]*?<\\/item>/g, '')
  .replace('</style>', '        <item name="android:windowSplashScreenBackground">@color/ethi_bingo_splash_background</item>\n        <item name="android:windowSplashScreenAnimatedIcon">@drawable/ethi_bingo_splash_transparent</item>\n        <item name="android:windowSplashScreenBrandingImage">@null</item>\n    </style>');
v31Styles = v31Styles.replace(launchStyle, updatedStyle);
fs.writeFileSync(v31StylesPath, v31Styles);

console.log('Removed the native splash icon and set a purple background; the app then displays the large Amharic welcome text.');

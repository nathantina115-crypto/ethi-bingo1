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
  colors = colors.replace(/<color name="ethi_bingo_splash_background">[^<]*<\/color>/, '<color name="ethi_bingo_splash_background">#241452</color>');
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

function updateLaunchTheme(filePath, android12) {
  let styles = fs.existsSync(filePath)
    ? fs.readFileSync(filePath, 'utf8')
    : '<?xml version="1.0" encoding="utf-8"?>\\n<resources>\\n</resources>\\n';
  if (!styles.includes('name="AppTheme.NoActionBarLaunch"')) {
    const parent = android12 ? 'Theme.SplashScreen' : 'AppTheme.NoActionBar';
    styles = styles.replace('</resources>', '    <style name="AppTheme.NoActionBarLaunch" parent="' + parent + '">\\n    </style>\\n</resources>');
  }
  const launchStyle = /<style name="AppTheme\\.NoActionBarLaunch"[^>]*>[\\s\\S]*?<\\/style>/;
  const match = styles.match(launchStyle);
  if (!match) throw new Error('Could not locate launch theme in ' + filePath);
  let block = match[0];
  const items = [
    ['android:windowBackground', '@drawable/launch_background'],
    ['android:statusBarColor', '@color/ethi_bingo_splash_background'],
    ['android:navigationBarColor', '@color/ethi_bingo_splash_background'],
    ['android:windowLightStatusBar', 'false'],
    ['android:windowLightNavigationBar', 'false']
  ];
  if (android12) {
    items.push(
      ['android:windowSplashScreenBackground', '@color/ethi_bingo_splash_background'],
      ['android:windowSplashScreenAnimatedIcon', '@drawable/ethi_bingo_splash_transparent'],
      ['android:windowSplashScreenIconBackgroundColor', '@color/ethi_bingo_splash_background'],
      ['android:windowSplashScreenBrandingImage', '@null']
    );
  }
  for (const [name, value] of items) {
    const escaped = name.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&');
    const item = new RegExp('<item name="' + escaped + '">[\\s\\S]*?<\\/item>', 'g');
    block = block.replace(item, '');
    block = block.replace('</style>', '        <item name="' + name + '">' + value + '</item>\\n    </style>');
  }
  styles = styles.replace(launchStyle, block);
  fs.writeFileSync(filePath, styles);
}

updateLaunchTheme(path.join(res, 'values', 'styles.xml'), false);
updateLaunchTheme(path.join(res, 'values-v31', 'styles.xml'), true);

console.log('Unified Android launch and WebView startup backgrounds to purple, removed splash artwork, and kept the welcome screen as the first app content.');

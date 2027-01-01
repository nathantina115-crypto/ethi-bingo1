const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const assetsSource = path.join(root, 'assets');
const output = path.join(root, 'www');

// Rebuild both app-logo and launcher-icon SVGs from the saved, approved logo.
const logoBase64 = fs.readFileSync(path.join(assetsSource, 'logo-image.b64'), 'utf8').trim();
if (!logoBase64 || !logoBase64.startsWith('UklG')) {
  throw new Error('Saved Ethi-Bingo logo image is missing or invalid.');
}
const logoSvg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256"><image width="256" height="256" href="data:image/webp;base64,' + logoBase64 + '"/></svg>';
fs.writeFileSync(path.join(assetsSource, 'ethi-bingo-logo.svg'), logoSvg);
fs.writeFileSync(path.join(assetsSource, 'icon.svg'), logoSvg);

fs.mkdirSync(output, { recursive: true });
fs.copyFileSync(path.join(root, 'index.html'), path.join(output, 'index.html'));
const assets = path.join(output, 'assets');
fs.mkdirSync(assets, { recursive: true });
fs.copyFileSync(path.join(assetsSource, 'ethi-bingo-logo.svg'), path.join(assets, 'ethi-bingo-logo.svg'));
console.log('Prepared Ethi-Bingo app with the saved logo and launcher icon source.');

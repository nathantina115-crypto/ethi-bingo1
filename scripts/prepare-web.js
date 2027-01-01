const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const output = path.join(root, 'www');
fs.mkdirSync(output, { recursive: true });
fs.copyFileSync(path.join(root, 'index.html'), path.join(output, 'index.html'));
const assets = path.join(output, 'assets');
fs.mkdirSync(assets, { recursive: true });
fs.copyFileSync(path.join(root, 'assets', 'ethi-bingo-logo.svg'), path.join(assets, 'ethi-bingo-logo.svg'));
console.log('Prepared Ethi-Bingo web app for Android.');

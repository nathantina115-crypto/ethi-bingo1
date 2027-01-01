const sharp = require('sharp');
(async () => {
  await sharp('assets/icon.svg').resize(1024, 1024).png().toFile('assets/icon.png');
  console.log('Generated Ethi-Bingo launcher icon.');
})().catch(error => { console.error(error); process.exit(1); });

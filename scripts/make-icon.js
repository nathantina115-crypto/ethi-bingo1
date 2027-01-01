const fs = require('fs');
const sharp = require('sharp');
(async () => {
  const encodedLogo = fs.readFileSync('assets/logo-image.b64', 'utf8').trim();
  const logo = Buffer.from(encodedLogo, 'base64');
  if (logo.length < 1000) throw new Error('Ethi-Bingo logo image is missing or incomplete.');
  await sharp(logo).resize(1024, 1024, { fit: 'contain', background: '#241452' }).png().toFile('assets/icon.png');
  console.log('Generated Ethi-Bingo launcher icon from the complete logo image.');
})().catch(error => { console.error(error); process.exit(1); });

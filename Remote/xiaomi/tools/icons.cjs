const path = require('node:path')
const sharp = require('sharp')
const lime = '#cafa68'
const mint = '#55eaca'
const amber = '#ffbf64'
const black = '#0d1208'
const white = '#f7f8fa'
const gray = '#a9afb5'

const icons = {
  arrow: 'M3 12h17m-7-7 7 7-7 7',
  back: 'M15 5 8 12l7 7',
  more: 'm9 5 7 7-7 7',
  check: 'm4 12.4 5.2 5.2L20 6.8',
  send: 'M12 20V4M5 11l7-7 7 7',
  phone: 'M8.4 2.2h7.2q2.8 0 2.8 2.8v14q0 2.8-2.8 2.8H8.4q-2.8 0-2.8-2.8V5q0-2.8 2.8-2.8ZM11 18.6h2',
  list: 'M8.5 6H21M8.5 12H21M8.5 18H21M3 6h.1M3 12h.1M3 18h.1',
  swap: 'M3 7.6h17L16 3.5M21 16.4H4l4 4.1',
  hour: 'M5 3h14M5 21h14M7 3v3q0 2 2 3l6 6q2 1 2 3v3M17 3v3q0 2-2 3l-6 6q-2 1-2 3v3',
  refresh: 'M3.3 10a9 9 0 0 1 15.5-4L21 9m0-5v5h-5M20.7 14a9 9 0 0 1-15.5 4L3 15m0 5v-5h5',
  lock: 'M7 10V7a5 5 0 0 1 10 0v3M6 10h12q2 0 2 2v7q0 2-2 2H6q-2 0-2-2v-7q0-2 2-2m6 4v3',
  offline: 'm3 3 18 18M2 9q1.8-1.6 3.7-2.3M10 5q6.2-.6 12 4m-16 4q2.4-1.9 5-2m4.4.3L18 13m-9 4q3-2.4 6 0m-3 3h.1'
}
function draw(name, size, art, width = 24, height = width) {
  const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="' + width + '" height="' + height +
    '" viewBox="0 0 ' + width + ' ' + height + '">' + art + '</svg>'
  return sharp(Buffer.from(svg), { density: 288 })
    .resize(size)
    .png({ compressionLevel: 9 })
    .toFile(path.join(__dirname, '../src/common/', name + '.png'))
}
function stroke(d, color, width) {
  return '<path d="' + d + '" fill="none" stroke="' + color + '" stroke-linecap="round" stroke-linejoin="round" stroke-width="' + width + '"/>'
}
function dot(x, y, r, color, opacity = 1) {
  return '<circle cx="' + x + '" cy="' + y + '" r="' + r + '" fill="' + color + '" opacity="' + opacity + '"/>'
}
function glow(color) {
  let art = '<defs><radialGradient id="g"><stop stop-color="' + color + '" stop-opacity=".26"/><stop offset=".53" stop-color="' +
    color + '" stop-opacity=".09"/><stop offset="1" stop-color="' + color + '" stop-opacity="0"/></radialGradient></defs>' +
    '<rect width="424" height="260" fill="black"/><ellipse cx="212" cy="130" rx="212" ry="130" fill="url(#g)"/>'
  for (let i = 0; i < 7; i++) {
    const n = 5 + i
    for (let j = -n; j <= n; j++) {
      const a = j / n * (44 - i * 2) * Math.PI / 180
      for (const sign of [-1, 1]) {
        art += dot(212 + sign * Math.cos(a) * (91 + i * 16), 130 + Math.sin(a) * (91 + i * 16),
          2.9 - i * 0.18, color, (0.61 - i * 0.08) * (1 - (j / n) ** 2))
      }
    }
  }
  return art
}

async function main() {
  await draw('icon', 192, dot(28, 28, 28, '#151a19') +
    stroke('M13 21H43L35 13', lime, 4.5) + stroke('M43 35H13L21 43', mint, 4.5), 56)
  for (const [name, color] of Object.entries({ arrow: black, back: white, more: gray, send: black, phone: black,
    list: white, swap: white, check: lime, refresh: black })) {
    await draw(name, 36, stroke(icons[name], color, 2.3))
  }
  await draw('mobile', 36, stroke(icons.phone, white, 2.1))
  for (const [name, color] of Object.entries({ lime, mint, amber })) {
    await draw(name, 212, glow(color), 424, 260)
  }
  for (const [name, color] of Object.entries({ hour: lime, check: lime, done: mint, phone: mint, offline: amber, lock: amber, unknown: amber })) {
    const key = { done: 'check', unknown: 'hour' }[name] || name
    const art = dot(28, 28, 28, color, .13) + dot(28, 28, 22, color) +
      '<g transform="translate(16,16)">' + stroke(icons[key], black, 2.35) + '</g>'
    await draw('status-' + name, 118, art, 56)
  }
  const bubble = '<defs><linearGradient id="mint" x2="1" y2="1"><stop stop-color="#55eaca"/><stop offset="1" stop-color="#0e977c"/></linearGradient>' +
    '<linearGradient id="pear" x2="1" y2="1"><stop stop-color="#f4ffb2"/><stop offset=".5" stop-color="#cafa68"/><stop offset="1" stop-color="#a3e846"/></linearGradient></defs>' +
    '<path transform="translate(102 74) rotate(-7)" d="M-42 0C-42-22-24-38 0-38S43-22 43 0C43 11 39 19 32 26L34 39Q34 42 31 41L17 35C12 37 6 38 0 38C-24 38-42 21-42 0Z" fill="url(#mint)"/>' +
    dot(118, 78, 4.2, '#073f31') + dot(130, 78, 4.2, '#073f31') +
    '<g transform="translate(59 54) rotate(-9)"><path d="M-50-3C-50-30-30-48 0-48S50-29 50-3S30 42 0 42C-6 42-11 41-16 40L-36 48Q-40 50-39 45L-36 29C-45 21-50 11-50-3Z" fill="url(#pear)" stroke="#151f0b" stroke-width="3.8"/>' +
    stroke('M-12-15C-11-30 13-30 13-16C13-6 0-7 0 4', black, 8.5) +
    dot(0, 18, 4.8, black) + '</g>' + stroke('m118 23 4-11m10 19 11-4', lime, 5.2)
  await draw('question', 156, bubble, 156, 124)
  const wave = [21, 38, 24, 56, 46, 77, 39, 60, 99, 51, 80, 48, 29, 57, 38, 18, 30].map((h, i) =>
    '<rect x="' + (i * 14 + 1) + '" y="' + (52 - h / 2) + '" width="9" height="' + h + '" rx="4.5" fill="' +
      (i === 8 ? lime : mint) + '"/>')
  await draw('wave', 236, wave.join(''), 236, 104)
}
main()

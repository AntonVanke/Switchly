import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash, verify, X509Certificate } from 'node:crypto'
import { readFileSync } from 'node:fs'
import JSZip from 'jszip'

const [rpkPath, apkPath] = process.argv.slice(2)
const sha256 = bytes => createHash('sha256').update(bytes).digest()
function sectionHash(bytes) {
  const header = Buffer.alloc(5)
  header[0] = 0xa5
  header.writeUInt32LE(bytes.length, 1)
  return sha256(Buffer.concat([header, bytes]))
}

// Both the application and META-INF/CERT use the AIoT Toolkit RPK signature format.
function verifyArchive(file) {
  const end = file.lastIndexOf(Buffer.from('504b0506', 'hex'))
  const directory = file.readUInt32LE(end + 16)
  assert.equal(file.toString('ascii', directory - 16, directory), 'RPK Sig Block 42')
  const size = file.readUInt32LE(directory - 24)
  const start = directory - size - 8
  assert.equal(file.readUInt32LE(start), size)
  assert.equal(file.readUInt32LE(start + 16), 0x01000101)

  const field = offset => file.subarray(offset + 4, offset + 4 + file.readUInt32LE(offset))
  const signed = field(start + 28)
  const signature = field(start + 44 + signed.length)
  const certificate = new X509Certificate(field(start + 40 + signed.readUInt32LE(0)))
  assert(verify('RSA-SHA256', signed, certificate.publicKey, signature), 'RPK 签名校验失败')

  const footer = Buffer.from(file.subarray(end))
  footer.writeUInt32LE(start, 16)
  const digest = sha256(Buffer.concat([
    Buffer.from([0x5a, 3, 0, 0, 0]),
    sectionHash(file.subarray(0, start)),
    sectionHash(file.subarray(directory, end)),
    sectionHash(footer)
  ]))
  assert.deepEqual(digest, signed.subarray(16, 48), 'RPK 内容校验失败')
  return sha256(certificate.raw).toString('hex')
}

const rpk = readFileSync(rpkPath)
const signer = verifyArchive(rpk)
const archive = await JSZip.loadAsync(rpk, {checkCRC32: true})
const record = await archive.file('META-INF/CERT').async('nodebuffer')
assert.equal(verifyArchive(record), signer)
const hashes = await JSZip.loadAsync(record, {checkCRC32: true})
const { digests } = JSON.parse(await hashes.file('hash.json').async('text'))
for (const [path, value] of Object.entries(digests)) {
  const content = await archive.file(path).async('nodebuffer')
  assert.equal(sha256(content).toString('hex'), value, path)
}
const app = JSON.parse(await archive.file('manifest-watch.json').async('text'))
const manifest = JSON.parse(await archive.file('manifest.json').async('text'))
for (const key of ['package', 'versionName', 'versionCode']) assert.equal(manifest[key], app[key], key)
assert.deepEqual(app.deviceTypeList, ['watch'])
assert.equal(app.config.designWidth, 466)
assert(app.features.some(item => item.name === 'system.interconnect'))
assert(digests[app.icon.slice(1)] && digests['app.js'] && digests['pages/index/index.js'])
if (apkPath) {
  const apk = execFileSync('apksigner', ['verify', '--verbose', '--print-certs', apkPath], {encoding: 'utf8'})
  assert(apk.includes('certificate SHA-256 digest: ' + signer), '手表与手机签名不一致')
  const phone = execFileSync('aapt2', ['dump', 'badging', apkPath], {encoding: 'utf8'}).split('\n', 1)[0]
  assert(phone.startsWith(`package: name='${app.package}'`), '手表与手机包名不一致')
  for (const key of ['versionName', 'versionCode']) assert(phone.includes(` ${key}='${app[key]}'`), key)
  const embedded = execFileSync('unzip', ['-p', apkPath, 'assets/watch/Switchly-S3.rpk'], {maxBuffer: rpk.length})
  assert(embedded.equals(rpk), 'APK 内置的手表安装包与独立 RPK 不一致')
  console.log('已校验 APK 签名、包名、版本和内置的 Switchly-S3.rpk')
}
console.log(app.package, app.versionName, app.versionCode, rpk.length, 'bytes, certificate SHA-256', signer)

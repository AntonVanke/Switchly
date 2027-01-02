const { spawnSync } = require('node:child_process')
const { createPrivateKey, X509Certificate } = require('node:crypto')
const { homedir } = require('node:os')
const { join } = require('node:path')

async function androidIdentity() {
  const dir = process.env.SWITCHLY_SIGNING_DIR || join(homedir(), 'Library/Application Support/Switchly/Signing/Android')
  const { status, stdout, stderr } = spawnSync('openssl', [
    'pkcs12', '-nodes', '-clcerts', '-in', join(dir, 'Switchly.p12'), '-passin', 'file:' + join(dir, 'store.pass')
  ])
  if (status !== 0) throw new Error('读取 Android 签名失败 ' + stderr)
  try {
    const certificate = new X509Certificate(stdout)
    const privatekey = createPrivateKey(stdout)
    if (!certificate.checkPrivateKey(privatekey)) throw new Error('Android 签名与证书不匹配')
    return { privatekey, certificate: Buffer.from(certificate.toString()) }
  } finally {
    stdout.fill(0)
  }
}

module.exports = {
  cli: process.env.SWITCHLY_SIGN_RPK ? { signRequest: androidIdentity } : {}
}

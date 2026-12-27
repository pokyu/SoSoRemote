// The dedicated Mac LAN build starts this child with a private data directory.
// Only the public profile may be copied to another Mac.
import {directory, issueInvite} from './directory.mjs'
import {networkInterfaces} from 'node:os'
import {execFileSync} from 'node:child_process'
import {X509Certificate} from 'node:crypto'
import {existsSync,readFileSync,writeFileSync,renameSync} from 'node:fs'
import {join} from 'node:path'
import {DatabaseSync} from 'node:sqlite'

process.umask(0o077)
const root = process.argv[2]
const parent = process.ppid
const test = process.argv[3] === '--loopback-test'
const file = name => join(root,name)
const fail = code => { console.log(JSON.stringify({error:code})); process.exit(1) }
const bind = test ? '127.0.0.1' : Object.entries(networkInterfaces())
  .filter(([name]) => /^en\d+$/.test(name))
  .flatMap(([,items]) => items)
  .find(i => i.family === 'IPv4' && !i.internal && /^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)/.test(i.address))?.address
if (!bind) fail('network')
const label = test ? 'localhost' : execFileSync('/usr/sbin/scutil',['--get','LocalHostName'],{encoding:'utf8'}).trim().toLowerCase()
if (!/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label)) fail('name')
const host = test ? '127.0.0.1' : label + '.local'
const san = (test ? 'IP:' : 'DNS:') + host
if (!existsSync(file('identity.pem'))) {
  writeFileSync(file('cert.cnf'), '[req]\ndistinguished_name=dn\n[dn]\n[ext]\nsubjectAltName='+san+
    '\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n')
  execFileSync('/usr/bin/openssl',['req','-new','-x509','-newkey','rsa:2048','-nodes','-sha256',
    '-config',file('cert.cnf'),'-extensions','ext','-subj','/CN='+host,'-days','365',
    '-keyout',file('key.tmp'),'-out',file('cert.tmp')],{stdio:'ignore'})
  writeFileSync(file('identity.tmp'),Buffer.concat([readFileSync(file('cert.tmp')),readFileSync(file('key.tmp'))]))
  renameSync(file('identity.tmp'),file('identity.pem'))
  const {unlinkSync} = await import('node:fs')
  unlinkSync(file('key.tmp'))
  unlinkSync(file('cert.tmp'))
}
const key = readFileSync(file('identity.pem'))
const leaf = new X509Certificate(key)
if (!(test ? leaf.checkIP(host) : leaf.checkHost(host)) || Date.parse(leaf.validTo) <= Date.now()) fail('identity')
const db = file('accounts.sqlite')
const server = directory(db,Date.now,{cert:leaf.toString(),key,minVersion:'TLSv1.2'},'invite')
server.on('error', e => fail(e.code))
server.listen(47871,bind,() => {
  const check = new DatabaseSync(db)
  const empty = !check.prepare('SELECT 1 FROM accounts LIMIT 1').get()
  check.close()
  const profile = {host,certificate:leaf.raw.toString('base64')}
  console.log(JSON.stringify({profile,invitation:empty ? issueInvite(db) : undefined}))
})
setInterval(() => { if (process.ppid !== parent) process.exit(0) },500).unref()

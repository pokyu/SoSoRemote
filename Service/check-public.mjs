// Check only the public status route. Never send credentials or follow redirects.
const url = 'https://sosoremote.tmuly.com/v1/status'
try {
  const response = await fetch(url, { redirect: 'error', signal: AbortSignal.timeout(8000) })
  if (response.status !== 200) throw new Error('HTTP ' + response.status)
  const data = await response.json()
  if (data.service !== 'SoSoRemote-Directory' || data.api !== 1) throw new Error('账号服务标识或版本不符')
  console.log(url, '账号服务状态正常')
} catch (error) {
  console.error(url, error.cause?.code ?? error.message)
  process.exitCode = 1
}

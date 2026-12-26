// Check only the public status route. Never send credentials or follow redirects.
export function verifyStatus(data, strict = false) {
  if (data?.service !== 'SoSoRemote-Directory' || data.api !== 1) throw new Error('账号服务标识或版本不符')
  const registration = new Map([['open','开放注册'], ['invite','注册需要邀请码'], ['closed','暂停注册']])
  if (strict && data.registration !== 'invite') throw new Error('未确认已启用邀请注册')
  if (strict && data.relay !== true) throw new Error('未确认服务端已开启中继')
  return [registration.get(data.registration) ?? '注册方式未知',
    data.relay === true ? '服务端已开启中继' : data.relay === false ? '服务端未开启中继' : '中继状态未知'].join(' · ')
}

if (import.meta.main) {
  const url = 'https://sosoremote.tmuly.com/v1/status'
  try {
    const args = process.argv.slice(2)
    if (args.length && (args.length !== 1 || args[0] !== '--require-invite-relay')) {
      throw new Error('仅支持可选参数 --require-invite-relay')
    }
    const response = await fetch(url, {redirect:'error', signal:AbortSignal.timeout(8000)})
    if (response.status !== 200) throw new Error('HTTP ' + response.status)
    console.log(url, '账号服务状态正常', verifyStatus(await response.json(), args.length === 1))
  } catch (error) {
    console.error(url, error.cause?.code ?? error.message)
    process.exitCode = 1
  }
}

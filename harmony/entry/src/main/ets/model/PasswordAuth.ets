// 查看和填充密码前确认是机主：人脸、指纹或锁屏密码。任何不可用或失败都不放行。
import { userAuth } from '@kit.UserAuthenticationKit'
import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { authNext, AuthNext } from './PasswordPolicy'
import { SharedConfig } from './SharedPolicy'

function attempt(types: userAuth.UserAuthType[]): Promise<number> {
  return new Promise<number>((resolve, reject) => {
    const instance = userAuth.getUserAuthInstance({
      challenge: cryptoFramework.createRandom().generateRandomSync(32).data,
      authType: types,
      authTrustLevel: userAuth.AuthTrustLevel.ATL2
    }, { title: '验证身份以使用已保存的密码' })
    instance.on('result', {
      onResult: (result: userAuth.UserAuthResult) => {
        instance.off('result')
        resolve(result.result)
      }
    })
    instance.start()
  })
}

async function outcome(types: userAuth.UserAuthType[]): Promise<AuthNext> {
  try {
    return authNext(await attempt(types))
  } catch (error) {
    return authNext((error as BusinessError).code)
  }
}

export async function verifyOwner(): Promise<AuthNext> {
  const first = await outcome([userAuth.UserAuthType.FACE, userAuth.UserAuthType.FINGERPRINT, userAuth.UserAuthType.PIN])
  return first === 'pin' ? outcome([userAuth.UserAuthType.PIN]) : first
}

export class SharedAuth {
  status: string = 'failed' // 'ok' | 'canceled' | 'failed'
  token: Uint8Array | undefined = undefined
}

function sharedAttempt(challenge: Uint8Array, type: userAuth.UserAuthType): Promise<userAuth.UserAuthResult> {
  return new Promise<userAuth.UserAuthResult>((resolve, reject) => {
    // 信任级别与星枢令一致，免得同一设备上一边能用一边不能用
    const instance = userAuth.getUserAuthInstance(
      { challenge: challenge, authType: [type], authTrustLevel: userAuth.AuthTrustLevel.ATL1 },
      { title: '验证身份以使用星枢令中的密码' })
    instance.on('result', {
      onResult: (result: userAuth.UserAuthResult) => {
        instance.off('result')
        resolve(result)
      }
    })
    instance.start()
  })
}

async function sharedOutcome(challenge: Uint8Array, type: userAuth.UserAuthType): Promise<SharedAuth> {
  const auth: SharedAuth = new SharedAuth()
  try {
    const result: userAuth.UserAuthResult = await sharedAttempt(challenge, type)
    const next: AuthNext = authNext(result.result)
    auth.status = next === 'ok' || next === 'canceled' ? next : 'failed'
    auth.token = next === 'ok' ? result.token : undefined
  } catch (error) {
    auth.status = authNext((error as BusinessError).code) === 'canceled' ? 'canceled' : 'failed'
  }
  return auth
}

// 按星枢令的设置验证：只用它选定的方式，允许时失败（非取消）后才退到锁屏密码
export async function authorizeShared(challenge: Uint8Array, config: SharedConfig): Promise<SharedAuth> {
  const primary: userAuth.UserAuthType = config.mode === 'face' ? userAuth.UserAuthType.FACE :
    (config.mode === 'fingerprint' ? userAuth.UserAuthType.FINGERPRINT : userAuth.UserAuthType.PIN)
  const first: SharedAuth = await sharedOutcome(challenge, primary)
  if (first.status !== 'failed' || !config.fallback || primary === userAuth.UserAuthType.PIN) return first
  return sharedOutcome(challenge, userAuth.UserAuthType.PIN)
}

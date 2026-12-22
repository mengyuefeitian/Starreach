// 查看和填充密码前确认是机主：人脸、指纹或锁屏密码。任何不可用或失败都不放行。
import { userAuth } from '@kit.UserAuthenticationKit'
import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { authNext, AuthNext } from './PasswordPolicy'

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

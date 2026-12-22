// 查看和填充密码前确认是机主：人脸、指纹或锁屏密码。任何不可用或失败都返回 false。
import { userAuth } from '@kit.UserAuthenticationKit'
import { cryptoFramework } from '@kit.CryptoArchitectureKit'

function attempt(types: userAuth.UserAuthType[]): Promise<boolean> {
  return new Promise<boolean>((resolve, reject) => {
    const instance = userAuth.getUserAuthInstance({
      challenge: cryptoFramework.createRandom().generateRandomSync(32).data,
      authType: types,
      authTrustLevel: userAuth.AuthTrustLevel.ATL2
    }, { title: '验证身份以使用已保存的密码' })
    instance.on('result', {
      onResult: (result: userAuth.UserAuthResult) => {
        instance.off('result')
        resolve(result.result === userAuth.UserAuthResultCode.SUCCESS)
      }
    })
    instance.start()
  })
}

export async function verifyOwner(): Promise<boolean> {
  try {
    return await attempt([userAuth.UserAuthType.FACE, userAuth.UserAuthType.FINGERPRINT, userAuth.UserAuthType.PIN])
  } catch (error) {
    // 有些设备不支持其中某种生物识别：退回锁屏密码
    try {
      return await attempt([userAuth.UserAuthType.PIN])
    } catch (fallback) {
      return false
    }
  }
}

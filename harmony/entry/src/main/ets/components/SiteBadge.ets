import { ConnectionState } from '../model/SiteConnection';

interface ConnectionStyle {
  icon: Resource;
  tag: string;
  title: string;
  detail: string;
  foreground: string;
  background: string;
  darkForeground: string;
  darkBackground: string;
}

const styles = new Map<ConnectionState, ConnectionStyle>([
  [ConnectionState.Encrypted, {
    icon: $r('app.media.site_encrypted'), tag: 'HTTPS', title: '连接已加密',
    detail: 'ArkWeb 已验证此 HTTPS 连接。提交信息前，请核对网站归属。',
    foreground: '#116043', background: '#E1F5EC', darkForeground: '#84E6B9', darkBackground: '#193930'
  }],
  [ConnectionState.Plaintext, {
    icon: $r('app.media.site_warning'), tag: 'HTTP', title: '连接未加密',
    detail: '此网页使用 HTTP。请勿输入密码、验证码或支付信息。',
    foreground: '#85520B', background: '#FFF0D3', darkForeground: '#FFCF79', darkBackground: '#43301A'
  }],
  [ConnectionState.Warning, {
    icon: $r('app.media.site_warning'), tag: '警告', title: '连接存在风险',
    detail: 'ArkWeb 对当前连接发出了安全警告。请勿输入敏感信息。',
    foreground: '#85520B', background: '#FFF0D3', darkForeground: '#FFCF79', darkBackground: '#43301A'
  }],
  [ConnectionState.Rejected, {
    icon: $r('app.media.site_rejected'), tag: '风险', title: '连接验证失败',
    detail: 'ArkWeb 未能验证此连接。请核对网址，或稍后重试。',
    foreground: '#A42439', background: '#FCE6EA', darkForeground: '#FF9AA7', darkBackground: '#491F2B'
  }],
  [ConnectionState.Unconfirmed, {
    icon: $r('app.media.site_pending'), tag: '待确认', title: '连接安全性待确认',
    detail: '当前没有可确认的连接安全信息。',
    foreground: '#465573', background: '#E6EBF7', darkForeground: '#C1CEE8', darkBackground: '#29354D'
  }]
]);

export function connectionStyle(state: ConnectionState): ConnectionStyle {
  return styles.get(state)!;
}

@Component
export struct SiteBadge {
  @Prop state: ConnectionState = ConnectionState.Unconfirmed;
  @Prop dark: boolean = false;
  onOpen: () => void = () => {};

  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 4 }) {
        Image(connectionStyle(this.state).icon).width(16).height(16).accessibilityLevel('no');
        Text(connectionStyle(this.state).tag).fontSize(11).fontWeight(FontWeight.Bold)
          .fontColor(this.dark ? connectionStyle(this.state).darkForeground : connectionStyle(this.state).foreground);
      }.height(28).padding({ left: 8, right: 8 }).borderRadius(14)
        .backgroundColor(this.dark ? connectionStyle(this.state).darkBackground : connectionStyle(this.state).background);
    }.height(48).constraintSize({ minWidth: 48 }).padding({ left: 3, right: 3 }).backgroundColor(Color.Transparent).borderRadius(24)
      .accessibilityText('网站信息，' + connectionStyle(this.state).title).onClick(this.onOpen);
  }
}

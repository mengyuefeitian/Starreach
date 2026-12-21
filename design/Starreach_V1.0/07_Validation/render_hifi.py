#!/usr/bin/env python3
"""Independent raster design spec renderer (not screenshots of live browser)."""
from PIL import Image,ImageDraw,ImageFont,ImageOps
from pathlib import Path
import re,subprocess,io,json,hashlib,fitz
ROOT=Path(__file__).resolve().parents[1]
AS=ROOT/'04_Prototype/assets'
OUT=ROOT/'03_HiFi';OUT.mkdir(exist_ok=True)
js=(ROOT/'04_Prototype/app.js').read_text()
paths=dict(re.findall(r"(\w+):'([^']+)'",js[js.index('const icons='):js.index('const icon=')]))
TOK=json.loads((ROOT/'02_DesignSystem/tokens.json').read_text())
F='/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc'; B='/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc'
fontcache={};iconcache={};imgcache={}
def rgb(c):return tuple(bytes.fromhex(c[1:]))
def blend(a,b,t):return '#'+''.join(f'{round(x*(1-t)+y*t):02x}' for x,y in zip(rgb(a),rgb(b)))
def getimg(name):
 if name not in imgcache:imgcache[name]=Image.open(AS/name).convert('RGBA')
 return imgcache[name]
def raster_svg(svg,size):
 doc=fitz.open(stream=svg.encode(),filetype='svg');page=doc[0];p=page.get_pixmap(matrix=fitz.Matrix(size/page.rect.width,size/page.rect.height),alpha=True);im=Image.open(io.BytesIO(p.tobytes('png'))).convert('RGBA');doc.close();return im
def ico(n,color,size):
 key=(n,color,size)
 if key not in iconcache:
  path=paths.get(n,paths['globe'])
  svg=f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 24 24"><path d="{path}" fill="none" stroke="{color}" stroke-width="{3 if n=="more" else 1.8}" stroke-linecap="round" stroke-linejoin="round"/></svg>'
  iconcache[key]=raster_svg(svg,size)
 return iconcache[key]
def logo(size):
 if ('logo',size) not in iconcache:iconcache[('logo',size)]=getimg('logo_512.png').resize((size,size),Image.Resampling.LANCZOS)
 return iconcache[('logo',size)]
class UI:
 def __init__(self,device,theme):
  self.device=device;self.theme=theme;self.pad=device=='tablet';self.w=1280 if self.pad else 360;self.h=800;self.s=2 if self.pad else 3
  t=TOK['color'][theme];self.bg=t['background'];self.surface=t['surface'];self.text=t['text'];self.sub=t['secondary'];self.selected=t['selected'];self.toolbar=t['toolbar'];self.brand=t.get('brand',TOK['color']['brand']);self.danger=t['danger'];self.card=blend(self.surface,self.bg,.28);self.line=blend(self.sub,self.bg,.82);self.white='#FFFFFF'
  self.im=Image.new('RGB',(self.w*self.s,self.h*self.s),self.bg);self.d=ImageDraw.Draw(self.im)
  self.x=190 if self.pad else 0;self.y=125 if self.pad else 26;self.right=self.w;self.bottom=800 if self.pad else 730
 def box(self,x,y,w,h,r,c,outline=None,stroke=1):
  if w<=0 or h<=0:return
  q=tuple(round(v*self.s) for v in (x,y,x+w,y+h))
  self.d.rounded_rectangle(q,radius=round(r*self.s),fill=c,outline=outline,width=max(1,round(stroke*self.s)))
 def line1(self,x,y,x2,y2,c=None,width=1):
  self.d.line(tuple(round(v*self.s) for v in (x,y,x2,y2)),fill=c or self.line,width=max(1,round(width*self.s)))
 def tx(self,x,y,t,size=14,c=None,bold=False,anchor='lt',maxw=None):
  if not t:return
  k=(size,bold,self.s)
  if k not in fontcache:fontcache[k]=ImageFont.truetype(B if bold else F,round(size*self.s),index=2)
  ft=fontcache[k]
  if maxw:
   while len(t)>1 and self.d.textlength(t,font=ft)>maxw*self.s:
    t=t[:-2]+'…' if t.endswith('…') else t[:-1]+'…'
  self.d.text((round(x*self.s),round(y*self.s)),t,font=ft,fill=c or self.text,anchor=anchor)
 def icon(self,n,x,y,size=21,c=None):
  im=ico(n,c or self.text,round(size*self.s));self.im.paste(im,(round(x*self.s),round(y*self.s)),im)
 def lg(self,x,y,size):
  im=logo(round(size*self.s));self.im.paste(im,(round(x*self.s),round(y*self.s)),im)
 def photo(self,name,x,y,w,h,r=0,shade=None):
  size=(round(w*self.s),round(h*self.s)); im=ImageOps.fit(getimg(name),size,Image.Resampling.LANCZOS)
  if shade:
   ov=Image.new('RGBA',size); dr=ImageDraw.Draw(ov)
   for yy in range(size[1]):
    a=int(shade*yy/size[1]);dr.line((0,yy,size[0],yy),fill=(13,27,65,a))
   im=Image.alpha_composite(im,ov)
  mask=Image.new('L',size);ImageDraw.Draw(mask).rounded_rectangle((0,0,size[0]-1,size[1]-1),radius=round(r*self.s),fill=255)
  self.im.paste(im.convert('RGB'),(round(x*self.s),round(y*self.s)),mask)
 def wallpaper(self):
  x,y,w,h=self.x,self.y,self.w-self.x,(430 if self.pad else 380)
  size=(int(w*self.s),int(h*self.s));im=ImageOps.fit(getimg('wallpaper.webp'),size,Image.Resampling.LANCZOS,centering=(.73,.45)).convert('RGB')
  fade=Image.new('L',size);fd=ImageDraw.Draw(fade)
  start=int(h*self.s*.40)
  for yy in range(start,size[1]):fd.line((0,yy,size[0],yy),fill=int(255*((yy-start)/(size[1]-start))**1.4))
  im=Image.composite(Image.new('RGB',size,self.bg),im,fade);self.im.paste(im,(int(x*self.s),int(y*self.s)))
 def button(self,x,y,w,h,label,icon=None,primary=False):
  self.box(x,y,w,h,13,'#376BF0' if primary else self.selected)
  col=self.white if primary else self.brand
  if icon:self.icon(icon,x+12,y+(h-20)/2,20,col);self.tx(x+38,y+h/2,label,13,col,True,'lm',maxw=w-40)
  else:self.tx(x+w/2,y+h/2,label,13,col,True,'mm',maxw=w-12)
 def status(self,home=False):
  c='#354F9E' if (home or self.pad) else self.toolbar; fg=self.white if(home or self.pad) else self.text
  self.box(0,0,self.w,27,0,c);self.tx(18,13,'10:08',12,fg,True,'lm')
  self.icon('wifi',self.w-75,6,16,fg);self.icon('signal',self.w-55,7,15,fg);self.icon('battery',self.w-30,5,21,fg)
 def chrome(self,state):
  self.status(state=='home')
  if self.pad:
   self.box(0,26,self.w,43,0,'#4C64AF')
   for i,(n,ic) in enumerate([('星域 - 新标签页','home'),('HarmonyOS 官网','globe'),('Chromium 项目','globe')]):
    x=48+i*225;active=(state!='web' and i==0) or (state=='web' and i==1)
    self.box(x,30,218,39,12,self.toolbar if active else '#8295D4');self.icon(ic,x+10,42,16,self.text if active else '#142D61');self.tx(x+33,50,n,12,self.text if active else '#152949',active,'lm',maxw=155);self.icon('close',x+192,42,15,self.text if active else '#152949')
   self.icon('plus',735,41,23,self.white)
   self.box(0,69,self.w,56,0,self.toolbar)
   for i,n in enumerate(['back','forward','refresh']):self.icon(n,20+42*i,86,21,self.sub if i<2 else self.text)
   self.box(146,77,875,40,22,self.card,self.line);self.icon('lock' if state=='web' else 'search',161,87,20,self.sub);self.tx(190,97,'https://developer.huawei.com' if state=='web' else '搜索或输入网址',13,self.sub,False,'lm')
   for i,n in enumerate(['star','download','history','shield','more']):self.icon(n,1030+46*i,87,20)
   self.box(0,125,190,675,0,self.surface);self.line1(190,125,190,800)
   self.lg(18,145,38);self.tx(64,150,'星域',21,bold=True);self.tx(64,177,'鸿蒙浏览器',10,self.sub)
   for i,(n,l) in enumerate([('home','首页'),('tabs','标签页'),('bookmark','书签'),('history','历史记录'),('download','下载管理'),('shield','隐私与安全'),('extension','扩展中心'),('settings','设置')]):
    ya=217+i*49;act=state=={'bookmark':'bookmarks','download':'downloads','shield':'privacy','extension':'extensions'}.get(n,n)
    if act:self.box(10,ya,170,42,12,self.selected)
    self.icon(n,24,ya+10,20,self.brand if act else self.text);self.tx(58,ya+21,l,14,self.brand if act else self.text,act,'lm')
   self.box(12,646,166,136,17,self.selected,self.line)
   self.icon('globe',25,659,28,self.brand);self.tx(25,695,'Chromium 内核',15,bold=True);self.tx(25,719,'浏览器架构设计目标',11,self.sub);self.tx(25,744,'网页兼容 · 多进程隔离',11,self.sub);self.tx(25,763,'现代 Web 标准体验',11,self.sub)
  else:
   if state in ['web','reader','network','tls','permission','siteinfo','loading','split']:
    self.box(0,26,self.w,54,0,self.toolbar);self.box(10,33,300,40,23,self.card,self.line);self.icon('alert' if state=='tls' else 'globe',22,44,18,self.danger if state=='tls' else self.sub);self.tx(49,53,'developer.huawei.com',12,self.text,False,'lm');self.icon('shield',327,44,22)
    self.y=80
   nav_y=730;self.box(0,nav_y,self.w,58,0,self.surface);self.line1(0,nav_y,self.w,nav_y)
   if state in ['web','reader','network','tls','permission','siteinfo','loading','split']:
    self.box(9,734,342,47,23,self.card,self.line)
    for i,n in enumerate(['back','forward','refresh','tabs','bookmark','more']):self.icon(n,26+56*i,747,22,self.sub if i==1 else self.text)
   else:
    for i,(n,l) in enumerate([('home','首页'),('tabs','标签页'),('star','书签'),('history','历史'),('user','我的')]):
     xx=5+i*70;act=state=={'star':'bookmarks','user':'menu'}.get(n,n)
     if act:self.box(xx,734,68,48,12,self.selected)
     self.icon(n,xx+23,739,22,self.brand if act else self.sub);self.tx(xx+34,771,l,10,self.brand if act else self.sub,act,'mm')
   self.box(130,793,100,4,2,self.text)
 def header(self,title,actions=''):
  x=self.x+14;y=self.y+9;self.icon('back',x,y+3,22,self.text);self.tx(x+33,y+14,title,23 if self.pad else 20,bold=True,anchor='lm')
  if actions:self.icon(actions,self.w-40,y+3,22)
  return y+47
 def content(self):
  return (self.x+(28 if self.pad else 14),self.w-self.x-(56 if self.pad else 28))
 def row(self,x,y,w,ic,title,sub='',tail='chevron',accent=None):
  self.box(x,y,w,64,0,self.surface);self.box(x+11,y+13,38,38,12,self.selected);self.icon(ic,x+20,y+22,20,accent or self.brand)
  self.tx(x+61,y+(16 if sub else 32),title,14,bold=True,anchor='lm',maxw=w-111)
  if sub:self.tx(x+61,y+38,sub,11,self.sub,maxw=w-111)
  if tail:self.icon(tail,x+w-34,y+22,19,self.sub)
  self.line1(x+61,y+64,x+w-12,y+64)
 def field(self,x,y,w,placeholder,sort=False):
  sw=105 if sort else 0;self.box(x,y,w-sw-(8 if sort else 0),40,12,self.surface,self.line);self.icon('search',x+10,y+10,19,self.sub);self.tx(x+36,y+20,placeholder,12,self.sub,False,'lm',maxw=w-sw-40)
  if sort:self.box(x+w-sw,y,sw,40,12,self.surface,self.line);self.tx(x+w-sw+11,y+20,'默认排序',12,self.text,False,'lm');self.icon('chevron',x+w-22,y+12,15,self.sub)
 def home(self):
  self.wallpaper()
  x=self.x;ww=self.w-x;start=self.y
  if not self.pad:
   self.icon('tabs',self.w-72,start+14,20,self.white);self.icon('more',self.w-35,start+14,22,self.white)
  cy=start+(32 if self.pad else 44);ls=72 if self.pad else 58;txtsize=43 if self.pad else 32;wid=ls+12+txtsize*2
  self.lg(x+(ww-wid)/2,cy,ls);self.tx(x+(ww-wid)/2+ls+12,cy+ls/2,'星域',txtsize,self.white,True,'lm')
  self.tx(x+ww/2,cy+ls+12,'鸿蒙原生浏览器 · 基于 Chromium 内核',15 if self.pad else 12,self.white,False,'mt')
  self.box(x+ww/2-114,cy+ls+36,228,23,13,'#7087D3');self.tx(x+ww/2,cy+ls+47,'Chromium 内核  ·  更快 · 更安全',11,self.white,False,'mm')
  seary=cy+ls+73;sw=min(710,ww-28);sx=x+(ww-sw)/2
  self.box(sx,seary,sw,48,25,'#E9EEFF');self.icon('search',sx+15,seary+13,22,'#35415F');self.tx(sx+45,seary+24,'搜索或输入网址',14,'#55617F',False,'lm');self.icon('mic',sx+sw-70,seary+14,20,'#24314C');self.icon('scan',sx+sw-35,seary+14,20,'#24314C')
  qy=seary+65;data=[('华为官网','华','#D93236'),('B站','B站','#E75B9E'),('微博','微博','#F8B52D'),('知乎','知','#1976F3'),('百度','百','#315EFB'),('京东','JD','#E63B38'),('淘宝','淘','#FC7231'),('网易云','♫','#D7314D'),('腾讯新闻','讯','#30A7A0'),('添加','+','#F0F3FF')]
  cols=10 if self.pad else 5;step=(ww-28)/cols;isize=48 if self.pad else 41
  for i,(l,char,c) in enumerate(data):
   xx=x+14+(i%cols+.5)*step;yy=qy+(i//cols)*68;self.box(xx-isize/2,yy,isize,isize,13,'#F5F7FF');self.box(xx-isize/2+4,yy+4,isize-8,isize-8,9,c);self.tx(xx,yy+isize/2,char,16 if char!='+' else 24,'#6174AA' if char=='+' else self.white,True,'mm');self.tx(xx,yy+isize+8,l,11,self.text,False,'mt')
  py=qy+(75 if self.pad else 139);px=x+16;pw=ww-32
  self.box(px,py,pw,(252 if self.pad else 285),18,self.surface,self.line)
  self.tx(px+12,py+13,'今日推荐',17,bold=True);self.icon('refresh',px+pw-35,py+13,19,self.sub)
  if self.pad:
   left=pw*.48;self.photo('mountain.webp',px+14,py+47,left-17,192,12,210);self.tx(px+26,py+180,'鸿蒙生态持续进化：',20,self.white,True);self.tx(px+26,py+209,'更流畅、更智能的全场景体验',17,self.white,True,maxw=left-42)
   for i,(asset,t1,t2) in enumerate([('station.webp','中国空间站最新动态：','多项科学实验取得新进展'),('chip.webp','AI 正加速融入日常生活','从办公到创作的全新体验'),('island.webp','小众海岛','值得在春天去一次')]):
    yy=py+47+i*66;xx=px+left+8;self.photo(asset,xx,yy,118,58,8);self.tx(xx+130,yy+9,t1,14,bold=True,maxw=pw-left-146);self.tx(xx+130,yy+34,t2,12,self.sub,maxw=pw-left-146)
  else:
   self.photo('mountain.webp',px+11,py+43,pw-22,134,11,210)
   self.tx(px+22,py+125,'鸿蒙生态持续进化：',15,self.white,True);self.tx(px+22,py+148,'更流畅、更智能的全场景体验',13,self.white,True,maxw=pw-44)
   self.photo('station.webp',px+11,py+187,94,50,8);self.tx(px+114,py+193,'中国空间站最新动态',13,bold=True,maxw=pw-125);self.tx(px+114,py+215,'多项科学实验取得新进展',11,self.sub,maxw=pw-125)
  if self.pad and py+267<800:
   yy=py+266;self.box(px,yy,pw*.5-5,800-yy-10,18,self.surface,self.line);self.box(px+pw*.5+5,yy,pw*.5-5,800-yy-10,18,self.surface,self.line)
   self.tx(px+14,yy+12,'快捷功能',16,bold=True);self.tx(px+pw*.5+20,yy+12,'继续浏览',16,bold=True)
   for i,(n,l) in enumerate([('star','书签'),('history','历史'),('download','下载'),('shield','隐私'),('settings','设置')]):
    xx=px+20+i*83;self.icon(n,xx+15,yy+42,22,self.brand);self.tx(xx+26,yy+68,l,11,self.sub,False,'mt')
   self.icon('globe',px+pw*.5+23,yy+45,22,self.brand);self.tx(px+pw*.5+56,yy+43,'HarmonyOS 开发者',14,bold=True);self.tx(px+pw*.5+56,yy+66,'developer.huawei.com',11,self.sub)
 def tabs(self):
  y=self.header('标签页管理','more');x,w=self.content();self.box(x,y,w,42,14,self.surface,self.line);self.box(x+4,y+4,w/2-6,34,12,self.selected);self.tx(x+w/4,y+21,'普通 · 3',14,self.brand,True,'mm');self.tx(x+3*w/4,y+21,'无痕 · 0',14,self.sub,False,'mm')
  self.field(x,y+54,w,'搜索标签页');y+=110
  cols=4 if self.pad else 2;cw=(w-(cols-1)*12)/cols;ch=235 if self.pad else 176
  for i,(t,ic) in enumerate([('星域 - 新标签页','home'),('HarmonyOS 官网','globe'),('Chromium 项目','globe')]):
   xx=x+i%cols*(cw+12);yy=y+(i//cols)*(ch+12);self.box(xx,yy,cw,ch,17,self.surface,self.brand if i==0 else self.line,2 if i==0 else 1);self.icon(ic,xx+9,yy+12,15,self.brand);self.tx(xx+30,yy+20,t,11,bold=True,anchor='lm',maxw=cw-52);self.icon('close',xx+cw-24,yy+12,15,self.sub)
   if i==0:self.photo('wallpaper.webp',xx+7,yy+37,cw-14,ch-44,11);self.lg(xx+cw/2-22,yy+ch/2-11,44);self.tx(xx+cw/2,yy+ch/2+42,'星域',14,self.white,True,'mm')
   else:self.box(xx+7,yy+37,cw-14,ch-44,11,self.selected);self.icon('globe',xx+cw/2-19,yy+ch/2-12,38,self.brand);self.tx(xx+cw/2,yy+ch/2+41,t,13,self.text,True,'mm',maxw=cw-22)
  by=min(self.bottom-52,y+(2 if not self.pad else 1)*(ch+12)+18)
  fw=min(w,500);fx=x+(w-fw)/2
  self.button(fx+45,by,fw-90,42,'新建标签页','plus',True);self.icon('trash',fx+12,by+10,22,self.sub);self.tx(fx+fw-21,by+21,'完成',12,self.brand,True,'mm')
 def lists(self,state):
  titles={'bookmarks':'书签','folder':'书签 · 技术文档','history':'历史记录','downloads':'下载管理','settings':'设置','privacy':'隐私与安全','extensions':'扩展中心','sync':'多设备同步','empty':'书签'}
  y=self.header(titles[state],'plus' if state in ['bookmarks','folder'] else 'trash' if state=='history' else 'more' if state=='downloads' else '')
  x,w=self.content()
  if state in ['extensions','sync','empty']:
   self.box(x,y,w,self.bottom-y-18,18,self.surface,self.line);cy=y+135
   self.icon('extension' if state=='extensions' else 'sync' if state=='sync' else 'bookmark',x+w/2-28,cy,56,self.brand)
   self.tx(x+w/2,cy+83,'扩展中心' if state=='extensions' else '多设备同步' if state=='sync' else '暂无书签',22,bold=True,anchor='mm')
   self.tx(x+w/2,cy+114,'需完成内核能力验证' if state=='extensions' else '账号同步尚未接入' if state=='sync' else '添加网页或新建文件夹',13,self.sub,False,'mm')
   self.button(x+w/2-75,cy+148,150,42,'返回设置' if state!='empty' else '新建文件夹',primary=True);return
  rows=[]
  if state in ['bookmarks','folder','history','downloads']:
   if state in ['bookmarks','folder']:
    self.tx(x+4,y+8,'全部书签'+('  ›  技术文档' if state=='folder' else ''),12,self.sub);y+=30
   self.field(x,y,w,'搜索'+titles[state].split(' · ')[0],True);y+=55
  if state=='bookmarks':rows=[('folder','工作资料','文件夹','chevron'),('folder','技术文档','文件夹','chevron'),('bookmark','HarmonyOS 开发者','developer.huawei.com','more')]
  elif state=='folder':rows=[('bookmark','Chromium 项目','chromium.org','more')]
  elif state=='history':self.tx(x,y,'今天',12,self.sub);y+=24;rows=[('history','HarmonyOS 开发者','10:06 · developer.huawei.com','close'),('history','Chromium 项目','09:32 · chromium.org','close'),('history','星域设计资料','昨天 · example.com/design','close')]
  elif state=='downloads':
   for i,(name,pct,st) in enumerate([('HarmonyOS 开发指南.pdf',67,'下载中 · 24.8 MB'),('星域壁纸.zip',42,'已暂停 · 16.2 MB'),('Chromium 架构笔记.pdf',100,'已完成 · 8.4 MB'),('示例资源.zip',0,'失败 · 12 MB')]):
    yy=y+i*79;self.box(x,yy,w,73,13,self.surface,self.line);self.box(x+11,yy+16,38,38,12,self.selected);self.icon('file',x+20,yy+25,20,self.brand);self.tx(x+61,yy+11,name,13,bold=True,maxw=w-142);self.tx(x+61,yy+32,st+f' · {pct}%',11,self.sub,maxw=w-142);self.box(x+61,yy+55,w-143,5,3,self.line);self.box(x+61,yy+55,(w-143)*pct/100,5,3,self.brand);self.icon('pause' if i==0 else 'file' if i==2 else 'play',x+w-63,yy+26,20,self.brand);self.icon('trash',x+w-32,yy+27,18,self.sub)
   self.tx(x,y+335,'示例下载任务 · 进度用于演示',12,self.sub);return
  elif state=='settings':
   groups=[('外观与主页',[('settings','外观主题','浅色' if self.theme=='light' else '深色','chevron'),('home','首页推荐','显示示例资讯卡片','toggle')]),('浏览偏好',[('search','默认搜索引擎','百度','chevron'),('tabs','启动恢复上次标签','普通标签会话','toggle'),('reader','阅读字号','18 px','chevron'),('shield','隐私与安全','网站权限、浏览数据','chevron')]),('账户与关于',[('sync','多设备同步','规划功能 · 未连接','chevron'),('info','关于星域','设计原型 V1.0','chevron')])]
   if self.pad:
    for j,(title,r) in enumerate(groups):
     xx=x+j*(w/3);ww=w/3-12;self.tx(xx,y,title,12,self.sub);self.drawrows(xx,y+23,ww,r)
   else:
    for title,r in groups:
     self.tx(x,y,title,12,self.sub);y+=22;self.drawrows(x,y,w,r,58);y+=len(r)*58+12
   return
  elif state=='privacy':
   self.box(x,y,w,186,19,self.selected,self.line);self.icon('shield',x+w/2-23,y+13,46,self.brand);self.tx(x+w/2,y+74,'隐私保护',22,self.text,True,'mm');self.tx(x+w/2,y+101,'保护策略由你控制',12,self.sub,False,'mm')
   for i,(v,l) in enumerate([('128','示例拦截追踪'),('36','示例拦截广告')]):
    xx=x+10+i*(w/2-4);self.box(xx,y+118,w/2-16,57,12,self.surface);self.tx(xx+(w/2-16)/2,y+136,v,21,self.brand,True,'mm');self.tx(xx+(w/2-16)/2,y+160,l,11,self.sub,False,'mm')
   y+=200;rows=[('shield','反追踪保护','限制第三方跟踪请求','toggle'),('globe','广告拦截','规则能力待引擎验证','toggle'),('lock','优先 HTTPS','不安全连接时提示','toggle'),('info','网站权限','相机、麦克风、位置','chevron'),('trash','清除浏览数据','选择要清除的数据范围','chevron')]
  self.drawrows(x,y,w,rows)
 def drawrows(self,x,y,w,rows,rh=64):
  self.box(x,y,w,rh*len(rows),17,self.surface,self.line)
  for i,(ic,t,s,tail) in enumerate(rows):
   yy=y+i*rh;self.box(x+11,yy+(rh-38)/2,38,38,12,self.selected);self.icon(ic,x+20,yy+(rh-20)/2,20,self.brand);self.tx(x+61,yy+17,t,14,bold=True,anchor='lm',maxw=w-116)
   self.tx(x+61,yy+37,s,11,self.sub,maxw=w-116)
   if tail=='toggle':
    self.box(x+w-57,yy+(rh-25)/2,44,25,13,'#376BF0');self.box(x+w-35,yy+(rh-19)/2,19,19,10,self.white)
   elif tail:self.icon(tail,x+w-34,yy+(rh-19)/2,19,self.sub)
   if i<len(rows)-1:self.line1(x+61,yy+rh,x+w-12,yy+rh)
 def webpage(self,state):
  if state in ['network','tls']:
   x,w=self.content();y=self.y+120;self.icon('alert' if state=='network' else 'lock',x+w/2-29,y,58,self.danger);self.tx(x+w/2,y+85,'无法打开网页' if state=='network' else '连接不安全',24,bold=True,anchor='mm');self.tx(x+w/2,y+123,'检查网络连接后重试' if state=='network' else '证书验证失败，请勿继续输入敏感信息',13,self.sub,False,'mm',maxw=w-10);self.button(x+w/2-82,y+160,164,44,'重新加载',primary=True);self.tx(x+w/2,y+230,'返回首页',14,self.brand,True,'mm');return
  x,w=self.content();y=self.y+20
  if state=='reader':
   y=self.header('阅读模式','settings');self.tx(x,y,'鸿蒙生态持续进化',25,bold=True);self.tx(x,y+41,'阅读模式 · 示例正文',12,self.sub);self.tx(x,y+76,'浏览体验不仅关乎速度，',17);self.tx(x,y+105,'也关乎阅读时的专注。',17);self.photo('mountain.webp',x,y+147,w,190 if self.pad else 142,12);self.tx(x,y+(365 if self.pad else 315),'在不同设备上，阅读界面可调整字号、',16,maxw=w);self.tx(x,y+(394 if self.pad else 346),'主题和行距，以专注阅读。',16,maxw=w);return
  if state=='loading':self.box(self.x,self.y,self.w-self.x,3,0,self.line);self.box(self.x,self.y,(self.w-self.x)*.65,3,0,self.brand)
  if state=='split' and self.pad:
   self.box(x,y,(w-12)/2,595,12,self.surface,self.line);self.box(x+(w+12)/2,y,(w-12)/2,595,12,self.surface,self.line)
   for i in range(2):
    xx=x+i*(w+12)/2+16;ww=(w-12)/2-32;self.tx(xx,y+16,'HarmonyOS 开发者' if i==0 else 'Chromium 项目',17,bold=True);self.tx(xx,y+58,'网页内容 · 原型示例',12,self.brand);self.photo('mountain.webp' if i==0 else 'chip.webp',xx,y+90,ww,180,12);self.tx(xx,y+294,'全场景浏览体验',21,bold=True);self.tx(xx,y+338,'同一窗口内并列浏览两个页面。',14,self.sub,maxw=ww)
   return
  self.box(self.x,self.y,self.w-self.x,self.bottom-self.y,0,self.surface);self.tx(x,y,'HarmonyOS 开发者',15,bold=True);self.box(x+w-82,y-3,82,26,13,self.selected);self.tx(x+w-41,y+10,'示例网页',11,self.brand,True,'mm');self.line1(x,y+35,x+w,y+35)
  self.tx(x,y+58,'网页内容 · 原型示例',12,self.brand);self.tx(x,y+87,'HarmonyOS 开发者',26,bold=True);self.tx(x,y+130,'探索更智能、更流畅的数字体验。',14,self.sub,maxw=w);self.tx(x,y+154,'网页内容为本地演示，用于验证浏览。',14,self.sub,maxw=w)
  ph=254 if self.pad else 190;self.photo('mountain.webp',x,y+186,w,ph,17);self.tx(x,y+ph+208,'全场景浏览体验',19,bold=True);self.tx(x,y+ph+240,'在手机与平板之间保持一致的浏览上下文。',14,self.sub,maxw=w)
  self.button(x,y+ph+271,128,39,'阅读模式','reader');self.button(x+139,y+ph+271,128,39,'添加书签','bookmark')
 def sheet(self,state):
  if state=='search':
   if self.pad:x,y,w,h=280,135,760,370
   else:x,y,w,h=0,26,360,762
   self.box(x,y,w,h,16 if self.pad else 0,self.surface,self.line);self.icon('back',x+14,y+21,20);self.box(x+44,y+10,w-122,43,22,self.card,self.line);self.tx(x+59,y+31,'HarmonyOS',14,self.text,False,'lm');self.button(x+w-70,y+10,60,43,'前往',primary=True);self.tx(x+16,y+71,'搜索建议',12,self.sub)
   for j,t in enumerate(['访问或搜索：HarmonyOS','HarmonyOS 开发者','HarmonyOS 官网']):
    self.icon('search' if j==0 else 'history',x+22,y+102+j*52,19,self.sub);self.tx(x+54,y+111+j*52,t,14,anchor='lm');self.icon('chevron',x+w-36,y+102+j*52,17,self.sub)
   return
  dim=Image.new('RGBA',self.im.size,(18,27,57,95));self.im=Image.alpha_composite(self.im.convert('RGBA'),dim).convert('RGB');self.d=ImageDraw.Draw(self.im)
  spec={
   'menu':('更多功能',465),'addsite':('添加快捷网站',283),'permission':('网站权限请求',235),'siteinfo':('网站信息',294),'clear':('清除浏览数据',310),'theme':('外观主题',265)}
  title,h=spec[state];w=460 if self.pad else 360;x=(self.w-w)/2;y=(self.h-h)/2 if self.pad else self.h-h
  self.box(x,y,w,h,25,self.surface);self.box(x+w/2-18,y+10,36,4,3,self.sub);self.tx(x+17,y+27,title,19,bold=True);self.icon('close',x+w-39,y+27,21,self.sub);left=x+16;ww=w-32;yy=y+67
  if state=='menu':
   for j,(n,l) in enumerate([('star','书签'),('history','历史记录'),('download','下载'),('incognito','无痕浏览')]):
    sw=(ww-21)/4;xx=left+j*(sw+7);self.box(xx,yy,sw,68,14,self.card,self.line);self.icon(n,xx+sw/2-12,yy+12,24);self.tx(xx+sw/2,yy+49,l,11,self.text,False,'mm')
   yy+=79;self.drawrows(left,yy,ww,[('shield','隐私与安全','','chevron'),('extension','扩展中心','','chevron'),('sync','多设备同步','规划功能 · 未连接','chevron'),('settings','设置','','chevron'),('info','关于星域','版本 1.0 设计原型','chevron')],55)
  elif state=='addsite':
   for i,(l,v) in enumerate([('名称','开发者社区'),('网址','https://example.com')]):
    self.tx(left,yy+i*70,l,12,self.sub);self.box(left,yy+20+i*70,ww,39,12,self.card,self.line);self.tx(left+12,yy+39+i*70,v,14,anchor='lm')
   self.button(left,yy+149,ww,43,'添加',primary=True)
  elif state=='permission':
   self.tx(left,yy,'https://developer.huawei.com',13,bold=True,maxw=ww);self.tx(left,yy+30,'示例网站想使用相机。',14);self.tx(left,yy+55,'是否允许本次访问？',13,self.sub);self.button(left,yy+92,(ww-9)/2,43,'拒绝');self.button(left+(ww+9)/2,yy+92,(ww-9)/2,43,'仅本次允许',primary=True)
  elif state=='siteinfo':self.drawrows(left,yy,ww,[('lock','连接状态','仅示例 · 未验证实际 TLS',''),('globe','当前地址','developer.huawei.com',''),('shield','权限管理','','chevron')],65)
  elif state=='clear':
   for i,(l,on) in enumerate([('浏览历史',True),('下载记录（不删除文件）',False),('普通标签会话',False)]):
    self.box(left+2,yy+i*42,22,22,6,self.brand if on else self.card,self.line); 
    if on:self.icon('check',left+4,yy+i*42+2,18,self.white)
    self.tx(left+37,yy+i*42+11,l,14,anchor='lm')
   self.tx(left,yy+130,'原型仅清除本地演示数据。',12,self.sub);self.button(left,yy+165,ww,43,'确认清除所选数据',primary=True)
  else:self.drawrows(left,yy,ww,[('settings','浅色','','check' if self.theme=='light' else ''),('settings','深色','','check' if self.theme=='dark' else ''),('settings','跟随系统','','')],58)
 def incognito(self):
  x,w=self.content();y=self.y+125;self.icon('incognito',x+w/2-37,y,74,self.brand);self.tx(x+w/2,y+110,'无痕浏览',26,bold=True,anchor='mm');self.tx(x+w/2,y+153,'关闭全部无痕标签后清除',13,self.sub,False,'mm');self.tx(x+w/2,y+176,'本次会话的本地浏览记录。',13,self.sub,False,'mm');self.tx(x+w/2,y+206,'网站和网络服务商仍可能识别访问。',12,self.sub,False,'mm');self.field(x,y+244,w,'搜索或输入网址');self.button(x+w/2-94,y+306,188,44,'返回普通浏览')
 def render(self,state):
  base={'menu':'home','search':'home','addsite':'home','permission':'web','siteinfo':'web','clear':'privacy','theme':'settings'}.get(state,state)
  self.chrome(base)
  if base=='home':self.home()
  elif base=='tabs':self.tabs()
  elif base=='incognito':self.incognito()
  elif base in ['web','reader','network','tls','split','loading']:self.webpage(base)
  else:self.lists(base)
  # redrawn bottom/chrome independently to avoid any content overflow into safe areas
  if not self.pad and base=='home':
   self.box(0,730,360,58,0,self.surface);self.line1(0,730,360,730)
   for i,(n,l) in enumerate([('home','首页'),('tabs','标签页'),('star','书签'),('history','历史'),('user','我的')]):
    xx=5+i*70
    if i==0:self.box(xx,734,68,48,12,self.selected)
    self.icon(n,xx+23,739,22,self.brand if i==0 else self.sub);self.tx(xx+34,771,l,10,self.brand if i==0 else self.sub,i==0,'mm')
  if state!=base:self.sheet(state)
  return self.im
def main():
 states=['home','web','search','tabs','menu','bookmarks','folder','history','downloads','privacy','settings','reader','incognito','network','tls','permission','siteinfo','addsite','clear','theme','empty','extensions','sync','loading']
 tablet=['home','web','search','tabs','bookmarks','folder','history','downloads','privacy','settings','reader','incognito','network','tls','permission','split','extensions','sync','clear','menu']
 records=[]
 for device,items in [('phone',states),('tablet',tablet)]:
  for theme in ['light','dark']:
   dd=OUT/device/theme;dd.mkdir(parents=True,exist_ok=True)
   for i,st in enumerate(items,1):
    actualtheme='dark' if st=='incognito' else theme
    ui=UI(device,actualtheme);im=ui.render(st);name=f'{i:02d}_{st}.png';fp=dd/name;im.save(fp,optimize=True)
    records.append({'device':device,'theme':theme,'state':st,'file':str(fp.relative_to(ROOT)),'size':list(im.size)})
 (OUT/'SCREEN_MANIFEST.json').write_text(json.dumps(records,ensure_ascii=False,indent=2))
 print('Rendered',len(records),'design screens')
 # contact sheets for inspection
 for device,items in [('phone',states),('tablet',tablet)]:
  for theme in ['light','dark']:
   items2=[a for a in records if a['device']==device and a['theme']==theme]
   tn=(180,400) if device=='phone' else (320,200);cols=6 if device=='phone' else 4
   rows=(len(items2)+cols-1)//cols;board=Image.new('RGB',(cols*(tn[0]+12)+12,rows*(tn[1]+27)+12),'#dce4f4');d=ImageDraw.Draw(board)
   for j,a in enumerate(items2):
    im=Image.open(ROOT/a['file']);im.thumbnail(tn);xx=12+j%cols*(tn[0]+12);yy=12+j//cols*(tn[1]+27);board.paste(im,(xx,yy));d.text((xx,yy+tn[1]+4),a['state'],fill='#15243a',font=ImageFont.truetype(F,12,index=2))
   board.save(OUT/f'overview_{device}_{theme}.jpg',quality=92)
if __name__=='__main__':main()

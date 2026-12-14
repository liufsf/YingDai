from pathlib import Path
import plistlib,json
root=Path(__file__).resolve().parents[1]
common={'CFBundleDevelopmentRegion':'zh_CN','CFBundleExecutable':'$(EXECUTABLE_NAME)','CFBundleIdentifier':'$(PRODUCT_BUNDLE_IDENTIFIER)','CFBundleInfoDictionaryVersion':'6.0','CFBundleName':'$(PRODUCT_NAME)','CFBundleShortVersionString':'$(MARKETING_VERSION)','CFBundleVersion':'$(CURRENT_PROJECT_VERSION)'}
app=dict(common,CFBundleDisplayName='影袋',CFBundlePackageType='APPL',LSRequiresIPhoneOS=True,UILaunchScreen={},UIApplicationSceneManifest={'UIApplicationSupportsMultipleScenes':False},UISupportedInterfaceOrientations=['UIInterfaceOrientationPortrait'],NSLocalNetworkUsageDescription='连接你配置的家庭 Emby 和影袋网关，查询媒体库与任务状态。',NSAppTransportSecurity={'NSAllowsArbitraryLoads':True})
ext=dict(common,CFBundleDisplayName='收进影袋',CFBundlePackageType='XPC!',NSExtension={'NSExtensionPointIdentifier':'com.apple.share-services','NSExtensionPrincipalClass':'$(PRODUCT_MODULE_NAME).ShareViewController','NSExtensionAttributes':{'NSExtensionActivationRule':{'NSExtensionActivationSupportsText':True,'NSExtensionActivationSupportsWebURLWithMaxCount':1}}})
for folder,name,data in [('App','Info.plist',app),('ShareExtension','Info.plist',ext)]:
    (root/folder/name).write_bytes(plistlib.dumps(data,sort_keys=False))
for folder,name in [('App','YingDai'),('ShareExtension','YingDaiShare')]:
    (root/folder/(name+'.entitlements')).write_bytes(plistlib.dumps({'com.apple.security.application-groups':['group.best.liu.yingdai']}))
try:
    from PIL import Image,ImageDraw
except ImportError:
    raise SystemExit('Install Pillow: apk add py3-pillow (Linux) or python3 -m pip install pillow (macOS)')
assets=root/'App'/'Assets.xcassets'
icons=assets/'AppIcon.appiconset'
icons.mkdir(parents=True,exist_ok=True)
(assets/'Contents.json').write_text(json.dumps({'info':{'author':'xcode','version':1}}))
im=Image.new('RGB',(1024,1024),'#0c1422');d=ImageDraw.Draw(im)
d.rounded_rectangle((226,270,798,820),radius=100,fill='#e9bd70')
d.arc((350,140,674,460),180,360,fill='#e9bd70',width=55)
d.rounded_rectangle((309,370,715,666),radius=38,fill='#172238')
d.polygon([(475,440),(475,596),(600,518)],fill='#e9bd70')
for x in (341,651):
    for y in (399,462,525,588): d.rounded_rectangle((x,y,x+24,y+28),radius=4,fill='#e9bd70')
entries=[]
for size,scale in [(20,2),(20,3),(29,2),(29,3),(40,2),(40,3),(60,2),(60,3)]:
    px=int(size*scale);name=f'icon-{px}.png';im.resize((px,px),Image.Resampling.LANCZOS).save(icons/name)
    entries.append({'idiom':'iphone','size':f'{size}x{size}','scale':f'{scale}x','filename':name})
im.save(icons/'icon-1024.png');entries.append({'idiom':'ios-marketing','size':'1024x1024','scale':'1x','filename':'icon-1024.png'})
(icons/'Contents.json').write_text(json.dumps({'images':entries,'info':{'author':'xcode','version':1}},indent=2))
print('Prepared Info.plist, entitlements, and app icon assets.')

from pathlib import Path
import plistlib,json,yaml,re
root=Path(__file__).resolve().parents[1]
spec=yaml.safe_load((root/'project.yml').read_text())
assert set(spec['targets'])=={'YingDai','YingDaiShare'}
for target in spec['targets'].values():
    settings=target['settings']['base']
    p=root/settings['INFOPLIST_FILE'];info=plistlib.loads(p.read_bytes())
    assert info['CFBundleExecutable']=='$(EXECUTABLE_NAME)'
    assert info['CFBundleVersion']=='$(CURRENT_PROJECT_VERSION)'
    for entry in target['sources']: assert (root/entry['path']).is_dir()
    ent=root/target['entitlements']['path']
    assert plistlib.loads(ent.read_bytes())['com.apple.security.application-groups']==['group.best.liu.yingdai']
share=plistlib.loads((root/'ShareExtension/Info.plist').read_bytes())
assert share['NSExtension']['NSExtensionPrincipalClass']=='$(PRODUCT_MODULE_NAME).ShareViewController'
workflow=yaml.safe_load((root/'.github/workflows/ios.yml').read_text())
assert workflow['jobs']['build']['runs-on']=='macos-15'
icons=root/'App/Assets.xcassets/AppIcon.appiconset'
for icon in json.loads((icons/'Contents.json').read_text())['images']:
    assert (icons/icon['filename']).exists()
for name in ['Models.swift','LibraryStore.swift','APIClient.swift','Views.swift','Theme.swift','YingDaiApp.swift']:
    assert (root/'App'/name).stat().st_size>100
assert 'demo-' in (root/'App/LibraryStore.swift').read_text()
print('PASS: plist, entitlements, YAML, icons and required Swift files. NOT a Swift compilation or device test.')

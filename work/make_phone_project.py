"""Generate the standalone iPhone and WidgetKit Xcode project."""
from pathlib import Path
import json
import os
import plistlib
import re
import subprocess
import uuid
from xml.etree import ElementTree as ET

root = Path(__file__).resolve().parent / 'phone'
project_dir = root / 'AgentUsagePhone.xcodeproj'
project_dir.mkdir(parents=True, exist_ok=True)
objects = {}
app_name = 'AgentUsagePhone'
widget_name = 'AgentUsagePhoneWidget'
test_name = 'AgentUsagePhoneUITests'
shared_sources = ['PhoneViews.swift', 'PhoneSync.swift', 'UsageInsights.swift', 'UsageRarity.swift']
poster_sources = ['SharePosterData.swift', 'SharePosterRenderer.swift', 'SharePosterExport.swift']
def identifier(setting, default, prefix=''):
    value = os.environ.get(setting, default)
    if not value.startswith(prefix) or not re.fullmatch(r'[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+', value):
        raise SystemExit(f'Invalid identifier in {setting}')
    return value

bundle_prefix = identifier('TOKENATLAS_BUNDLE_PREFIX', 'org.example.TokenAtlas')
app_id = bundle_prefix + '.phone'
group_id = identifier('TOKENATLAS_APP_GROUP', 'group.' + app_id, 'group.')
cloud_id = identifier('TOKENATLAS_ICLOUD_CONTAINER', 'iCloud.' + bundle_prefix, 'iCloud.')
resources = 'Resources/'

def oid(key):
    return uuid.uuid5(uuid.NAMESPACE_URL, 'TokenAtlas/phone/' + key).hex[:24].upper()

def obj(key, kind, **fields):
    ident = oid(key)
    assert ident not in objects
    objects[ident] = {'isa': kind, **fields}
    return ident

def write_plist(path, fields):
    (root / path).write_bytes(plistlib.dumps(fields, sort_keys=False))

def make_configs(key, settings, debug=None, release=None):
    ids = []
    for name, more in [('Debug', debug), ('Release', release)]:
        config = {**settings, **(more or {})}
        ids.append(obj(f'{key}.{name}', 'XCBuildConfiguration', name=name, buildSettings=config))
    return obj(key+'.configs', 'XCConfigurationList', buildConfigurations=ids,
               defaultConfigurationIsVisible=0, defaultConfigurationName='Release')

def file_ref(path, file_type):
    return obj(path, 'PBXFileReference', lastKnownFileType=file_type, path=path, sourceTree='<group>')

def build_file(key, ref, **kwargs):
    return obj(key, 'PBXBuildFile', fileRef=ref, **kwargs)

def phase(key, kind, files, **fields):
    return obj(key, kind, buildActionMask=2147483647, files=files,
               runOnlyForDeploymentPostprocessing=0, **fields)

def product(key, name, typ):
    return obj(key, 'PBXFileReference', explicitFileType=typ,
               includeInIndex=0, path=name, sourceTree='BUILT_PRODUCTS_DIR')

common_info = {
    'CFBundleDevelopmentRegion': '$(DEVELOPMENT_LANGUAGE)',
    'CFBundleExecutable': '$(EXECUTABLE_NAME)',
    'CFBundleIdentifier': '$(PRODUCT_BUNDLE_IDENTIFIER)',
    'CFBundleInfoDictionaryVersion': '6.0',
    'CFBundleName': '$(PRODUCT_NAME)',
    'CFBundleShortVersionString': '$(MARKETING_VERSION)',
    'CFBundleVersion': '$(CURRENT_PROJECT_VERSION)',
    'CFBundleDisplayName': 'Agent 用量',
    'TokenAtlasCloudContainer': cloud_id,
    'TokenAtlasAppGroup': group_id
}
write_plist('Phone-Info.plist', {
    **common_info, 'CFBundlePackageType': 'APPL',
    'NSPhotoLibraryAddUsageDescription': '将你选择的 Token 用量海报保存到照片图库。',
    'NSUbiquitousContainers': {cloud_id: {
        'NSUbiquitousContainerIsDocumentScopePublic': True,
        'NSUbiquitousContainerName': 'Agent 用量',
        'NSUbiquitousContainerSupportedFolderLevels': 'One',
    }},
    'CFBundleURLTypes': [{'CFBundleURLName': app_id, 'CFBundleURLSchemes': ['tokenatlas-phone']}],
    'LSRequiresIPhoneOS': True,
    'UIApplicationSceneManifest': {
        'UIApplicationSupportsMultipleScenes': False,
        'UISceneConfigurations': {}
    },
    'UILaunchScreen': {},
    'UISupportedInterfaceOrientations': ['UIInterfaceOrientationPortrait',
          'UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight'],
    'UIBackgroundModes': ['fetch'],
    'BGTaskSchedulerPermittedIdentifiers': [app_id + '.refresh']
})
write_plist('Widget-Info.plist', {
    **common_info, 'CFBundlePackageType': 'XPC!',
    'NSExtension': {'NSExtensionPointIdentifier': 'com.apple.widgetkit-extension'}
})
write_plist('Shared.entitlements', {
    'com.apple.security.application-groups': [group_id],
    'com.apple.developer.icloud-services': ['CloudDocuments'],
    'com.apple.developer.icloud-container-identifiers': [cloud_id],
    'com.apple.developer.ubiquity-container-identifiers': [cloud_id],
})
icon_set = root / resources / 'App.xcassets/AppIcon.appiconset'
icon_master = icon_set / 'AppIcon.png'
icon_slots = []
for points in (20, 29, 40, 60):
    for scale in (2, 3):
        filename = f'AppIcon-{points}@{scale}x.png'
        pixels = str(points * scale)
        subprocess.run(['/usr/bin/sips', '--resampleHeightWidth', pixels, pixels, str(icon_master),
                        '--out', str(icon_set / filename)], check=True, stdout=subprocess.DEVNULL)
        icon_slots.append({'idiom': 'iphone', 'size': f'{points}x{points}',
                           'scale': f'{scale}x', 'filename': filename})
icon_slots.append({'idiom': 'ios-marketing', 'size': '1024x1024', 'scale': '1x',
                   'filename': icon_master.name})
(icon_set / 'Contents.json').write_text(json.dumps({
    'images': icon_slots,
    'info': {'author': 'xcode', 'version': 1}
}, indent=2) + '\n')

all_sources = shared_sources + poster_sources + ['PhoneApp.swift', 'PhoneWidget.swift', 'Tests/FirstConnectionUITests.swift']
file_refs = {f: file_ref(f, 'sourcecode.swift') for f in all_sources}
for f, typ in [('Marks.xcassets', 'folder.assetcatalog'), ('App.xcassets', 'folder.assetcatalog'),
               ('Provider-Icons-LICENSE.txt', 'text')]:
    file_refs[f] = file_ref(resources + f, typ)
configs = [file_ref(f, 'text.plist.xml') for f in ['Phone-Info.plist', 'Widget-Info.plist', 'Shared.entitlements']]
app_product = product('appProduct', app_name+'.app', 'wrapper.application')
widget_product = product('widgetProduct', widget_name+'.appex', 'wrapper.app-extension')
test_product = product('testProduct', test_name+'.xctest', 'wrapper.cfbundle')
products = obj('products', 'PBXGroup', name='Products', children=[app_product, widget_product, test_product], sourceTree='<group>')
main_group = obj('main', 'PBXGroup', children=list(file_refs.values())+configs+[products], sourceTree='<group>')

def target_config(name, bundle_id, info, **extra):
    settings = dict(PRODUCT_NAME='$(TARGET_NAME)', PRODUCT_BUNDLE_IDENTIFIER=bundle_id,
                    CODE_SIGN_STYLE='Automatic', CODE_SIGN_ENTITLEMENTS='Shared.entitlements',
                    SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) PHONE_ICLOUD_CONTAINER',
                    INFOPLIST_FILE=info, GENERATE_INFOPLIST_FILE='NO', **extra)
    return make_configs(name, settings)

def build_phases(name, sources, assets):
    src = [build_file(name+'.source.'+f, file_refs[f]) for f in sources]
    res = [build_file(name+'.resource.'+f, file_refs[f]) for f in assets]
    return [phase(name+'.sources', 'PBXSourcesBuildPhase', src),
            phase(name+'.frameworks', 'PBXFrameworksBuildPhase', []),
            phase(name+'.resources', 'PBXResourcesBuildPhase', res)]

resource_list = ['Marks.xcassets', 'Provider-Icons-LICENSE.txt']
widget_target = obj('widgetTarget', 'PBXNativeTarget', name=widget_name, productName=widget_name,
    buildConfigurationList=target_config(widget_name, app_id+'.widget', 'Widget-Info.plist',
        APPLICATION_EXTENSION_API_ONLY='YES', SKIP_INSTALL='YES',
        LD_RUNPATH_SEARCH_PATHS=['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks']),
    buildPhases=build_phases(widget_name, shared_sources+['PhoneWidget.swift'], resource_list),
    buildRules=[], dependencies=[], productReference=widget_product,
    productType='com.apple.product-type.app-extension')
proxy = obj('widgetProxy', 'PBXContainerItemProxy', containerPortal=oid('project'), proxyType=1,
            remoteGlobalIDString=widget_target, remoteInfo=widget_name)
dependency = obj('widgetDependency', 'PBXTargetDependency', target=widget_target, targetProxy=proxy)
embedded_widget = build_file('widgetCopy', widget_product, settings={'ATTRIBUTES': ['RemoveHeadersOnCopy']})
embed_phase = phase('appEmbed', 'PBXCopyFilesBuildPhase', [embedded_widget], dstPath='',
                    dstSubfolderSpec=13, name='Embed App Extensions')
app_target = obj('appTarget', 'PBXNativeTarget', name=app_name, productName=app_name,
    buildConfigurationList=target_config(app_name, app_id, 'Phone-Info.plist', SKIP_INSTALL='NO',
        ASSETCATALOG_COMPILER_APPICON_NAME='AppIcon',
        LD_RUNPATH_SEARCH_PATHS=['$(inherited)', '@executable_path/Frameworks']),
    buildPhases=build_phases(app_name, shared_sources+poster_sources+['PhoneApp.swift'], resource_list+['App.xcassets'])+[embed_phase],
    buildRules=[], dependencies=[dependency], productReference=app_product,
    productType='com.apple.product-type.application')
def ui_test_target(key, name, source, bundle_id, bundle):
    proxy = obj(key+'.hostProxy', 'PBXContainerItemProxy', containerPortal=oid('project'), proxyType=1,
                remoteGlobalIDString=app_target, remoteInfo=app_name)
    dependency = obj(key+'.hostDependency', 'PBXTargetDependency', target=app_target, targetProxy=proxy)
    return obj(key, 'PBXNativeTarget', name=name, productName=name,
        buildConfigurationList=make_configs(name, dict(
            PRODUCT_NAME='$(TARGET_NAME)', PRODUCT_BUNDLE_IDENTIFIER=bundle_id,
            CODE_SIGN_STYLE='Automatic', GENERATE_INFOPLIST_FILE='YES', TEST_TARGET_NAME=app_name,
            SKIP_INSTALL='YES')),
        buildPhases=build_phases(name, [source], []),
        buildRules=[], dependencies=[dependency], productReference=bundle,
        productType='com.apple.product-type.bundle.ui-testing')

test_target = ui_test_target('testTarget', test_name, 'Tests/FirstConnectionUITests.swift', app_id+'.uitests', test_product)
common_settings = dict(SDKROOT='iphoneos', SUPPORTED_PLATFORMS='iphoneos iphonesimulator',
    SUPPORTS_MACCATALYST='NO', TARGETED_DEVICE_FAMILY='1', IPHONEOS_DEPLOYMENT_TARGET='17.0',
    SWIFT_VERSION='5.0', CLANG_ENABLE_MODULES='YES', CLANG_ENABLE_OBJC_ARC='YES',
    ENABLE_USER_SCRIPT_SANDBOXING='YES', CURRENT_PROJECT_VERSION='40', MARKETING_VERSION='1.11.0',
    SWIFT_EMIT_LOC_STRINGS='YES')
app_groups = {'com.apple.ApplicationGroups.iOS': {'enabled': 1}, 'com.apple.iCloud': {'enabled': 1}}
project = obj('project', 'PBXProject',
    attributes=dict(LastUpgradeCheck='2700', TargetAttributes={
        app_target: {'ProvisioningStyle': 'Automatic', 'SystemCapabilities': {**app_groups, 'com.apple.BackgroundModes': {'enabled': 1}}},
        widget_target: {'ProvisioningStyle': 'Automatic', 'SystemCapabilities': app_groups},
        test_target: {'ProvisioningStyle': 'Automatic', 'TestTargetID': app_target}}),
    buildConfigurationList=make_configs('project', common_settings,
        debug=dict(SWIFT_OPTIMIZATION_LEVEL='-Onone', SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) DEBUG'),
        release=dict(SWIFT_OPTIMIZATION_LEVEL='-O', SWIFT_COMPILATION_MODE='wholemodule', VALIDATE_PRODUCT='YES')),
    compatibilityVersion='Xcode 16.0', developmentRegion='zh-Hans', knownRegions=['zh-Hans','en','Base'],
    mainGroup=main_group, productRefGroup=products, projectDirPath='', projectRoot='',
    targets=[app_target, widget_target, test_target])
project_file = project_dir/'project.pbxproj'
project_file.write_bytes(plistlib.dumps(dict(archiveVersion='1', classes={},
    objectVersion='77', objects=objects, rootObject=project), sort_keys=False))

scheme_dir = project_dir/'xcshareddata/xcschemes'
scheme_dir.mkdir(parents=True, exist_ok=True)
scheme = ET.Element('Scheme', LastUpgradeVersion='2700', version='1.7')
action = ET.SubElement(scheme, 'BuildAction', parallelizeBuildables='YES', buildImplicitDependencies='YES')
entries = ET.SubElement(action, 'BuildActionEntries')
entry = ET.SubElement(entries, 'BuildActionEntry', buildForTesting='YES', buildForRunning='YES',
                      buildForProfiling='YES', buildForArchiving='YES', buildForAnalyzing='YES')
reference = dict(BuildableIdentifier='primary', BlueprintIdentifier=app_target, BuildableName=app_name+'.app',
                 BlueprintName=app_name, ReferencedContainer='container:AgentUsagePhone.xcodeproj')
ET.SubElement(entry, 'BuildableReference', reference)
test = ET.SubElement(scheme, 'TestAction', buildConfiguration='Debug',
              selectedDebuggerIdentifier='Xcode.DebuggerFoundation.Debugger.LLDB',
              selectedLauncherIdentifier='Xcode.DebuggerFoundation.Launcher.LLDB', shouldUseLaunchSchemeArgsEnv='YES')
testable = ET.SubElement(ET.SubElement(test, 'Testables'), 'TestableReference', skipped='NO', parallelizable='NO')
ET.SubElement(testable, 'BuildableReference', dict(reference, BlueprintIdentifier=test_target,
              BuildableName=test_name+'.xctest', BlueprintName=test_name))
launch = ET.SubElement(scheme, 'LaunchAction', buildConfiguration='Debug',
                       selectedDebuggerIdentifier='',
                       selectedLauncherIdentifier='Xcode.IDEFoundation.Launcher.PosixSpawn', launchStyle='0',
                       useCustomWorkingDirectory='NO', ignoresPersistentStateOnLaunch='NO',
                       debugDocumentVersioning='YES', allowLocationSimulation='YES')
ET.SubElement(ET.SubElement(launch, 'BuildableProductRunnable', runnableDebuggingMode='0'), 'BuildableReference', reference)
profile = ET.SubElement(scheme, 'ProfileAction', buildConfiguration='Release', shouldUseLaunchSchemeArgsEnv='YES',
                        savedToolIdentifier='', useCustomWorkingDirectory='NO', debugDocumentVersioning='YES')
ET.SubElement(ET.SubElement(profile, 'BuildableProductRunnable', runnableDebuggingMode='0'), 'BuildableReference', reference)
ET.SubElement(scheme, 'AnalyzeAction', buildConfiguration='Debug')
ET.SubElement(scheme, 'ArchiveAction', buildConfiguration='Release', revealArchiveInOrganizer='YES')
ET.indent(scheme)
ET.ElementTree(scheme).write(scheme_dir/(app_name+'.xcscheme'), encoding='utf-8', xml_declaration=True)

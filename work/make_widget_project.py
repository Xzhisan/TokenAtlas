import plistlib,uuid
from pathlib import Path
work=Path(__file__).resolve().parent
dest=work/'Widget.xcodeproj';dest.mkdir(exist_ok=True)
objects={}
def obj(key,kind,**v):
 ident=uuid.uuid5(uuid.NAMESPACE_URL,'local.tokenatlas/'+key).hex[:24].upper()
 objects[ident]=dict(isa=kind,**v);return ident
def config(key,values):
 cfg=obj(key+'release','XCBuildConfiguration',name='Release',buildSettings=values)
 return obj(key+'configs','XCConfigurationList',buildConfigurations=[cfg],defaultConfigurationIsVisible=0,defaultConfigurationName='Release')
files=[];build=[]
for filename in ['Widget','Model','Dashboard','UsagePanel','Shares','Selection','Balances','AccountTiers']:
 f=obj(filename,'PBXFileReference',lastKnownFileType='sourcecode.swift',path='src/'+filename+'.swift',sourceTree='<group>')
 files.append(f);build.append(obj('build'+filename,'PBXBuildFile',fileRef=f))
for name in ['UsageInsights', 'UsageRarity']:
 f=obj(name,'PBXFileReference',lastKnownFileType='sourcecode.swift',path='phone/'+name+'.swift',sourceTree='<group>')
 files.append(f);build.append(obj('build'+name,'PBXBuildFile',fileRef=f))
product=obj('product','PBXFileReference',explicitFileType='wrapper.app-extension',path='AgentUsageWidget.appex',sourceTree='BUILT_PRODUCTS_DIR')
products=obj('products','PBXGroup',children=[product],name='Products',sourceTree='<group>')
main=obj('main','PBXGroup',children=files+[products],sourceTree='<group>')
sources=obj('sources','PBXSourcesBuildPhase',buildActionMask=2147483647,files=build,runOnlyForDeploymentPostprocessing=0)
frames=obj('frameworks','PBXFrameworksBuildPhase',buildActionMask=2147483647,files=[],runOnlyForDeploymentPostprocessing=0)
tconfig=config('target',dict(PRODUCT_NAME='AgentUsageWidget',PRODUCT_BUNDLE_IDENTIFIER='$(TOKENATLAS_BUNDLE_PREFIX).Widget',TOKENATLAS_BUNDLE_PREFIX='org.example.TokenAtlas',TOKENATLAS_ICLOUD_CONTAINER='iCloud.$(TOKENATLAS_BUNDLE_PREFIX)',CURRENT_PROJECT_VERSION='41',MARKETING_VERSION='1.11.1',INFOPLIST_FILE='macos/Widget-Info.plist',APPLICATION_EXTENSION_API_ONLY='YES',GENERATE_INFOPLIST_FILE='NO',SWIFT_ACTIVE_COMPILATION_CONDITIONS='USAGE_WIDGET',SKIP_INSTALL='YES',OTHER_LDFLAGS='$(inherited) -e _NSExtensionMain',SWIFT_VERSION='5.0',SWIFT_EMIT_LOC_STRINGS='YES',CODE_SIGNING_ALLOWED='NO'))
target=obj('target','PBXNativeTarget',buildConfigurationList=tconfig,buildPhases=[sources,frames],buildRules=[],dependencies=[],name='AgentUsageWidget',productName='AgentUsageWidget',productReference=product,productType='com.apple.product-type.app-extension')
proj=obj('project','PBXProject',attributes=dict(LastUpgradeCheck='2700'),buildConfigurationList=config('project',dict(ARCHS='$(ARCHS_STANDARD)',SDKROOT='macosx',MACOSX_DEPLOYMENT_TARGET='14.0',CLANG_ENABLE_MODULES='YES',SWIFT_OPTIMIZATION_LEVEL='-O',SWIFT_COMPILATION_MODE='wholemodule')),compatibilityVersion='Xcode 14.0',developmentRegion='en',knownRegions=['en','zh-Hans','Base'],mainGroup=main,productRefGroup=products,projectDirPath='',projectRoot='',targets=[target])
(dest/'project.pbxproj').write_bytes(plistlib.dumps(dict(archiveVersion='1',classes={},objectVersion='56',objects=objects,rootObject=proj)))

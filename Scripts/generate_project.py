#!/usr/bin/env python3
"""Generate a small, deterministic, dependency-free native Xcode project."""
from pathlib import Path
import hashlib, json
root=Path(__file__).resolve().parents[1]
src=root/'FramePilot'
proj=root/'FramePilot.xcodeproj'
proj.mkdir(exist_ok=True)
def id(s):return hashlib.sha1(s.encode()).hexdigest().upper()[:24]
def q(s):return json.dumps(str(s))
objects=[]
def item(i,isa,**props):
    lines=[]
    for k,v in props.items():
        lines.append(f'{k} = {v};')
    objects.append(f'{i} = {{isa = {isa}; '+' '.join(lines)+'};')
def arr(values):return '('+', '.join(values)+', )' if values else '()'
paths=[p.relative_to(src).as_posix() for p in src.rglob('*.swift') if 'Reference' not in p.parts]
paths.sort()
refs=[]
builds=[]
for p in paths:
    f=id('ref/'+p); b=id('build/'+p); refs.append(f); builds.append(b)
    item(f,'PBXFileReference',lastKnownFileType='sourcecode.swift',path=q(p),sourceTree='"<group>"')
    item(b,'PBXBuildFile',fileRef=f)
asset=id('asset');assetbuild=id('assetbuild');privacy=id('privacy');privacybuild=id('privacybuild')
item(asset,'PBXFileReference',lastKnownFileType='folder.assetcatalog',path='Assets.xcassets',sourceTree='"<group>"')
item(assetbuild,'PBXBuildFile',fileRef=asset)
item(privacy,'PBXFileReference',lastKnownFileType='text.xml',path='PrivacyInfo.xcprivacy',sourceTree='"<group>"')
item(privacybuild,'PBXBuildFile',fileRef=privacy)
info=id('info');item(info,'PBXFileReference',lastKnownFileType='text.plist.xml',path='Info.plist',sourceTree='"<group>"')
product=id('product');item(product,'PBXFileReference',explicitFileType='wrapper.application',includeInIndex=0,path='FramePilot.app',sourceTree='BUILT_PRODUCTS_DIR')
main=id('main');sources=id('sourcegroup');products=id('products');testproduct=id('testproduct');testgroup=id('testgroup');testref=id('testref');testbuild=id('testbuild')
item(sources,'PBXGroup',children=arr(refs+[asset,info,privacy]),path='FramePilot',sourceTree='"<group>"')
item(testproduct,'PBXFileReference',explicitFileType='wrapper.cfbundle',includeInIndex=0,path='FramePilotUITests.xctest',sourceTree='BUILT_PRODUCTS_DIR')
item(testref,'PBXFileReference',lastKnownFileType='sourcecode.swift',path='FramePilotUITests.swift',sourceTree='"<group>"')
item(testbuild,'PBXBuildFile',fileRef=testref)
item(testgroup,'PBXGroup',children=arr([testref]),path='UITests',sourceTree='"<group>"')
item(products,'PBXGroup',children=arr([product,testproduct]),name='Products',sourceTree='"<group>"')
item(main,'PBXGroup',children=arr([sources,testgroup,products]),sourceTree='"<group>"')
compile_=id('compile');resources=id('resources');frameworks=id('frameworks')
item(compile_,'PBXSourcesBuildPhase',buildActionMask=2147483647,files=arr(builds),runOnlyForDeploymentPostprocessing=0)
item(resources,'PBXResourcesBuildPhase',buildActionMask=2147483647,files=arr([assetbuild,privacybuild]),runOnlyForDeploymentPostprocessing=0)
item(frameworks,'PBXFrameworksBuildPhase',buildActionMask=2147483647,files='()',runOnlyForDeploymentPostprocessing=0)
def settings(d):return '{ '+' '.join(f'{k} = {q(v)};' for k,v in d.items())+' }'
def configs(prefix, common):
    ids=[]
    for name in ['Debug','Release']:
        cid=id(prefix+name); ids.append(cid)
        d=common.copy()
        if name=='Debug':d.update({'SWIFT_OPTIMIZATION_LEVEL':'-Onone','SWIFT_ACTIVE_COMPILATION_CONDITIONS':'DEBUG','DEBUG_INFORMATION_FORMAT':'dwarf'})
        else:d.update({'SWIFT_OPTIMIZATION_LEVEL':'-O','DEBUG_INFORMATION_FORMAT':'dwarf-with-dsym'})
        item(cid,'XCBuildConfiguration',buildSettings=settings(d),name=name)
    cid=id(prefix+'config');item(cid,'XCConfigurationList',buildConfigurations=arr(ids),defaultConfigurationIsVisible=0,defaultConfigurationName='Release')
    return cid
projconfig=configs('project',{'CLANG_ENABLE_MODULES':'YES','SDKROOT':'iphoneos','IPHONEOS_DEPLOYMENT_TARGET':'17.0','SWIFT_VERSION':'5.0','SWIFT_STRICT_CONCURRENCY':'minimal'})
targetconfig=configs('target',{'PRODUCT_NAME':'FramePilot','PRODUCT_BUNDLE_IDENTIFIER':'org.framepilot.monitor','MARKETING_VERSION':'0.3.4','CURRENT_PROJECT_VERSION':'7','INFOPLIST_FILE':'FramePilot/Info.plist','GENERATE_INFOPLIST_FILE':'NO','ASSETCATALOG_COMPILER_APPICON_NAME':'AppIcon','ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME':'AccentColor','TARGETED_DEVICE_FAMILY':'1,2','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','IPHONEOS_DEPLOYMENT_TARGET':'17.0','CODE_SIGN_STYLE':'Automatic','SWIFT_VERSION':'5.0','SWIFT_STRICT_CONCURRENCY':'minimal','ENABLE_PREVIEWS':'YES','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks','SKIP_INSTALL':'NO'})
target=id('target');project=id('project');testtarget=id('testtarget');testphase=id('testphase');testframeworks=id('testframeworks');proxy=id('proxy');dependency=id('dependency')
item(target,'PBXNativeTarget',buildConfigurationList=targetconfig,buildPhases=arr([compile_,frameworks,resources]),buildRules='()',dependencies='()',name='FramePilot',productName='FramePilot',productReference=product,productType='"com.apple.product-type.application"')
testconfig=configs('uitest',{'PRODUCT_NAME':'FramePilotUITests','PRODUCT_BUNDLE_IDENTIFIER':'org.framepilot.monitor.uitests','GENERATE_INFOPLIST_FILE':'YES','TARGETED_DEVICE_FAMILY':'1,2','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','IPHONEOS_DEPLOYMENT_TARGET':'17.0','CODE_SIGN_STYLE':'Automatic','SWIFT_VERSION':'5.0','TEST_TARGET_NAME':'FramePilot','TEST_HOST':'','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks @loader_path/Frameworks'})
item(testphase,'PBXSourcesBuildPhase',buildActionMask=2147483647,files=arr([testbuild]),runOnlyForDeploymentPostprocessing=0)
item(testframeworks,'PBXFrameworksBuildPhase',buildActionMask=2147483647,files='()',runOnlyForDeploymentPostprocessing=0)
item(proxy,'PBXContainerItemProxy',containerPortal=project,proxyType=1,remoteGlobalIDString=target,remoteInfo='FramePilot')
item(dependency,'PBXTargetDependency',target=target,targetProxy=proxy)
item(testtarget,'PBXNativeTarget',buildConfigurationList=testconfig,buildPhases=arr([testphase,testframeworks]),buildRules='()',dependencies=arr([dependency]),name='FramePilotUITests',productName='FramePilotUITests',productReference=testproduct,productType='"com.apple.product-type.bundle.ui-testing"')
item(project,'PBXProject',attributes='{ LastSwiftUpdateCheck = 2700; LastUpgradeCheck = 2700; }',buildConfigurationList=projconfig,compatibilityVersion='"Xcode 14.0"',developmentRegion='en',hasScannedForEncodings=0,knownRegions='(en, Base, ru, )',mainGroup=main,productRefGroup=products,projectDirPath='""',projectRoot='""',targets=arr([target,testtarget]))
(proj/'project.pbxproj').write_text('// !$*UTF8*$!\n{\narchiveVersion = 1;\nclasses = {};\nobjectVersion = 56;\nobjects = {\n'+'\n'.join(objects)+'\n};\nrootObject = '+project+';\n}\n')
scheme=proj/'xcshareddata/xcschemes';scheme.mkdir(parents=True,exist_ok=True)
(scheme/'FramePilot.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2700" version="1.7">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
<BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="FramePilot.app" BlueprintName="FramePilot" ReferencedContainer="container:FramePilot.xcodeproj"/>
</BuildActionEntry>
<BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">
<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{testtarget}" BuildableName="FramePilotUITests.xctest" BlueprintName="FramePilotUITests" ReferencedContainer="container:FramePilot.xcodeproj"/>
</BuildActionEntry></BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{testtarget}" BuildableName="FramePilotUITests.xctest" BlueprintName="FramePilotUITests" ReferencedContainer="container:FramePilot.xcodeproj"/></TestableReference></Testables></TestAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES">
<BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="FramePilot.app" BlueprintName="FramePilot" ReferencedContainer="container:FramePilot.xcodeproj"/></BuildableProductRunnable>
</LaunchAction><ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"/>
<AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
''')
print('Project generated: '+', '.join(paths))

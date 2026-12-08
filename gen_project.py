#!/usr/bin/env python3
"""Generate VoxelSandbox.xcodeproj/project.pbxproj + shared scheme.

The app target compiles the App/ SwiftUI + Metal sources together with the
VoxelCore simulation sources (Sources/VoxelCore) so the app and the SPM
test package always build identical core code.
"""
import hashlib, os

ROOT = os.path.dirname(os.path.abspath(__file__))
PROJ_DIR = os.path.join(ROOT, "VoxelSandbox.xcodeproj")
OUT = os.path.join(PROJ_DIR, "project.pbxproj")

APP_FILES = [
    "VoxelSandboxApp.swift", "GameController.swift", "GameView.swift",
    "MetalView.swift", "Renderer.swift", "AudioEngine.swift",
]
RENDER_FILES = [
    "RenderCore.swift",
]
CORE_FILES = [
    "Math3D.swift", "Material.swift", "ElementData.swift", "CompoundData.swift",
    "VoxelWorld.swift", "Components.swift", "Body.swift", "Particles.swift",
    "Events.swift", "Damage.swift", "Simulation.swift", "SimSystems.swift",
    "Blueprint.swift", "SaveGame.swift", "Mesher.swift", "Player.swift",
    "ToolActions.swift",
]

def uuid_for(seed):
    return hashlib.md5(("voxel-" + seed).encode()).hexdigest().upper()[:24]

proj_uuid = uuid_for("proj")
target_uuid = uuid_for("target")
config_list_proj = uuid_for("configlistproj")
config_list_target = uuid_for("configlisttarget")
debug_proj = uuid_for("debugproj")
release_proj = uuid_for("releaseproj")
debug_target = uuid_for("debugtarget")
release_target = uuid_for("releasetarget")
sources_phase = uuid_for("sourcesphase")
frameworks_phase = uuid_for("frameworksphase")
resources_phase = uuid_for("resourcesphase")
app_group = uuid_for("appgroup")
core_group = uuid_for("coregroup")
render_group = uuid_for("rendergroup")
main_group = uuid_for("maingroup")
products_group = uuid_for("productsgroup")
app_ref = uuid_for("appref")
metal_ref = uuid_for("fileShaders.metal")
metal_build = uuid_for("buildShaders.metal")
plist_ref = uuid_for("fileInfo.plist")

file_refs = {}
for name in APP_FILES:
    file_refs[("App", name)] = (uuid_for("file" + name), uuid_for("build" + name))
for name in CORE_FILES:
    file_refs[("Core", name)] = (uuid_for("file" + name), uuid_for("build" + name))
for name in RENDER_FILES:
    file_refs[("Render", name)] = (uuid_for("file" + name), uuid_for("build" + name))

L = []
def e(s=""): L.append(s)

e("// !$*UTF8*$!")
e("{")
e("\tarchiveVersion = 1;")
e("\tclasses = {")
e("\t};")
e("\tobjectVersion = 56;")
e("\tobjects = {")

# PBXBuildFile
for (grp, name), (fu, bu) in file_refs.items():
    e(f"\t\t{bu} = {{isa = PBXBuildFile; fileRef = {fu}; }};")
# (No Shaders.metal build file: shaders live in RenderCore.swift.)

# PBXFileReference
for (grp, name), (fu, bu) in file_refs.items():
    e(f'\t\t{fu} = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{name}"; sourceTree = "<group>"; }};')
e(f'\t\t{plist_ref} = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = "Info.plist"; sourceTree = "<group>"; }};')
e(f'\t\t{app_ref} = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = VoxelSandbox.app; sourceTree = BUILT_PRODUCTS_DIR; }};')

# Groups
app_children = " ".join(file_refs[("App", n)][0] + "," for n in APP_FILES) + f" {plist_ref},"
core_children = " ".join(file_refs[("Core", n)][0] + "," for n in CORE_FILES)
render_children = " ".join(file_refs[("Render", n)][0] + "," for n in RENDER_FILES)
e(f'\t\t{main_group} = {{isa = PBXGroup; children = ({app_group}, {core_group}, {render_group}, {products_group}); sourceTree = "<group>"; }};')
e(f'\t\t{app_group} = {{isa = PBXGroup; children = ({app_children}); path = App; sourceTree = "<group>"; }};')
e(f'\t\t{core_group} = {{isa = PBXGroup; children = ({core_children}); path = Sources/VoxelCore; sourceTree = "<group>"; }};')
e(f'\t\t{render_group} = {{isa = PBXGroup; children = ({render_children}); path = Sources/VoxelRender; sourceTree = "<group>"; }};')
e(f'\t\t{products_group} = {{isa = PBXGroup; children = ({app_ref}); name = Products; sourceTree = "<group>"; }};')

# Target
src_files = " ".join(bu + "," for (fu, bu) in file_refs.values())
e(f'\t\t{target_uuid} = {{isa = PBXNativeTarget; buildConfigurationList = {config_list_target}; buildPhases = ({sources_phase}, {frameworks_phase}, {resources_phase}); buildRules = (); dependencies = (); name = VoxelSandbox; productName = VoxelSandbox; productReference = {app_ref}; productType = "com.apple.product-type.application"; }};')

# Build phases
e(f"\t\t{sources_phase} = {{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({src_files}); runOnlyForDeploymentPostprocessing = 0; }};")
e(f"\t\t{frameworks_phase} = {{isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};")
e(f"\t\t{resources_phase} = {{isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};")

# Project
e(f'\t\t{proj_uuid} = {{isa = PBXProject; attributes = {{TargetAttributes = {{{target_uuid} = {{CreatedOnToolsVersion = 15.0; }}; }}; }}; buildConfigurationList = {config_list_proj}; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = {main_group}; productRefGroup = {products_group}; projectDirPath = ""; projectRoot = ""; targets = ({target_uuid}); }};')

# Configurations
PROJ_SETTINGS = 'ALWAYS_SEARCH_USER_PATHS = NO; CLANG_ENABLE_MODULES = YES; IPHONEOS_DEPLOYMENT_TARGET = 17.0; SWIFT_VERSION = 5.0;'
TARGET_SETTINGS = ('CODE_SIGN_IDENTITY = ""; CURRENT_PROJECT_VERSION = 3; GENERATE_INFOPLIST_FILE = NO; '
                   'INFOPLIST_FILE = App/Info.plist; IPHONEOS_DEPLOYMENT_TARGET = 17.0; '
                   'SDKROOT = iphoneos; SUPPORTED_PLATFORMS = iphoneos; '
                   'LD_RUNPATH_SEARCH_PATHS = ("@executable_path/Frameworks"); MARKETING_VERSION = 1.2; '
                   'PRODUCT_BUNDLE_IDENTIFIER = com.user.voxelsandbox; PRODUCT_NAME = "$(TARGET_NAME)"; '
                   'SWIFT_VERSION = 5.0; TARGETED_DEVICE_FAMILY = "1,2";')
for cuuid, name in [(debug_proj, "Debug"), (release_proj, "Release")]:
    e(f'\t\t{cuuid} = {{isa = XCBuildConfiguration; buildSettings = {{{PROJ_SETTINGS}}}; name = {name}; }};')
for cuuid, name in [(debug_target, "Debug"), (release_target, "Release")]:
    e(f'\t\t{cuuid} = {{isa = XCBuildConfiguration; buildSettings = {{{TARGET_SETTINGS}}}; name = {name}; }};')

e(f"\t\t{config_list_proj} = {{isa = XCConfigurationList; buildConfigurations = ({debug_proj}, {release_proj}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};")
e(f"\t\t{config_list_target} = {{isa = XCConfigurationList; buildConfigurations = ({debug_target}, {release_target}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};")

e("\t};")
e(f"\trootObject = {proj_uuid};")
e("}")

os.makedirs(PROJ_DIR, exist_ok=True)
with open(OUT, "w") as f:
    f.write("\n".join(L) + "\n")

# Shared scheme (minimal: build + launch the app target).
scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1500" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{target_uuid}" BuildableName = "VoxelSandbox.app" BlueprintName = "VoxelSandbox" ReferencedContainer = "container:VoxelSandbox.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{target_uuid}" BuildableName = "VoxelSandbox.app" BlueprintName = "VoxelSandbox" ReferencedContainer = "container:VoxelSandbox.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
'''
scheme_dir = os.path.join(PROJ_DIR, "xcshareddata", "xcschemes")
os.makedirs(scheme_dir, exist_ok=True)
with open(os.path.join(scheme_dir, "VoxelSandbox.xcscheme"), "w") as f:
    f.write(scheme)
print(f"Wrote {OUT} and scheme")

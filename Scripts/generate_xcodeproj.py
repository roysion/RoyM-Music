#!/usr/bin/env python3
"""Generates the RoyMMusic Xcode project from the files in the RoyMMusic folder.

The repository ships a checked-in RoyMMusic.xcodeproj. Re-run this script only if you
add or remove source/resources files outside Xcode:

    python3 Scripts/generate_xcodeproj.py
"""

from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PROJECT_NAME = "RoyMMusic"
APP_DIR = ROOT / PROJECT_NAME
PROJECT_DIR = ROOT / f"{PROJECT_NAME}.xcodeproj"
BUNDLE_ID = "com.roym.music"


def oid(key: str) -> str:
    return "A" + hashlib.sha1(key.encode("utf-8")).hexdigest()[:23].upper()


def quote(value: str) -> str:
    if re.fullmatch(r"[A-Za-z0-9_./]+", value):
        return value
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


@dataclass
class Group:
    name: str
    rel: str
    groups: dict[str, "Group"] = field(default_factory=dict)
    files: list[tuple[str, str]] = field(default_factory=list)  # name, object id

    def child(self, name: str, rel: str) -> "Group":
        if name not in self.groups:
            self.groups[name] = Group(name=name, rel=rel)
        return self.groups[name]


def add_to_tree(root: Group, rel_parts: list[str], file_name: str, file_id: str) -> None:
    current = root
    for index, part in enumerate(rel_parts):
        rel = "/".join(rel_parts[: index + 1])
        current = current.child(part, rel)
    current.files.append((file_name, file_id))


def file_type(path: Path) -> str:
    suffix = path.suffix.lower()
    if suffix == ".swift":
        return "sourcecode.swift"
    if suffix == ".plist":
        return "text.plist.xml"
    if suffix == ".mp3":
        return "audio.mp3"
    if suffix == ".lrc":
        return "text"
    if suffix == ".md":
        return "net.daringfireball.markdown"
    if path.name.endswith(".xcassets"):
        return "folder.assetcatalog"
    return "text"


def preferred_order(group_rel: str, name: str) -> tuple[int, str]:
    if group_rel == PROJECT_NAME:
        order = ["App", "Models", "Core", "Services", "Design", "Features", "Resources"]
        if name in order:
            return (order.index(name), name)
        return (50, name)
    if group_rel == f"{PROJECT_NAME}/Features":
        order = ["Home", "Search", "Library", "Player", "Sources", "Settings", "Components"]
        if name in order:
            return (order.index(name), name)
        return (50, name)
    if group_rel == f"{PROJECT_NAME}/Resources":
        order = ["Assets.xcassets", "Demo", "Info.plist"]
        if name in order:
            return (order.index(name), name)
        return (50, name)
    return (0, name)


def collect() -> tuple[list[Path], list[Path], list[Path]]:
    swift_files = sorted(APP_DIR.rglob("*.swift"))
    mp3_files = sorted(APP_DIR.rglob("*.mp3"))
    lrc_files = sorted(APP_DIR.rglob("*.lrc"))
    assets = APP_DIR / "Resources" / "Assets.xcassets"
    if not assets.exists():
        raise SystemExit("Missing RoyMMusic/Resources/Assets.xcassets")
    if not (APP_DIR / "Resources" / "Info.plist").exists():
        raise SystemExit("Missing RoyMMusic/Resources/Info.plist")
    return swift_files, mp3_files, lrc_files


def build_settings_target() -> dict[str, str]:
    return {
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
        "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
        "CODE_SIGN_STYLE": "Automatic",
        "CURRENT_PROJECT_VERSION": "1",
        "DEVELOPMENT_TEAM": "",
        "ENABLE_PREVIEWS": "YES",
        "GENERATE_INFOPLIST_FILE": "NO",
        "INFOPLIST_FILE": "RoyMMusic/Resources/Info.plist",
        "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
        "MARKETING_VERSION": "1.0.0",
        "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE_ID,
        "PRODUCT_NAME": "$(TARGET_NAME)",
        "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
        "SUPPORTS_MACCATALYST": "NO",
        "SWIFT_EMIT_LOC_STRINGS": "YES",
        "SWIFT_STRICT_CONCURRENCY": "minimal",
        "SWIFT_VERSION": "5.9",
        "TARGETED_DEVICE_FAMILY": "1",
    }


def build_settings_project_debug() -> dict[str, str]:
    return {
        "ALWAYS_SEARCH_USER_PATHS": "NO",
        "CLANG_ANALYZER_NONNULL": "YES",
        "CLANG_ANALYZER_NUMBER_OBJECT_CONVERSION": "YES_AGGRESSIVE",
        "CLANG_CXX_LANGUAGE_STANDARD": "gnu++20",
        "CLANG_ENABLE_MODULES": "YES",
        "CLANG_ENABLE_OBJC_ARC": "YES",
        "CLANG_ENABLE_OBJC_WEAK": "YES",
        "CLANG_WARN_BLOCK_CAPTURE_AUTORELEASING": "YES",
        "CLANG_WARN_BOOL_CONVERSION": "YES",
        "CLANG_WARN_COMMA": "YES",
        "CLANG_WARN_CONSTANT_CONVERSION": "YES",
        "CLANG_WARN_DEPRECATED_OBJC_IMPLEMENTATIONS": "YES",
        "CLANG_WARN_DIRECT_OBJC_ISA_USAGE": "YES_ERROR",
        "CLANG_WARN_DOCUMENTATION_COMMENTS": "YES",
        "CLANG_WARN_EMPTY_BODY": "YES",
        "CLANG_WARN_ENUM_CONVERSION": "YES",
        "CLANG_WARN_INFINITE_RECURSION": "YES",
        "CLANG_WARN_INT_CONVERSION": "YES",
        "CLANG_WARN_NON_LITERAL_NULL_CONVERSION": "YES",
        "CLANG_WARN_OBJC_IMPLICIT_RETAIN_SELF": "YES",
        "CLANG_WARN_OBJC_LITERAL_CONVERSION": "YES",
        "CLANG_WARN_OBJC_ROOT_CLASS": "YES_ERROR",
        "CLANG_WARN_QUOTED_INCLUDE_IN_FRAMEWORK_HEADER": "YES",
        "CLANG_WARN_RANGE_LOOP_ANALYSIS": "YES",
        "CLANG_WARN_STRICT_PROTOTYPES": "YES",
        "CLANG_WARN_SUSPICIOUS_MOVE": "YES",
        "CLANG_WARN_UNGUARDED_AVAILABILITY": "YES_AGGRESSIVE",
        "CLANG_WARN_UNREACHABLE_CODE": "YES",
        "CLANG_WARN__DUPLICATE_METHOD_MATCH": "YES",
        "COPY_PHASE_STRIP": "NO",
        "DEBUG_INFORMATION_FORMAT": "dwarf",
        "ENABLE_STRICT_OBJC_MSGSEND": "YES",
        "ENABLE_TESTABILITY": "YES",
        "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
        "GCC_C_LANGUAGE_STANDARD": "gnu17",
        "GCC_DYNAMIC_NO_PIC": "NO",
        "GCC_NO_COMMON_BLOCKS": "YES",
        "GCC_OPTIMIZATION_LEVEL": "0",
        "GCC_PREPROCESSOR_DEFINITIONS": ["DEBUG=1", "$(inherited)"],
        "GCC_WARN_64_TO_32_BIT_CONVERSION": "YES",
        "GCC_WARN_ABOUT_RETURN_TYPE": "YES_ERROR",
        "GCC_WARN_UNDECLARED_SELECTOR": "YES",
        "GCC_WARN_UNINITIALIZED_AUTOS": "YES_AGGRESSIVE",
        "GCC_WARN_UNUSED_FUNCTION": "YES",
        "GCC_WARN_UNUSED_VARIABLE": "YES",
        "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
        "MTL_ENABLE_DEBUG_INFO": "INCLUDE_SOURCE",
        "MTL_FAST_MATH": "YES",
        "ONLY_ACTIVE_ARCH": "YES",
        "SDKROOT": "iphoneos",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited)",
        "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
    }


def build_settings_project_release() -> dict[str, str]:
    return {
        "ALWAYS_SEARCH_USER_PATHS": "NO",
        "CLANG_ANALYZER_NONNULL": "YES",
        "CLANG_ANALYZER_NUMBER_OBJECT_CONVERSION": "YES_AGGRESSIVE",
        "CLANG_CXX_LANGUAGE_STANDARD": "gnu++20",
        "CLANG_ENABLE_MODULES": "YES",
        "CLANG_ENABLE_OBJC_ARC": "YES",
        "CLANG_ENABLE_OBJC_WEAK": "YES",
        "CLANG_WARN_BLOCK_CAPTURE_AUTORELEASING": "YES",
        "CLANG_WARN_BOOL_CONVERSION": "YES",
        "CLANG_WARN_COMMA": "YES",
        "CLANG_WARN_CONSTANT_CONVERSION": "YES",
        "CLANG_WARN_DEPRECATED_OBJC_IMPLEMENTATIONS": "YES",
        "CLANG_WARN_DIRECT_OBJC_ISA_USAGE": "YES_ERROR",
        "CLANG_WARN_DOCUMENTATION_COMMENTS": "YES",
        "CLANG_WARN_EMPTY_BODY": "YES",
        "CLANG_WARN_ENUM_CONVERSION": "YES",
        "CLANG_WARN_INFINITE_RECURSION": "YES",
        "CLANG_WARN_INT_CONVERSION": "YES",
        "CLANG_WARN_NON_LITERAL_NULL_CONVERSION": "YES",
        "CLANG_WARN_OBJC_IMPLICIT_RETAIN_SELF": "YES",
        "CLANG_WARN_OBJC_LITERAL_CONVERSION": "YES",
        "CLANG_WARN_OBJC_ROOT_CLASS": "YES_ERROR",
        "CLANG_WARN_QUOTED_INCLUDE_IN_FRAMEWORK_HEADER": "YES",
        "CLANG_WARN_RANGE_LOOP_ANALYSIS": "YES",
        "CLANG_WARN_STRICT_PROTOTYPES": "YES",
        "CLANG_WARN_SUSPICIOUS_MOVE": "YES",
        "CLANG_WARN_UNGUARDED_AVAILABILITY": "YES_AGGRESSIVE",
        "CLANG_WARN_UNREACHABLE_CODE": "YES",
        "CLANG_WARN__DUPLICATE_METHOD_MATCH": "YES",
        "COPY_PHASE_STRIP": "NO",
        "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
        "ENABLE_NS_ASSERTIONS": "NO",
        "ENABLE_STRICT_OBJC_MSGSEND": "YES",
        "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
        "GCC_C_LANGUAGE_STANDARD": "gnu17",
        "GCC_NO_COMMON_BLOCKS": "YES",
        "GCC_WARN_64_TO_32_BIT_CONVERSION": "YES",
        "GCC_WARN_ABOUT_RETURN_TYPE": "YES_ERROR",
        "GCC_WARN_UNDECLARED_SELECTOR": "YES",
        "GCC_WARN_UNINITIALIZED_AUTOS": "YES_AGGRESSIVE",
        "GCC_WARN_UNUSED_FUNCTION": "YES",
        "GCC_WARN_UNUSED_VARIABLE": "YES",
        "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
        "MTL_ENABLE_DEBUG_INFO": "NO",
        "MTL_FAST_MATH": "YES",
        "SDKROOT": "iphoneos",
        "SWIFT_COMPILATION_MODE": "wholemodule",
        "VALIDATE_PRODUCT": "YES",
    }


def render_settings(settings: dict[str, str | list[str]]) -> str:
    lines: list[str] = []
    for key in sorted(settings):
        value = settings[key]
        if isinstance(value, list):
            lines.append(f"\t\t\t\t{key} = (")
            for item in value:
                lines.append(f"\t\t\t\t\t{quote(item)},")
            lines.append("\t\t\t\t);")
        else:
            lines.append(f"\t\t\t\t{key} = {quote(value)};")
    return "\n".join(lines)


def render_group(group: Group, objects: list[str]) -> None:
    group_id = oid("group:" + group.rel)
    children: list[tuple[str, str, int]] = []

    for child in group.groups.values():
        children.append((child.name, oid("group:" + child.rel), 0))
    for file_name, file_id in group.files:
        children.append((file_name, file_id, 1))

    children.sort(key=lambda item: (item[2], preferred_order(group.rel, item[0]), item[0]))

    lines = ["\t\t" + group_id + " /* " + group.name + " */ = {", "\t\t\tisa = PBXGroup;", "\t\t\tchildren = ("]
    for name, child_id, _ in children:
        lines.append("\t\t\t\t" + child_id + " /* " + name + " */,")
    lines.append("\t\t\t);")
    # Every group rendered here is a child of another group, including the
    # top-level "RoyMMusic" group, so it needs an explicit path.
    lines.append("\t\t\tpath = " + quote(group.name) + ";")
    lines.append('\t\t\tsourceTree = "<group>";')
    lines.append("\t\t};")
    objects.append("\n".join(lines))

    for child in sorted(group.groups.values(), key=lambda value: preferred_order(group.rel, value.name)):
        render_group(child, objects)


def main() -> None:
    swift_files, mp3_files, lrc_files = collect()
    assets = APP_DIR / "Resources" / "Assets.xcassets"
    info_plist = APP_DIR / "Resources" / "Info.plist"

    build_files: list[tuple[str, str, str]] = []  # ref id, name, phase
    file_refs: list[tuple[str, str, str, str]] = []  # id, name, type, path
    sources_build_ids: list[tuple[str, str]] = []
    resources_build_ids: list[tuple[str, str]] = []

    def add_swift(path: Path) -> None:
        rel = path.relative_to(ROOT).as_posix()
        file_id = oid("fileref:" + rel)
        build_id = oid("build:" + rel)
        file_refs.append((file_id, path.name, "sourcecode.swift", path.name))
        build_files.append((build_id, path.name, "Sources"))
        sources_build_ids.append((build_id, path.name))

    def add_resource(path: Path) -> None:
        rel = path.relative_to(ROOT).as_posix()
        file_id = oid("fileref:" + rel)
        build_id = oid("build:" + rel)
        file_refs.append((file_id, path.name if path.suffix else path.name, file_type(path), path.name))
        build_files.append((build_id, path.name if path.suffix else path.name, "Resources"))
        resources_build_ids.append((build_id, path.name if path.suffix else path.name))

    for path in swift_files:
        add_swift(path)
    add_resource(assets)
    for path in mp3_files:
        add_resource(path)
    for path in lrc_files:
        add_resource(path)

    # Info.plist is referenced by INFOPLIST_FILE and must not be copied as a resource.
    info_rel = info_plist.relative_to(ROOT).as_posix()
    info_id = oid("fileref:" + info_rel)
    file_refs.append((info_id, "Info.plist", "text.plist.xml", "Info.plist"))

    extra_refs: list[tuple[str, str, str, str]] = []
    attribution = APP_DIR / "Resources" / "Demo" / "ATTRIBUTION.md"
    if attribution.exists():
        rel = attribution.relative_to(ROOT).as_posix()
        extra_refs.append((oid("fileref:" + rel), attribution.name, file_type(attribution), attribution.name))

    app_group = Group(name=PROJECT_NAME, rel=PROJECT_NAME)
    for path in swift_files + mp3_files + lrc_files:
        rel = path.relative_to(APP_DIR).as_posix().split("/")
        file_id = oid("fileref:" + path.relative_to(ROOT).as_posix())
        add_to_tree(app_group, rel[:-1], rel[-1], file_id)

    add_to_tree(app_group, ["Resources"], "Assets.xcassets", oid("fileref:" + assets.relative_to(ROOT).as_posix()))
    add_to_tree(app_group, ["Resources"], "Info.plist", info_id)
    if extra_refs:
        id_, name, _type, _ = extra_refs[0]
        add_to_tree(app_group, ["Resources", "Demo"], name, id_)

    product_id = oid("product")
    products_group = Group(name="Products", rel="Products")
    products_group.files.append((f"{PROJECT_NAME}.app", product_id))

    main_group_id = oid("mainGroup")
    products_group_id = oid("group:Products")
    app_group_id = oid("group:" + PROJECT_NAME)
    project_id = oid("project")
    target_id = oid("target")
    sources_phase_id = oid("phase:sources")
    frameworks_phase_id = oid("phase:frameworks")
    resources_phase_id = oid("phase:resources")
    project_config_list_id = oid("configlist:project")
    target_config_list_id = oid("configlist:target")
    project_debug_id = oid("config:project:Debug")
    project_release_id = oid("config:project:Release")
    target_debug_id = oid("config:target:Debug")
    target_release_id = oid("config:target:Release")

    group_objects: list[str] = []
    render_group(app_group, group_objects)

    # Products group plus root group.
    products = [
        "\t\t" + products_group_id + " /* Products */ = {",
        "\t\t\tisa = PBXGroup;",
        "\t\t\tchildren = (",
        "\t\t\t\t" + product_id + f" /* {PROJECT_NAME}.app */,",
        "\t\t\t);",
        '\t\t\tsourceTree = "<group>";',
        "\t\t};",
    ]
    root_group = [
        "\t\t" + main_group_id + " = {",
        "\t\t\tisa = PBXGroup;",
        "\t\t\tchildren = (",
        "\t\t\t\t" + app_group_id + f" /* {PROJECT_NAME} */,",
        "\t\t\t\t" + products_group_id + " /* Products */,",
        "\t\t\t);",
        '\t\t\tsourceTree = "<group>";',
        "\t\t};",
    ]

    build_file_objects = []
    for build_id, name, phase in sorted(build_files, key=lambda item: item[1].lower()):
        rel = ""
        if phase == "Sources":
            for path in swift_files:
                if path.name == name:
                    rel = path.relative_to(ROOT).as_posix()
                    break
        else:
            for path in [assets] + mp3_files + lrc_files:
                if path.name == name or (path == assets and name == assets.name):
                    rel = path.relative_to(ROOT).as_posix()
                    break
        file_ref_id = oid("fileref:" + rel) if rel else ""
        build_file_objects.append(
            "\t\t" + build_id + " /* " + name + " in " + phase + " */ = {isa = PBXBuildFile; fileRef = "
            + file_ref_id + " /* " + name + " */; };"
        )

    file_ref_objects = []
    for file_id, name, type_, path in sorted(file_refs, key=lambda item: item[1].lower()):
        file_ref_objects.append(
            "\t\t" + file_id + " /* " + name + " */ = {isa = PBXFileReference; lastKnownFileType = " + type_
            + "; path = " + quote(path) + '; sourceTree = "<group>"; };'
        )
    for file_id, name, type_, path in extra_refs:
        file_ref_objects.append(
            "\t\t" + file_id + " /* " + name + " */ = {isa = PBXFileReference; lastKnownFileType = " + type_
            + "; path = " + quote(path) + '; sourceTree = "<group>"; };'
        )
    file_ref_objects.append(
        "\t\t" + product_id + " /* " + PROJECT_NAME + ".app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = "
        + PROJECT_NAME + ".app; sourceTree = BUILT_PRODUCTS_DIR; };"
    )

    build_file_block = "\n".join(build_file_objects)
    file_ref_block = "\n".join(file_ref_objects)
    root_group_block = "\n".join(root_group)
    group_block = "\n".join(group_objects)
    products_block = "\n".join(products)
    resources_block = "\n".join(
        "\t\t\t\t" + build_id + " /* " + name + " in Resources */,"
        for build_id, name in sorted(resources_build_ids, key=lambda item: item[1].lower())
    )
    sources_block = "\n".join(
        "\t\t\t\t" + build_id + " /* " + name + " in Sources */,"
        for build_id, name in sorted(sources_build_ids, key=lambda item: item[1].lower())
    )

    project_file = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 56;
\tobjects = {{

/* Begin PBXBuildFile section */
{build_file_block}
/* End PBXBuildFile section */

/* Begin PBXFileReference section */
{file_ref_block}
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
\t\t{frameworks_phase_id} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
{root_group_block}
{group_block}
{products_block}
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{target_id} /* {PROJECT_NAME} */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {target_config_list_id} /* Build configuration list for PBXNativeTarget "{PROJECT_NAME}" */;
\t\t\tbuildPhases = (
\t\t\t\t{sources_phase_id} /* Sources */,
\t\t\t\t{frameworks_phase_id} /* Frameworks */,
\t\t\t\t{resources_phase_id} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = {PROJECT_NAME};
\t\t\tproductName = {PROJECT_NAME};
\t\t\tproductReference = {product_id} /* {PROJECT_NAME}.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{project_id} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 1600;
\t\t\t\tLastUpgradeCheck = 1600;
\t\t\t\tTargetAttributes = {{
\t\t\t\t\t{target_id} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 16.0;
\t\t\t\t\t}};
\t\t\t\t}};
\t\t\t}};
\t\t\tbuildConfigurationList = {project_config_list_id} /* Build configuration list for PBXProject "{PROJECT_NAME}" */;
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = "zh-Hans";
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\ten,
\t\t\t\tBase,
\t\t\t\t"zh-Hans",
\t\t\t);
\t\t\tmainGroup = {main_group_id};
\t\t\tproductRefGroup = {products_group_id} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{target_id} /* {PROJECT_NAME} */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
\t\t{resources_phase_id} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{resources_block}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
\t\t{sources_phase_id} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{sources_block}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin XCBuildConfiguration section */
\t\t{project_debug_id} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{render_settings(build_settings_project_debug())}
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{project_release_id} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{render_settings(build_settings_project_release())}
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{target_debug_id} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{render_settings(build_settings_target())}
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{target_release_id} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{render_settings(build_settings_target())}
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{project_config_list_id} /* Build configuration list for PBXProject "{PROJECT_NAME}" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{project_debug_id} /* Debug */,
\t\t\t\t{project_release_id} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{target_config_list_id} /* Build configuration list for PBXNativeTarget "{PROJECT_NAME}" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{target_debug_id} /* Debug */,
\t\t\t\t{target_release_id} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
/* End XCConfigurationList section */
\t}};
\trootObject = {project_id} /* Project object */;
}}
"""

    PROJECT_DIR.mkdir(parents=True, exist_ok=True)
    (PROJECT_DIR / "project.pbxproj").write_text(project_file, encoding="utf-8")

    scheme_dir = PROJECT_DIR / "xcshareddata" / "xcschemes"
    scheme_dir.mkdir(parents=True, exist_ok=True)
    scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES"
      buildArchitectures = "Automatic">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target_id}"
               BuildableName = "{PROJECT_NAME}.app"
               BlueprintName = "{PROJECT_NAME}"
               ReferencedContainer = "container:{PROJECT_NAME}.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES"
      shouldAutocreateTestPlan = "YES">
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "{PROJECT_NAME}.app"
            BlueprintName = "{PROJECT_NAME}"
            ReferencedContainer = "container:{PROJECT_NAME}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "{PROJECT_NAME}.app"
            BlueprintName = "{PROJECT_NAME}"
            ReferencedContainer = "container:{PROJECT_NAME}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
    (scheme_dir / f"{PROJECT_NAME}.xcscheme").write_text(scheme, encoding="utf-8")

    workspace_dir = PROJECT_DIR / "project.xcworkspace"
    workspace_dir.mkdir(parents=True, exist_ok=True)
    (workspace_dir / "contents.xcworkspacedata").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<Workspace\n'
        '   version = "1.0">\n'
        '   <FileRef\n'
        '      location = "self:">\n'
        '   </FileRef>\n'
        '</Workspace>\n',
        encoding="utf-8",
    )

    (workspace_dir / "xcshareddata").mkdir(exist_ok=True)
    (workspace_dir / "xcshareddata" / "IDEWorkspaceChecks.plist").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        '<plist version="1.0">\n'
        '<dict>\n'
        '\t<key>IDEDidComputeMac32BitWarning</key>\n'
        '\t<true/>\n'
        '</dict>\n'
        '</plist>\n',
        encoding="utf-8",
    )

    print(f"Wrote {PROJECT_DIR / 'project.pbxproj'}")
    print(f"  Swift files: {len(swift_files)}")
    print(f"  Audio files: {len(mp3_files)}")
    print(f"  Lyric files: {len(lrc_files)}")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Static gates for the app target.

Gate 1 (registration): every .swift under App/Features/LocalLibrary is listed in
project.pbxproj — a file on disk that is not registered silently never compiles,
which is how the LocalLibrary merge first lost half its views.

Gate 2 (deployment target consistency): project.pbxproj and the CI workflow must
agree on the iOS deployment target. The workflow passes
IPHONEOS_DEPLOYMENT_TARGET on the xcodebuild command line, which *overrides*
pbxproj — so editing one and not the other is a silent no-op.

NOTE: the old "iOS 17+ API ban" gate is retired on purpose. The app target moved
to iOS 26, so iOS 17 APIs (ContentUnavailableView, @Observable, two-parameter
onChange, presentationDetents, …) are all legal now. Keeping that list would flag
correct code.

Exit code 0 = pass, 1 = fail.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PBX = os.path.join(ROOT, "Legado.xcodeproj", "project.pbxproj")
SRC = os.path.join(ROOT, "App", "Features", "LocalLibrary")
WORKFLOW = os.path.join(ROOT, ".github", "workflows", "build-external-reader.yml")

EXPECTED_TARGET = "26.0"

errors = []

# ---- gate 1: registration ----
if os.path.isdir(SRC):
    pbx = open(PBX, encoding="utf-8").read()
    registered = set(re.findall(r"/\* ([A-Za-z0-9_]+\.swift) \*/", pbx))
    for f in sorted(os.listdir(SRC)):
        if f.endswith(".swift") and f not in registered:
            errors.append(f"[pbxproj] {f} 未在 project.pbxproj 登记")

# ---- gate 2: deployment target consistency ----
pbx_targets = set(re.findall(r"IPHONEOS_DEPLOYMENT_TARGET = ([0-9.]+);", open(PBX, encoding="utf-8").read()))
if pbx_targets != {EXPECTED_TARGET}:
    errors.append(f"[target] pbxproj 部署目标为 {sorted(pbx_targets)}，期望仅 {EXPECTED_TARGET}")

if os.path.isfile(WORKFLOW):
    wf = open(WORKFLOW, encoding="utf-8").read()
    wf_targets = set(re.findall(r"IPHONEOS_DEPLOYMENT_TARGET=([0-9.]+)", wf))
    if wf_targets != {EXPECTED_TARGET}:
        errors.append(
            f"[target] CI workflow 的 IPHONEOS_DEPLOYMENT_TARGET 为 {sorted(wf_targets)}，期望 {EXPECTED_TARGET}"
            "（命令行参数会覆盖 pbxproj）"
        )
else:
    errors.append("[target] 未找到 build-external-reader.yml")

if errors:
    print("LOCALMERGE CHECK FAILED:")
    for e in errors:
        print("  " + e)
    sys.exit(1)
print("LOCALMERGE CHECK OK")

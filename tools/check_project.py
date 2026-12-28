from pathlib import Path
import json
import plistlib
import re
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
with (root / 'IOSCamera/Info.plist').open('rb') as f:
    info = plistlib.load(f)
for key in ('NSCameraUsageDescription', 'NSMicrophoneUsageDescription', 'NSLocalNetworkUsageDescription'):
    assert key in info
for p in root.rglob('Contents.json'):
    json.loads(p.read_text(encoding='utf-8'))
ET.parse(root / 'IOSCamera.xcodeproj/xcshareddata/xcschemes/IOSCamera.xcscheme')
project = (root / 'IOSCamera.xcodeproj/project.pbxproj').read_text()
defined = set(re.findall(r'\b(A[0-9A-F]{23})\s*=', project))
used = set(re.findall(r'\bA[0-9A-F]{23}\b', project))
assert used == defined, used - defined
for file in ('IOSCameraApp.swift', 'CameraEngine.swift', 'CameraServer.swift', 'NetworkDiscovery.swift'):
    assert (root / 'IOSCamera' / file).is_file() and file in project
for file in ('control.html', 'screen.html', 'player.js', 'logo.svg'):
    assert (root / 'IOSCamera/Web' / file).is_file()
print('Project metadata and resource checks passed')

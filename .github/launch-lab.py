import json, os, plistlib, subprocess, sys, time
UDID = sys.argv[1]
SET = 'LibreChat/Resources/Assets.xcassets/LaunchMark.imageset/Light@%dx.png'
run = lambda *a, **k: subprocess.run(a, check=True, **k)
SDK = subprocess.check_output(['xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path'], text=True).strip()
os.makedirs('out', exist_ok=True); os.makedirs('lab', exist_ok=True)
open('lab/main.swift', 'w').write('''
import SwiftUI
import UIKit
struct Lab: App {
    init() { Thread.sleep(forTimeInterval: 5) }
    var body: some Scene { WindowGroup { Image("LaunchMark").frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea().background(Color.white.ignoresSafeArea()) } }
}
Lab.main()
''')
run('xcrun', '-sdk', 'iphonesimulator', 'swiftc', '-target', 'arm64-apple-ios17.0-simulator', '-sdk', SDK, 'lab/main.swift', '-o', 'lab/Lab')
STORY = '''<?xml version="1.0" encoding="UTF-8"?>
<document type="com.apple.InterfaceBuilder3.CocoaTouch.Storyboard.XIB" version="3.0" toolsVersion="22505" targetRuntime="iOS.CocoaTouch" propertyAccessControl="none" useAutolayout="YES" launchScreen="YES" useTraitCollections="YES" useSafeAreas="YES" colorMatched="YES" initialViewController="vc">
<dependencies><plugIn identifier="com.apple.InterfaceBuilder.IBCocoaTouchPlugin" version="22504"/></dependencies>
<scenes><scene sceneID="s"><objects><viewController id="vc" sceneMemberID="viewController"><view key="view" contentMode="scaleToFill" id="v"><rect key="frame" x="0.0" y="0.0" width="402" height="874"/><autoresizingMask key="autoresizingMask" widthSizable="YES" heightSizable="YES"/><subviews><imageView contentMode="center" image="LaunchMark" translatesAutoresizingMaskIntoConstraints="NO" id="i"><rect key="frame" x="159" y="395" width="84" height="84"/></imageView></subviews><color key="backgroundColor" systemColor="systemBackgroundColor"/><constraints><constraint firstItem="i" firstAttribute="centerX" secondItem="v" secondAttribute="centerX" id="a"/><constraint firstItem="i" firstAttribute="centerY" secondItem="v" secondAttribute="centerY" id="b"/></constraints></view></viewController><placeholder placeholderIdentifier="IBFirstResponder" id="r" sceneMemberID="firstResponder"/></objects></scene></scenes>
<resources><image name="LaunchMark" width="84" height="84"/></resources></document>'''
open('lab/Launch.storyboard', 'w').write(STORY)
def image(rev, scale, path):
    open(path, 'wb').write(subprocess.check_output(['git', 'show', f'{rev}:{SET % scale}']))
SRGB, P3 = 'c63ed5b', '29032db'
for name in ('list-srgb', 'list-p3', 'list-both', 'story-srgb', 'story-p3', 'story-both'):
    kind, colour = name.split('-')
    folder = f'lab/{name}'; catalog = f'{folder}/A.xcassets/LaunchMark.imageset'; app = f'{folder}/Lab.app'
    os.makedirs(catalog); os.makedirs(app)
    images = []
    for tag, rev in (('sRGB', SRGB), ('display-P3', P3)):
        if colour != 'both' and (colour == 'srgb') != (tag == 'sRGB'): continue
        for scale in (1, 2, 3):
            file = f'{tag}{scale}.png'; image(rev, scale, f'{catalog}/{file}')
            entry = {'filename': file, 'idiom': 'universal', 'scale': f'{scale}x'}
            if colour == 'both': entry['display-gamut'] = tag
            images.append(entry)
    json.dump({'images': images, 'info': {'author': 'xcode', 'version': 1}}, open(f'{catalog}/Contents.json', 'w'))
    json.dump({'info': {'author': 'xcode', 'version': 1}}, open(f'{folder}/A.xcassets/Contents.json', 'w'))
    run('xcrun', 'actool', '--compile', app, '--platform', 'iphonesimulator', '--minimum-deployment-target', '17.0', '--target-device', 'iphone', f'{folder}/A.xcassets', stdout=subprocess.DEVNULL)
    info = {'CFBundleIdentifier': f'lab.{name}', 'CFBundleExecutable': 'Lab', 'CFBundleName': name, 'CFBundlePackageType': 'APPL',
            'CFBundleVersion': '1', 'CFBundleShortVersionString': '1', 'MinimumOSVersion': '17.0', 'UIDeviceFamily': [1], 'LSRequiresIPhoneOS': True}
    if kind == 'list': info['UILaunchScreen'] = {'UIImageName': 'LaunchMark'}
    else:
        info['UILaunchStoryboardName'] = 'Launch'
        run('xcrun', 'ibtool', '--compile', f'{app}/Launch.storyboardc', '--target-device', 'iphone', '--minimum-deployment-target', '17.0', 'lab/Launch.storyboard')
    plistlib.dump(info, open(f'{app}/Info.plist', 'wb'))
    run('cp', 'lab/Lab', app); run('codesign', '-s', '-', '--force', app)
    run('xcrun', 'simctl', 'install', UDID, app); time.sleep(3)
    launch = subprocess.Popen(['xcrun', 'simctl', 'launch', UDID, f'lab.{name}']); time.sleep(3)
    run('xcrun', 'simctl', 'io', UDID, 'screenshot', f'out/{name}-launch.png'); launch.wait(timeout=60); time.sleep(6)
    run('xcrun', 'simctl', 'io', UDID, 'screenshot', f'out/{name}-app.png')
    run('xcrun', 'simctl', 'terminate', UDID, f'lab.{name}')

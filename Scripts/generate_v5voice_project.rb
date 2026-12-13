#!/usr/bin/env ruby
# Generates Examples/IrodoriV5Voice.xcodeproj: the Irodori v5 Small MF trial screens
# (from Corvelis/irodori-tts-coreml v0.3.1) plus ReazonSpeech recognition (IrodoriSpeechCpp).
require 'xcodeproj'
require 'pathname'
require 'fileutils'

root = Pathname.new(__dir__).parent
version = root.join('VERSION').read.strip
path = root.join('Examples/IrodoriV5Voice.xcodeproj')
FileUtils.rm_rf(path)
project = Xcodeproj::Project.new(path.to_s)

group = project.main_group.new_group('IrodoriV5Voice', 'IrodoriV5Voice')
refs = root.join('Examples/IrodoriV5Voice').glob('*.swift').sort.map { |file| group.new_file(file.basename.to_s) }
assets = group.new_file('Assets.xcassets')

docs = project.main_group.new_group('Documents', '..')
documents = %w[LICENSE NOTICE THIRD_PARTY_NOTICES.md].map { |name| docs.new_file(name) }
licenses = docs.new_file('LICENSES')
licenses.last_known_file_type = 'folder'
v5_docs = docs.new_file('Distribution/V5')
v5_docs.last_known_file_type = 'folder'

package = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
package.relative_path = '..'
project.root_object.package_references << package
speech_package = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
speech_package.relative_path = '../Packages/IrodoriSpeechCpp'
project.root_object.package_references << speech_package

name = 'IrodoriV5Voice'
target = project.new_target(:application, name, :ios, '18.0')
target.add_file_references(refs)
([assets] + documents + [licenses, v5_docs]).each { |ref| target.resources_build_phase.add_file_reference(ref, true) }
[[package, 'IrodoriTTSV5'], [speech_package, 'IrodoriSpeechCpp']].each do |dependency, product_name|
  product = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
  product.package = dependency
  product.product_name = product_name
  target.package_product_dependencies << product
  build = project.new(Xcodeproj::Project::Object::PBXBuildFile)
  build.product_ref = product
  target.frameworks_build_phase.files << build
end
target.build_configurations.each do |config|
  s = config.build_settings
  s['PRODUCT_BUNDLE_IDENTIFIER'] = 'org.example.irodori.v5voice.ios'
  s['SWIFT_VERSION'] = '5.0'
  s['ASSETCATALOG_COMPILER_APPICON_NAME'] = 'AppIcon-iOS'
  s['GENERATE_INFOPLIST_FILE'] = 'YES'
  s['INFOPLIST_FILE'] = 'IrodoriV5Voice/Info-iOS.plist'
  s['INFOPLIST_KEY_CFBundleDisplayName'] = 'Irodori V5 音声'
  s['INFOPLIST_KEY_NSMicrophoneUsageDescription'] = '話しかけた声を文字にするために、マイクで録音します。'
  s['INFOPLIST_KEY_UILaunchScreen_Generation'] = 'YES'
  s['INFOPLIST_KEY_UIApplicationSceneManifest_Generation'] = 'YES'
  s['TARGETED_DEVICE_FAMILY'] = '1,2'
  s['EXCLUDED_ARCHS[sdk=iphonesimulator*]'] = 'x86_64'
  s['CODE_SIGN_STYLE'] = 'Automatic'
  s['MARKETING_VERSION'] = version
  s['CURRENT_PROJECT_VERSION'] = '1'
end
project.predictabilize_uuids
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.set_launch_target(target)
scheme.save_as(path, name, true)
project.save
puts path

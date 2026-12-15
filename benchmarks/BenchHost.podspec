# The bench host (host/ios/BenchHost.swift) as a local pod, for the React
# Native and Flutter apps' iOS builds; Isomer's and Valdi's apps link the same
# file through Bazel (benchmarks/README.md). Each app's Podfile takes it by
# path: `pod 'BenchHost', :path => '../../..'`.
Pod::Spec.new do |s|
  s.name = 'BenchHost'
  s.version = '1.0.0'
  s.summary = "The cross-framework benchmark's bench host"
  s.homepage = 'https://github.com/AttilaTheFun/isomer'
  s.license = { :type => 'Apache-2.0' }
  s.author = 'Isomer'
  s.source = { :git => 'https://github.com/AttilaTheFun/isomer.git' }
  s.platform = :ios, '15.0'
  s.swift_version = '6.0'
  s.default_subspec = 'Core'

  s.subspec 'Core' do |core|
    core.source_files = 'host/ios/BenchHost.swift'
  end

  # React Native's Bench module (as BenchModule.kt is on Android).
  s.subspec 'ReactNative' do |react|
    react.dependency 'BenchHost/Core'
    react.dependency 'React-Core'
    react.source_files = 'host/ios/react_native/BenchModule.m'
  end

  # The contacts app's canned database, in the app's main bundle (where
  # op-sqlite's moveAssetsDatabase looks for it).
  s.subspec 'ContactsData' do |data|
    data.resources = 'contacts/data/contacts.sqlite'
  end
end

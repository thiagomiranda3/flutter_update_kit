Pod::Spec.new do |s|
  s.name = 'flutter_update_kit'
  s.version = '0.3.0'
  s.summary = 'Present the App Store product for the running Flutter application.'
  s.homepage = 'https://github.com/thiagomiranda3/flutter_update_kit'
  s.license = { :type => 'MIT', :file => '../LICENSE' }
  s.author = 'Thiago Miranda'
  s.source = { :path => '.' }
  s.source_files = 'flutter_update_kit/Sources/flutter_update_kit/**/*.swift'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'
  s.swift_version = '5.0'
end

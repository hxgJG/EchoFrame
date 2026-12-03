Pod::Spec.new do |s|
  s.name             = 'music_downloader'
  s.version          = '0.1.0'
  s.summary          = 'Flutter integration for Quark audio downloads.'
  s.homepage         = 'https://github.com/hxgJG/EchoFrame'
  s.author           = 'Lumio contributors'
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*.swift'
  s.ios.deployment_target = '13.0'
  s.osx.deployment_target = '13.0'
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.swift_version = '5.0'
end

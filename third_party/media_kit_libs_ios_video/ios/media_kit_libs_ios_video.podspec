Pod::Spec.new do |s|
  s.name             = 'media_kit_libs_ios_video'
  s.version          = '1.1.4'
  s.summary          = 'Empty stand-in for media_kit iOS libs (spyou_mpv ships its own).'
  s.homepage         = 'https://github.com/Spyou/Zangetsu'
  s.license          = { :type => 'MIT' }
  s.author           = { 'Zangetsu' => 'none@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '13.0'
  s.swift_version = '5.0'
end

Pod::Spec.new do |s|
  s.name             = 'zangetsu_ios_hls'
  s.version          = '0.0.1'
  s.summary          = 'Background HLS transfers for Zangetsu'
  s.homepage         = 'https://github.com/Spyou/Zangetsu'
  s.license          = { :type => 'GPL-3.0' }
  s.author           = 'Zangetsu contributors'
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*.swift'
  s.dependency 'Flutter'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end

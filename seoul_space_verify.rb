# frozen_string_literal: true
# encoding: UTF-8

require 'sketchup.rb'
require 'extensions.rb'

module SeoulSpaceVerify
  set_constant = lambda do |name, value|
    remove_const(name) if const_defined?(name, false)
    const_set(name, value)
  end

  set_constant.call(:EXTENSION_NAME, 'Verify Tool'.freeze)
  set_constant.call(:EXTENSION_VERSION, '1.0.7'.freeze)
  set_constant.call(:EXTENSION_CREATOR, 'ULOL'.freeze)
  set_constant.call(:EXTENSION_DESCRIPTION, '모델링 파일 검증 참고용 도구'.freeze)
  set_constant.call(:EXTENSION_COPYRIGHT, 'Copyright 2026 ULOL. All rights reserved.'.freeze)
  set_constant.call(
    :EXTENSION,
    SketchupExtension.new(
      EXTENSION_NAME,
      File.join(__dir__, 'seoul_space_verify', 'core')
    )
  )
  EXTENSION.creator = EXTENSION_CREATOR
  EXTENSION.description = EXTENSION_DESCRIPTION
  EXTENSION.version = EXTENSION_VERSION
  EXTENSION.copyright = EXTENSION_COPYRIGHT

  Sketchup.register_extension(EXTENSION, true)
end

# frozen_string_literal: true
# encoding: UTF-8

require 'sketchup.rb'
require 'extensions.rb'

module SeoulSpaceVerify
  EXTENSION_NAME = 'Verify Tool'.freeze
  EXTENSION_VERSION = '1.0.4'.freeze
  EXTENSION_CREATOR = 'ULOL'.freeze
  EXTENSION_DESCRIPTION = '모델링 파일 검증 참고용 도구'.freeze
  EXTENSION_COPYRIGHT = 'Copyright 2026 ULOL. All rights reserved.'.freeze

  EXTENSION = SketchupExtension.new(
    EXTENSION_NAME,
    File.join(__dir__, 'seoul_space_verify', 'core')
  )
  EXTENSION.creator = EXTENSION_CREATOR
  EXTENSION.description = EXTENSION_DESCRIPTION
  EXTENSION.version = EXTENSION_VERSION
  EXTENSION.copyright = EXTENSION_COPYRIGHT

  Sketchup.register_extension(EXTENSION, true)
end

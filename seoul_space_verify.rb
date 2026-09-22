# frozen_string_literal: true
# encoding: UTF-8

require 'sketchup.rb'
require 'extensions.rb'

module SeoulSpaceVerify
  EXTENSION_NAME = 'Seoul Space Verify'.freeze
  EXTENSION_VERSION = '0.6.0'.freeze
  EXTENSION_CREATOR = 'ULOL'.freeze
  EXTENSION_DESCRIPTION = 'Seoul Space model verification extension.'.freeze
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

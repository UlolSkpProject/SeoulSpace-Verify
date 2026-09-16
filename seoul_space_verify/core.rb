# frozen_string_literal: true
# encoding: UTF-8

require 'sketchup.rb'

module SeoulSpaceVerify
  ROOT_PATH = __dir__ unless const_defined?(:ROOT_PATH, false)

  require_relative 'material_transparency_cache'
  require_relative 'face_orientation_inspector'
  require_relative 'solid_overlap_inspector'
  require_relative 'modeling_inspector'
  require_relative 'modeling_material_service'
  require_relative 'model_focus_service'
  require_relative 'overlap_overlay'
  require_relative 'application'
  require_relative 'ui/main_dialog'

  class << self
    def show_dialog
      main_dialog.show
    end

    def close_dialog
      @main_dialog&.close
      @main_dialog = nil
      @application = nil
    end

    def register_ui
      return if @ui_registered

      @command = ::UI::Command.new(EXTENSION_NAME) { show_dialog }
      @command.tooltip = EXTENSION_NAME
      @command.status_bar_text = 'Seoul Space 모델 점검 창을 엽니다.'

      icon_path = File.join(ROOT_PATH, 'icons', 'verify.svg')
      if File.file?(icon_path)
        @command.small_icon = icon_path
        @command.large_icon = icon_path
      end

      ::UI.menu('Extensions').add_item(@command)

      @toolbar = ::UI::Toolbar.new(EXTENSION_NAME)
      @toolbar.add_item(@command)
      @toolbar.restore

      @ui_registered = true
    end

    private

    def application
      @application ||= Application.new
    end

    def main_dialog
      @main_dialog ||= UI::MainDialog.new(application)
    end
  end
end

SeoulSpaceVerify.register_ui

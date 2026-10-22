# frozen_string_literal: true
# encoding: UTF-8

require 'sketchup.rb'
require_relative 'ui/seoul_space_toolbar'
require_relative 'bridges/native_bridge'
require_relative 'bridges/orientation_native_bridge'
require_relative 'bridges/edge_native_bridge'
require_relative 'bridges/adjacency_native_bridge'

module SeoulSpacePluginsMenu
  desired_groups = %i[tag rm verify indoorgml obj manager].freeze
  if const_defined?(:EXPECTED_GROUPS, false) && const_get(:EXPECTED_GROUPS) != desired_groups
    remove_const(:EXPECTED_GROUPS)
  end
  const_set(:EXPECTED_GROUPS, desired_groups) unless const_defined?(:EXPECTED_GROUPS, false)
  const_set(:FALLBACK_DELAY, 0.25) unless const_defined?(:FALLBACK_DELAY, false)

  @groups ||= {}
  @timer_id = nil unless instance_variable_defined?(:@timer_id)
  @built = false unless instance_variable_defined?(:@built)
  @built_groups ||= if @built
                      @groups.keys.each_with_object({}) { |key, memo| memo[key] = true }
                    else
                      {}
                    end
  class << self
    def korean?
      return false unless defined?(::Sketchup) && ::Sketchup.respond_to?(:get_locale)

      ::Sketchup.get_locale.to_s.downcase.start_with?('ko')
    end

    def text(english, korean)
      korean? ? korean : english
    end

    def register(group, order:, &builder)
      raise ArgumentError, 'menu builder is required' unless builder

      key = group.to_sym
      @groups[key] = {
        order: Integer(order),
        builder: builder
      }

      if @built
        append_group(key)
      elsif ready?
        cancel_timer
        build
      else
        schedule_build
      end
    end

    private

    def menu
      @menu ||= ::UI.menu('Extensions').add_submenu(
        text('SeoulSpace Plugins', 'SeoulSpace 플러그인')
      )
    end

    def ready?
      (EXPECTED_GROUPS - @groups.keys).empty?
    end

    def schedule_build
      return if @built
      return unless ::UI.respond_to?(:start_timer)

      cancel_timer
      @timer_id = ::UI.start_timer(FALLBACK_DELAY, false) do
        @timer_id = nil
        build
      end
    end

    def cancel_timer
      return unless @timer_id

      ::UI.stop_timer(@timer_id)
      @timer_id = nil
    rescue StandardError
      @timer_id = nil
    end

    def build
      return if @built || @groups.empty?

      target_menu = menu
      @built_groups = {}

      @groups.sort_by { |_key, group| group[:order] }.each_with_index do |(key, group), index|
        target_menu.add_separator if index.positive?
        group[:builder].call(target_menu)
        @built_groups[key] = true
      end

      @built = true
    rescue StandardError => e
      puts "[SeoulSpacePluginsMenu] Build failed: #{e.class}: #{e.message}"
    end

    def append_group(key)
      return if @built_groups[key]

      group = @groups[key]
      return unless group

      target_menu = menu
      target_menu.add_separator unless @built_groups.empty?
      group[:builder].call(target_menu)
      @built_groups[key] = true
    rescue StandardError => e
      puts "[SeoulSpacePluginsMenu] Late group append failed (#{key}): #{e.class}: #{e.message}"
    end
  end
end

module SeoulSpaceVerify
  ROOT_PATH = __dir__ unless const_defined?(:ROOT_PATH, false)

  require_relative 'services/material_transparency_cache'
  require_relative 'inspectors/solid_overlap_inspector'
  require_relative 'inspectors/bounding_box_inspector'
  require_relative 'inspectors/unused_items_inspector'
  require_relative 'inspectors/modeling_inspector'
  require_relative 'services/modeling_material_service'
  require_relative 'services/model_focus_service'
  require_relative 'services/overlap_overlay'
  require_relative 'services/face_vertex_overlay'
  require_relative 'app/application'
  require_relative 'ui/main_dialog'

  class << self
    def show_dialog
      main_dialog.show
    end

    def register_ui
      return if @ui_registered

      @command = ::UI::Command.new(
        SeoulSpacePluginsMenu.text('SeoulSpace Verify', '모델 점검')
      ) { show_dialog }
      description = SeoulSpacePluginsMenu.text(
        'Check Modeling, RM, Bounding Box, and unused model assets.',
        'Modeling, RM, Bounding Box와 미사용 모델 항목을 점검합니다.'
      )
      @command.tooltip = SeoulSpacePluginsMenu.text('Model Check', '모델 점검')
      @command.status_bar_text = description

      icon_path = File.join(ROOT_PATH, 'icons', 'verify.svg')
      if File.file?(icon_path)
        @command.small_icon = icon_path
        @command.large_icon = icon_path
      end

      SeoulSpacePluginsMenu.register(:verify, order: 30) do |menu|
        menu.add_item(@command)
      end
      SeoulSpaceToolbar.register(:verify, order: 30, items: [@command])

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

at_exit do
  application = SeoulSpaceVerify.instance_variable_get(:@application)
  application.clear_inspection_session if application&.respond_to?(:clear_inspection_session)
  SeoulSpaceVerify::NativeBridge.clear_session
  SeoulSpaceVerify::OrientationNativeBridge.clear_session
  SeoulSpaceVerify::EdgeNativeBridge.clear_session
  SeoulSpaceVerify::AdjacencyNativeBridge.clear_session
rescue StandardError
  nil
end
